/// Raw inline HTML: the five constructs of the spec, each matched on the bytes the
/// way cmark's scanners do, and what happens at a `<`.
enum MarkdownInlineHTML {
    private static func at(_ bytes: [UInt8], _ index: Int, _ end: Int) -> UInt8 {
        index < end ? bytes[index] : 0
    }

    /// A complete open or closing tag after `<`: where it ends, after its `>`. `nil`
    /// when the bytes are not a tag, which makes the `<` literal.
    ///
    /// A tag name is a letter followed by letters, digits and hyphens. An open tag
    /// then holds attributes, each after whitespace: a name, optionally `=` and a
    /// value in quotes or without them, and ends with `>` or `/>`. Whitespace here
    /// includes line endings, so a tag may run over several lines.
    static func tag(_ bytes: [UInt8], at start: Int, end: Int) -> Int? {
        var position = start
        let closing = at(bytes, position, end) == 0x2F
        if closing { position += 1 }
        guard MarkdownBytes.isLetter(at(bytes, position, end)) else { return nil }
        position += 1
        while MarkdownBytes.isLetter(at(bytes, position, end)) || MarkdownBytes.isDigit(at(bytes, position, end))
            || at(bytes, position, end) == 0x2D {
            position += 1
        }
        while true {
            let byte = at(bytes, position, end)
            if byte == 0x3E { return position + 1 }
            if closing {
                // a closing tag holds whitespace, then `>` and nothing else
                guard MarkdownBytes.isWhitespace(byte) else { return nil }
                while MarkdownBytes.isWhitespace(at(bytes, position, end)) { position += 1 }
                return at(bytes, position, end) == 0x3E ? position + 1 : nil
            }
            if byte == 0x2F, at(bytes, position + 1, end) == 0x3E { return position + 2 }
            guard MarkdownBytes.isWhitespace(byte) else { return nil }
            while MarkdownBytes.isWhitespace(at(bytes, position, end)) { position += 1 }
            let afterSpaces = at(bytes, position, end)
            if afterSpaces == 0x3E { return position + 1 }
            if afterSpaces == 0x2F, at(bytes, position + 1, end) == 0x3E { return position + 2 }
            guard isAttributeNameStart(afterSpaces) else { return nil }
            position += 1
            while isAttributeNameByte(at(bytes, position, end)) { position += 1 }
            let afterName = position
            while MarkdownBytes.isWhitespace(at(bytes, position, end)) { position += 1 }
            if at(bytes, position, end) == 0x3D {
                // a value must follow the `=`, or the tag is not one
                position += 1
                while MarkdownBytes.isWhitespace(at(bytes, position, end)) { position += 1 }
                guard let afterValue = attributeValue(bytes, at: position, end: end) else { return nil }
                position = afterValue
            } else {
                position = afterName
            }
        }
    }

    /// An attribute value in quotes, which may run over line endings, or without
    /// them, which holds none of the characters that end a tag. Where it ends.
    private static func attributeValue(_ bytes: [UInt8], at start: Int, end: Int) -> Int? {
        let quote = at(bytes, start, end)
        if quote == 0x22 || quote == 0x27 {
            var position = start + 1
            while position < end {
                let byte = bytes[position]
                position += 1
                if byte == quote { return position }
            }
            return nil
        }
        var position = start
        while position < end, isUnquotedValueByte(bytes[position]) { position += 1 }
        return position > start ? position : nil
    }

    private static func isAttributeNameStart(_ byte: UInt8) -> Bool {
        MarkdownBytes.isLetter(byte) || byte == 0x5F || byte == 0x3A
    }

    private static func isAttributeNameByte(_ byte: UInt8) -> Bool {
        MarkdownInlineScanner.isAlphanumeric(byte) || byte == 0x5F || byte == 0x2E || byte == 0x3A || byte == 0x2D
    }

    private static func isUnquotedValueByte(_ byte: UInt8) -> Bool {
        byte > 0 && !MarkdownBytes.isWhitespace(byte)
            && byte != 0x22 && byte != 0x27 && byte != 0x3D && byte != 0x3C && byte != 0x3E && byte != 0x60
    }

    /// A comment from the first `-` of `<!--`: where it ends, after `-->`. `nil` when
    /// it never closes. Inside, `--` may occur as long as it is followed by something
    /// other than `>`, and a single `-` as long as it is followed by something other
    /// than `-` — which is why `<!-- a --->` is not a comment, as in cmark.
    static func comment(_ bytes: [UInt8], at start: Int, end: Int) -> Int? {
        var position = start + 2
        while true {
            let byte = at(bytes, position, end)
            if byte == 0 { return nil }
            guard byte == 0x2D else {
                position += 1
                continue
            }
            let next = at(bytes, position + 1, end)
            if next == 0x2D {
                let third = at(bytes, position + 2, end)
                if third == 0x3E { return position + 3 }
                guard third != 0 else { return nil }
                position += 3
            } else {
                guard next != 0 else { return nil }
                position += 2
            }
        }
    }

    /// A CDATA section from the `C` of `CDATA[`: where its content ends, which is
    /// right before a closing `]]>` when there is one, and the end of the input when
    /// there is none — the caller tells the two apart. `nil` without the `CDATA[`.
    static func cdata(_ bytes: [UInt8], at start: Int, end: Int) -> Int? {
        guard MarkdownInlineScanner.matches("CDATA[", bytes, at: start, end: end) else { return nil }
        var position = start + 6
        while position < end {
            guard bytes[position] == 0x5D else {
                position += 1
                continue
            }
            if position + 2 < end, bytes[position + 1] == 0x5D, bytes[position + 2] == 0x3E { return position }
            if position + 1 < end, bytes[position + 1] != 0x5D {
                position += 2
            } else if position + 2 < end, bytes[position + 1] == 0x5D {
                position += 3
            } else {
                break
            }
        }
        return position
    }

    /// A declaration from its first letter: where its content ends, right before the
    /// `>` that closes it, or at the end of the input when there is none.
    static func declaration(_ bytes: [UInt8], at start: Int, end: Int) -> Int? {
        var position = start
        while position < end, MarkdownBytes.isLetter(bytes[position]) { position += 1 }
        guard position > start else { return nil }
        while position < end, bytes[position] != 0x3E { position += 1 }
        return position
    }

    /// A processing instruction from after its `?`: how many bytes its content has.
    /// The content ends right before `?>`; a `?` followed by anything else, and a
    /// lone `>`, belong to it.
    static func processingInstruction(_ bytes: [UInt8], at start: Int, end: Int) -> Int {
        var position = start
        while position < end {
            if bytes[position] == 0x3F {
                let next = at(bytes, position + 1, end)
                if next == 0x3E || next == 0 { break }
                position += 2
                continue
            }
            position += 1
        }
        return position - start
    }
}

extension MarkdownInlineParser {
    /// At a `<`: an autolink in angle brackets, a tag, a comment, a processing
    /// instruction, a declaration or a CDATA section, each one raw HTML node; any other
    /// `<` is text.
    func handlePointyBrace() -> MarkdownInlineNode {
        position += 1
        if let after = MarkdownInlineScanner.autolinkURI(input, at: position, end: end) {
            let node = makeAutolink(input[position..<after - 1], email: false)
            position = after
            return node
        }
        if let after = MarkdownInlineScanner.autolinkEmail(input, at: position, end: end) {
            let node = makeAutolink(input[position..<after - 1], email: true)
            position = after
            return node
        }
        let length = htmlLength()
        guard length > 0 else { return text([0x3C]) }
        let node = MarkdownInlineNode(kind: .html, literal: Array(input[(position - 1)..<position + length]))
        position += length
        return node
    }

    /// The length of the HTML construct that starts right after a `<`, 0 when there is
    /// none. Once a comment, declaration, instruction or section is found to run past
    /// the end of the input, no later one is looked for, which keeps a text full of
    /// `<!--` from costing quadratic time.
    private func htmlLength() -> Int {
        guard position + 2 <= end else { return 0 }
        let first = input[position]
        if first == 0x21 {
            return htmlLengthAfterExclamationMark()
        }
        if first == 0x3F {
            guard !skipHTMLProcessingInstruction else { return 0 }
            // the instruction is `<?` + content + `?>`; cmark accepts an empty content
            let length = MarkdownInlineHTML.processingInstruction(input, at: position + 1, end: end) + 3
            guard position + length <= end else {
                skipHTMLProcessingInstruction = true
                return 0
            }
            return length
        }
        return MarkdownInlineHTML.tag(input, at: position, end: end).map { $0 - position } ?? 0
    }

    private func htmlLengthAfterExclamationMark() -> Int {
        let second = input[position + 1]
        let third = position + 2 < end ? input[position + 2] : 0
        if second == 0x2D, third == 0x2D {
            // `<!-->` and `<!--->` close at once; a longer comment needs its `-->`
            let fourth = position + 3 < end ? input[position + 3] : 0
            if fourth == 0x3E { return 4 }
            if fourth == 0x2D, position + 4 < end, input[position + 4] == 0x3E { return 5 }
            guard !skipHTMLComment, let after = MarkdownInlineHTML.comment(input, at: position + 1, end: end) else {
                skipHTMLComment = true
                return 0
            }
            return after - position
        }
        if second == 0x5B {
            guard !skipHTMLCDATA, let after = MarkdownInlineHTML.cdata(input, at: position + 2, end: end) else { return 0 }
            // the content must be followed by `]]>`
            let length = after - position + 3
            guard position + length <= end else {
                skipHTMLCDATA = true
                return 0
            }
            return length
        }
        guard !skipHTMLDeclaration, MarkdownBytes.isLetter(second),
              let after = MarkdownInlineHTML.declaration(input, at: position + 1, end: end) else { return 0 }
        // the content must be followed by `>`
        guard after < end else {
            skipHTMLDeclaration = true
            return 0
        }
        return after + 1 - position
    }
}
