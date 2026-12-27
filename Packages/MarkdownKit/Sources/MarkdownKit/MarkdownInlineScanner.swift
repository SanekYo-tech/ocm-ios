/// Byte-level scanners of the inline parser: the characters the main loop dispatches
/// on, code points and their classes, and the pieces of the grammar that are matched
/// straight on the bytes: whitespace runs, link destinations, titles and autolinks.
/// Each takes the bytes and the range it may read, and returns where the match ends.
enum MarkdownInlineScanner {
    /// The bytes that end a run of text: line ending, backslash, backtick, `&`, `<`,
    /// `*`, `_`, `[`, `]`, `!` and `~`, plus `w` and `:`, where the extended autolinks
    /// of GFM may start.
    static func isSpecial(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x0A, 0x0D, 0x21, 0x26, 0x2A, 0x3A, 0x3C, 0x5B, 0x5C, 0x5D, 0x5F, 0x60, 0x77, 0x7E: true
        default: false
        }
    }

    static func isLetter(_ byte: UInt8) -> Bool {
        MarkdownBytes.isLetter(byte)
    }

    static func isDigit(_ byte: UInt8) -> Bool {
        MarkdownBytes.isDigit(byte)
    }

    static func isAlphanumeric(_ byte: UInt8) -> Bool {
        MarkdownBytes.isLetter(byte) || MarkdownBytes.isDigit(byte)
    }

    /// Whether `text` is what the bytes hold at `index`, up to the end of the range.
    static func matches(_ text: String, _ bytes: [UInt8], at index: Int, end: Int, ignoringCase: Bool = false) -> Bool {
        var offset = 0
        for expected in text.utf8 {
            guard index + offset < end else { return false }
            let actual = bytes[index + offset]
            if ignoringCase ? MarkdownBytes.lowercased(actual) != MarkdownBytes.lowercased(expected) : actual != expected {
                return false
            }
            offset += 1
        }
        return true
    }

    // MARK: - Code points

    /// The code point that starts at `index`; `nil` at the end of the range or when
    /// the bytes there do not form one.
    static func codePoint(_ bytes: [UInt8], at index: Int, end: Int) -> UInt32? {
        guard index < end else { return nil }
        let first = bytes[index]
        if first < 0x80 { return UInt32(first) }
        let extra: Int
        switch first {
        case 0xC2...0xDF: extra = 1
        case 0xE0...0xEF: extra = 2
        case 0xF0...0xF4: extra = 3
        default: return nil
        }
        guard index + extra < end else { return nil }
        var value: UInt32
        switch extra {
        case 1: value = UInt32(first & 0x1F)
        case 2: value = UInt32(first & 0x0F)
        default: value = UInt32(first & 0x07)
        }
        for offset in 1...extra {
            let byte = bytes[index + offset]
            guard byte & 0xC0 == 0x80 else { return nil }
            value = value << 6 | UInt32(byte & 0x3F)
        }
        // overlong forms, the surrogates and anything beyond U+10FFFF are not characters
        switch extra {
        case 1 where value < 0x80, 2 where value < 0x800, 2 where (0xD800...0xDFFF).contains(value): return nil
        case 3 where value < 0x10000, 3 where value >= 0x110000: return nil
        default: return value
        }
    }

    /// The code point that ends at `index`.
    static func codePoint(before index: Int, in bytes: [UInt8]) -> UInt32? {
        var start = index - 1
        guard start >= 0 else { return nil }
        while start > 0, bytes[start] >> 6 == 2 { start -= 1 }
        return codePoint(bytes, at: start, end: index)
    }

    /// Unicode whitespace as the delimiter rules of the spec see it: the space
    /// separators, and tab, line feed, form feed and carriage return.
    static func isSpace(_ codePoint: UInt32) -> Bool {
        switch codePoint {
        case 0x09, 0x0A, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000: true
        default: false
        }
    }

    /// Unicode punctuation as the spec sees it: the punctuation and symbol categories,
    /// which for ASCII are the punctuation characters a backslash may escape.
    static func isPunctuation(_ codePoint: UInt32) -> Bool {
        if codePoint < 0x80 { return MarkdownBytes.isPunctuation(UInt8(codePoint)) }
        guard let scalar = Unicode.Scalar(codePoint) else { return false }
        return switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: true
        default: false
        }
    }

    // MARK: - Parts of the link grammar

    /// The number of spaces, tabs and line endings at `start`: the whitespace a link
    /// destination may be wrapped in.
    static func spaceChars(_ bytes: [UInt8], at start: Int, end: Int) -> Int {
        var position = start
        while position < end, MarkdownBytes.isWhitespace(bytes[position]) { position += 1 }
        return position - start
    }

    /// A link destination at `start`: `<...>`, with no line ending and no unescaped `<`
    /// inside, or a run without whitespace in which parentheses are escaped or balanced.
    /// Returns the destination's range and where it ends. `nil` when there is none.
    static func linkDestination(_ bytes: [UInt8], at start: Int, end: Int) -> (range: Range<Int>, after: Int)? {
        guard start < end else { return nil }
        if bytes[start] == 0x3C {
            var position = start + 1
            var closed = false
            while position < end {
                let byte = bytes[position]
                if byte == 0x3E {
                    position += 1
                    closed = true
                    break
                }
                if byte == 0x5C {
                    position += 2
                } else if byte == 0x0A || byte == 0x3C {
                    return nil
                } else {
                    position += 1
                }
            }
            // the `)` after the destination must still be ahead
            guard closed, position < end else { return nil }
            return (start + 1..<position - 1, position)
        }
        var position = start
        var depth = 0
        while position < end {
            let byte = bytes[position]
            if byte == 0x5C, position + 1 < end, MarkdownBytes.isPunctuation(bytes[position + 1]) {
                position += 2
            } else if byte == 0x28 {
                depth += 1
                position += 1
                if depth > 32 { return nil }
            } else if byte == 0x29 {
                if depth == 0 { break }
                depth -= 1
                position += 1
            } else if MarkdownBytes.isWhitespace(byte) {
                if position == start { return nil }
                break
            } else {
                position += 1
            }
        }
        guard position < end, depth == 0 else { return nil }
        return (start..<position, position)
    }

    /// A link title at `start`, in double quotes, single quotes or parentheses:
    /// its length, quotes included. A title in parentheses holds no unescaped
    /// parenthesis. 0 when there is no title.
    static func linkTitle(_ bytes: [UInt8], at start: Int, end: Int) -> Int {
        guard start < end else { return 0 }
        let opener = bytes[start]
        let closer: UInt8
        switch opener {
        case 0x22: closer = 0x22
        case 0x27: closer = 0x27
        case 0x28: closer = 0x29
        default: return 0
        }
        var position = start + 1
        while position < end {
            let byte = bytes[position]
            if byte == 0x5C, position + 1 < end, MarkdownBytes.isPunctuation(bytes[position + 1]) {
                position += 2
                continue
            }
            if byte == closer { return position + 1 - start }
            if opener == 0x28, byte == 0x28 { return 0 }
            position += 1
        }
        return 0
    }

    // MARK: - Autolinks in angle brackets

    /// A URI autolink after `<`: `scheme:` followed by anything but whitespace, `<`
    /// and `>`, up to `>`. The scheme is two to thirty-two letters, digits, `+`, `.`
    /// and `-`, starting with a letter. Returns where the `>` ends.
    static func autolinkURI(_ bytes: [UInt8], at start: Int, end: Int) -> Int? {
        guard start < end, isLetter(bytes[start]) else { return nil }
        var position = start + 1
        while position < end, isSchemeByte(bytes[position]) { position += 1 }
        let schemeLength = position - start
        guard (2...32).contains(schemeLength), position < end, bytes[position] == 0x3A else { return nil }
        position += 1
        while position < end {
            let byte = bytes[position]
            if byte == 0x3E { return position + 1 }
            if byte <= 0x20 || byte == 0x3C { return nil }
            position += 1
        }
        return nil
    }

    /// An email autolink after `<`: `local@domain`, where the domain is labels of
    /// letters, digits and hyphens, not ending in a hyphen, separated by periods.
    /// Returns where the `>` ends.
    static func autolinkEmail(_ bytes: [UInt8], at start: Int, end: Int) -> Int? {
        var position = start
        while position < end, isEmailLocalByte(bytes[position]) { position += 1 }
        guard position > start, position < end, bytes[position] == 0x40 else { return nil }
        position += 1
        while true {
            guard position < end, isAlphanumeric(bytes[position]) else { return nil }
            position += 1
            let runStart = position
            while position < end, isAlphanumeric(bytes[position]) || bytes[position] == 0x2D { position += 1 }
            let run = position - runStart
            // a label is at most 63 characters and ends in a letter or digit
            if run > 0, run > 62 || !isAlphanumeric(bytes[position - 1]) { return nil }
            guard position < end, bytes[position] == 0x2E else { break }
            position += 1
        }
        guard position < end, bytes[position] == 0x3E else { return nil }
        return position + 1
    }

    private static func isSchemeByte(_ byte: UInt8) -> Bool {
        isAlphanumeric(byte) || byte == 0x2B || byte == 0x2E || byte == 0x2D
    }

    /// The punctuation an email address may hold before the `@`: `.!#$%&'*+/=?^_` and
    /// `` ` `` and `{|}~-` — everything but parentheses, comma, colon, semicolon, the
    /// angle brackets, `@` and the brackets.
    private static func isEmailLocalByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x21, 0x23...0x27, 0x2A, 0x2B, 0x2D, 0x2E, 0x2F, 0x3D, 0x3F, 0x5E...0x60, 0x7B...0x7E: true
        default: isAlphanumeric(byte)
        }
    }
}
