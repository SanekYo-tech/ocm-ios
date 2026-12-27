/// GFM tables: the delimiter row that follows a header line, and the rows after it.
///
/// Cells are the text between pipes; a pipe may be escaped with a backslash to be
/// part of a cell. A leading and a trailing pipe are optional, and whitespace around
/// cell content is trimmed. The parsing follows cmark-gfm, the implementation the
/// GitHub spec was written against.
enum MarkdownTableParser {
    /// A delimiter row: cells of hyphens with optional colons at either end, separated
    /// by pipes, with optional pipes at both ends. One alignment per column, `nil` for a
    /// column without colons. `nil` when the line is not a delimiter row.
    static func delimiterRow(_ bytes: [UInt8]) -> [MarkdownTableAlign?]? {
        var position = 0
        if at(bytes, 0) == 0x7C { position = 1 }
        guard let (first, afterFirst) = marker(bytes, at: position) else { return nil }
        var aligns = [first]
        position = afterFirst
        while at(bytes, position) == 0x7C, let (next, after) = marker(bytes, at: position + 1) {
            aligns.append(next)
            position = after
        }
        if at(bytes, position) == 0x7C { position += 1 }
        while MarkdownBytes.isSpaceOrTab(at(bytes, position)) { position += 1 }
        return at(bytes, position) == 0 ? aligns : nil
    }

    /// The cells of one row: the text between unescaped pipes, trimmed, with `\|`
    /// resolved to `|`. Empty cells are kept. `nil` when the row does not end cleanly.
    static func cells(_ bytes: [UInt8]) -> [[UInt8]]? {
        var position = 0
        if at(bytes, 0) == 0x7C {
            position = 1
            while MarkdownBytes.isSpaceOrTab(at(bytes, position)) { position += 1 }
        }
        var cells: [[UInt8]] = []
        while position < bytes.count {
            let end = cellEnd(bytes, at: position)
            var afterCell = end
            var followedByPipe = false
            if at(bytes, afterCell) == 0x7C {
                followedByPipe = true
                afterCell += 1
                while MarkdownBytes.isSpaceOrTab(at(bytes, afterCell)) { afterCell += 1 }
            }
            if end > position || followedByPipe { cells.append(cellText(bytes, position, end)) }
            position = afterCell
            if !followedByPipe { break }
        }
        while MarkdownBytes.isSpaceOrTab(at(bytes, position)) { position += 1 }
        return at(bytes, position) == 0 ? cells : nil
    }

    private static func at(_ bytes: [UInt8], _ index: Int) -> UInt8 {
        index < bytes.count ? bytes[index] : 0
    }

    /// One delimiter cell: spaces, an optional `:`, hyphens, an optional `:`, spaces.
    private static func marker(_ bytes: [UInt8], at start: Int) -> (MarkdownTableAlign?, Int)? {
        var position = start
        while MarkdownBytes.isSpaceOrTab(at(bytes, position)) { position += 1 }
        let leading = at(bytes, position) == 0x3A
        if leading { position += 1 }
        var hyphens = 0
        while at(bytes, position) == 0x2D {
            hyphens += 1
            position += 1
        }
        guard hyphens > 0 else { return nil }
        let trailing = at(bytes, position) == 0x3A
        if trailing { position += 1 }
        while MarkdownBytes.isSpaceOrTab(at(bytes, position)) { position += 1 }
        let align: MarkdownTableAlign? = leading && trailing ? .center : leading ? .leading : trailing ? .trailing : nil
        return (align, position)
    }

    /// Where the cell starting at `start` ends: at a pipe, a line ending or the end.
    /// A backslash before punctuation belongs to the cell, so `\|` is not a separator.
    private static func cellEnd(_ bytes: [UInt8], at start: Int) -> Int {
        var position = start
        while position < bytes.count {
            let byte = bytes[position]
            if byte == 0x7C || byte == 0x0A || byte == 0x0D { break }
            if byte == 0x5C, position + 1 < bytes.count, MarkdownBytes.isPunctuation(bytes[position + 1]) {
                position += 2
            } else {
                position += 1
            }
        }
        return position
    }

    private static func cellText(_ bytes: [UInt8], _ from: Int, _ to: Int) -> [UInt8] {
        var text: [UInt8] = []
        text.reserveCapacity(to - from)
        var position = from
        while position < to {
            if bytes[position] == 0x5C, position + 1 < to, bytes[position + 1] == 0x7C { position += 1 }
            text.append(bytes[position])
            position += 1
        }
        var start = 0
        var end = text.count
        while start < end, MarkdownBytes.isSpaceOrTab(text[start]) { start += 1 }
        while end > start, MarkdownBytes.isSpaceOrTab(text[end - 1]) { end -= 1 }
        return start == 0 && end == text.count ? text : Array(text[start..<end])
    }
}
