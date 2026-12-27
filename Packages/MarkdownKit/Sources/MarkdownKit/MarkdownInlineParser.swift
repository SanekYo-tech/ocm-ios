/// The inline parser: reads the raw bytes of one text container — a paragraph, a
/// heading, a list item's first paragraph, a table cell — and builds `[MarkdownInline]`.
///
/// It is a port of cmark's `inlines.c`. One pass over the bytes resolves what is
/// complete in itself as it goes — escapes, entities, code spans, autolinks, raw
/// HTML — and notes the rest on two stacks: the `[` and `![` whose `]` is still to
/// come, and the runs of `*`, `_` and `~` that may make emphasis. A `]` tries to make
/// a link out of what its `[` gathered; the delimiters are paired once the end is
/// reached, in place, in the linked list of nodes. The parts live in their own files:
/// ``MarkdownEmphasis``, ``MarkdownLinkParser``, ``MarkdownInlineHTML`` and
/// ``MarkdownAutolink``.
final class MarkdownInlineParser {
    /// A closing run of backticks is looked for only when the opening run is at most
    /// this long; a longer run is text, as in cmark.
    private static let maximumBackticks = 1000

    let input: [UInt8]
    /// Where the input ends: its trailing whitespace is cut off before parsing, so that
    /// the last line of a paragraph never ends in a hard break.
    let end: Int
    var position = 0
    let references: [String: MarkdownReference]
    let root = MarkdownInlineNode(kind: .root)
    var lastDelimiter: MarkdownDelimiter?
    var lastBracket: MarkdownBracket?
    /// Whether a `[` that can still become a link is open. A link never goes inside a link.
    var noLinkOpeners = true
    /// Where the last run of each length of backticks was, once the input has been
    /// searched for a closing run that does not exist: no later code span searches again.
    var backticks: [Int]
    var scannedForBackticks = false
    /// Once one of these constructs is found to run past the end of the input, no later
    /// one is looked for, which keeps a text full of `<!--` from costing quadratic time.
    var skipHTMLComment = false
    var skipHTMLCDATA = false
    var skipHTMLDeclaration = false
    var skipHTMLProcessingInstruction = false
    private let footnoteLabels: Set<String>

    /// The inline content of a text container's raw lines.
    static func parse(_ bytes: [UInt8], references: [String: MarkdownReference], footnotes: Set<String>) -> [MarkdownInline] {
        let parser = MarkdownInlineParser(bytes, references: references, footnotes: footnotes)
        return parser.parse()
    }

    init(_ bytes: [UInt8], references: [String: MarkdownReference], footnotes: Set<String>) {
        input = bytes
        var end = bytes.count
        while end > 0, MarkdownBytes.isWhitespace(bytes[end - 1]) { end -= 1 }
        self.end = end
        self.references = references
        footnoteLabels = footnotes
        backticks = [Int](repeating: 0, count: Self.maximumBackticks + 1)
    }

    func parse() -> [MarkdownInline] {
        while position < end { parseOne() }
        processEmphasis(stackBottom: 0)
        return convert(root, insideLink: false)
    }

    // MARK: - One node

    private func parseOne() {
        switch input[position] {
        case 0x0A, 0x0D:
            append(handleNewline())
        case 0x60:
            append(handleBackticks())
        case 0x5C:
            append(handleBackslash())
        case 0x26:
            append(handleEntity())
        case 0x3C:
            append(handlePointyBrace())
        case 0x2A, 0x5F:
            handleDelim(input[position])
        case 0x7E:
            handleTilde()
        case 0x5B:
            openBracket()
        case 0x5D:
            if let node = handleCloseBracket() { append(node) }
        case 0x21:
            handleExclamationMark()
        case 0x77:
            if !wwwAutolink() { parseText() }
        case 0x3A:
            if !urlAutolink() { parseText() }
        default:
            parseText()
        }
    }

    func at(_ index: Int) -> UInt8 {
        index < end ? input[index] : 0
    }

    func text(_ literal: [UInt8]) -> MarkdownInlineNode {
        MarkdownInlineNode(kind: .text, literal: literal)
    }

    func append(_ node: MarkdownInlineNode) {
        root.append(node)
    }

    /// A run of text up to the next special character. Before a line ending it loses
    /// its trailing spaces and tabs.
    private func parseText() {
        let start = position
        var stop = position + 1
        while stop < end, !MarkdownInlineScanner.isSpecial(input[stop]) { stop += 1 }
        position = stop
        var literal = Array(input[start..<stop])
        if stop >= end || input[stop] == 0x0A || input[stop] == 0x0D {
            while let last = literal.last, MarkdownBytes.isSpaceOrTab(last) { literal.removeLast() }
        }
        append(text(literal))
    }

    /// A line ending: a hard break after two spaces, otherwise a soft break. The spaces
    /// and tabs that begin the next line are skipped — a lazy continuation line keeps
    /// its indentation.
    private func handleNewline() -> MarkdownInlineNode {
        let newlinePosition = position
        if input[position] == 0x0D { position += 1 }
        if position < end, input[position] == 0x0A { position += 1 }
        while position < end, MarkdownBytes.isSpaceOrTab(input[position]) { position += 1 }
        let hard = newlinePosition > 1 && input[newlinePosition - 1] == 0x20 && input[newlinePosition - 2] == 0x20
        return MarkdownInlineNode(kind: hard ? .hardBreak : .softBreak)
    }

    /// A backslash: an escape before ASCII punctuation, a hard break before a line
    /// ending, and a plain backslash otherwise.
    private func handleBackslash() -> MarkdownInlineNode {
        position += 1
        if MarkdownBytes.isPunctuation(at(position)) {
            position += 1
            return text([input[position - 1]])
        }
        if position < end, input[position] == 0x0A || input[position] == 0x0D {
            if input[position] == 0x0D { position += 1 }
            if position < end, input[position] == 0x0A { position += 1 }
            return MarkdownInlineNode(kind: .hardBreak)
        }
        return text([0x5C])
    }

    /// An entity reference, or a plain `&`.
    private func handleEntity() -> MarkdownInlineNode {
        position += 1
        guard let (value, consumed) = MarkdownEntities.resolve(input, from: position, to: end) else {
            return text([0x26])
        }
        position += consumed
        return text(value)
    }

    /// A code span: a run of backticks closed by a run of the same length. Without a
    /// closing run, the opening run is text.
    private func handleBackticks() -> MarkdownInlineNode {
        let initial = position
        while position < end, input[position] == 0x60 { position += 1 }
        let openerLength = position - initial
        let start = position
        guard let closer = scanToClosingBackticks(openerLength) else {
            position = start
            return text(Array(input[initial..<start]))
        }
        position = closer
        return MarkdownInlineNode(kind: .code, literal: normalizeCode(input[start..<closer - openerLength]))
    }

    /// Searches for a closing run of `openerLength` backticks from the position, which
    /// moves to its end; `nil` when there is none, in which case the position ends at
    /// the end of the input.
    private func scanToClosingBackticks(_ openerLength: Int) -> Int? {
        guard openerLength <= Self.maximumBackticks,
              !(scannedForBackticks && backticks[openerLength] <= position) else { return nil }
        while true {
            while position < end, input[position] != 0x60 { position += 1 }
            guard position < end else { break }
            var numticks = 0
            while position < end, input[position] == 0x60 {
                position += 1
                numticks += 1
            }
            if numticks <= Self.maximumBackticks { backticks[numticks] = position - numticks }
            if numticks == openerLength { return position }
        }
        scannedForBackticks = true
        return nil
    }

    /// The content of a code span: line endings become spaces, and when both ends are
    /// a single space and the content is not all spaces, one space comes off each end —
    /// as cmark reads it, which checks the rewritten bytes, so a lone line ending ends
    /// up as one space that stays.
    private func normalizeCode(_ content: ArraySlice<UInt8>) -> [UInt8] {
        var bytes = Array(content)
        var write = 0
        var containsNonSpace = false
        for read in bytes.indices {
            switch bytes[read] {
            case 0x0D:
                if read + 1 >= bytes.count || bytes[read + 1] != 0x0A {
                    bytes[write] = 0x20
                    write += 1
                }
            case 0x0A:
                bytes[write] = 0x20
                write += 1
            default:
                bytes[write] = bytes[read]
                write += 1
            }
            if bytes[read] != 0x20 { containsNonSpace = true }
        }
        bytes.removeLast(bytes.count - write)
        if containsNonSpace, bytes.first == 0x20, bytes.last == 0x20 {
            bytes = Array(bytes.dropFirst().dropLast())
        }
        return bytes
    }

    // MARK: - Brackets

    /// At a `[`: a footnote reference when a definition of the label exists, otherwise
    /// the bracket is noted for a link or an image and becomes text if none is made.
    private func openBracket() {
        if let node = footnoteReference() {
            append(node)
            return
        }
        position += 1
        let node = text([0x5B])
        append(node)
        pushBracket(image: false, node: node)
    }

    /// At a `!`: an image opens with `![`, otherwise the `!` is text.
    private func handleExclamationMark() {
        position += 1
        guard position < end, input[position] == 0x5B else {
            append(text([0x21]))
            return
        }
        position += 1
        let node = text([0x21, 0x5B])
        append(node)
        pushBracket(image: true, node: node)
    }

    private func pushBracket(image: Bool, node: MarkdownInlineNode) {
        let bracket = MarkdownBracket(node: node, position: position, image: image, previous: lastBracket)
        lastBracket?.bracketAfter = true
        lastBracket = bracket
        if !image { noLinkOpeners = false }
    }

    /// `[^label]` for a label that is defined somewhere in the text. GitHub's
    /// footnote syntax, which the block parser collects the definitions of.
    private func footnoteReference() -> MarkdownInlineNode? {
        guard position + 1 < end, input[position + 1] == 0x5E else { return nil }
        var labelEnd = position + 2
        while labelEnd < end, !MarkdownBytes.isWhitespace(input[labelEnd]), input[labelEnd] != 0x5B, input[labelEnd] != 0x5D {
            labelEnd += 1
        }
        let label = Array(input[(position + 2)..<labelEnd])
        guard labelEnd > position + 2, labelEnd < end, input[labelEnd] == 0x5D,
              let key = MarkdownReference.normalizeLabel(label), footnoteLabels.contains(key) else { return nil }
        position = labelEnd + 1
        return MarkdownInlineNode(kind: .footnote, literal: label)
    }

    /// Takes the last `count` bytes off the last text node: the letters of the `http`
    /// of a URL autolink were read as text and belong to the link instead.
    func unput(_ count: Int) {
        if let last = root.lastChild, last.kind == .text, last.literal.count >= count {
            last.literal.removeLast(count)
        }
    }

    // MARK: - The result

    /// The tree as public nodes. Adjacent text nodes are merged into one — they are
    /// one run of text to the reader — and outside links, the email autolinks are
    /// found in the merged text.
    private func convert(_ node: MarkdownInlineNode, insideLink: Bool) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        var pending: [UInt8] = []
        var child = node.firstChild
        while let current = child {
            if current.kind == .text {
                pending += current.literal
            } else {
                appendText(&pending, to: &result, insideLink: insideLink)
                result.append(convertNode(current, insideLink: insideLink))
            }
            child = current.next
        }
        appendText(&pending, to: &result, insideLink: insideLink)
        return result
    }

    private func appendText(_ pending: inout [UInt8], to result: inout [MarkdownInline], insideLink: Bool) {
        guard !pending.isEmpty else { return }
        if insideLink {
            result.append(.text(MarkdownBytes.decode(pending)))
        } else {
            result += MarkdownAutolink.emailLinks(in: pending)
        }
        pending = []
    }

    private func convertNode(_ node: MarkdownInlineNode, insideLink: Bool) -> MarkdownInline {
        switch node.kind {
        case .root:
            preconditionFailure("the root is not a node of the result")
        case .text:
            return .text(MarkdownBytes.decode(node.literal))
        case .code:
            return .code(MarkdownBytes.decode(node.literal))
        case .html:
            return .html(MarkdownBytes.decode(node.literal))
        case .softBreak:
            return .softBreak
        case .hardBreak:
            return .hardBreak
        case .footnote:
            return .footnoteReference(MarkdownBytes.decode(node.literal))
        case .emphasis:
            return .emphasis(convert(node, insideLink: insideLink))
        case .strong:
            return .strong(convert(node, insideLink: insideLink))
        case .strikethrough:
            return .strikethrough(convert(node, insideLink: insideLink))
        case .link:
            return .link(text: convert(node, insideLink: true), url: MarkdownBytes.decode(node.url),
                         title: node.title.map { MarkdownBytes.decode($0) })
        case .image:
            return .image(alt: MarkdownBytes.decode(altText(of: node)), url: MarkdownBytes.decode(node.url),
                          title: node.title.map { MarkdownBytes.decode($0) })
        }
    }

    /// The alt text of an image, as cmark renders it into the `alt` attribute: text,
    /// code and HTML as they are, line breaks as spaces, markup stripped.
    private func altText(of node: MarkdownInlineNode) -> [UInt8] {
        var bytes: [UInt8] = []
        var child = node.firstChild
        while let current = child {
            switch current.kind {
            case .text, .code, .html:
                bytes += current.literal
            case .footnote:
                bytes.append(0x5B)
                bytes += current.literal
                bytes.append(0x5D)
            case .softBreak, .hardBreak:
                bytes.append(0x20)
            case .root:
                break
            default:
                bytes += altText(of: current)
            }
            child = current.next
        }
        return bytes
    }
}
