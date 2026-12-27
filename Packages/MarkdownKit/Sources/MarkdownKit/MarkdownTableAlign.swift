/// How a table column is aligned, from the colons of its delimiter cell.
/// A column without colons is `.leading` too: that is the default alignment of text.
public enum MarkdownTableAlign: Equatable, Sendable {
    case leading
    case center
    case trailing
}
