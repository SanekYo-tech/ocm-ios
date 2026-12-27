/// Link reference definitions: `[label]: destination "title"`, read from the start of a
/// paragraph when the paragraph closes. A definition may run over several lines, its
/// title may follow on the next line, and nothing may follow it but whitespace.
/// Destination and title are cleaned here as links clean theirs (``MarkdownLinkParser``).
enum MarkdownLinkReferenceParser {
    static let maximumLabelLength = 999

    /// Parses the definition at `start`. Returns how many bytes it occupies (through the
    /// line ending after it), its normalised label and the reference itself.
    static func parse(_ bytes: [UInt8], from start: Int) -> (consumed: Int, label: String, reference: MarkdownReference)? {
        var position = start
        guard let (rawLabel, afterLabel) = linkLabel(bytes, at: position),
              let label = MarkdownReference.normalizeLabel(rawLabel) else { return nil }
        position = afterLabel
        guard position < bytes.count, bytes[position] == 0x3A else { return nil }
        position = skipSpacesAndLineEnd(bytes, at: position + 1)
        guard let (destination, afterDestination) = linkDestination(bytes, at: position) else { return nil }
        position = afterDestination

        // An optional title, which must be separated from the destination by whitespace.
        let beforeTitle = position
        let afterWhitespace = skipSpacesAndLineEnd(bytes, at: position)
        var titleLength = 0
        if afterWhitespace != position { titleLength = linkTitleLength(bytes, at: afterWhitespace) }
        var title: [UInt8]? = nil
        if titleLength > 0 {
            title = Array(bytes[(afterWhitespace + 1)..<(afterWhitespace + titleLength - 1)])
            position = afterWhitespace + titleLength
        } else {
            position = beforeTitle
        }

        // Nothing but spaces and one line ending may follow. If the title was not the
        // end of the definition, the definition ends before it — but keeps the title,
        // as cmark does.
        var end = skipLineEnd(bytes, at: skipSpaces(bytes, at: position))
        if end == nil, titleLength > 0 {
            position = beforeTitle
            end = skipLineEnd(bytes, at: skipSpaces(bytes, at: position))
        }
        guard let final = end else { return nil }
        position = final

        let reference = MarkdownReference(
            destination: MarkdownBytes.decode(MarkdownLinkParser.cleanURL(destination[...])),
            title: title.flatMap { MarkdownLinkParser.cleanTitle($0[...]) }.map { MarkdownBytes.decode($0) }
        )
        return (position - start, label, reference)
    }

    /// A link label: from `[` to the first `]`, with no unescaped `[` inside, at most
    /// 999 characters, and trimmed of whitespace.
    private static func linkLabel(_ bytes: [UInt8], at start: Int) -> (label: [UInt8], end: Int)? {
        guard start < bytes.count, bytes[start] == 0x5B else { return nil }
        var position = start + 1
        var length = 0
        var byte: UInt8 = 0
        while true {
            byte = position < bytes.count ? bytes[position] : 0
            if byte == 0 || byte == 0x5B || byte == 0x5D { break }
            if byte == 0x5C {
                position += 1
                length += 1
                if position < bytes.count, MarkdownBytes.isPunctuation(bytes[position]) {
                    position += 1
                    length += 1
                }
            } else {
                position += 1
                length += 1
            }
            if length > maximumLabelLength { return nil }
        }
        guard byte == 0x5D else { return nil }
        var from = start + 1
        var to = position
        while from < to, MarkdownBytes.isWhitespace(bytes[from]) { from += 1 }
        while to > from, MarkdownBytes.isWhitespace(bytes[to - 1]) { to -= 1 }
        return (Array(bytes[from..<to]), position + 1)
    }

    /// A link destination: `<...>` with no line ending inside, or a run without whitespace
    /// in which parentheses are balanced or escaped.
    private static func linkDestination(_ bytes: [UInt8], at start: Int) -> (destination: [UInt8], end: Int)? {
        guard start < bytes.count else { return nil }
        if bytes[start] == 0x3C {
            var position = start + 1
            var closed = false
            while position < bytes.count {
                let byte = bytes[position]
                if byte == 0x3E {
                    position += 1
                    closed = true
                    break
                }
                if byte == 0x5C {
                    position += 2
                } else if byte == 0x0A || byte == 0x0D || byte == 0x3C {
                    return nil
                } else {
                    position += 1
                }
            }
            guard closed else { return nil }
            return (Array(bytes[(start + 1)..<position - 1]), position)
        }
        var position = start
        var openParens = 0
        while position < bytes.count {
            let byte = bytes[position]
            if byte == 0x5C, position + 1 < bytes.count, MarkdownBytes.isPunctuation(bytes[position + 1]) {
                position += 2
            } else if byte == 0x28 {
                openParens += 1
                position += 1
                if openParens > 32 { return nil }
            } else if byte == 0x29 {
                if openParens == 0 { break }
                openParens -= 1
                position += 1
            } else if MarkdownBytes.isWhitespace(byte) {
                if position == start { return nil }
                break
            } else {
                position += 1
            }
        }
        if position >= bytes.count || openParens != 0 { return nil }
        return (Array(bytes[start..<position]), position)
    }

    /// The length of a title starting at `start`, quotes or parentheses included; 0 if
    /// the text does not start with a complete title.
    private static func linkTitleLength(_ bytes: [UInt8], at start: Int) -> Int {
        guard start < bytes.count else { return 0 }
        let opener = bytes[start]
        let closer: UInt8
        switch opener {
        case 0x22: closer = 0x22
        case 0x27: closer = 0x27
        case 0x28: closer = 0x29
        default: return 0
        }
        var position = start + 1
        while position < bytes.count {
            let byte = bytes[position]
            if byte == 0x5C, position + 1 < bytes.count, MarkdownBytes.isPunctuation(bytes[position + 1]) {
                position += 2
                continue
            }
            if byte == closer { return position + 1 - start }
            if opener == 0x28, byte == 0x28 { return 0 }
            position += 1
        }
        return 0
    }

    private static func skipSpaces(_ bytes: [UInt8], at start: Int) -> Int {
        var position = start
        while position < bytes.count, MarkdownBytes.isSpaceOrTab(bytes[position]) { position += 1 }
        return position
    }

    /// Skips one line ending (`\r`, `\n` or `\r\n`); `nil` when there is none.
    private static func skipLineEnd(_ bytes: [UInt8], at start: Int) -> Int? {
        guard start < bytes.count else { return nil }
        if bytes[start] == 0x0D {
            if start + 1 < bytes.count, bytes[start + 1] == 0x0A { return start + 2 }
            return start + 1
        }
        if bytes[start] == 0x0A { return start + 1 }
        return nil
    }

    private static func skipSpacesAndLineEnd(_ bytes: [UInt8], at start: Int) -> Int {
        var position = skipSpaces(bytes, at: start)
        if let afterLineEnd = skipLineEnd(bytes, at: position) {
            position = skipSpaces(bytes, at: afterLineEnd)
        }
        return position
    }
}
