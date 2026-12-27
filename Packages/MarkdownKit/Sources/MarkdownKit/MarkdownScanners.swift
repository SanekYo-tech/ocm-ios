/// Line scanners: the tests that decide whether a line starts a block.
/// Each takes the line and the index of its first non-space byte, and is a direct
/// translation of the corresponding rule of the spec.
enum MarkdownScanners {
    /// A thematic break: three or more `-`, `_` or `*`, the same one throughout, with
    /// nothing but spaces and tabs between and after them.
    static func isThematicBreak(_ line: MarkdownLine, at index: Int) -> Bool {
        let marker = line.at(index)
        guard marker == 0x2A || marker == 0x5F || marker == 0x2D else { return false }
        var position = index + 1
        var count = 1
        var byte: UInt8 = 0
        while true {
            byte = line.at(position)
            if byte == marker {
                count += 1
            } else if !MarkdownBytes.isSpaceOrTab(byte) {
                break
            }
            position += 1
        }
        return count >= 3 && byte == 0
    }

    /// An ATX heading start: one to six `#` followed by a space, a tab or the end of the
    /// line. Returns the level and the index where the heading's text begins.
    static func atxHeadingStart(_ line: MarkdownLine, at index: Int) -> (level: Int, textStart: Int)? {
        var level = 0
        var position = index
        while line.at(position) == 0x23, level < 6 {
            level += 1
            position += 1
        }
        guard level > 0 else { return nil }
        let byte = line.at(position)
        if byte == 0 { return (level, position) }
        guard MarkdownBytes.isSpaceOrTab(byte) else { return nil }
        while MarkdownBytes.isSpaceOrTab(line.at(position)) { position += 1 }
        return (level, position)
    }

    /// A setext heading underline: a run of `=` or `-` with nothing but spaces and tabs
    /// after it. Returns the heading level.
    static func setextHeadingLevel(_ line: MarkdownLine, at index: Int) -> Int? {
        let marker = line.at(index)
        guard marker == 0x3D || marker == 0x2D else { return nil }
        var position = index + 1
        while line.at(position) == marker { position += 1 }
        while MarkdownBytes.isSpaceOrTab(line.at(position)) { position += 1 }
        return line.at(position) == 0 ? (marker == 0x3D ? 1 : 2) : nil
    }

    /// An opening code fence: three or more backticks or tildes. The info string of a
    /// backtick fence may not contain a backtick. Returns the fence character and its length.
    static func openCodeFence(_ line: MarkdownLine, at index: Int) -> (char: UInt8, length: Int)? {
        let fenceChar = line.at(index)
        guard fenceChar == 0x60 || fenceChar == 0x7E else { return nil }
        var position = index + 1
        while line.at(position) == fenceChar { position += 1 }
        let length = position - index
        guard length >= 3 else { return nil }
        if fenceChar == 0x60 {
            while line.at(position) != 0 {
                if line.at(position) == 0x60 { return nil }
                position += 1
            }
        }
        return (fenceChar, length)
    }

    /// A closing code fence: at least three of the fence's character, then nothing but
    /// spaces and tabs. Returns the length of the run, or 0.
    static func closeCodeFenceLength(_ line: MarkdownLine, at index: Int, fenceChar: UInt8) -> Int {
        guard line.at(index) == fenceChar else { return 0 }
        var position = index + 1
        while line.at(position) == fenceChar { position += 1 }
        let length = position - index
        guard length >= 3 else { return 0 }
        while MarkdownBytes.isSpaceOrTab(line.at(position)) { position += 1 }
        return line.at(position) == 0 ? length : 0
    }

    /// A list marker at `index`: `-`, `+`, `*`, or one to nine digits and `.` or `)`,
    /// each followed by a space, a tab or the end of the line.
    ///
    /// A marker that would interrupt a paragraph needs non-blank content after it, and
    /// an ordered one has to start at 1.
    static func listMarker(_ line: MarkdownLine, at index: Int, interruptsParagraph: Bool) -> (length: Int, data: MarkdownListData)? {
        let byte = line.at(index)
        var position = index
        var data: MarkdownListData
        if byte == 0x2A || byte == 0x2D || byte == 0x2B {
            position += 1
            guard isSpaceTabOrEnd(line.at(position)) else { return nil }
            if interruptsParagraph, blankAfterSpaces(line, at: position) { return nil }
            data = MarkdownListData(style: .bullet, bulletChar: byte)
        } else if MarkdownBytes.isDigit(byte) {
            var start = 0
            var digits = 0
            repeat {
                start = start * 10 + Int(line.at(position) - 0x30)
                position += 1
                digits += 1
            } while digits < 9 && MarkdownBytes.isDigit(line.at(position))
            if interruptsParagraph, start != 1 { return nil }
            let delimiter = line.at(position)
            guard delimiter == 0x2E || delimiter == 0x29 else { return nil }
            position += 1
            guard isSpaceTabOrEnd(line.at(position)) else { return nil }
            if interruptsParagraph, blankAfterSpaces(line, at: position) { return nil }
            data = MarkdownListData(style: .ordered, start: start, delimiter: delimiter)
        } else {
            return nil
        }
        return (position - index, data)
    }

    private static func isSpaceTabOrEnd(_ byte: UInt8) -> Bool {
        byte == 0 || MarkdownBytes.isSpaceOrTab(byte)
    }

    private static func blankAfterSpaces(_ line: MarkdownLine, at index: Int) -> Bool {
        var position = index
        while MarkdownBytes.isSpaceOrTab(line.at(position)) { position += 1 }
        return line.at(position) == 0
    }

    /// A footnote definition start: `[^label]:`. Returns the label and the length of
    /// the whole marker.
    static func footnoteDefinition(_ line: MarkdownLine, at index: Int) -> (label: [UInt8], length: Int)? {
        guard line.at(index) == 0x5B, line.at(index + 1) == 0x5E else { return nil }
        var position = index + 2
        while true {
            let byte = line.at(position)
            guard byte != 0, !MarkdownBytes.isWhitespace(byte), byte != 0x5B, byte != 0x5D else { break }
            position += 1
        }
        guard position > index + 2, line.at(position) == 0x5D, line.at(position + 1) == 0x3A else { return nil }
        var label: [UInt8] = []
        label.reserveCapacity(position - index - 2)
        for offset in index + 2..<position { label.append(line.at(offset)) }
        return (label, position + 2 - index)
    }

    /// Removes the closing sequence of `#`s from an ATX heading's text, with the
    /// whitespace around it. The sequence must be preceded by a space or tab, which the
    /// space after the opening `#`s counts as: `### ###` is an empty heading, `# foo#`
    /// keeps its `#`.
    static func chopTrailingHashtags(_ bytes: [UInt8]) -> [UInt8] {
        var end = bytes.count
        while end > 0, MarkdownBytes.isSpaceOrTab(bytes[end - 1]) { end -= 1 }
        let textEnd = end
        while end > 0, bytes[end - 1] == 0x23 { end -= 1 }
        guard end != textEnd else { return bytes }
        if end == 0 { return [] }
        guard MarkdownBytes.isSpaceOrTab(bytes[end - 1]) else { return bytes }
        end -= 1
        while end > 0, MarkdownBytes.isSpaceOrTab(bytes[end - 1]) { end -= 1 }
        return Array(bytes[0..<end])
    }
}
