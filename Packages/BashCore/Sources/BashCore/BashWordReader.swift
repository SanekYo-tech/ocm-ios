import Foundation

// Reading words: quoting, escapes, tilde prefixes, assignment prefixes and every form
// of `$` expansion. One loop serves words, the words inside `${…}` and the inside of
// double quotes; the mode says where it is.

struct BashWordMode {
    var inDoubleQuotes = false
    /// Inside `${…}`: an unquoted `}` ends the word.
    var stopsAtBrace = false
    /// The pattern of `${p/pattern/word}`: an unquoted `/` ends it.
    var stopsAtSlash = false
    /// The right operand of `=~` in `[[ … ]]`: parentheses are word characters, balanced.
    var regexParens = false
    /// Inside an extended pattern `@(…)`: only the parenthesis that closes the pattern ends
    /// the word; blanks, newlines and operators are text.
    var inExtendedPattern = false
    /// Where an unterminated double-quoted string began, for its error message.
    var openPosition: BashSourcePosition?

    /// Outside quotes, braces and extended patterns, where `| & ; ( ) < >` and blanks end the word.
    var isTopLevel: Bool { !inDoubleQuotes && !stopsAtBrace && !inExtendedPattern }
}

struct BashPartsResult {
    var parts: [BashWordPart]
    var isQuoted = false
    var assignment: BashLexedAssignment?
    var compoundParenPosition: BashSourcePosition?
    var compoundAssignmentUnterminated = false
}

extension BashLexer {
    func readWord() throws -> BashLexedWord {
        let start = index
        let position = self.position
        let result = try readParts(mode: BashWordMode())
        return BashLexedWord(parts: result.parts, position: position, startIndex: start, isQuoted: result.isQuoted,
                             assignment: result.assignment, compoundParenPosition: result.compoundParenPosition,
                             compoundAssignmentUnterminated: result.compoundAssignmentUnterminated)
    }

    /// The parts of a word, up to the blank, newline or operator that ends it (or the
    /// closing `"` or `}`, which are consumed).
    func readParts(mode: BashWordMode) throws -> BashPartsResult {
        var literal = String.UnicodeScalarView()
        var parts: [BashWordPart] = []
        var isQuoted = false
        var assignment: BashLexedAssignment?
        var compoundParenPosition: BashSourcePosition?
        var compoundAssignmentUnterminated = false
        var valueStart = 0
        var equalsSeen = 0
        /// The last scalar added to the literal run unquoted, when it was: `=` and `:`
        /// are what makes a following `~` a tilde prefix in an assignment.
        var previousScalar: Unicode.Scalar?
        var regexDepth = 0
        var extendedDepth = 0
        var closedDoubleQuote = false

        func flush() {
            if !literal.isEmpty {
                parts.append(.literal(String(literal)))
                literal.removeAll(keepingCapacity: true)
            }
        }

        wordLoop: while let c = current {
            if mode.inDoubleQuotes {
                if c == "\"" {
                    consume()
                    closedDoubleQuote = true
                    break wordLoop
                }
            } else if mode.stopsAtBrace && c == "}" {
                break wordLoop
            } else if mode.stopsAtSlash && c == "/" {
                break wordLoop
            }
            if mode.regexParens && c == "(" {
                regexDepth += 1
                literal.append(c)
                consume()
                previousScalar = c
                continue
            }
            if mode.regexParens && c == ")" {
                if regexDepth > 0 {
                    regexDepth -= 1
                    literal.append(c)
                    consume()
                    previousScalar = c
                    continue
                }
                break wordLoop
            }
            // In the pattern of `=~`, `|` is a word character, and inside parentheses so is
            // everything but quotes, `$` and backslashes: `[[ x =~ a|b ]]`, `(a b)`, `(a;b)`.
            if mode.regexParens, c == "|" || (regexDepth > 0 && (c == ";" || c == "&" || c == "<" || c == ">" || c.isShellBlank)) {
                literal.append(c)
                consume()
                previousScalar = c
                continue
            }

            // Inside an extended pattern a parenthesis is text unless it closes the pattern.
            if mode.inExtendedPattern {
                if c == ")" {
                    if extendedDepth == 0 { break wordLoop }
                    extendedDepth -= 1
                    literal.append(c)
                    consume()
                    previousScalar = c
                    continue
                }
                if c == "(" {
                    extendedDepth += 1
                    literal.append(c)
                    consume()
                    previousScalar = c
                    continue
                }
            }
            // `*(…)`, `?(…)`, `+(…)`, `@(…)` and `!(…)` with the `extglob` option are one
            // word, up to the parenthesis that closes the pattern, whatever else would end
            // a word (the manual, Pattern Matching): `@(a b)`, `@(a|b)`. Quotes, escapes
            // and substitutions inside are read as anywhere else, so `@(a\)(b)` has an
            // escaped parenthesis and `@(a<(b)` a process substitution. `!(` counts
            // anywhere in the word, and is then not the reserved word. Inside `[[ … ]]`
            // bash recognises the operators always, but only' in operand position:
            // `[[ !(a == b) ]]` is the negation of a group even with the option on, and a
            // term-start `!(` cannot be told from an operand `!(` here; the interpreter
            // reparses with `extendedGlobbing: true` when `[[ ]]` needs it.
            if extendedGlobbing, c == "(", !mode.inDoubleQuotes, !mode.regexParens,
               let previous = previousScalar, previous.isExtendedPatternOperator {
                let openPosition = position
                consume()
                let inner = try readParts(mode: BashWordMode(inExtendedPattern: true, openPosition: openPosition))
                guard current == ")" else { throw BashSyntaxError("unexpected EOF while looking for matching `)'", at: openPosition) }
                consume()
                if inner.parts.isEmpty {
                    literal.append(contentsOf: "()".unicodeScalars)
                } else if inner.parts.count == 1, case .literal(let text) = inner.parts[0] {
                    literal.append("(")
                    literal.append(contentsOf: text.unicodeScalars)
                    literal.append(")")
                } else {
                    flush()
                    parts.append(.literal("("))
                    parts.append(contentsOf: inner.parts)
                    parts.append(.literal(")"))
                }
                previousScalar = ")"
                continue
            }

            switch c {
            case "\\":
                isQuoted = true
                if next == "\n" {
                    // "If a \newline pair appears, and the backslash itself is not quoted,
                    // the \newline is treated as a line continuation (that is, it is removed)."
                    consume()
                    consume()
                    continue
                }
                guard let escaped = next else {
                    consume()
                    literal.append("\\")
                    break
                }
                consume()
                consume()
                // The backslash goes when it quotes `$`, a backquote, a quote or a
                // newline; before any other character it stays, so that the expander
                // knows the character is quoted (and resolves `\\` itself). Inside double
                // quotes only `$`, a backquote, `"`, `\` and newline are special:
                // `"a\\b"` is `a\b` and `"a\'b"` keeps its backslash.
                let removedInsideQuotes = escaped == "$" || escaped == "`" || escaped == "\"" || escaped == "\\"
                let removedOutsideQuotes = escaped == "$" || escaped == "`" || escaped == "\"" || escaped == "'"
                if mode.inDoubleQuotes ? removedInsideQuotes : removedOutsideQuotes {
                    literal.append(escaped)
                } else {
                    literal.append("\\")
                    literal.append(escaped)
                }
                previousScalar = nil

            case "'" where !mode.inDoubleQuotes:
                isQuoted = true
                flush()
                parts.append(.singleQuoted(try readSingleQuoted()))
                previousScalar = nil

            case "\"" where !mode.inDoubleQuotes:
                isQuoted = true
                flush()
                let openPosition = position
                consume()
                let inner = try readParts(mode: BashWordMode(inDoubleQuotes: true, openPosition: openPosition))
                parts.append(.doubleQuoted(inner.parts))
                previousScalar = nil

            case "$":
                // `readDollarPart` has consumed the `$` either way.
                if let part = try readDollarPart(inDoubleQuotes: mode.inDoubleQuotes) {
                    flush()
                    parts.append(part)
                    previousScalar = nil
                } else {
                    literal.append("$")
                    previousScalar = "$"
                }

            case "`":
                isQuoted = true
                flush()
                parts.append(.backtickSubstitution(try readBackticks()))
                previousScalar = nil

            case "~" where !mode.inDoubleQuotes && isTildePosition(parts: parts, literal: literal, assignment: assignment,
                                                                     previousScalar: previousScalar, equalsSeen: equalsSeen):
                // "If a word begins with an unquoted tilde character, all of the characters
                // up to the first unquoted slash … are considered a tilde-prefix. If none of
                // the characters in the tilde-prefix are quoted, the characters in the
                // tilde-prefix following the tilde are treated as a possible login name."
                // Bash also looks for tilde-prefixes right after the first `=` of an
                // assignment-like word and after each `:` in it.
                consume()
                var user: [Unicode.Scalar] = []
                var cleanEnd = current == nil
                while let u = current {
                    if u == "/" || (u == ":" && assignment != nil) || u.isShellMetacharacter || (u == "}" && mode.stopsAtBrace) {
                        cleanEnd = true
                        break
                    }
                    if u == "$" || u == "`" || u == "'" || u == "\"" || u == "\\" { break }
                    user.append(u)
                    consume()
                }
                if current == nil { cleanEnd = true }
                if cleanEnd {
                    flush()
                    parts.append(.tilde(String(String.UnicodeScalarView(user))))
                    previousScalar = nil
                } else {
                    // Quoted characters in the prefix: bash leaves the tilde alone.
                    literal.append("~")
                    literal.append(contentsOf: user)
                    previousScalar = user.last
                }

            case "=" where mode.isTopLevel:
                if assignment == nil, parts.isEmpty, !isQuoted, BashText.isAssignmentName(String(literal)) {
                    // "A word consisting solely of letters, numbers, and underscores, and
                    // beginning with a letter or underscore" (or with a subscript), then
                    // `=` or `+=`: an assignment.
                    let prefix = String(literal)
                    let append = prefix.hasSuffix("+")
                    let name = append ? String(prefix.dropLast()) : prefix
                    literal.append("=")
                    consume()
                    flush()
                    valueStart = parts.count
                    assignment = BashLexedAssignment(name: name, append: append, valueParts: [], compoundWords: nil)
                    equalsSeen = 1
                    previousScalar = "="
                    if current == "(" {
                        compoundParenPosition = position
                        consume()
                        let compound = try readCompoundAssignmentWords()
                        assignment?.compoundWords = compound.words
                        compoundAssignmentUnterminated = !compound.terminated
                        previousScalar = nil
                    }
                } else {
                    literal.append("=")
                    consume()
                    equalsSeen += 1
                    previousScalar = "="
                }

            case "<", ">":
                if !mode.inDoubleQuotes && next == "(" {
                    // A process substitution, wherever it is in the word.
                    flush()
                    parts.append(try readProcessSubstitution(output: c == ">"))
                    previousScalar = nil
                    continue
                }
                if mode.isTopLevel { break wordLoop }
                literal.append(c)
                consume()
                previousScalar = c

            case " ", "\t", "\n", "|", "&", ";", "(", ")":
                if mode.isTopLevel { break wordLoop }
                literal.append(c)
                consume()
                previousScalar = c

            default:
                literal.append(c)
                consume()
                previousScalar = c
            }
        }

        if regexDepth > 0 {
            throw BashSyntaxError("unexpected EOF while looking for matching `)'", at: position)
        }
        if mode.inDoubleQuotes && !closedDoubleQuote {
            throw BashSyntaxError("unexpected EOF while looking for matching `\"'", at: mode.openPosition ?? position)
        }
        flush()

        if mode.isTopLevel { try readHeredocsPendingInWord(&parts) }

        var result = BashPartsResult(parts: parts, isQuoted: isQuoted)
        result.compoundParenPosition = compoundParenPosition
        result.compoundAssignmentUnterminated = compoundAssignmentUnterminated
        if var found = assignment, valueStart <= parts.count {
            let valueParts = Array(parts[valueStart...])
            found.valueParts = valueParts
            result.assignment = found
            // In the whole word the prefix and a following literal are one run of text.
            if valueParts.count > 0, case .literal(let value) = valueParts[0], case .literal(let prefix) = parts[0] {
                var merged = parts
                merged[0] = .literal(prefix + value)
                merged.remove(at: 1)
                result.parts = merged
            }
        }
        return result
    }

    private func isTildePosition(parts: [BashWordPart], literal: String.UnicodeScalarView, assignment: BashLexedAssignment?,
                                 previousScalar: Unicode.Scalar?, equalsSeen: Int) -> Bool {
        if parts.isEmpty && literal.isEmpty { return true }
        guard assignment != nil else { return false }
        if previousScalar == ":" { return true }
        return previousScalar == "=" && equalsSeen == 1
    }

    // MARK: Quoted strings

    func readSingleQuoted() throws -> String {
        let openPosition = position
        consume()
        let start = index
        while let c = current {
            consume()
            if c == "'" { return text(from: start, to: index - 1) }
        }
        throw BashSyntaxError("unexpected EOF while looking for matching `''", at: openPosition)
    }

    func readBackticks() throws -> String {
        let openPosition = position
        consume()
        let start = index
        while let c = current {
            if c == "\\" {
                consume()
                if current != nil { consume() }
                continue
            }
            consume()
            if c == "`" { return text(from: start, to: index - 1) }
        }
        throw BashSyntaxError("unexpected EOF while looking for matching ``'", at: openPosition)
    }

    func readANSICQuoted(openPosition: BashSourcePosition) throws -> String {
        consume()
        let start = index
        while let c = current {
            if c == "\\" {
                consume()
                if current != nil { consume() }
                continue
            }
            consume()
            if c == "'" { return text(from: start, to: index - 1) }
        }
        throw BashSyntaxError("unexpected EOF while looking for matching `''", at: openPosition)
    }

    // MARK: `$`

    /// What follows `$`, or nil when the `$` is an ordinary character.
    func readDollarPart(inDoubleQuotes: Bool) throws -> BashWordPart? {
        let dollarPosition = position
        consume()
        guard let c = current else { return nil }
        if c.isNameStarter {
            let start = index
            while let n = current, n.isNameCharacter { consume() }
            return .parameter(BashParameter(name: text(from: start, to: index)))
        }
        if c.isASCIIDigit {
            consume()
            return .parameter(BashParameter(name: String(c)))
        }
        if c.isSpecialParameterCharacter {
            consume()
            return .parameter(BashParameter(name: String(c)))
        }
        switch c {
        case "{":
            return .parameter(try readParameterExpansion(inDoubleQuotes: inDoubleQuotes))
        case "(":
            consume()
            if current == "(" {
                let scan = try scanArithmetic(contentStart: index + 1, openPosition: dollarPosition)
                if let end = scan.end, scan.closed {
                    let rawSource = text(from: index + 1, to: end.index - 2)
                    BashArithmeticSourceStore.record(rawSource)
                    let source = BashText.trimmed(rawSource)
                    advance(to: end.index)
                    return .arithmetic(source)
                }
                // `echo $(( a)b `: the end of the input is the missing `)`, as when the text
                // was arithmetic.
                if scan.end == nil { throw scan.unterminatedError(at: dollarPosition) }
            }
            return .commandSubstitution(try readNestedProgram(openPosition: dollarPosition, bodyStart: index))
        case "[":
            return .arithmetic(try readBracketedArithmetic(openPosition: dollarPosition))
        case "'" where !inDoubleQuotes:
            let raw = try readANSICQuoted(openPosition: dollarPosition)
            return .ansiCQuoted(BashANSIEscapes.decode(raw))
        case "\"" where !inDoubleQuotes:
            consume()
            let inner = try readParts(mode: BashWordMode(inDoubleQuotes: true, openPosition: dollarPosition))
            return .doubleQuoted(inner.parts)
        default:
            return nil
        }
    }

    /// `<( list )` or `>( list )`: parsed in place with the same parser, up to the `)`.
    func readProcessSubstitution(output: Bool) throws -> BashWordPart {
        let openPosition = position
        consume()
        consume()
        let program = try readNestedProgram(openPosition: openPosition, bodyStart: index)
        return .processSubstitution(program, output: output)
    }

    /// Parses `$( … )` or `<( … )` in place: the program is read with the same parser
    /// until the `)` that closes it. The nested parse has its own here-documents: one
    /// whose body was read goes with its redirection; one still pending when the `)`
    /// comes is handed to the outer lexer, which reads the body after the outer line and
    /// patches it into the program. When the nested parse read a here-document body
    /// beyond its own `)`, the outer lexer continues after that body once the tokens it
    /// left behind are consumed.
    func readNestedProgram(openPosition: BashSourcePosition, bodyStart: Int) throws -> BashProgram {
        let saved = saveState()
        index = bodyStart
        pendingHeredocs = []
        queued = []
        queuedStart = 0
        splicedTokens = 0
        resume = nil
        isReadingAhead = false
        openParens = 1
        let program: BashProgram
        let closeToken: BashToken
        do {
            let parser = try BashTokenParser(lexer: self)
            (program, closeToken) = try parser.parseNestedBody()
        } catch {
            restoreState(saved)
            // Inside a substitution the end of the input is the missing `)`, whatever was
            // being read (`echo <((`).
            if let error = error as? BashSyntaxError, error.message == "syntax error: unexpected end of file" {
                throw BashSyntaxError("unexpected EOF while looking for matching `)'", at: openPosition)
            }
            throw error
        }
        let nestedPendings = pendingHeredocs
        let leftovers = queuedStart < queued.count ? Array(queued[queuedStart...]) : []
        let nestedEnd = BashLexerState(index: index, line: line, column: column)
        restoreState(saved)
        pendingHeredocs.append(contentsOf: nestedPendings)
        // The word goes on right after the `)`; what the nested lexer read beyond it
        // stays queued (tokens the word re-reads are dropped as stale by `nextToken`).
        index = closeToken.endIndex
        line = closeToken.position.line
        column = closeToken.position.column + 1
        if saved.isReadingAhead {
            // The outer lexer is running ahead to the end of a here-document's line and
            // already queued the tokens before this word; keep them in front of whatever
            // the nested parse read beyond its `)`.
            queued.append(contentsOf: leftovers)
            queuedStart = saved.queuedStart
            splicedTokens = saved.splicedTokens + leftovers.count
        } else {
            queued = leftovers
            queuedStart = 0
            splicedTokens = leftovers.count
        }
        resume = nestedEnd.index > closeToken.endIndex ? nestedEnd : nil
        return program
    }

    // MARK: Compound assignments

    /// The words of `name=( word … )`. Only words are allowed: an operator is a syntax
    /// error, as in bash (`a=(a|b)`). `terminated` is false when the input ends first;
    /// whether that is an error depends on where the word is (`echo a=(x` fails at the
    /// parenthesis, `a=(x` at the end of the input).
    func readCompoundAssignmentWords() throws -> (words: [BashWord], terminated: Bool) {
        var words: [BashWord] = []
        while true {
            while let c = current {
                if c.isShellBlank || c == "\n" {
                    consume()
                } else if c == "\\", next == "\n" {
                    consume()
                    consume()
                } else if c == "#" {
                    while let n = current, n != "\n" { consume() }
                } else {
                    break
                }
            }
            guard let c = current else { return (words, false) }
            if c == ")" {
                consume()
                return (words, true)
            }
            if c.isShellMetacharacter && !((c == "<" || c == ">") && next == "(") {
                throw unexpectedToken(try lexToken())
            }
            words.append(try readWord().word)
        }
    }
}
