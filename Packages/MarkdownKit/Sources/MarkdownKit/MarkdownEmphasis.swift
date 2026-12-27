/// Emphasis, strong emphasis and strikethrough: delimiter runs, their stack, and the
/// pass that pairs closers with openers once the text has been read.
extension MarkdownInlineParser {
    private struct DelimiterRun {
        let count: Int
        let leftFlanking: Bool
        let rightFlanking: Bool
        let punctuationBefore: Bool
        let punctuationAfter: Bool
    }

    /// At `*` or `_`: the run becomes a text node, and a delimiter on the stack when
    /// it can open or close emphasis.
    func handleDelim(_ character: UInt8) {
        let run = scanDelimiters(character, maximum: Int.max)
        let node = text(Array(repeating: character, count: run.count))
        append(node)
        var canOpen = run.leftFlanking
        var canClose = run.rightFlanking
        if character == 0x5F {
            // an underscore works inside a word only when punctuation is on its other side
            canOpen = run.leftFlanking && (!run.rightFlanking || run.punctuationBefore)
            canClose = run.rightFlanking && (!run.leftFlanking || run.punctuationAfter)
        }
        if canOpen || canClose {
            pushDelimiter(character, canOpen: canOpen, canClose: canClose, node: node)
        }
    }

    /// At `~`: GFM strikethrough. One or two tildes, flanking like the asterisk —
    /// inside a word too — become a delimiter; three or more stay text, and cmark-gfm
    /// reads a run of at most a hundred tildes as one.
    func handleTilde() {
        let run = scanDelimiters(0x7E, maximum: 100)
        let node = text(Array(repeating: 0x7E, count: run.count))
        append(node)
        if (run.leftFlanking || run.rightFlanking) && (run.count == 1 || run.count == 2) {
            pushDelimiter(0x7E, canOpen: run.leftFlanking, canClose: run.rightFlanking, node: node)
        }
    }

    /// Reads the run of `character` at the position and measures how it flanks: a run
    /// is left-flanking when it is not followed by whitespace and either not preceded
    /// by punctuation or preceded by whitespace or punctuation; right-flanking the
    /// other way round. The start and the end of the text count as whitespace.
    private func scanDelimiters(_ character: UInt8, maximum: Int) -> DelimiterRun {
        let before = position == 0 ? 10 : MarkdownInlineScanner.codePoint(before: position, in: input) ?? 10
        let start = position
        while position < end, input[position] == character, position - start < maximum { position += 1 }
        let count = position - start
        let after = MarkdownInlineScanner.codePoint(input, at: position, end: end) ?? 10
        let spaceBefore = MarkdownInlineScanner.isSpace(before)
        let spaceAfter = MarkdownInlineScanner.isSpace(after)
        let punctuationBefore = MarkdownInlineScanner.isPunctuation(before)
        let punctuationAfter = MarkdownInlineScanner.isPunctuation(after)
        return DelimiterRun(
            count: count,
            leftFlanking: count > 0 && !spaceAfter && (!punctuationAfter || spaceBefore || punctuationBefore),
            rightFlanking: count > 0 && !spaceBefore && (!punctuationBefore || spaceAfter || punctuationAfter),
            punctuationBefore: punctuationBefore,
            punctuationAfter: punctuationAfter)
    }

    private func pushDelimiter(_ character: UInt8, canOpen: Bool, canClose: Bool, node: MarkdownInlineNode) {
        let delimiter = MarkdownDelimiter(character: character, canOpen: canOpen, canClose: canClose,
                                          position: position, node: node)
        delimiter.previous = lastDelimiter
        lastDelimiter?.next = delimiter
        lastDelimiter = delimiter
    }

    private func removeDelimiter(_ delimiter: MarkdownDelimiter) {
        if let next = delimiter.next {
            next.previous = delimiter.previous
        } else {
            lastDelimiter = delimiter.previous
        }
        delimiter.previous?.next = delimiter.next
    }

    /// Pairs the closers above `stackBottom` with openers, first closer first, and
    /// removes every delimiter above it afterwards. `stackBottom` is the position of a
    /// `[` while the text of a link is processed, and 0 for the whole container.
    func processEmphasis(stackBottom: Int) {
        // For each kind of closer, where the search for an opener stops for good once
        // it has failed: one slot per delimiter character, length modulo 3, and
        // whether the closer could open as well. Tildes keep cmark-gfm's three slots.
        var openersBottom = [Int](repeating: stackBottom, count: 15)
        var tildeOpenersBottom = [Int](repeating: stackBottom, count: 3)

        // move back to the first relevant delimiter
        var closer: MarkdownDelimiter? = nil
        var candidate = lastDelimiter
        while let current = candidate, current.position >= stackBottom {
            closer = current
            candidate = current.previous
        }

        // now move forward, looking for closers, and handling each
        while let current = closer {
            guard current.canClose else {
                closer = current.next
                continue
            }
            let slot: Int
            let bottom: Int
            switch current.character {
            case 0x5F: slot = 2 + (current.canOpen ? 3 : 0) + current.length % 3
            case 0x2A: slot = 8 + (current.canOpen ? 3 : 0) + current.length % 3
            default: slot = -1
            }
            bottom = slot < 0 ? tildeOpenersBottom[current.length % 3] : openersBottom[slot]

            // look back for the first matching opener above the bottom
            var opener = current.previous
            var openerFound = false
            while let candidate = opener, candidate.position >= bottom {
                if candidate.canOpen, candidate.character == current.character,
                   // the "rule of 3": when both runs could open and close, they match
                   // only if their lengths together are not a multiple of three
                   !(current.canOpen || candidate.canClose) || current.length % 3 == 0
                    || (candidate.length + current.length) % 3 != 0 {
                    opener = candidate
                    openerFound = true
                    break
                }
                opener = candidate.previous
            }

            let oldCloser = current
            let next: MarkdownDelimiter?
            if openerFound, let matched = opener {
                next = matched.character == 0x7E ? insertStrikethrough(matched, current) : insertEmphasis(matched, current)
            } else {
                next = current.next
            }
            if !openerFound {
                // no opener for a closer of this kind from here on
                if slot < 0 {
                    tildeOpenersBottom[oldCloser.length % 3] = oldCloser.position
                } else {
                    openersBottom[slot] = oldCloser.position
                }
                // a closer that cannot open is done; it can never match anything
                if !oldCloser.canOpen { removeDelimiter(oldCloser) }
            }
            closer = next
        }
        // every delimiter above the bottom is gone
        while let delimiter = lastDelimiter, delimiter.position >= stackBottom {
            removeDelimiter(delimiter)
        }
    }

    /// Pairs `opener` and `closer`: the nodes between them become the children of a
    /// new emphasis or strong emphasis node, a delimiter is taken off both runs, and
    /// the delimiters between them are removed. Returns the next closer: the closer
    /// itself when it has delimiters left, otherwise the one after it.
    private func insertEmphasis(_ opener: MarkdownDelimiter, _ closer: MarkdownDelimiter) -> MarkdownDelimiter? {
        let openerText = opener.node
        let closerText = closer.node
        // two delimiters on both sides make strong emphasis, otherwise emphasis
        let used = closer.length >= 2 && opener.length >= 2 ? 2 : 1
        openerText.literal.removeLast(used)
        closerText.literal.removeLast(used)

        // the delimiters between opener and closer are gone
        var between = closer.previous
        while let delimiter = between, delimiter !== opener {
            between = delimiter.previous
            removeDelimiter(delimiter)
        }

        // the new node goes between the opener and the closer and takes their nodes
        let emphasis = MarkdownInlineNode(kind: used == 1 ? .emphasis : .strong)
        var node = openerText.next
        if let first = node, first !== closerText {
            emphasis.firstChild = first
            first.previous = nil
            while let current = node, current !== closerText {
                node = current.next
                current.parent = emphasis
                if node === closerText {
                    emphasis.lastChild = current
                    current.next = nil
                }
            }
        }
        emphasis.previous = openerText
        emphasis.next = closerText
        openerText.next = emphasis
        closerText.previous = emphasis
        emphasis.parent = openerText.parent

        // a run that is used up disappears with its node and its delimiter
        if openerText.literal.isEmpty {
            openerText.unlink()
            removeDelimiter(opener)
        }
        if closerText.literal.isEmpty {
            closerText.unlink()
            let next = closer.next
            removeDelimiter(closer)
            return next
        }
        return closer
    }

    /// Pairs two tilde runs: runs of the same length make the opener's node a
    /// strikethrough with the nodes between them as its children, and the closer's node
    /// goes; runs of different lengths change nothing. Either way the delimiters from
    /// the closer down to the opener are removed, as in cmark-gfm.
    private func insertStrikethrough(_ opener: MarkdownDelimiter, _ closer: MarkdownDelimiter) -> MarkdownDelimiter? {
        let next = closer.next
        let node = opener.node
        if opener.length == closer.length {
            node.kind = .strikethrough
            node.literal = []
            var child = node.next
            while let current = child, current !== closer.node {
                child = current.next
                node.append(current)
            }
            closer.node.unlink()
        }
        var delimiter: MarkdownDelimiter? = closer
        while let current = delimiter, current !== opener {
            delimiter = current.previous
            removeDelimiter(current)
        }
        removeDelimiter(opener)
        return next
    }
}
