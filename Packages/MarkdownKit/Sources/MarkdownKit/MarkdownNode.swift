/// The tree the block parser builds while it reads a text: a chain of open blocks
/// (document → block quote → list → item → paragraph, say) that grows and shrinks with
/// every line, the way the spec's appendix describes. Once the text is read, the tree
/// is turned into `[MarkdownBlock]` by ``MarkdownBlockBuilder``.
final class MarkdownNode {
    enum Kind {
        case document
        case blockQuote
        case list
        case item
        case paragraph
        case heading
        case code
        case html
        case thematicBreak
        case table
        case footnoteDefinition
    }

    var kind: Kind
    var children: [MarkdownNode] = []
    /// Raw bytes of a leaf block: its lines, each ending in a newline. A heading made
    /// from `#` marks holds its single line without the newline.
    var content: [UInt8] = []
    /// Whether the last line seen while this block was the innermost one was blank;
    /// what decides whether a list is loose.
    var lastLineBlank = false
    var lastLineChecked = false
    /// Lists only: whether the previous line seen by this list was blank.
    var lastLineWasBlank = false
    /// The line the block started on.
    let startLine: Int

    var listData: MarkdownListData?
    var headingLevel = 0
    var isSetextHeading = false
    var codeData: MarkdownCodeData?
    var htmlType = 0
    var tableData: MarkdownTableData?
    var footnoteLabel = ""
    /// A paragraph whose last line did not match a table delimiter row never becomes a table.
    var tableRejected = false

    init(kind: Kind, line: Int) {
        self.kind = kind
        startLine = line
    }

    var isLeaf: Bool {
        switch kind {
        case .paragraph, .heading, .code, .html, .thematicBreak, .table: true
        case .document, .blockQuote, .list, .item, .footnoteDefinition: false
        }
    }

    /// Blocks that take text line by line.
    var acceptsLines: Bool {
        kind == .paragraph || kind == .heading || kind == .code
    }
}

/// What a list and its items share: the marker that made them.
struct MarkdownListData {
    enum Style {
        case bullet
        case ordered
    }

    var style: Style
    /// `-`, `+` or `*` for bullets.
    var bulletChar: UInt8 = 0
    /// The first item's number for ordered lists.
    var start = 0
    /// `.` or `)` for ordered lists.
    var delimiter: UInt8 = 0
    /// Columns of indentation before the marker, relative to the enclosing container.
    var markerOffset = 0
    /// Columns from the start of the marker to where the item's content begins.
    var padding = 0
    var tight = false

    /// Whether an item with this marker continues the list.
    func matches(_ other: MarkdownListData) -> Bool {
        style == other.style && delimiter == other.delimiter && bulletChar == other.bulletChar
    }
}

/// A code block's fence; indented code blocks have a default value.
struct MarkdownCodeData {
    var fenced = false
    var fenceChar: UInt8 = 0
    var fenceLength = 0
    /// Columns of indentation before the fence: that many are removed from content lines.
    var fenceOffset = 0
    /// The info string of the fence, as written.
    var info: [UInt8] = []
}

/// A GFM table while it is being read.
final class MarkdownTableData {
    /// One entry per column; `nil` for a column without alignment markers.
    var aligns: [MarkdownTableAlign?]
    var header: [[UInt8]]
    var rows: [[[UInt8]]] = []
    /// Cells actually written in the body; the rest of a short row is padded.
    var writtenCells = 0

    init(aligns: [MarkdownTableAlign?], header: [[UInt8]]) {
        self.aligns = aligns
        self.header = header
        writtenCells = header.count
    }

    /// Cells that were padded rather than written; cmark-gfm stops reading a table
    /// when this grows beyond a limit, so that a hostile text cannot blow up the output.
    var autocompletedCells: Int { aligns.count * (rows.count + 1) - writtenCells }

    static let maximumAutocompletedCells = 0x80000
}
