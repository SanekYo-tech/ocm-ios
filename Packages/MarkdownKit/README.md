# MarkdownKit

A Markdown reader in Swift, written for the chat views of the app. It reads a text the
way an AI answer is written — headings, lists with their nesting, tables, code fences,
block quotes, footnotes — and keeps the author's line breaks and indentation, which
`AttributedString(markdown:)` glues together. It is a complete implementation of the
block grammar of [CommonMark 0.31.2](https://spec.commonmark.org/0.31.2/) plus the
block extensions of GitHub Flavored Markdown (tables, task list items, footnote
definitions), not an approximation of it.

The package is pure Foundation, has no dependencies, and is built in two stages.

## Stages

**Stage 1 — blocks (this package as it stands).** Every line of a text is read in order
and sorted into the document's blocks: thematic breaks, ATX and setext headings,
indented and fenced code blocks, HTML blocks, link reference definitions, paragraphs,
block quotes and lists (with tab stops, lazy continuation lines and tight or loose
items exactly as the spec defines them), plus GFM tables, task list items and footnote
definitions. The inline content of a block is kept as raw text, split into `.text`
pieces at the line breaks, and the parser decides only what is a block matter: where a
line is a soft or a hard break, and where `[^label]` is a footnote reference.

**Stage 2 — inlines (next).** Emphasis, code spans, links, images, raw inline HTML,
backslash escapes and entity references will be parsed from the raw text the block
parser hands over, into the other `MarkdownInline` nodes. The public API does not change
for it: the inline nodes, the link reference table and the raw `.text` pieces are all in
place.

## API

```swift
/// The blocks of a Markdown text, in order.
MarkdownDocument.parse("# Title\n\n- one\n- two")

/// The same, and the link reference definitions `[label]: url "title"` keyed by
/// normalised label, for resolving `[text][label]` links in stage 2.
var references: [String: MarkdownReference] = [:]
let blocks = MarkdownDocument.parse(text, references: &references)
```

A document is `[MarkdownBlock]`:

| Block | Content |
| --- | --- |
| `.heading(level: 1…6, text:)` | ATX and setext headings |
| `.paragraph(text:)` | prose, with its line breaks kept |
| `.list(items:, ordered:, start:, loose:)` | bullet or numbered list; `start` is the first item's number (1 for bullets) |
| `.code(language:, code:)` | fenced or indented code; `language` is the first word of the info string |
| `.quote(blocks:)` | a block quote |
| `.rule` | a thematic break (`---`, `***`, `___`) |
| `.table(head:, align:, rows:)` | a GFM table; cells are inline content, columns have the same width everywhere |
| `.html(String)` | an HTML block, verbatim |
| `.footnoteDefinition(label:, blocks:)` | `[^label]:` with its content |

A list item is a `MarkdownItem`: `text` holds the item's **first paragraph**, `children`
everything else nested under it (further paragraphs, sub-lists, code, quotes, tables).
A task item has `checked` set to `false` for `[ ]` and `true` for `[x]` / `[X]`; its
marker is removed from `text`. `align` is `.leading`, `.center` or `.trailing`; a column
without alignment markers is `.leading`, the default.

Inline content is `[MarkdownInline]`. Stage 1 produces `.text`, `.softBreak`,
`.hardBreak` and `.footnoteReference`; the remaining cases exist so that the API does
not change in stage 2.

## Content conventions

The strings follow the HTML of the spec's examples:

- `code` keeps every line ending and ends with a newline; an empty code block is `""`.
- `html` is the block's lines joined with `\n`, without a trailing newline.
- Headings, paragraphs, table cells and list item text have no trailing newline; a
  line ending inside them is a `.softBreak`, or a `.hardBreak` after two or more spaces
  or a backslash (which are removed).
- Inline text is raw Markdown in stage 1 (`foo **bar**` stays `foo **bar**`); escapes
  and entities are resolved only in code block info strings and in link reference
  destinations and titles.
- Table cells are trimmed and `\|` inside them become `|`, as GitHub renders it.
- `MarkdownReference` labels are case folded with runs of whitespace collapsed, so
  `[FOO]` and `[foo]` find the same definition; the first definition of a label wins.

## Behaviour worth knowing

- Line endings `\n`, `\r\n` and `\r` are all recognised, as are U+2028 and U+2029 (chat
  clients tend to send them as paragraph breaks). A byte order mark at the very start is
  ignored and NUL bytes become U+FFFD, as the spec requires.
- Tabs count as tab stops of four columns everywhere indentation matters.
- Lists follow the spec's algorithm to the letter: items keep their own indentation,
  continuation lines may be lazy, a list interrupts a paragraph only under the spec's
  conditions, and `loose` follows the blank-line rule.
- Tables follow cmark-gfm: the header is the last line of a paragraph, the delimiter row
  must have as many cells as the header, and every following line that does not start
  another block is a row (short rows are padded, long rows cut).
- Footnote definitions are read the GitHub way: `[^label]:` with continuation lines
  indented by four columns; `[^label]` in text becomes a `.footnoteReference` only when
  a definition of that label exists somewhere in the text.
- Parsing a prefix of a text yields, for every block that is complete in the prefix, the
  same block as the whole text — what a streaming answer needs. A prefix cut right
  before a heading at the left margin is always complete.
- Containers (block quotes, list items, footnote definitions) nest at most 1000 deep;
  beyond that the markers are left as text. No real document gets near it, and it keeps
  a hostile text from nesting without bound.

## Tests

`Tests/MarkdownKitTests` runs the spec's own examples (from
`Fixtures/CommonMarkSpec.json`). 316 of them are compared against the HTML the spec
expects — every block-level example except four hard-line-break ones that hinge on
inline parsing, plus four inline examples that hinge on block markers — tag for tag,
lists tight or loose as expected, code and HTML content exactly, prose word for word;
328 of them a second time against an exact tree written by hand. The GFM extensions,
realistic chat answers, the streaming property, a seeded fuzz run, hostile inputs and
the parse time of a 150 KB text (about 20 ms in a debug build) are covered as well.
