import Foundation

// `${ … }`: the forms of shell parameter expansion. The manual: "When braces are used,
// the matching ending brace is the first `}` not escaped by a backslash or within a
// quoted string, and not within an embedded arithmetic expansion, command substitution,
// or parameter expansion."
//
// Bash checks little of this while parsing: it is while expanding that it reports
// `bad substitution`, naming the expansion (`${1a}: bad substitution`). The parser reports
// those forms here with bash's wording, and a few forms that bash 5.2 silently expands to
// nothing (`${x~}`, `${x@}`, an unknown `${x@X}`) as a plain `bad substitution`.

extension BashLexer {
    /// Reads `${…}` from its `{`. `inDoubleQuotes` decides whether an `@` or `*`
    /// subscript is a quoted one (`"${a[@]}"`).
    func readParameterExpansion(inDoubleQuotes: Bool) throws -> BashParameter {
        let openPosition = position
        // The `$` before the brace: the expansion starts there.
        let start = index - 1
        consume()
        var length = false
        if current == "#" {
            // `${#}` is the special parameter `#`; `${#p}` is the length of p.
            if next == "}" {
                consume()
                consume()
                return BashParameter(name: "#")
            }
            consume()
            length = true
        }
        var indirect = false
        // "The exclamation point must immediately follow the left brace in order to
        // introduce indirection." `${!}` is the special parameter `!` (bash 5.2 prints
        // `$!` for it), not an indirection through an empty name.
        if !length && current == "!", next != "}" {
            consume()
            indirect = true
        }

        let name = try readParameterName(openPosition: openPosition, start: start)
        var subscriptText: String?
        let quoted: Bool
        if current == "[", let first = name.unicodeScalars.first, first.isNameStarter {
            consume()
            let text = try readSubscript(openPosition: openPosition, start: start)
            guard !text.isEmpty else { throw bashBadSubstitution(start, openPosition) }
            subscriptText = text
            // "indexQuoted is true only when the whole `${…}` is inside double quotes and
            // the `@`/`*` subscript itself is quoted" (`"${a[@]}"`).
            quoted = inDoubleQuotes && (text == "@" || text == "*")
        } else {
            quoted = false
        }

        if length {
            guard current == "}" else { throw bashBadSubstitution(start, openPosition) }
            consume()
            return BashParameter(name: name, index: subscriptText, indexQuoted: quoted, operation: .length)
        }
        if indirect {
            if current == "*", next == "}" {
                consume()
                consume()
                return BashParameter(name: name, operation: .names(prefix: name, expanded: false))
            }
            if current == "@", next == "}" {
                consume()
                consume()
                return BashParameter(name: name, operation: .names(prefix: name, expanded: true))
            }
            if let text = subscriptText, text == "@" || text == "*" {
                try expectClosingBrace(openPosition)
                return BashParameter(name: name, index: text, indexQuoted: quoted, operation: .keys(expanded: text == "@"))
            }
            guard let c = current else { throw unterminatedBrace(openPosition) }
            if c == "}", subscriptText == nil {
                // `${!$}` and `${!!}` are bad substitution; `${!1}`, `${!*}`, `${!#}` … are
                // an indirection through a positional or special parameter in bash 5.2.
                if name == "$" || name == "!" { throw bashBadSubstitution(start, openPosition) }
                consume()
                return BashParameter(name: name, operation: .indirect)
            }
            if c == "}" || ":-=?+/#%^,@".unicodeScalars.contains(c) {
                // `${!x[0]}`, `${!x:-y}`: only the keys of an array and a plain name can be
                // indirect; bash names the parameter it cannot expand.
                throw BashSyntaxError("\(name)\(subscriptText.map { "[\($0)]" } ?? ""): invalid indirect expansion", at: openPosition)
            }
            // `${!a b}`, `${!a[0]b}`: anything else is bad substitution, as bash reports it.
            throw bashBadSubstitution(start, openPosition)
        }
        if current == "}" {
            consume()
            return BashParameter(name: name, index: subscriptText, indexQuoted: quoted)
        }
        guard let operatorScalar = current else { throw unterminatedBrace(openPosition) }

        switch operatorScalar {
        case ":":
            consume()
            if let c = current, c == "-" || c == "=" || c == "?" || c == "+" {
                consume()
                let word = try readBracedWord(openPosition: openPosition)
                try expectClosingBrace(openPosition)
                return BashParameter(name: name, index: subscriptText, indexQuoted: quoted, operation: wordOperation(c, word, colon: true))
            }
            // "Note that a negative offset must be separated from the colon by at least
            // one space to avoid being confused with the `:-' expansion."
            let offset = try readRawArithmeticText(stops: ":}", openPosition: openPosition)
            var lengthText: String?
            var hasLength = false
            if current == ":" {
                consume()
                hasLength = true
                lengthText = try readRawArithmeticText(stops: "}", openPosition: openPosition)
            }
            try expectClosingBrace(openPosition)
            // The offset may be left out only when a length follows (`${x::2}`); `${x:}`
            // is bad substitution.
            guard !offset.isEmpty || hasLength else { throw bashBadSubstitution(start, openPosition) }
            return BashParameter(name: name, index: subscriptText, indexQuoted: quoted,
                                 operation: .substring(offset: offset, length: lengthText))

        case "-", "=", "?", "+":
            consume()
            let word = try readBracedWord(openPosition: openPosition)
            try expectClosingBrace(openPosition)
            return BashParameter(name: name, index: subscriptText, indexQuoted: quoted,
                                 operation: wordOperation(operatorScalar, word, colon: false))

        case "/":
            consume()
            let all = current == "/"
            if all { consume() }
            var anchorStart = false
            var anchorEnd = false
            // `/#` and `/%` anchor the pattern, after a single slash only: bash 5.2 replaces
            // the `#` characters of `#a#` with `${x//#/X}`, and `${x/##/X}` the leading one.
            if !all {
                if current == "#" {
                    anchorStart = true
                    consume()
                } else if current == "%" {
                    anchorEnd = true
                    consume()
                }
            }
            let pattern = try readBracedWord(openPosition: openPosition, pattern: true)
            var replacement = BashWord([])
            if current == "/" {
                consume()
                replacement = try readBracedWord(openPosition: openPosition)
            }
            try expectClosingBrace(openPosition)
            return BashParameter(name: name, index: subscriptText, indexQuoted: quoted,
                                 operation: .substitute(pattern: pattern, word: replacement, all: all, anchorStart: anchorStart,
                                                        anchorEnd: anchorEnd))

        case "#":
            consume()
            let longest = current == "#"
            if longest { consume() }
            let pattern = try readBracedWord(openPosition: openPosition)
            try expectClosingBrace(openPosition)
            return BashParameter(name: name, index: subscriptText, indexQuoted: quoted, operation: .removePrefix(pattern: pattern, longest: longest))

        case "%":
            consume()
            let longest = current == "%"
            if longest { consume() }
            let pattern = try readBracedWord(openPosition: openPosition)
            try expectClosingBrace(openPosition)
            return BashParameter(name: name, index: subscriptText, indexQuoted: quoted, operation: .removeSuffix(pattern: pattern, longest: longest))

        case "^", ",":
            consume()
            let all = current == operatorScalar
            if all { consume() }
            var pattern: BashWord?
            if current != "}" {
                pattern = try readBracedWord(openPosition: openPosition)
            }
            try expectClosingBrace(openPosition)
            return BashParameter(name: name, index: subscriptText, indexQuoted: quoted,
                                 operation: .changeCase(upper: operatorScalar == "^", all: all, pattern: pattern))

        case "@":
            consume()
            guard let letter = current else { throw unterminatedBrace(openPosition) }
            guard let transform = BashParameterTransform(rawValue: String(letter)) else { throw badSubstitution(openPosition) }
            consume()
            guard let c = current else { throw unterminatedBrace(openPosition) }
            guard c == "}" else { throw badSubstitution(openPosition) }
            consume()
            return BashParameter(name: name, index: subscriptText, indexQuoted: quoted, operation: .transform(transform))

        default:
            // A quote is read first, so that an unterminated one is what is reported.
            if "\"'`".unicodeScalars.contains(operatorScalar) { _ = try skipEmbeddedConstruct() }
            // Bash 5.2 reports `${x*}`, `${1[0]}` and anything but an operator after a
            // subscript; `${x~}` it expands to nothing. The brace must close either way.
            guard closingBraceIndex(from: start, openPosition: openPosition) != nil else { throw unterminatedBrace(openPosition) }
            if subscriptText != nil || operatorScalar.isSpecialParameterCharacter || operatorScalar == "[" {
                throw bashBadSubstitution(start, openPosition)
            }
            throw badSubstitution(openPosition)
        }
    }

    /// The parameter between `${` and the operation: a name, a positional parameter
    /// (digits only: `${10}`, but `${1abc}` is bad substitution) or a special parameter.
    private func readParameterName(openPosition: BashSourcePosition, start: Int) throws -> String {
        guard let c = current else { throw unterminatedBrace(openPosition) }
        if c == "\"" || c == "'" || c == "`" || c == "\\" {
            // `${x"a}`: the unterminated quote is reported before the bad name.
            _ = try skipEmbeddedConstruct()
            throw bashBadSubstitution(start, openPosition)
        }
        if c.isASCIIDigit {
            let from = index
            while let n = current, n.isASCIIDigit { consume() }
            if let n = current, n.isNameCharacter { throw bashBadSubstitution(start, openPosition) }
            return text(from: from, to: index)
        }
        if c.isSpecialParameterCharacter {
            consume()
            return String(c)
        }
        if c.isNameStarter {
            let from = index
            while let n = current, n.isNameCharacter { consume() }
            return text(from: from, to: index)
        }
        throw bashBadSubstitution(start, openPosition)
    }

    /// The word of an operation, up to the closing brace (which stays).
    private func readBracedWord(openPosition: BashSourcePosition, pattern: Bool = false) throws -> BashWord {
        let result = try readParts(mode: BashWordMode(stopsAtBrace: true, stopsAtSlash: pattern))
        if current == nil { throw unterminatedBrace(openPosition) }
        return BashWord(result.parts)
    }

    private func wordOperation(_ scalar: Unicode.Scalar, _ word: BashWord, colon: Bool) -> BashParameterOperation {
        switch scalar {
        case "-": return .useDefault(word, colon: colon)
        case "=": return .assignDefault(word, colon: colon)
        case "?": return .error(word, colon: colon)
        default: return .alternate(word, colon: colon)
        }
    }

    private func expectClosingBrace(_ openPosition: BashSourcePosition) throws {
        guard let c = current else { throw unterminatedBrace(openPosition) }
        guard c == "}" else { throw badSubstitution(openPosition) }
        consume()
    }

    /// Bash's message for an expansion it cannot make: the expansion, then `bad substitution`.
    func bashBadSubstitution(_ start: Int, _ openPosition: BashSourcePosition) -> BashSyntaxError {
        BashSyntaxError("\(expansionText(from: start, openPosition: openPosition)): bad substitution", at: openPosition)
    }

    /// The expansion as written, from its `$` to the brace that ends it.
    func expansionText(from start: Int, openPosition: BashSourcePosition) -> String {
        let saved = saveState()
        defer { restoreState(saved) }
        guard let end = closingBraceIndex(from: start, openPosition: openPosition) else {
            return text(from: start, to: scalars.count)
        }
        return text(from: start, to: end)
    }

    /// The index just after the brace that ends the expansion beginning at `start` (its
    /// `$`), found as the manual says: "the first `}` not escaped by a backslash or within
    /// a quoted string, and not within an embedded arithmetic expansion, command
    /// substitution, or parameter expansion". Nil when there is none.
    private func closingBraceIndex(from start: Int, openPosition: BashSourcePosition) -> Int? {
        let saved = saveState()
        defer { restoreState(saved) }
        setState(BashLexerState(index: start + 2, line: openPosition.line, column: openPosition.column + 1))
        while let c = current {
            if c == "}" {
                consume()
                return index
            }
            if (try? skipEmbeddedConstruct()) == true { continue }
            consume()
        }
        return nil
    }

    private func badSubstitution(_ openPosition: BashSourcePosition) -> BashSyntaxError {
        BashSyntaxError("bad substitution", at: openPosition)
    }

    private func unterminatedBrace(_ openPosition: BashSourcePosition) -> BashSyntaxError {
        BashSyntaxError("unexpected EOF while looking for matching `}'", at: openPosition)
    }
}
