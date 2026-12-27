/// The characters a reader sees in inline content, with the markup stripped.
public enum MarkdownPlainText {
    /// Plain text of inline content: text, code and HTML as they are, line breaks as
    /// `"\n"`, the text of a link without its destination, the alt text of an image,
    /// and a footnote reference as `[label]`.
    public static func text(_ nodes: [MarkdownInline]) -> String {
        var result = ""
        append(nodes, to: &result)
        return result
    }

    private static func append(_ nodes: [MarkdownInline], to result: inout String) {
        for node in nodes {
            switch node {
            case .text(let string), .code(let string), .html(let string):
                result += string
            case .emphasis(let items), .strong(let items), .strikethrough(let items):
                append(items, to: &result)
            case .link(let items, _, _):
                append(items, to: &result)
            case .image(let alt, _, _):
                result += alt
            case .softBreak, .hardBreak:
                result += "\n"
            case .footnoteReference(let label):
                result += "[\(label)]"
            }
        }
    }
}
