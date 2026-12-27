/// Links and images: what happens at a `]`, and how destinations and titles are cleaned.
extension MarkdownInlineParser {
    /// At a `]`: an inline link, a reference link, an image — or a literal bracket.
    /// Returns the node to add, which is `nil` when a link was made: it is already in
    /// the tree, holding everything that came after its `[`.
    func handleCloseBracket() -> MarkdownInlineNode? {
        position += 1
        let initialPosition = position

        guard let opener = lastBracket else { return text([0x5D]) }
        let isImage = opener.image
        // a link cannot go inside a link: the brackets of an outer one are literal
        if !isImage, noLinkOpeners {
            popBracket()
            return text([0x5D])
        }
        let afterLinkText = position

        // an inline link: `[text](destination "title")`, with whitespace around both
        if at(position) == 0x28 {
            let spaces = MarkdownInlineScanner.spaceChars(input, at: position + 1, end: end)
            if let (destination, afterDestination) = MarkdownInlineScanner.linkDestination(input, at: position + 1 + spaces, end: end) {
                let startTitle = afterDestination + MarkdownInlineScanner.spaceChars(input, at: afterDestination, end: end)
                // a title needs whitespace before it
                let endTitle = startTitle == afterDestination
                    ? startTitle
                    : startTitle + MarkdownInlineScanner.linkTitle(input, at: startTitle, end: end)
                let endAll = endTitle + MarkdownInlineScanner.spaceChars(input, at: endTitle, end: end)
                if at(endAll) == 0x29 {
                    position = endAll + 1
                    return finishLink(opener, url: MarkdownLinkParser.cleanURL(input[destination]),
                                      title: MarkdownLinkParser.cleanTitle(input[startTitle..<endTitle]))
                }
                // it could still be a reference link
                position = afterLinkText
            }
        }

        // a full reference `[text][label]`, or a collapsed one `[label][]`
        var rawLabel: ArraySlice<UInt8> = []
        var foundLabel = false
        if let label = scanLinkLabel() {
            rawLabel = label
            foundLabel = true
        } else {
            position = initialPosition
        }
        // a shortcut reference `[label]`, unless another bracket follows the opener:
        // then the text between the brackets contains one, and is no label
        if (!foundLabel || rawLabel.isEmpty), !opener.bracketAfter {
            rawLabel = input[opener.position..<initialPosition - 1]
            foundLabel = true
        }
        if foundLabel, let reference = lookupReference(rawLabel) {
            return finishLink(opener, url: Array(reference.destination.utf8),
                              title: reference.title.map { Array($0.utf8) })
        }

        // no link: the bracket is literal and the opener is gone
        popBracket()
        position = initialPosition
        return text([0x5D])
    }

    /// Makes the link or image of a matched `opener`: the nodes after its bracket move
    /// into it, the emphasis among them is processed, and the bracket's node goes.
    private func finishLink(_ opener: MarkdownBracket, url: [UInt8], title: [UInt8]?) -> MarkdownInlineNode? {
        let node = MarkdownInlineNode(kind: opener.image ? .image : .link)
        node.url = url
        node.title = title
        node.insert(before: opener.node)
        var child = opener.node.next
        while let current = child {
            child = current.next
            node.append(current)
        }
        opener.node.unlink()
        processEmphasis(stackBottom: opener.position)
        popBracket()
        if !opener.image { noLinkOpeners = true }
        return nil
    }

    func popBracket() {
        lastBracket = lastBracket?.previous
    }

    /// A link label `[…]` at the position: the text between the brackets, trimmed,
    /// backslashes as written. It holds no unescaped bracket and is at most 999 bytes
    /// long. The position moves past the `]`, or stays where it was.
    private func scanLinkLabel() -> ArraySlice<UInt8>? {
        let start = position
        guard at(start) == 0x5B else { return nil }
        position += 1
        var length = 0
        var byte: UInt8 = 0
        while true {
            byte = at(position)
            if byte == 0 || byte == 0x5B || byte == 0x5D { break }
            position += 1
            length += 1
            if byte == 0x5C, MarkdownBytes.isPunctuation(at(position)) {
                position += 1
                length += 1
            }
            if length > MarkdownLinkReferenceParser.maximumLabelLength {
                position = start
                return nil
            }
        }
        guard byte == 0x5D else {
            position = start
            return nil
        }
        let label = MarkdownBytes.trim(input[(start + 1)..<position])
        position += 1
        return label
    }

    /// The definition of a label, matched on its normalised form: case folded, with
    /// runs of whitespace collapsed. No unescaping — a label is spelled as it was defined.
    private func lookupReference(_ rawLabel: ArraySlice<UInt8>) -> MarkdownReference? {
        guard !rawLabel.isEmpty, rawLabel.count <= MarkdownLinkReferenceParser.maximumLabelLength,
              let key = MarkdownReference.normalizeLabel(Array(rawLabel)) else { return nil }
        return references[key]
    }

    /// An autolink `<…>`: a link whose text is its content with the entities resolved
    /// and whose destination is the same, with `mailto:` in front of an email address.
    func makeAutolink(_ content: ArraySlice<UInt8>, email: Bool) -> MarkdownInlineNode {
        let trimmed = Array(MarkdownBytes.trim(content))
        let decoded = MarkdownEntities.decode(trimmed[...]) ?? trimmed
        let node = MarkdownInlineNode(kind: .link)
        node.url = (email ? Array("mailto:".utf8) : []) + decoded
        node.append(MarkdownInlineNode(kind: .text, literal: decoded))
        return node
    }
}

/// Destinations and titles once the parser has read them.
enum MarkdownLinkParser {
    /// A destination without surrounding whitespace, entities resolved and backslash
    /// escapes removed — in that order, as cmark does it: `&#92;*` becomes `\*` first
    /// and then `*`.
    static func cleanURL(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        let trimmed = MarkdownBytes.trim(bytes)
        return MarkdownBytes.unescape(MarkdownEntities.decode(trimmed) ?? Array(trimmed))
    }

    /// A title without its quotes (when they match), entities resolved and escapes
    /// removed; `nil` for no title.
    static func cleanTitle(_ bytes: ArraySlice<UInt8>) -> [UInt8]? {
        guard let first = bytes.first, let last = bytes.last else { return nil }
        let quoted = (first == 0x22 && last == 0x22) || (first == 0x27 && last == 0x27)
            || (first == 0x28 && last == 0x29)
        let inner = quoted ? bytes.dropFirst().dropLast() : bytes
        return MarkdownBytes.unescape(MarkdownEntities.decode(inner) ?? Array(inner))
    }
}
