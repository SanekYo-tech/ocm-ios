import Foundation

// `[[ expression ]]`, read with precedence. The manual (Conditional Constructs):
// "Expressions may be combined using the following operators, listed in decreasing order
// of precedence: `( expression )`, `! expression`, `expression1 && expression2`,
// `expression1 || expression2`". The primaries are those of "Bash Conditional
// Expressions"; "Conditional operators such as `-f` must be unquoted to be recognized as
// primaries". `<` and `>` are binary operators here, which the lexer read as redirections
// (`a < b` comes as the redirection of `a` to `b`).
//
// The expression is one frame with a stack of parenthesis levels, one per `(` still
// open: each level holds the `||` chain and the `&&` chain being built in it, and the
// `!`s that preceded its `(`. A thousand nested parentheses cost what one does.

final class ConditionalFrame: BashParseFrame {
    /// One level of parentheses: the chains being built there, and the `!`s before its `(`.
    struct Level {
        var orLeft: BashConditionalExpression?
        /// An `||` was read: the next `&&` chain joins as the right side.
        var pendingOr = false
        var andLeft: BashConditionalExpression?
        /// A `&&` was read: the next term joins as the right side.
        var pendingAnd = false
        let bangs: Int
    }

    enum State {
        case start, term, unaryArgument, afterUnary, afterOperand, binaryRight, afterRegex, afterBinaryRight, afterBinaryRedirection
        case afterTerm, afterGroupClose, afterEnd
    }

    static let conditionalUnaryOperators: Set<String> = [
        "-a", "-b", "-c", "-d", "-e", "-f", "-g", "-h", "-k", "-n", "-o", "-p", "-r", "-s", "-t", "-u", "-v", "-w", "-x", "-z",
        "-G", "-L", "-N", "-O", "-R", "-S",
    ]
    static let conditionalBinaryOperators: Set<String> = ["==", "=", "!=", "-eq", "-ne", "-lt", "-le", "-gt", "-ge", "-nt", "-ot", "-ef", "=~"]

    var levels: [Level] = [Level(orLeft: nil, pendingOr: false, andLeft: nil, pendingAnd: false, bangs: 0)]
    var state: State = .start
    /// The `!`s read before the term about to be parsed.
    var bangs = 0
    var unary = ""
    var operand = BashWord([])
    var operator_ = ""
    var right = BashWord([])
    var group: BashConditionalExpression?
    var expression: BashConditionalExpression?
    var wasConditional = false
    var finished = false

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            // A here-document met here is an error before its body could be read, and bash
            // names the operator (`[[ a <<EOF ]]`).
            wasConditional = parser.lexer.isConditional
            parser.lexer.isConditional = true
            state = .term
            return .next

        // MARK: Terms

        case .term:
            if parser.isKeyword("!") {
                bangs += 1
                return .next
            }
            if case .operator(.leftParen) = parser.current.kind {
                levels.append(Level(orLeft: nil, pendingOr: false, andLeft: nil, pendingAnd: false, bangs: bangs))
                bangs = 0
                return .next
            }
            if parser.isKeyword("]]") {
                // `[[ ]]`, `[[ ! ]]`, `[[ a && ]]`: "syntax error near `]]'"; when a `;`
                // follows at once (`if [[ ]]; then …`), bash names that instead.
                let near = parser.lexer.scalar(at: parser.current.endIndex) == ";" ? ";" : "]]"
                throw BashSyntaxError("syntax error near `\(near)'", at: parser.current.position)
            }
            if case .redirection(let redirection) = parser.current.kind, redirection.fd != nil {
                // `[[ 2>1 ]]`: bash prints its internal token number here.
                throw BashSyntaxError("unexpected token 284 in conditional command", at: parser.current.position)
            }
            guard case .word(let word) = parser.current.kind else {
                throw BashSyntaxError("unexpected token `\(parser.current.isEndOfInput ? "EOF" : parser.current.text)' in conditional command",
                                      at: parser.current.position)
            }
            operand = word.word
            if let unary = word.keyword, ConditionalFrame.conditionalUnaryOperators.contains(unary) {
                self.unary = unary
                state = .unaryArgument
                return .next
            }
            state = .afterOperand
            return .next
        case .unaryArgument:
            // `[[ -f ]]`: "unexpected argument `]]' to conditional unary operator".
            guard case .word(let argument) = parser.current.kind, argument.keyword != "]]" else { throw unexpectedArgument(parser, unary: true) }
            right = argument.word
            state = .afterUnary
            return .next
        case .afterUnary:
            return combine(.unary(operator: unary, operand: right))
        case .afterOperand:
            switch parser.current.kind {
            case .word(let word):
                guard let text = word.keyword, ConditionalFrame.conditionalBinaryOperators.contains(text) else { break }
                operator_ = text
                if text == "=~" {
                    // The right side of `=~` is one word in which parentheses are not special;
                    // it is read from the text right after the operator.
                    state = .afterRegex
                    return .regexOperand
                }
                state = .binaryRight
                return .next
            case .redirection(let redirection):
                // `<` and `>` came as a redirection whose target is the right operand.
                guard redirection.fd == nil, redirection.fdVariable == nil else { break }
                switch redirection.kind {
                case .input: operator_ = "<"
                case .output(append: false, force: false): operator_ = ">"
                default: return combine(.word(operand))
                }
                if redirection.target.parts.count == 1, case .literal("]]") = redirection.target.parts[0] { throw unexpectedArgument(parser, unary: false) }
                right = redirection.target
                state = .afterBinaryRedirection
                return .next
            default:
                break
            }
            return combine(.word(operand))
        case .binaryRight:
            guard case .word(let rightWord) = parser.current.kind, rightWord.keyword != "]]" else { throw unexpectedArgument(parser, unary: false) }
            right = rightWord.word
            state = .afterBinaryRight
            return .next
        case .afterRegex:
            guard case .word(let pattern) = parser.current.kind, pattern.keyword != "]]" else { throw unexpectedArgument(parser, unary: false) }
            right = pattern.word
            state = .afterBinaryRight
            return .next
        case .afterBinaryRight:
            return combine(.binary(operator: operator_, left: operand, right: right))
        case .afterBinaryRedirection:
            return combine(.binary(operator: operator_, left: operand, right: right))

        // MARK: Chains

        case .afterTerm:
            switch parser.current.kind {
            case .operator(.and):
                levels[levels.count - 1].pendingAnd = true
                state = .term
                return .next
            case .operator(.or):
                foldAnd()
                levels[levels.count - 1].pendingOr = true
                state = .term
                return .next
            default:
                foldAnd()
                let completed = levels[levels.count - 1].orLeft!
                let depth = levels.count - 1
                var afterPlainWord = false
                if case .word = completed { afterPlainWord = true }
                try checkConditionalTermEnd(parser, depth: depth, afterPlainWord: afterPlainWord)
                guard depth > 0 else {
                    guard parser.isKeyword("]]") else {
                        if parser.current.isEndOfInput {
                            throw BashSyntaxError("unexpected EOF while looking for `]]'", at: parser.current.position)
                        }
                        throw parser.unexpected()
                    }
                    expression = completed
                    state = .afterEnd
                    return .next
                }
                guard case .operator(.rightParen) = parser.current.kind else {
                    throw BashSyntaxError("unexpected token `\(parser.current.isEndOfInput ? "EOF" : parser.current.text)', expected `)'", at: parser.current.position)
                }
                group = completed
                state = .afterGroupClose
                return .next
            }
        case .afterGroupClose:
            var term = BashConditionalExpression.group(group!)
            group = nil
            let level = levels.removeLast()
            for _ in 0..<level.bangs { term = .not(term) }
            return combine(term)
        case .afterEnd:
            finished = true
            parser.lexer.isConditional = wasConditional
            return .done(.compound(.conditional(expression!)))
        }
    }

    func abort(_ parser: BashTokenParser) {
        // The lexer flag was changed at the start; it outlives the frame only on the stack.
        if state != .start, !finished { parser.lexer.isConditional = wasConditional }
    }

    /// The term goes at the end of the `&&` chain of the current level, under its `!`s.
    private func combine(_ term: BashConditionalExpression) -> BashStep {
        var term = term
        for _ in 0..<bangs { term = .not(term) }
        bangs = 0
        var level = levels[levels.count - 1]
        level.andLeft = level.pendingAnd ? .and(level.andLeft!, term) : term
        level.pendingAnd = false
        levels[levels.count - 1] = level
        state = .afterTerm
        return .again
    }

    /// The `&&` chain of the current level is complete: it joins the `||` chain.
    private func foldAnd() {
        var level = levels[levels.count - 1]
        let and = level.andLeft!
        level.orLeft = level.pendingOr ? .or(level.orLeft!, and) : and
        level.pendingOr = false
        level.andLeft = nil
        levels[levels.count - 1] = level
    }

    /// A complete term must be followed by `&&`, `||`, `)`, `]]` or the end: anything
    /// else is a syntax error, as in bash (`[[ a b ]]`, `[[ a == b c ]]`). After a word on
    /// its own bash says that an operator was expected; after any other term, that the
    /// expression is in error, and names the token.
    private func checkConditionalTermEnd(_ parser: BashTokenParser, depth: Int, afterPlainWord: Bool) throws {
        let operatorExpected = "conditional binary operator expected"
        switch parser.current.kind {
        case .operator(.and), .operator(.or):
            return
        case .operator(.rightParen):
            if depth > 0 { return }
            throw BashSyntaxError("syntax error in conditional expression: unexpected token `)'", at: parser.current.position)
        case .word(let word):
            if word.keyword == "]]" { return }
            throw BashSyntaxError(afterPlainWord ? operatorExpected : "syntax error in conditional expression", at: parser.current.position)
        case .redirection(let redirection):
            // `[[ a >&1 ]]` names the operator alone; with a descriptor bash leaves the
            // first line out (`[[ a 2>f ]]`).
            if redirection.fd != nil, afterPlainWord {
                throw BashSyntaxError(operatorExpected, at: parser.current.position)
            }
            throw BashSyntaxError(afterPlainWord
                                  ? "unexpected token `\(redirection.operatorText)', \(operatorExpected)"
                                  : "syntax error in conditional expression: unexpected token `\(redirection.operatorText)'", at: parser.current.position)
        case .eof:
            // Inside parentheses the `)` is what is missing; after a word on its own, bash
            // names the newline it adds to a last line without one.
            if depth > 0 || !afterPlainWord { return }
            throw BashSyntaxError("unexpected token `newline', \(operatorExpected)", at: parser.current.position)
        case .newline:
            throw BashSyntaxError(afterPlainWord ? "unexpected token `newline', \(operatorExpected)" : "syntax error in conditional expression",
                                  at: parser.current.position)
        default:
            throw BashSyntaxError(afterPlainWord ? "unexpected token `\(parser.current.text)', \(operatorExpected)"
                                  : "syntax error in conditional expression: unexpected token `\(parser.current.text)'", at: parser.current.position)
        }
    }

    /// `[[ a == ]]`, `[[ -f ]]`: bash's message for the missing operand; at the end of the
    /// input it names a newline, which it supplies for a last line without one.
    private func unexpectedArgument(_ parser: BashTokenParser, unary: Bool) -> BashSyntaxError {
        let text = parser.current.isEndOfInput ? "newline" : parser.current.text
        return BashSyntaxError("unexpected argument `\(text)' to conditional \(unary ? "unary" : "binary") operator", at: parser.current.position)
    }
}
