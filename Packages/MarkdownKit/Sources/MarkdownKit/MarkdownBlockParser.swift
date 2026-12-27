/// The block parser: a port of the line-by-line algorithm of the spec's appendix, as
/// the reference implementation (cmark) spells it out.
///
/// Every line goes through three steps. First the open containers are tried in turn,
/// from the document down to the innermost block: does the line continue the block
/// quote, the list item, the code block? Whatever prefix each of them claims is
/// consumed. Then the rest of the line is checked for the blocks it may start. Finally
/// what is left becomes a line of text in the innermost open block. Blocks that a line
/// did not continue are closed, unless the line turns out to be a lazy continuation of
/// an open paragraph. The open blocks form a stack, the document at its bottom.
final class MarkdownBlockParser {
    private let document: MarkdownNode
    var stack: [MarkdownNode]
    private var line = MarkdownLine(bytes: [], start: 0, end: 0)
    private var cursor = MarkdownCursor(line: MarkdownLine(bytes: [], start: 0, end: 0))
    var lineNumber = 0
    /// The container the current line continued, and how deep in the stack it is.
    var matchedDepth = 0
    var lastMatched: MarkdownNode?
    /// Whether this line opened a block; blocks opened by the line are never "unmatched".
    var openedThisLine = false
    var references: [String: MarkdownReference]
    private(set) var footnoteLabels: Set<String> = []

    /// Containers nested deeper than this are not opened: it keeps a hostile text from
    /// costing quadratic time and the output from nesting without bound.
    static let maximumDepth = 1000

    init(references: [String: MarkdownReference]) {
        let document = MarkdownNode(kind: .document, line: 0)
        self.document = document
        stack = [document]
        self.references = references
    }

    func parse(_ text: String) -> [MarkdownBlock] {
        let (bytes, ranges) = MarkdownLines.split(text)
        for range in ranges {
            processLine(MarkdownLine(bytes: bytes, start: range.lowerBound, end: range.upperBound))
        }
        while stack.count > 1 { closeTip() }
        // every text container is parsed once the whole text is read, so that a link
        // finds its definition wherever in the document it is given
        return MarkdownBlockBuilder.build(document, references: references, footnoteLabels: footnoteLabels)
    }

    // MARK: - One line

    private func processLine(_ newLine: MarkdownLine) {
        lineNumber += 1
        line = newLine
        cursor = MarkdownCursor(line: line)
        guard let (depth, allMatched) = checkOpenBlocks() else { return }
        matchedDepth = depth
        lastMatched = stack[depth]
        openedThisLine = false
        let container = openNewBlocks(allMatched: allMatched)
        addText(to: container)
    }

    var tip: MarkdownNode { stack[stack.count - 1] }

    /// Steps the open containers through the line, consuming each one's prefix.
    /// Returns the depth of the last container that continued and whether all of them
    /// did; `nil` when the line is finished here (a closing fence, or a blank line
    /// in a run of blank lines inside a list).
    private func checkOpenBlocks() -> (depth: Int, allMatched: Bool)? {
        var depth = 0
        while true {
            if depth + 1 >= stack.count { return (depth, true) }
            let container = stack[depth + 1]
            cursor.findFirstNonspace()
            switch container.kind {
            case .blockQuote:
                guard cursor.indent <= 3, line.at(cursor.firstNonspace) == 0x3E else { return (depth, false) }
                cursor.advance(cursor.indent + 1, columns: true)
                if MarkdownBytes.isSpaceOrTab(line.at(cursor.offset)) { cursor.advance(1, columns: true) }
            case .list:
                // Blank lines between items make a list loose, but only the first of a
                // run of them changes anything; the rest are skipped without work.
                if cursor.blank {
                    if container.lastLineWasBlank, cursor.indent == 0 {
                        if tip.kind == .code || tip.kind == .html { appendLine(to: tip) }
                        return nil
                    }
                    container.lastLineWasBlank = true
                } else {
                    container.lastLineWasBlank = false
                }
            case .item:
                guard let data = container.listData else { return (depth, false) }
                if cursor.indent >= data.markerOffset + data.padding {
                    cursor.advance(data.markerOffset + data.padding, columns: true)
                } else if cursor.blank, !container.children.isEmpty {
                    cursor.advance(cursor.firstNonspace - cursor.offset, columns: false)
                } else {
                    return (depth, false)
                }
            case .code:
                var shouldContinue = true
                if !continuesCodeBlock(container, &shouldContinue) { return shouldContinue ? (depth, false) : nil }
            case .heading:
                return (depth, false)
            case .html:
                if cursor.blank, (6...7).contains(container.htmlType) { return (depth, false) }
            case .paragraph, .table:
                if cursor.blank { return (depth, false) }
            case .footnoteDefinition:
                if cursor.indent >= 4 {
                    cursor.advance(4, columns: true)
                } else if !cursor.blank {
                    return (depth, false)
                }
            case .document, .thematicBreak:
                break
            }
            depth += 1
        }
    }

    /// Whether the line continues a code block; for a fenced block, a closing fence
    /// ends it and the line with it.
    private func continuesCodeBlock(_ container: MarkdownNode, _ shouldContinue: inout Bool) -> Bool {
        guard let code = container.codeData else { return false }
        if !code.fenced {
            if cursor.indent >= 4 {
                cursor.advance(4, columns: true)
                return true
            }
            if cursor.blank {
                cursor.advance(cursor.firstNonspace - cursor.offset, columns: false)
                return true
            }
            return false
        }
        var closing = 0
        if cursor.indent <= 3 {
            closing = MarkdownScanners.closeCodeFenceLength(line, at: cursor.firstNonspace, fenceChar: code.fenceChar)
        }
        if closing >= code.fenceLength {
            shouldContinue = false
            closeTip()
            return false
        }
        // up to the fence's own indentation is removed from the content
        var removable = code.fenceOffset
        while removable > 0, MarkdownBytes.isSpaceOrTab(line.at(cursor.offset)) {
            cursor.advance(1, columns: true)
            removable -= 1
        }
        return true
    }

    // MARK: - New blocks

    /// Checks the rest of the line for blocks it starts, opening them as children of the
    /// last container. Returns the innermost block the line's text belongs to.
    private func openNewBlocks(allMatched: Bool) -> MarkdownNode {
        var maybeLazy = tip.kind == .paragraph
        var container = stack[matchedDepth]
        while container.kind != .code && container.kind != .html {
            cursor.findFirstNonspace()
            let indented = cursor.indent >= 4
            let first = cursor.firstNonspace

            if !indented, line.at(first) == 0x3E, stack.count <= Self.maximumDepth {
                cursor.advance(first + 1 - cursor.offset, columns: false)
                if MarkdownBytes.isSpaceOrTab(line.at(cursor.offset)) { cursor.advance(1, columns: true) }
                container = addChild(.blockQuote, to: container)
            } else if !indented, let heading = MarkdownScanners.atxHeadingStart(line, at: first) {
                cursor.advance(heading.textStart - cursor.offset, columns: false)
                container = addChild(.heading, to: container)
                container.headingLevel = heading.level
            } else if !indented, let fence = MarkdownScanners.openCodeFence(line, at: first) {
                let offset = first - cursor.offset
                cursor.advance(fence.length + offset, columns: false)
                container = addChild(.code, to: container)
                container.codeData = MarkdownCodeData(fenced: true, fenceChar: fence.char,
                                                      fenceLength: Swift.min(fence.length, 255), fenceOffset: offset)
            } else if !indented, let type = htmlBlockType(at: first, in: container) {
                // the tag itself is part of the block's text
                container = addChild(.html, to: container)
                container.htmlType = type
            } else if !indented, container.kind == .paragraph,
                      let level = MarkdownScanners.setextHeadingLevel(line, at: first) {
                // the paragraph becomes a heading, unless it held nothing but link definitions
                if resolveReferenceLinkDefinitions(container) {
                    container.kind = .heading
                    container.headingLevel = level
                    container.isSetextHeading = true
                    cursor.skipToEnd()
                }
            } else if !indented, !(container.kind == .paragraph && !allMatched),
                      MarkdownScanners.isThematicBreak(line, at: first) {
                container = addChild(.thematicBreak, to: container)
                cursor.skipToEnd()
            } else if !indented, stack.count <= Self.maximumDepth, let footnote = MarkdownScanners.footnoteDefinition(line, at: first) {
                cursor.advance(first + footnote.length - cursor.offset, columns: false)
                container = addChild(.footnoteDefinition, to: container)
                container.footnoteLabel = MarkdownBytes.decode(footnote.label)
                if let key = MarkdownReference.normalizeLabel(footnote.label) { footnoteLabels.insert(key) }
            } else if (!indented || container.kind == .list), cursor.indent < 4, stack.count <= Self.maximumDepth,
                      let marker = MarkdownScanners.listMarker(line, at: first, interruptsParagraph: container.kind == .paragraph) {
                container = openListItem(marker, indent: cursor.indent, at: first, in: container)
            } else if indented, !maybeLazy, !cursor.blank {
                cursor.advance(4, columns: true)
                container = addChild(.code, to: container)
                container.codeData = MarkdownCodeData(fenced: false)
            } else if !indented, container.kind == .paragraph, openTableHeader(container) {
                // the paragraph became a table; the delimiter row is the line
            } else if !indented, container.kind == .table, appendTableRow(container) {
                // the line became a row
            } else {
                break
            }
            if container.acceptsLines { break }
            maybeLazy = false
        }
        return container
    }

    /// The type of an HTML block the line starts at `first`, if any. Type 7, a lone tag,
    /// may not interrupt a paragraph.
    private func htmlBlockType(at first: Int, in container: MarkdownNode) -> Int? {
        if let type = MarkdownHTMLBlock.startType(line, at: first) { return type }
        if container.kind != .paragraph, MarkdownHTMLBlock.startType7(line, at: first) { return 7 }
        return nil
    }

    /// Opens a list item at `first`, starting a new list unless the item continues the
    /// container's list.
    private func openListItem(_ marker: (length: Int, data: MarkdownListData), indent: Int, at first: Int, in container: MarkdownNode) -> MarkdownNode {
        var data = marker.data
        cursor.advance(first + marker.length - cursor.offset, columns: false)
        // The spaces after the marker decide how far the item's content is indented: up
        // to four count; with five or more the content starts four columns in, as code.
        let saved = cursor
        while cursor.column - saved.column <= 5, MarkdownBytes.isSpaceOrTab(line.at(cursor.offset)) {
            cursor.advance(1, columns: true)
        }
        let spaces = cursor.column - saved.column
        if spaces >= 5 || spaces < 1 || line.at(cursor.offset) == 0 {
            data.padding = marker.length + 1
            cursor = saved
            if spaces > 0 { cursor.advance(1, columns: true) }
        } else {
            data.padding = marker.length + spaces
        }
        data.markerOffset = indent
        var list = container
        if container.kind != .list || container.listData?.matches(data) != true {
            list = addChild(.list, to: container)
            list.listData = data
        }
        let item = addChild(.item, to: list)
        item.listData = data
        return item
    }

    /// A GFM table header: the paragraph's last line is the header, the current line its
    /// delimiter row, and both must have the same number of cells.
    private func openTableHeader(_ paragraph: MarkdownNode) -> Bool {
        let rest = Array(line.slice(from: cursor.firstNonspace))
        guard !paragraph.tableRejected, let aligns = MarkdownTableParser.delimiterRow(rest) else { return false }
        let content = paragraph.content
        var headerStart = content.count - 1
        while headerStart > 0, content[headerStart - 1] != 0x0A { headerStart -= 1 }
        let headerLine = Array(content[headerStart..<(content.count - 1)])
        guard let header = MarkdownTableParser.cells(headerLine), header.count == aligns.count else {
            paragraph.tableRejected = true
            return false
        }
        let preceding = Array(content[0..<headerStart])
        paragraph.kind = .table
        paragraph.content = []
        paragraph.tableData = MarkdownTableData(aligns: aligns, header: header)
        if !MarkdownBytes.isBlank(preceding), let index = stack.firstIndex(where: { $0 === paragraph }), index > 0 {
            // the lines before the header remain a paragraph of their own
            let parent = stack[index - 1]
            let before = MarkdownNode(kind: .paragraph, line: paragraph.startLine)
            before.content = preceding
            parent.children.insert(before, at: parent.children.count - 1)
            finalize(before, parent: parent)
        }
        cursor.skipToEnd()
        return true
    }

    /// A GFM table row: any line that does not start another block. Short rows are
    /// padded and long ones cut to the header's width.
    private func appendTableRow(_ table: MarkdownNode) -> Bool {
        guard !cursor.blank, let data = table.tableData,
              data.autocompletedCells <= MarkdownTableData.maximumAutocompletedCells else { return false }
        let rest = Array(line.slice(from: cursor.firstNonspace))
        guard let cells = MarkdownTableParser.cells(rest), !cells.isEmpty else { return false }
        var row = Array(cells.prefix(data.aligns.count))
        let written = row.count
        row.append(contentsOf: [[UInt8]](repeating: [], count: data.aligns.count - written))
        data.rows.append(row)
        data.writtenCells += written
        cursor.skipToEnd()
        return true
    }

    // MARK: - Text

    /// Adds what is left of the line to the innermost block.
    private func addText(to container: MarkdownNode) {
        cursor.findFirstNonspace()
        if cursor.blank, let last = container.children.last { last.lastLineBlank = true }
        container.lastLineBlank = cursor.blank && countsBlankLine(container)
        if let index = stack.lastIndex(where: { $0 === container }) {
            for depth in 0..<index { stack[depth].lastLineBlank = false }
        }

        // A non-blank line that continued no container fully, started nothing new and
        // follows an open paragraph is a lazy continuation of that paragraph.
        if tip !== lastMatched, container === lastMatched, !cursor.blank, tip.kind == .paragraph {
            appendLine(to: tip)
            return
        }

        if !openedThisLine { closeUnmatched() }
        switch container.kind {
        case .code:
            appendLine(to: container)
        case .html:
            appendLine(to: container)
            if MarkdownHTMLBlock.ends(container.htmlType, line: line, at: cursor.firstNonspace) { closeTip() }
        case .heading:
            if !container.isSetextHeading, !cursor.blank {
                container.content = MarkdownScanners.chopTrailingHashtags(cursor.rest())
            }
        case .paragraph:
            if !cursor.blank {
                cursor.advance(cursor.firstNonspace - cursor.offset, columns: false)
                appendLine(to: container)
            }
        default:
            if !cursor.blank {
                let paragraph = addChild(.paragraph, to: container)
                cursor.advance(cursor.firstNonspace - cursor.offset, columns: false)
                appendLine(to: paragraph)
            }
        }
    }

    /// Whether a blank line here separates the container's blocks, for the tightness of lists.
    private func countsBlankLine(_ container: MarkdownNode) -> Bool {
        switch container.kind {
        case .blockQuote, .heading, .thematicBreak, .table: false
        case .code: container.codeData?.fenced != true
        case .item: !(container.children.isEmpty && container.startLine == lineNumber)
        default: true
        }
    }

    private func appendLine(to node: MarkdownNode) {
        node.content += cursor.rest()
        node.content.append(0x0A)
    }
}
