/// Bytes of a Markdown text and the lines it is made of.
///
/// The block parser works on UTF-8 bytes rather than `String`s: everything that decides
/// block structure is ASCII (spaces, tabs, markers, line endings), and cutting a UTF-8
/// sequence at an ASCII byte never splits a character.
enum MarkdownBytes {
    static let space: UInt8 = 0x20
    static let tab: UInt8 = 0x09
    static let newline: UInt8 = 0x0A
    static let carriageReturn: UInt8 = 0x0D

    static func isSpaceOrTab(_ byte: UInt8) -> Bool {
        byte == space || byte == tab
    }

    /// Whitespace as the spec's link grammar sees it: the ASCII space characters.
    static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == space || (0x09...0x0D).contains(byte)
    }

    /// ASCII punctuation, the characters a backslash can escape.
    static func isPunctuation(_ byte: UInt8) -> Bool {
        (0x21...0x2F).contains(byte) || (0x3A...0x40).contains(byte)
            || (0x5B...0x60).contains(byte) || (0x7B...0x7E).contains(byte)
    }

    static func isDigit(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte)
    }

    static func isLetter(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    static func lowercased(_ byte: UInt8) -> UInt8 {
        (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
    }

    static func decode(_ bytes: [UInt8]) -> String {
        String(decoding: bytes, as: UTF8.self)
    }

    static func decode(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes, as: UTF8.self)
    }

    /// Trims spaces and tabs from both ends.
    static func trim(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var start = bytes.startIndex
        var end = bytes.endIndex
        while start < end, isSpaceOrTab(bytes[start]) { start += 1 }
        while end > start, isSpaceOrTab(bytes[end - 1]) { end -= 1 }
        return bytes[start..<end]
    }

    /// Whether the bytes are all spaces, tabs and line endings.
    static func isBlank(_ bytes: [UInt8]) -> Bool {
        bytes.allSatisfy { isSpaceOrTab($0) || $0 == newline || $0 == carriageReturn }
    }

    /// Cuts the blank lines off the end of a code block, keeping the newline of its
    /// last content line.
    static func trimTrailingBlankLines(_ content: [UInt8]) -> [UInt8] {
        var last = content.count - 1
        while last >= 0, content[last] == newline || isSpaceOrTab(content[last]) { last -= 1 }
        guard last >= 0 else { return [] }
        var end = last
        while end < content.count, content[end] != newline { end += 1 }
        return end < content.count ? Array(content[0...end]) : content + [newline]
    }

    /// Resolves backslash escapes: `\` before ASCII punctuation becomes the punctuation,
    /// every other backslash stays.
    static func unescape(_ bytes: [UInt8]) -> [UInt8] {
        guard bytes.contains(0x5C) else { return bytes }
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x5C, index + 1 < bytes.count, isPunctuation(bytes[index + 1]) {
                index += 1
            }
            result.append(bytes[index])
            index += 1
        }
        return result
    }
}

/// One line of the text: a range into the document's bytes, without its line ending.
/// Reading past the end gives `0`, which the scanners treat as the end of the line.
struct MarkdownLine {
    let bytes: [UInt8]
    let start: Int
    let end: Int

    var count: Int { end - start }

    func at(_ index: Int) -> UInt8 {
        let position = start + index
        return position < end ? bytes[position] : 0
    }

    /// The bytes from `index` to the end of the line.
    func slice(from index: Int) -> ArraySlice<UInt8> {
        let lower = Swift.min(start + index, end)
        return bytes[lower..<end]
    }

    /// The first index at or after `from` where `predicate` holds, or `nil`.
    func index(after from: Int, where predicate: (UInt8) -> Bool) -> Int? {
        var index = from
        while start + index < end {
            if predicate(bytes[start + index]) { return index }
            index += 1
        }
        return nil
    }

    /// Whether `text` occurs at `index`, optionally ignoring case.
    func matches(_ text: [UInt8], at index: Int, ignoringCase: Bool = false) -> Bool {
        var offset = 0
        for byte in text {
            let actual = at(index + offset)
            let expected = ignoringCase ? MarkdownBytes.lowercased(byte) : byte
            if ignoringCase ? MarkdownBytes.lowercased(actual) != expected : actual != expected { return false }
            offset += 1
        }
        return true
    }

    /// Whether `text` occurs at `index`, optionally ignoring case.
    func matches(_ text: String, at index: Int, ignoringCase: Bool = false) -> Bool {
        matches(Array(text.utf8), at: index, ignoringCase: ignoringCase)
    }

    /// Whether the line contains `text` from `index` on, ignoring case.
    func contains(_ text: String, from index: Int) -> Bool {
        let needle = Array(text.utf8)
        var position = index
        while position < count {
            if matches(needle, at: position, ignoringCase: true) { return true }
            position += 1
        }
        return false
    }
}

/// Splits a text into lines the way the spec does.
enum MarkdownLines {
    /// Line endings are `\n`, `\r\n` and `\r`; U+2028 and U+2029 are counted as line
    /// endings too, since chat clients tend to send them as paragraph breaks. A byte order
    /// mark at the very start is ignored, and NUL bytes become U+FFFD.
    ///
    /// A text that ends with a line ending has no empty last line; `""` has no lines.
    static func split(_ text: String) -> (bytes: [UInt8], ranges: [Range<Int>]) {
        var source = Array(text.utf8)
        if let first = source.firstIndex(of: 0) { source = replaceNULs(source, startingAt: first) }
        var index = 0
        let end = source.count
        if end >= 3, source[0] == 0xEF, source[1] == 0xBB, source[2] == 0xBF { index = 3 }
        var ranges: [Range<Int>] = []
        while index < end {
            var lineEnd = index
            while lineEnd < end {
                let byte = source[lineEnd]
                if byte == MarkdownBytes.newline || byte == MarkdownBytes.carriageReturn { break }
                if byte == 0xE2, lineEnd + 2 < end, source[lineEnd + 1] == 0x80,
                   source[lineEnd + 2] == 0xA8 || source[lineEnd + 2] == 0xA9 {
                    break
                }
                lineEnd += 1
            }
            ranges.append(index..<lineEnd)
            guard lineEnd < end else { break }
            switch source[lineEnd] {
            case MarkdownBytes.carriageReturn:
                index = lineEnd + 1
                if index < end, source[index] == MarkdownBytes.newline { index += 1 }
            case MarkdownBytes.newline:
                index = lineEnd + 1
            default:
                index = lineEnd + 3
            }
        }
        return (source, ranges)
    }

    private static func replaceNULs(_ bytes: [UInt8], startingAt first: Int) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count + 2)
        result.append(contentsOf: bytes[0..<first])
        for byte in bytes[first...] {
            if byte == 0 {
                result.append(contentsOf: [0xEF, 0xBF, 0xBD])
            } else {
                result.append(byte)
            }
        }
        return result
    }
}

/// A position in a line, counted in bytes and in columns at once.
///
/// Columns are what the spec's indentation rules are about: a tab is as wide as it
/// takes to reach the next multiple of 4. When a tab is only partly consumed (a list
/// marker's padding ends in the middle of it), the position stays on the tab and the
/// rest of it turns into spaces for whatever is appended next.
struct MarkdownCursor {
    let line: MarkdownLine
    /// Byte position in the line.
    var offset = 0
    /// Column of the byte at `offset`.
    var column = 0
    /// Set when the tab at `offset` has been consumed partly, up to `column`.
    var partiallyConsumedTab = false
    /// Byte position and column of the first byte that is neither a space nor a tab.
    var firstNonspace = 0
    var firstNonspaceColumn = 0
    /// Columns between the cursor and the first non-space byte.
    var indent = 0
    /// Whether only spaces and tabs follow the cursor.
    var blank = false

    init(line: MarkdownLine) {
        self.line = line
        findFirstNonspace()
    }

    /// Finds the first non-space byte after the cursor and measures the indentation.
    mutating func findFirstNonspace() {
        firstNonspace = offset
        firstNonspaceColumn = column
        var columnsToTabStop = 4 - (column % 4)
        while true {
            let byte = line.at(firstNonspace)
            if byte == MarkdownBytes.space {
                firstNonspace += 1
                firstNonspaceColumn += 1
                columnsToTabStop -= 1
                if columnsToTabStop == 0 { columnsToTabStop = 4 }
            } else if byte == MarkdownBytes.tab {
                firstNonspace += 1
                firstNonspaceColumn += columnsToTabStop
                columnsToTabStop = 4
            } else {
                break
            }
        }
        indent = firstNonspaceColumn - column
        blank = line.at(firstNonspace) == 0
    }

    /// Moves the cursor forward by `count` bytes, or by `count` columns when `columns` is true.
    mutating func advance(_ count: Int, columns: Bool) {
        var remaining = count
        while remaining > 0 {
            let byte = line.at(offset)
            guard byte != 0 else { return }
            if byte == MarkdownBytes.tab {
                let columnsToTabStop = 4 - (column % 4)
                if columns {
                    partiallyConsumedTab = columnsToTabStop > remaining
                    let consumed = Swift.min(remaining, columnsToTabStop)
                    column += consumed
                    offset += partiallyConsumedTab ? 0 : 1
                    remaining -= consumed
                } else {
                    partiallyConsumedTab = false
                    column += columnsToTabStop
                    offset += 1
                    remaining -= 1
                }
            } else {
                partiallyConsumedTab = false
                offset += 1
                column += 1
                remaining -= 1
            }
        }
    }

    /// Moves the cursor to the end of the line.
    mutating func skipToEnd() {
        offset = line.count
        partiallyConsumedTab = false
        findFirstNonspace()
    }

    /// The bytes from the cursor to the end of the line, with the rest of a partly
    /// consumed tab turned into spaces.
    func rest() -> [UInt8] {
        var result: [UInt8] = []
        var start = offset
        if partiallyConsumedTab {
            let spaces = 4 - (column % 4)
            result.append(contentsOf: [UInt8](repeating: MarkdownBytes.space, count: spaces))
            start += 1
        }
        guard start < line.count else { return result }
        result.append(contentsOf: line.slice(from: start))
        return result
    }
}
