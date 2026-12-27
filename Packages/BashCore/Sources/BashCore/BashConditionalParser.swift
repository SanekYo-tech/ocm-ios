import Foundation

// `[[ expression ]]`, read with precedence. The manual (Conditional Constructs):
// "Expressions may be combined using the following operators, listed in decreasing order
// of precedence: `( expression )`, `! expression`, `expression1 && expression2`,
// `expression1 || expression2`". The primaries are those of "Bash Conditional
// Expressions"; "Conditional operators such as `-f` must be unquoted to be recognized as
// primaries". `<` and `>` are binary operators here, which the lexer read as redirections
// (`a < b` comes as the redirection of `a` to `b`).

extension BashTokenParser {
    static let conditionalUnaryOperators: Set<String> = [
        "-a", "-b", "-c", "-d", "-e", "-f", "-g", "-h", "-k", "-n", "-o", "-p", "-r", "-s", "-t", "-u", "-v", "-w", "-x", "-z",
        "-G", "-L", "-N", "-O", "-R", "-S",
    ]
    static let conditionalBinaryOperators: Set<String> = ["==", "=", "!=", "-eq", "-ne", "-lt", "-le", "-gt", "-ge", "-nt", "-ot", "-ef", "=~"]

    /// Parses `[[ … ]]`; `current` is `[[`.
    func parseConditional() throws -> BashConditionalExpression {
        // A here-document met here is an error before its body could be read, and bash
        // names the operator (`[[ a <<EOF ]]`).
        let wasConditional = lexer.isConditional
        lexer.isConditional = true
        defer { lexer.isConditional = wasConditional }
        try advance()
        let expression = try parseConditionalOr(depth: 0)
        guard isKeyword("]]") else {
            if current.isEndOfInput { throw BashSyntaxError("unexpected EOF while looking for `]]'", at: current.position) }
            throw unexpected()
        }
        try advance()
        return expression
    }

    private func parseConditionalOr(depth: Int) throws -> BashConditionalExpression {
        var left = try parseConditionalAnd(depth: depth)
        while case .operator(.or) = current.kind {
            try advance()
            left = .or(left, try parseConditionalAnd(depth: depth))
        }
        var afterPlainWord = false
        if case .word = left { afterPlainWord = true }
        try checkConditionalTermEnd(depth: depth, afterPlainWord: afterPlainWord)
        return left
    }

    private func parseConditionalAnd(depth: Int) throws -> BashConditionalExpression {
        var left = try parseConditionalTerm(depth: depth)
        while case .operator(.and) = current.kind {
            try advance()
            left = .and(left, try parseConditionalTerm(depth: depth))
        }
        return left
    }

    /// A complete term must be followed by `&&`, `||`, `)`, `]]` or the end: anything
    /// else is a syntax error, as in bash (`[[ a b ]]`, `[[ a == b c ]]`). After a word on
    /// its own bash says that an operator was expected; after any other term, that the
    /// expression is in error, and names the token.
    private func checkConditionalTermEnd(depth: Int, afterPlainWord: Bool) throws {
        let operatorExpected = "conditional binary operator expected"
        switch current.kind {
        case .operator(.and), .operator(.or):
            return
        case .operator(.rightParen):
            if depth > 0 { return }
            throw BashSyntaxError("syntax error in conditional expression: unexpected token `)'", at: current.position)
        case .word(let word):
            if word.keyword == "]]" { return }
            throw BashSyntaxError(afterPlainWord ? operatorExpected : "syntax error in conditional expression", at: current.position)
        case .redirection(let redirection):
            // `[[ a >&1 ]]` names the operator alone; with a descriptor bash leaves the
            // first line out (`[[ a 2>f ]]`).
            if redirection.fd != nil, afterPlainWord {
                throw BashSyntaxError(operatorExpected, at: current.position)
            }
            throw BashSyntaxError(afterPlainWord
                                  ? "unexpected token `\(redirection.operatorText)', \(operatorExpected)"
                                  : "syntax error in conditional expression: unexpected token `\(redirection.operatorText)'", at: current.position)
        case .eof:
            // Inside parentheses the `)` is what is missing; after a word on its own, bash
            // names the newline it adds to a last line without one.
            if depth > 0 || !afterPlainWord { return }
            throw BashSyntaxError("unexpected token `newline', \(operatorExpected)", at: current.position)
        case .newline:
            throw BashSyntaxError(afterPlainWord ? "unexpected token `newline', \(operatorExpected)" : "syntax error in conditional expression",
                                  at: current.position)
        default:
            throw BashSyntaxError(afterPlainWord ? "unexpected token `\(current.text)', \(operatorExpected)"
                                  : "syntax error in conditional expression: unexpected token `\(current.text)'", at: current.position)
        }
    }

    private func parseConditionalTerm(depth: Int) throws -> BashConditionalExpression {
        if isKeyword("!") {
            try advance()
            return .not(try parseConditionalTerm(depth: depth))
        }
        if case .operator(.leftParen) = current.kind {
            try advance()
            let inner = try parseConditionalOr(depth: depth + 1)
            guard case .operator(.rightParen) = current.kind else {
                throw BashSyntaxError("unexpected token `\(current.isEndOfInput ? "EOF" : current.text)', expected `)'", at: current.position)
            }
            try advance()
            return .group(inner)
        }
        if isKeyword("]]") {
            // `[[ ]]`, `[[ ! ]]`, `[[ a && ]]`: "syntax error near `]]'"; when a `;`
            // follows at once (`if [[ ]]; then …`), bash names that instead.
            let near = lexer.scalar(at: current.endIndex) == ";" ? ";" : "]]"
            throw BashSyntaxError("syntax error near `\(near)'", at: current.position)
        }
        if case .redirection(let redirection) = current.kind, redirection.fd != nil {
            // `[[ 2>1 ]]`: bash prints its internal token number here.
            throw BashSyntaxError("unexpected token 284 in conditional command", at: current.position)
        }
        guard case .word(let word) = current.kind else {
            throw BashSyntaxError("unexpected token `\(current.isEndOfInput ? "EOF" : current.text)' in conditional command", at: current.position)
        }
        let operand = word.word
        if let unary = word.keyword, BashTokenParser.conditionalUnaryOperators.contains(unary) {
            try advance()
            // `[[ -f ]]`: "unexpected argument `]]' to conditional unary operator".
            guard case .word(let argument) = current.kind, argument.keyword != "]]" else { throw unexpectedConditionalArgument(unary: true) }
            try advance()
            return .unary(operator: unary, operand: argument.word)
        }
        try advance()
        if let operator_ = conditionalBinaryOperator() {
            let right: BashWord
            if let operand = operator_.operand {
                // `<` and `>` came as a redirection whose target is the right operand.
                if operand.parts.count == 1, case .literal("]]") = operand.parts[0] { throw unexpectedConditionalArgument(unary: false) }
                right = operand
                try advance()
            } else if operator_.text == "=~" {
                // The right side of `=~` is one word in which parentheses are not special;
                // it is read from the text right after the operator.
                current = try lexer.readRegexOperand()
                guard case .word(let pattern) = current.kind, pattern.keyword != "]]" else { throw unexpectedConditionalArgument(unary: false) }
                right = pattern.word
                try advance()
            } else {
                try advance()
                guard case .word(let rightWord) = current.kind, rightWord.keyword != "]]" else { throw unexpectedConditionalArgument(unary: false) }
                right = rightWord.word
                try advance()
            }
            return .binary(operator: operator_.text, left: operand, right: right)
        }
        return .word(operand)
    }

    private struct ConditionalOperator {
        var text: String
        /// The right operand, when `<` or `>` came as a redirection.
        var operand: BashWord?
    }

    private func conditionalBinaryOperator() -> ConditionalOperator? {
        switch current.kind {
        case .word(let word):
            guard let text = word.keyword, BashTokenParser.conditionalBinaryOperators.contains(text) else { return nil }
            return ConditionalOperator(text: text, operand: nil)
        case .redirection(let redirection):
            guard redirection.fd == nil, redirection.fdVariable == nil else { return nil }
            switch redirection.kind {
            case .input: return ConditionalOperator(text: "<", operand: redirection.target)
            case .output(append: false, force: false): return ConditionalOperator(text: ">", operand: redirection.target)
            default: return nil
            }
        default:
            return nil
        }
    }

    /// `[[ a == ]]`, `[[ -f ]]`: bash's message for the missing operand; at the end of the
    /// input it names a newline, which it supplies for a last line without one.
    private func unexpectedConditionalArgument(unary: Bool) -> BashSyntaxError {
        let text = current.isEndOfInput ? "newline" : current.text
        return BashSyntaxError("unexpected argument `\(text)' to conditional \(unary ? "unary" : "binary") operator", at: current.position)
    }
}
