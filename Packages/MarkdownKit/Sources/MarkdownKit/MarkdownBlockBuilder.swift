/// Turns the parser's tree into the public blocks, reading the inline content of
/// every text container on the way: a paragraph, a heading, a list item's first
/// paragraph and a table cell all hold their raw lines until here, so that the inline
/// parser sees a paragraph whole — its line breaks, its code spans across lines, its
/// link reference definitions — and resolves every reference against the definitions
/// of the whole document.
enum MarkdownBlockBuilder {
    static func build(_ document: MarkdownNode, references: [String: MarkdownReference], footnoteLabels: Set<String>) -> [MarkdownBlock] {
        blocks(document.children, references: references, footnoteLabels: footnoteLabels)
    }

    static func blocks(_ nodes: [MarkdownNode], references: [String: MarkdownReference], footnoteLabels: Set<String>) -> [MarkdownBlock] {
        nodes.map { block($0, references: references, footnoteLabels: footnoteLabels) }
    }

    static func block(_ node: MarkdownNode, references: [String: MarkdownReference], footnoteLabels: Set<String>) -> MarkdownBlock {
        switch node.kind {
        case .heading:
            return .heading(level: node.headingLevel, text: inlines(node.content, references: references, footnoteLabels: footnoteLabels))
        case .paragraph:
            return .paragraph(inlines(node.content, references: references, footnoteLabels: footnoteLabels))
        case .code:
            return .code(language: language(node.codeData?.info ?? []), code: MarkdownBytes.decode(node.content))
        case .blockQuote:
            return .quote(blocks(node.children, references: references, footnoteLabels: footnoteLabels))
        case .thematicBreak:
            return .rule
        case .list:
            let data = node.listData
            // bullet lists carry the start number 1, so that views need no special case
            let start = data?.style == .ordered ? data?.start ?? 1 : 1
            return .list(items: node.children.map { item($0, references: references, footnoteLabels: footnoteLabels) },
                         ordered: data?.style == .ordered,
                         start: start,
                         loose: data?.tight == false)
        case .html:
            return .html(MarkdownBytes.decode(dropTrailingNewline(node.content)))
        case .table:
            guard let data = node.tableData else { return .table(head: [], align: [], rows: []) }
            let align: [MarkdownTableAlign] = data.aligns.map { $0 ?? .leading }
            return .table(head: data.header.map { cell($0, references: references, footnoteLabels: footnoteLabels) },
                          align: align,
                          rows: data.rows.map { $0.map { cell($0, references: references, footnoteLabels: footnoteLabels) } })
        case .footnoteDefinition:
            return .footnoteDefinition(label: node.footnoteLabel,
                                       blocks: blocks(node.children, references: references, footnoteLabels: footnoteLabels))
        case .document, .item:
            preconditionFailure("items only exist inside lists, and the document is never a block")
        }
    }

    /// An item's first paragraph is its text; everything else is nested under it.
    static func item(_ node: MarkdownNode, references: [String: MarkdownReference], footnoteLabels: Set<String>) -> MarkdownItem {
        var children = node.children
        var text: [MarkdownInline] = []
        var checked: Bool? = nil
        if let first = children.first, first.kind == .paragraph {
            children.removeFirst()
            let (marker, content) = taskMarker(first.content)
            checked = marker
            text = inlines(content, references: references, footnoteLabels: footnoteLabels)
        }
        return MarkdownItem(text: text, checked: checked,
                            children: blocks(children, references: references, footnoteLabels: footnoteLabels))
    }

    /// The inline content of a text container's raw lines, each ending in a newline.
    static func inlines(_ content: [UInt8], references: [String: MarkdownReference], footnoteLabels: Set<String>) -> [MarkdownInline] {
        MarkdownInlineParser.parse(content, references: references, footnotes: footnoteLabels)
    }

    /// The language of a code block: the first word of its info string, with entity
    /// references resolved and backslash escapes removed.
    static func language(_ info: [UInt8]) -> String {
        let trimmed = MarkdownBytes.trim(info[...])
        var end = trimmed.startIndex
        while end < trimmed.endIndex, !MarkdownBytes.isSpaceOrTab(trimmed[end]) { end += 1 }
        let word = Array(trimmed[trimmed.startIndex..<end])
        return MarkdownBytes.decode(MarkdownBytes.unescape(MarkdownEntities.decode(word[...]) ?? word))
    }

    /// An HTML block keeps its lines, joined by newlines, without a trailing one.
    private static func dropTrailingNewline(_ content: [UInt8]) -> [UInt8] {
        content.last == MarkdownBytes.newline ? Array(content.dropLast()) : content
    }

    /// A table cell is inline content like a paragraph; an empty cell has none.
    private static func cell(_ bytes: [UInt8], references: [String: MarkdownReference], footnoteLabels: Set<String>) -> [MarkdownInline] {
        bytes.isEmpty ? [] : inlines(bytes, references: references, footnoteLabels: footnoteLabels)
    }

    /// Strips a task list marker, `[ ]`, `[x]` or `[X]` and the whitespace after it, from
    /// the first line of an item's first paragraph. The marker must be followed by a
    /// space or tab. Returns `nil` for both when there is no marker.
    private static func taskMarker(_ content: [UInt8]) -> (checked: Bool?, content: [UInt8]) {
        var start = 0
        while start < content.count, MarkdownBytes.isSpaceOrTab(content[start]) { start += 1 }
        guard start + 3 < content.count, content[start] == 0x5B, content[start + 2] == 0x5D,
              MarkdownBytes.isSpaceOrTab(content[start + 3]) else { return (nil, content) }
        let checked: Bool
        switch content[start + 1] {
        case 0x20: checked = false
        case 0x78, 0x58: checked = true
        default: return (nil, content)
        }
        var after = start + 3
        while after < content.count, MarkdownBytes.isSpaceOrTab(content[after]) { after += 1 }
        return (checked, Array(content[after...]))
    }
}
