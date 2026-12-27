/// One item of a list: its own text and the blocks nested under it.
public struct MarkdownItem: Equatable, Sendable {
    /// The item's first paragraph: inline Markdown with its line breaks kept.
    /// A task item has its `[ ]` / `[x]` marker removed from here.
    public var text: [MarkdownInline]
    /// A task item: `[ ]` is `false`, `[x]` or `[X]` is `true`; `nil` for a plain item.
    public var checked: Bool?
    /// Everything nested in the item after its first paragraph: further paragraphs,
    /// sub-lists, code, quotes, tables.
    public var children: [MarkdownBlock]

    public init(text: [MarkdownInline], checked: Bool? = nil, children: [MarkdownBlock] = []) {
        self.text = text
        self.checked = checked
        self.children = children
    }
}
