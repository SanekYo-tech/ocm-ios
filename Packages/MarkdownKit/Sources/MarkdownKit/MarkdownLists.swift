/// Lists: whether a list is tight or loose.
///
/// A list is loose when a blank line falls between two of its items, or between two
/// blocks inside one of its items; otherwise it is tight. Blank lines inside code
/// blocks, block quotes and the like do not count, which the parser notes on each block
/// as it goes (``MarkdownNode/lastLineBlank``).
enum MarkdownLists {
    static func isTight(_ list: MarkdownNode) -> Bool {
        let items = list.children
        for (index, item) in items.enumerated() {
            // a non-final item that ended in a blank line
            if item.lastLineBlank, index + 1 < items.count { return false }
            let blocks = item.children
            for (blockIndex, block) in blocks.enumerated() where blockIndex + 1 < blocks.count || index + 1 < items.count {
                if endsWithBlankLine(block) { return false }
            }
        }
        return true
    }

    /// Whether the block's last line was blank, looking at the last block of a list
    /// or item when the blank line fell inside it.
    private static func endsWithBlankLine(_ node: MarkdownNode) -> Bool {
        if node.lastLineChecked { return node.lastLineBlank }
        node.lastLineChecked = true
        if node.kind == .list || node.kind == .item, let last = node.children.last {
            return endsWithBlankLine(last)
        }
        return node.lastLineBlank
    }
}
