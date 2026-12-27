/// Inline content. Stage 1 produces only `.text`, `.softBreak`, `.hardBreak` and
/// `.footnoteReference`; the other nodes are here so that the API does not change
/// when stage 2 adds inline formatting.
public indirect enum MarkdownInline: Equatable, Hashable, Sendable {
    /// A run of plain text: one piece per line of the block, with breaks between the pieces.
    case text(String)
    /// `` `code` ``
    case code(String)
    /// `*x*`, `_x_`
    case emphasis([MarkdownInline])
    /// `**x**`, `__x__`
    case strong([MarkdownInline])
    /// `~~x~~`
    case strikethrough([MarkdownInline])
    /// `[text](url "title")`
    case link(text: [MarkdownInline], url: String, title: String?)
    /// `![alt](url "title")`
    case image(alt: String, url: String, title: String?)
    /// A line ending inside a paragraph: rendered as a space or a line break, as the view prefers.
    case softBreak
    /// A line ending that must be rendered as a line break: two spaces or a backslash before it.
    case hardBreak
    /// Raw inline HTML.
    case html(String)
    /// `[^label]`, when a definition `[^label]:` exists somewhere in the text.
    case footnoteReference(String)
}

/// A block of Markdown: what a text is made of, top to bottom.
///
/// Strings follow the HTML convention of the CommonMark spec: `code` keeps every line
/// ending and ends with a newline (an empty code block is `""`); `html` is the block's
/// lines joined with `\n` and has no trailing newline; headings and paragraphs have
/// no trailing newline. In stage 1 the inline content of headings, paragraphs and table
/// cells is raw Markdown text, split into `.text` pieces at the line breaks.
public indirect enum MarkdownBlock: Equatable, Sendable {
    /// `# text` … `###### text`; `level` is 1…6 and `text` is inline Markdown without the marks.
    case heading(level: Int, text: [MarkdownInline])
    /// Prose. The author's line breaks are kept as `.softBreak` and `.hardBreak`.
    case paragraph([MarkdownInline])
    /// A bullet or numbered list; `loose` is true when its items are separated by blank lines.
    case list(items: [MarkdownItem], ordered: Bool, start: Int, loose: Bool)
    /// A fenced or indented block; `language` is the first word of the info string, `""` when there is none.
    case code(language: String, code: String)
    /// A block quote; its content is parsed like any other text.
    case quote([MarkdownBlock])
    /// A thematic break: `---`, `***` or `___` on a line of its own.
    case rule
    /// A table; `head` and each row have the same number of cells, as does `align`.
    /// Columns without an alignment marker are `.leading`, the default.
    case table(head: [[MarkdownInline]], align: [MarkdownTableAlign], rows: [[[MarkdownInline]]])
    /// An HTML block, verbatim.
    case html(String)
    /// `[^label]:` with a definition; the references are `.footnoteReference` nodes in the text.
    case footnoteDefinition(label: String, blocks: [MarkdownBlock])
}
