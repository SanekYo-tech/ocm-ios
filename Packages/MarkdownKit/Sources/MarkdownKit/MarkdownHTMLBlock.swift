/// HTML blocks: the seven start conditions of the spec and their end conditions.
enum MarkdownHTMLBlock {
    /// Tag names that start a block of type 6 wherever they appear at the start of a line.
    static let blockTagNames: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption",
        "center", "col", "colgroup", "dd", "details", "dialog", "dir", "div", "dl", "dt",
        "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset", "h1",
        "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend",
        "li", "link", "main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup",
        "option", "p", "param", "search", "section", "summary", "table", "tbody", "td",
        "tfoot", "th", "thead", "title", "tr", "track", "ul",
    ]

    /// The end strings of the block types that close on a line containing them;
    /// types 6 and 7 close at a blank line instead.
    static let endStrings: [Int: String] = [
        1: "</pre>", 2: "-->", 3: "?>", 4: ">", 5: "]]>",
    ]

    /// Whether the line at `index` starts an HTML block of type 1 to 6.
    static func startType(_ line: MarkdownLine, at index: Int) -> Int? {
        guard line.at(index) == 0x3C else { return nil }
        let next = line.at(index + 1)
        if next == 0x21 {
            if line.at(index + 2) == 0x2D, line.at(index + 3) == 0x2D { return 2 }
            if MarkdownBytes.isLetter(line.at(index + 2)) { return 4 }
            if line.matches("<![CDATA[", at: index) { return 5 }
            return nil
        }
        if next == 0x3F { return 3 }
        // Type 1: <pre, <script, <style, <textarea followed by a space, a tab, `>` or the end of the line.
        for name in ["pre", "script", "style", "textarea"] {
            let nameLength = name.utf8.count
            if line.matches(name, at: index + 1, ignoringCase: true),
               endsTag(line, at: index + 1 + nameLength, allowingSlash: false) {
                return 1
            }
        }
        // Type 6: a block-level tag name, after `<` or `</`.
        var position = index + 1
        if line.at(position) == 0x2F { position += 1 }
        if let (name, nameEnd) = tagName(line, at: position),
           endsTag(line, at: nameEnd, allowingSlash: true),
           blockTagNames.contains(name) {
            return 6
        }
        return nil
    }

    /// Whether the line at `index` is a complete tag on its own, the start of a type 7 block.
    /// Such a block may not interrupt a paragraph; the caller decides.
    static func startType7(_ line: MarkdownLine, at index: Int) -> Bool {
        guard line.at(index) == 0x3C, let end = tag(line, at: index) else { return false }
        var position = end
        while MarkdownBytes.isSpaceOrTab(line.at(position)) { position += 1 }
        return line.at(position) == 0
    }

    /// Whether the line at `index` ends an HTML block of the given type.
    static func ends(_ type: Int, line: MarkdownLine, at index: Int) -> Bool {
        guard let endString = endStrings[type] else { return false }
        if type == 1 {
            // `</pre>`, `</script>`, `</style>` or `</textarea>`, whichever comes first.
            var position = index
            while let found = line.index(after: position, where: { $0 == 0x3C }) {
                if line.at(found + 1) == 0x2F {
                    for name in ["pre", "script", "style", "textarea"] {
                        let nameLength = name.utf8.count
                        if line.matches(name, at: found + 2, ignoringCase: true),
                           line.at(found + 2 + nameLength) == 0x3E {
                            return true
                        }
                    }
                }
                position = found + 1
            }
            return false
        }
        return line.contains(endString, from: index)
    }

    /// A complete open or closing tag at `index`; returns the index after its `>`.
    static func tag(_ line: MarkdownLine, at index: Int) -> Int? {
        guard line.at(index) == 0x3C else { return nil }
        if line.at(index + 1) == 0x2F {
            guard let (_, end) = tagName(line, at: index + 2) else { return nil }
            var position = end
            while MarkdownBytes.isSpaceOrTab(line.at(position)) { position += 1 }
            return line.at(position) == 0x3E ? position + 1 : nil
        }
        return openTag(line, at: index)
    }

    /// A tag name starting at `index`: its text and the index after it.
    private static func tagName(_ line: MarkdownLine, at index: Int) -> (name: String, end: Int)? {
        guard MarkdownBytes.isLetter(line.at(index)) else { return nil }
        var position = index + 1
        while MarkdownBytes.isLetter(line.at(position)) || MarkdownBytes.isDigit(line.at(position))
            || line.at(position) == 0x2D {
            position += 1
        }
        var name: [UInt8] = []
        for offset in index..<position { name.append(MarkdownBytes.lowercased(line.at(offset))) }
        return (MarkdownBytes.decode(name), position)
    }

    private static func endsTag(_ line: MarkdownLine, at index: Int, allowingSlash: Bool) -> Bool {
        let byte = line.at(index)
        if byte == 0 || MarkdownBytes.isSpaceOrTab(byte) || byte == 0x3E { return true }
        return allowingSlash && byte == 0x2F && line.at(index + 1) == 0x3E
    }

    /// `<name attr="value" …>` without a line ending inside; the index after `>`, or `nil`.
    private static func openTag(_ line: MarkdownLine, at index: Int) -> Int? {
        guard let (_, nameEnd) = tagName(line, at: index + 1) else { return nil }
        var position = nameEnd
        while true {
            // An attribute starts with whitespace; the tag may also end there.
            var afterSpaces = position
            while MarkdownBytes.isSpaceOrTab(line.at(afterSpaces)) { afterSpaces += 1 }
            if afterSpaces == position { break }
            position = afterSpaces
            guard let attributeEnd = attribute(line, at: position) else { break }
            position = attributeEnd
        }
        if line.at(position) == 0x2F { position += 1 }
        return line.at(position) == 0x3E ? position + 1 : nil
    }

    /// An attribute name with an optional `= value`; the index after it, or `nil`.
    private static func attribute(_ line: MarkdownLine, at index: Int) -> Int? {
        let first = line.at(index)
        guard MarkdownBytes.isLetter(first) || first == 0x5F || first == 0x3A else { return nil }
        var position = index + 1
        while true {
            let byte = line.at(position)
            if MarkdownBytes.isLetter(byte) || MarkdownBytes.isDigit(byte) || byte == 0x5F
                || byte == 0x2E || byte == 0x3A || byte == 0x2D {
                position += 1
            } else {
                break
            }
        }
        var afterName = position
        while MarkdownBytes.isSpaceOrTab(line.at(afterName)) { afterName += 1 }
        guard line.at(afterName) == 0x3D else { return position }
        afterName += 1
        while MarkdownBytes.isSpaceOrTab(line.at(afterName)) { afterName += 1 }
        guard let valueEnd = attributeValue(line, at: afterName) else { return position }
        return valueEnd
    }

    /// A quoted or unquoted attribute value; the index after it, or `nil`.
    private static func attributeValue(_ line: MarkdownLine, at index: Int) -> Int? {
        let quote = line.at(index)
        if quote == 0x22 || quote == 0x27 {
            var position = index + 1
            while true {
                let byte = line.at(position)
                if byte == 0 { return nil }
                position += 1
                if byte == quote { return position }
            }
        }
        var position = index
        var length = 0
        while true {
            let byte = line.at(position)
            if byte == 0 || MarkdownBytes.isWhitespace(byte) || byte == 0x22 || byte == 0x27
                || byte == 0x3D || byte == 0x3C || byte == 0x3E || byte == 0x60 {
                return length > 0 ? position : nil
            }
            position += 1
            length += 1
        }
    }
}
