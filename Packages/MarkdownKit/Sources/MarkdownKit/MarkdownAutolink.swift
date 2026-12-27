/// GFM's extended autolinks: `www.`, `http://`, `https://` and `ftp://` found in the
/// text while it is parsed, and email addresses found in the text once it is parsed.
/// A port of cmark-gfm's `autolink.c`, which is what the GFM spec describes.
enum MarkdownAutolink {
    /// Where a link ends when its raw end is `proposed`. The punctuation that belongs
    /// to the sentence rather than to the link comes off its end — `?`, `!`, `.`, `,`,
    /// `:`, `*`, `_`, `~`, `'` and `"` — and a `;` does too when it closes something
    /// that looks like an entity reference (`&hl;`). A `)` comes off when no `(` inside
    /// the link opened it, so that `(http://x.y/z)` keeps its parenthesis.
    static func end(of bytes: [UInt8], from start: Int, to proposed: Int) -> Int {
        var linkEnd = proposed
        var opening = 0
        var closing = 0
        counting: for index in start..<proposed {
            switch bytes[index] {
            case 0x28: opening += 1
            case 0x29: closing += 1
            case 0x3C:
                linkEnd = index
                break counting
            default: break
            }
        }
        while linkEnd > start {
            switch bytes[linkEnd - 1] {
            case 0x29:
                if closing <= opening { return linkEnd }
                closing -= 1
                linkEnd -= 1
            case 0x3F, 0x21, 0x2E, 0x2C, 0x3A, 0x2A, 0x5F, 0x7E, 0x27, 0x22:
                linkEnd -= 1
            case 0x3B:
                // `&hl;` at the end is text, not part of the link
                let boundary = linkEnd - 2
                var scan = Swift.max(boundary, start)
                while scan > start, MarkdownBytes.isLetter(bytes[scan]) { scan -= 1 }
                if scan < boundary, bytes[scan] == 0x26 {
                    linkEnd = scan
                } else {
                    linkEnd -= 1
                }
            default:
                return linkEnd
            }
        }
        return linkEnd
    }

    /// Splits a run of text at the email addresses in it, which become links with
    /// `mailto:` in front — unless a `mailto:` or `xmpp:` already is. GFM recognises
    /// letters, digits, `.`, `-`, `_` and `+` before the `@`, and after it labels of
    /// letters, digits and `-` separated by periods: at least one period, and the last
    /// character a letter or a period, which does not belong to the address.
    static func emailLinks(in bytes: [UInt8]) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        let count = bytes.count
        // the text before the next link starts at `runStart`; the search for an `@`
        // goes on from `cursor`, past the addresses that were rejected
        var runStart = 0
        var cursor = 0
        outer: while cursor < count {
            guard let found = bytes[cursor..<count].firstIndex(of: 0x40) else { break }
            var address = found
            var maxRewind = address - cursor
            var rewind = 0
            var mailto = true
            var xmpp = false
            while true {
                // the characters before the `@` that belong to the address, and its scheme
                rewind = 0
                while rewind < maxRewind {
                    let byte = bytes[address - rewind - 1]
                    if MarkdownInlineScanner.isAlphanumeric(byte) || byte == 0x2E || byte == 0x2B || byte == 0x2D || byte == 0x5F {
                        rewind += 1
                    } else if byte == 0x3A, hasScheme("mailto:", bytes, at: address, rewind: rewind, maxRewind: maxRewind) {
                        mailto = false
                        rewind += 1
                    } else if byte == 0x3A, hasScheme("xmpp:", bytes, at: address, rewind: rewind, maxRewind: maxRewind) {
                        mailto = false
                        xmpp = true
                        rewind += 1
                    } else {
                        break
                    }
                }
                if rewind == 0 {
                    cursor = address + 1
                    continue outer
                }

                // the domain, up to the first character that cannot be in one
                var linkEnd = 1
                var periods = 0
                var restart = false
                while address + linkEnd < count {
                    let byte = bytes[address + linkEnd]
                    if MarkdownInlineScanner.isAlphanumeric(byte) {
                        linkEnd += 1
                        continue
                    }
                    if byte == 0x40 {
                        // another `@`: the address may start after it
                        cursor = address + 1
                        maxRewind = linkEnd - 1
                        address += linkEnd
                        restart = true
                        break
                    }
                    if byte == 0x2E, address + linkEnd + 1 < count, MarkdownInlineScanner.isAlphanumeric(bytes[address + linkEnd + 1]) {
                        periods += 1
                    } else if byte == 0x2F, xmpp {
                        linkEnd += 1
                        continue
                    } else if byte != 0x2D, byte != 0x5F {
                        break
                    }
                    linkEnd += 1
                }
                if restart { continue }

                // a letter or a period must end the address, after at least one period
                let last = bytes[address + linkEnd - 1]
                if linkEnd < 2 || periods == 0 || (!MarkdownBytes.isLetter(last) && last != 0x2E) {
                    cursor = address + linkEnd
                    continue outer
                }
                let trimmed = end(of: bytes, from: address, to: address + linkEnd)
                guard trimmed > address else {
                    cursor = address + 1
                    continue outer
                }
                let text = Array(bytes[(address - rewind)..<trimmed])
                if address - rewind > runStart {
                    result.append(.text(MarkdownBytes.decode(bytes[runStart..<address - rewind])))
                }
                let scheme = mailto ? "mailto:" : ""
                result.append(.link(text: [.text(MarkdownBytes.decode(text))], url: scheme + MarkdownBytes.decode(text), title: nil))
                runStart = trimmed
                cursor = trimmed
                continue outer
            }
        }
        if runStart < count {
            result.append(.text(MarkdownBytes.decode(bytes[runStart..<count])))
        }
        return result
    }

    /// Whether `scheme` is spelled right before the `rewind` characters that lead up to
    /// the `@` at `address`, with nothing but a non-alphanumeric character in front of it.
    private static func hasScheme(_ scheme: String, _ bytes: [UInt8], at address: Int, rewind: Int, maxRewind: Int) -> Bool {
        let length = scheme.utf8.count
        guard length <= maxRewind - rewind,
              MarkdownInlineScanner.matches(scheme, bytes, at: address - rewind - length, end: bytes.count) else { return false }
        if length == maxRewind - rewind { return true }
        return !MarkdownInlineScanner.isAlphanumeric(bytes[address - rewind - length - 1])
    }
}

extension MarkdownInlineParser {
    /// At a `w`: `www.` and a domain start a link whose destination is `http://` and
    /// the text itself. Returns whether one was made.
    func wwwAutolink() -> Bool {
        // never inside the text of a link
        guard lastBracket == nil else { return false }
        // the link starts at the beginning, after whitespace, or after `*`, `_`, `~` or `(`
        if position > 0 {
            let before = input[position - 1]
            let allowed: Bool
            switch before {
            case 0x2A, 0x5F, 0x7E, 0x28: allowed = true
            default: allowed = MarkdownBytes.isWhitespace(before)
            }
            guard allowed else { return false }
        }
        guard MarkdownInlineScanner.matches("www.", input, at: position, end: end),
              let domain = checkDomain(at: position, requireDot: true) else { return false }
        let linkEnd = MarkdownAutolink.end(of: input, from: position, to: extendedEnd(from: position + domain))
        guard linkEnd > position else { return false }
        let text = Array(input[position..<linkEnd])
        let node = MarkdownInlineNode(kind: .link)
        node.url = Array("http://".utf8) + text
        node.append(MarkdownInlineNode(kind: .text, literal: text))
        append(node)
        position = linkEnd
        return true
    }

    /// At a `:` followed by `//`: `http`, `https` or `ftp`, in any case, and a domain
    /// start a link. The letters of the scheme were read as text already and are taken
    /// back off the last text node. Returns whether a link was made.
    func urlAutolink() -> Bool {
        guard lastBracket == nil, position + 4 <= end, input[position + 1] == 0x2F, input[position + 2] == 0x2F else {
            return false
        }
        var rewind = 0
        while rewind < position, MarkdownBytes.isLetter(input[position - rewind - 1]) { rewind += 1 }
        guard hasSafeScheme(at: position - rewind) else { return false }
        guard let domain = checkDomain(at: position + 3, requireDot: false) else { return false }
        let linkEnd = MarkdownAutolink.end(of: input, from: position, to: extendedEnd(from: position + 3 + domain))
        guard linkEnd > position else { return false }
        unput(rewind)
        let text = Array(input[position - rewind..<linkEnd])
        let node = MarkdownInlineNode(kind: .link)
        node.url = text
        node.append(MarkdownInlineNode(kind: .text, literal: text))
        append(node)
        position = linkEnd
        return true
    }

    /// Where a link runs to once its domain is read: up to whitespace or `<`.
    private func extendedEnd(from domainEnd: Int) -> Int {
        var linkEnd = domainEnd
        while linkEnd < end, !MarkdownBytes.isWhitespace(input[linkEnd]), input[linkEnd] != 0x3C { linkEnd += 1 }
        return linkEnd
    }

    /// Whether one of the three schemes is at `start`, in any case, followed by a
    /// character a host name may hold.
    private func hasSafeScheme(at start: Int) -> Bool {
        let length = end - start
        for scheme in ["http://", "https://", "ftp://"] {
            let schemeLength = scheme.utf8.count
            if length > schemeLength, MarkdownInlineScanner.matches(scheme, input, at: start, end: end, ignoringCase: true),
               isValidHostCharacter(at: start + schemeLength) {
                return true
            }
        }
        return false
    }

    /// The length of the domain starting at `start`: letters, digits, `_` and `-` in
    /// period-separated segments, up to the first character a host name cannot hold.
    /// `nil` when there is no period (unless `requireDot` is false), or when one of the
    /// last two segments holds an underscore — unless there are more than ten segments,
    /// a limit cmark-gfm chose so that a hostile text stays linear.
    private func checkDomain(at start: Int, requireDot: Bool) -> Int? {
        let size = end - start
        var index = 1
        var periods = 0
        var underscoresPrevious = 0
        var underscoresCurrent = 0
        while index < size - 1 {
            var byte = input[start + index]
            if byte == 0x5C, index < size - 2 {
                index += 1
                byte = input[start + index]
            }
            if byte == 0x5F {
                underscoresCurrent += 1
            } else if byte == 0x2E {
                underscoresPrevious = underscoresCurrent
                underscoresCurrent = 0
                periods += 1
            } else if !isValidHostCharacter(at: start + index), byte != 0x2D {
                break
            }
            index += 1
        }
        if (underscoresPrevious > 0 || underscoresCurrent > 0), periods <= 10 { return nil }
        if requireDot, periods == 0 { return nil }
        return index
    }

    private func isValidHostCharacter(at index: Int) -> Bool {
        guard let codePoint = MarkdownInlineScanner.codePoint(input, at: index, end: end) else { return false }
        return !MarkdownInlineScanner.isSpace(codePoint) && !MarkdownInlineScanner.isPunctuation(codePoint)
    }
}
