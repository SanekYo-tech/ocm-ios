/// The entry point: Markdown text to blocks.
public enum MarkdownDocument {
    /// The blocks of a Markdown text, in order.
    ///
    /// Stage 1 reads the block structure of CommonMark 0.31.2 plus the GFM tables, task
    /// list items and footnote definitions; the inline content is kept as raw text with
    /// its line breaks.
    public static func parse(_ text: String) -> [MarkdownBlock] {
        var references: [String: MarkdownReference] = [:]
        return parse(text, references: &references)
    }

    /// The blocks of a Markdown text, in order, and the link reference definitions found
    /// in it, keyed by normalised label (see ``MarkdownReference``). The first definition
    /// of a label wins, as the spec requires. Exists so that the inline parser of stage 2
    /// can resolve `[label][ref]` links without a second pass over the text.
    public static func parse(_ text: String, references: inout [String: MarkdownReference]) -> [MarkdownBlock] {
        let parser = MarkdownBlockParser(references: references)
        let blocks = parser.parse(text)
        references = parser.references
        return blocks
    }
}
