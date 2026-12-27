import Foundation

// Arithmetic text is kept as source: `$(( expression ))`, `(( expression ))`, the
// obsolete `$[ expression ]`, and the offset and length of `${p:offset:length}`. The
// readers below copy the text as written and skip whole whatever could hide the closing
// delimiter: quoted strings, backslash escapes, backquotes, `$(…)`, `${…}`, `$((…))`.

/// What `scanArithmetic` found after `((`.
struct BashArithmeticScan {
    /// Just after the `((`.
    var contentStart: BashLexerState
    /// Just after `))` when `closed`; after the unmatched parenthesis otherwise; nil when
    /// the input ends first.
    var end: BashLexerState?
    var closed = false
    /// Whether anything came before the parenthesis that closes the inner one.
    var content = false

    var complete: Bool { closed }

    /// Bash's error for an input that ends inside the arithmetic text.
    func unterminatedError(at openPosition: BashSourcePosition) -> BashSyntaxError {
        BashSyntaxError("unexpected EOF while looking for matching `)'", at: openPosition)
    }

    /// Bash's error for the parenthesis that closed the inner one with no second one
    /// after it (`for (( ; ; ) )`, `(( 1 )` at the end of a line).
    func unmatchedParenthesisError() -> BashSyntaxError {
        guard let end = end else {
            return BashSyntaxError("syntax error near `)'", at: BashSourcePosition(line: contentStart.line, column: contentStart.column))
        }
        return BashSyntaxError("syntax error near `)'", at: BashSourcePosition(line: end.line, column: end.column - 1))
    }
}

extension BashLexer {
    /// Whether `((` at `contentStart` (just after the two parentheses) is arithmetic:
    /// it is when the parenthesis that closes the inner one is followed at once by
    /// another. Otherwise the text is `( ( … ) … )`: for `$((` a command substitution
    /// whose first command is a subshell, for `((` a subshell in a subshell. Bash 5.2:
    /// `echo $(( (1) ))` is 1, `echo $((1+1) )` runs the command `1+1`, `(( 1 ); echo; )`
    /// is a subshell. `$(())` is an empty arithmetic expansion, `(())` is not arithmetic
    /// (`allowEmpty` false). The end of the input is reported by a nil `end`.
    func scanArithmetic(contentStart: Int, openPosition: BashSourcePosition, allowEmpty: Bool = true) throws -> BashArithmeticScan {
        let saved = saveState()
        defer { restoreState(saved) }
        advance(to: contentStart)
        var scan = BashArithmeticScan(contentStart: state, end: nil)
        var depth = 0
        while let c = current {
            if c == "(" {
                depth += 1
                scan.content = true
                consume()
                continue
            }
            if c == ")" {
                if depth == 0 {
                    consume()
                    if current == ")", scan.content || allowEmpty {
                        consume()
                        scan.closed = true
                    }
                    scan.end = state
                    return scan
                }
                depth -= 1
                consume()
                continue
            }
            scan.content = true
            if try skipEmbeddedConstruct() { continue }
            consume()
        }
        return scan
    }

    /// The position just after the `))` that closes the arithmetic text at `contentStart`,
    /// or nil when the text is not arithmetic (see `scanArithmetic`).
    func scanArithmeticEnd(contentStart: Int, openPosition: BashSourcePosition) throws -> BashLexerState? {
        let scan = try scanArithmetic(contentStart: contentStart, openPosition: openPosition)
        return scan.complete ? scan.end : nil
    }

    /// `$[ expression ]`: the old form of arithmetic expansion, still accepted. The
    /// lexer is at the `[`.
    func readBracketedArithmetic(openPosition: BashSourcePosition) throws -> String {
        consume()
        let start = index
        var depth = 0
        while let c = current {
            if c == "[" {
                depth += 1
                consume()
                continue
            }
            if c == "]" {
                if depth == 0 {
                    consume()
                    let rawBracket = text(from: start, to: index - 1)
            BashArithmeticSourceStore.record(rawBracket)
            return BashText.trimmed(rawBracket)
                }
                depth -= 1
                consume()
                continue
            }
            if try skipEmbeddedConstruct() { continue }
            consume()
        }
        throw BashSyntaxError("unexpected EOF while looking for matching `]'", at: openPosition)
    }

    /// Source text up to one of the stop characters, outside parentheses and quoted
    /// strings: the offset or the length of a substring expansion.
    func readRawArithmeticText(stops: String, openPosition: BashSourcePosition) throws -> String {
        let start = index
        var depth = 0
        while let c = current {
            if depth == 0, stops.unicodeScalars.contains(c) { break }
            if c == "(" {
                depth += 1
                consume()
                continue
            }
            if c == ")" {
                if depth > 0 { depth -= 1 }
                consume()
                continue
            }
            if try skipEmbeddedConstruct() { continue }
            consume()
        }
        if current == nil { throw BashSyntaxError("unexpected EOF while looking for matching `}'", at: openPosition) }
        let rawRaw = text(from: start, to: index)
        BashArithmeticSourceStore.record(rawRaw)
        return BashText.trimmed(rawRaw)
    }

    /// The subscript of `${name[…]}`, up to the `]` that matches the opening bracket.
    /// Brackets nest and quotes are respected; the text is kept as written. `start` is the
    /// index of the `$` of the expansion, for bash's message.
    func readSubscript(openPosition: BashSourcePosition, start: Int) throws -> String {
        let from = index
        var depth = 0
        while let c = current {
            if c == "[" {
                depth += 1
                consume()
                continue
            }
            if c == "]" {
                if depth == 0 {
                    consume()
                    return text(from: from, to: index - 1)
                }
                depth -= 1
                consume()
                continue
            }
            if c == "}" { throw bashBadSubstitution(start, openPosition) }
            if try skipEmbeddedConstruct() { continue }
            consume()
        }
        throw BashSyntaxError("unexpected EOF while looking for matching `}'", at: openPosition)
    }

    /// Skips a backslash escape, a quoted string, a backquote substitution or a `$…`
    /// construct at the current position. Returns false when there is nothing of the kind.
    func skipEmbeddedConstruct() throws -> Bool {
        guard let c = current else { return false }
        switch c {
        case "\\":
            consume()
            if current != nil { consume() }
            return true
        case "'":
            _ = try readSingleQuoted()
            return true
        case "\"":
            let openPosition = position
            consume()
            _ = try readParts(mode: BashWordMode(inDoubleQuotes: true, openPosition: openPosition))
            return true
        case "`":
            _ = try readBackticks()
            return true
        case "$":
            if next == "{" {
                consume()
                _ = try readParameterExpansion(inDoubleQuotes: false)
                return true
            }
            if next == "[" {
                consume()
                _ = try readBracketedArithmetic(openPosition: position)
                return true
            }
            if next == "(" {
                if scalar(at: index + 2) == "(" {
                    let scan = try scanArithmetic(contentStart: index + 3, openPosition: position)
                    if let end = scan.end, scan.closed {
                        advance(to: end.index)
                        return true
                    }
                }
                _ = try readNestedProgram(openPosition: position, bodyStart: index + 2)
                // The text around keeps the substitution as written: what the nested
                // parse left for the token stream is not wanted here.
                queued = []
                queuedStart = 0
                splicedTokens = 0
                resume = nil
                return true
            }
            consume()
            return true
        default:
            return false
        }
    }
}
