import Foundation

// MARK: - Substitution

/// `$(…)`, `` `…` `` and `$((…))` inside a word.
///
/// The tokenizer only needs to know where such a construct ends (`parenthesizedEnd`,
/// `backquoteEnd`), so that it stays inside one word and nothing in it is read as an
/// operator. `expand` then replaces each construct by what it evaluates to, in a form the
/// tokenizer and the word splitter read back as plain data.
public enum Substitution {

    // MARK: finding the end

    /// The index just past the `)` that closes the `$(` at `scalars[index]`, or `nil` when
    /// the construct never closes.
    ///
    /// `$((…))` is read as one construct, never as `$(` followed by `(`: parentheses nest,
    /// so the scan ends where the depth returns to zero. Quotes inside are honoured (a `)`
    /// within `'…'` or `"…"` is literal), a backslash escapes the next character, and a
    /// nested `$(` or backquote is stepped over as a whole.
    static func parenthesizedEnd(_ scalars: [Unicode.Scalar], at index: Int) -> Int? {
        guard index + 1 < scalars.count, scalars[index + 1] == "(" else { return nil }
        var depth = 0
        var i = index + 1
        while i < scalars.count {
            switch scalars[i] {
            case "\\":
                i += 2
            case "'":
                i += 1
                while i < scalars.count, scalars[i] != "'" { i += 1 }
                guard i < scalars.count else { return nil }
                i += 1
            case "\"":
                i += 1
                while i < scalars.count, scalars[i] != "\"" {
                    i += (scalars[i] == "\\" && i + 1 < scalars.count) ? 2 : 1
                }
                guard i < scalars.count else { return nil }
                i += 1
            case "`":
                guard let end = backquoteEnd(scalars, at: i) else { return nil }
                i = end
            case "$" where i + 1 < scalars.count && scalars[i + 1] == "(":
                guard let end = parenthesizedEnd(scalars, at: i) else { return nil }
                i = end
            case "(":
                depth += 1
                i += 1
            case ")":
                depth -= 1
                i += 1
                if depth == 0 { return i }
            default:
                i += 1
            }
        }
        return nil
    }

    /// The index just past the backquote that closes the one at `scalars[index]`, or `nil`.
    /// A backslash escapes the next character, so `` \` `` does not close it.
    static func backquoteEnd(_ scalars: [Unicode.Scalar], at index: Int) -> Int? {
        var i = index + 1
        while i < scalars.count {
            if scalars[i] == "\\" {
                i += 2
                continue
            }
            if scalars[i] == "`" { return i + 1 }
            i += 1
        }
        return nil
    }

    /// The end of the `$(…)` or backquote starting at `scalars[index]`, if one does: `nil`
    /// for any other character, and also when the construct never closes.
    static func spanEnd(_ scalars: [Unicode.Scalar], at index: Int) -> Int? {
        guard index < scalars.count else { return nil }
        if scalars[index] == "`" { return backquoteEnd(scalars, at: index) }
        if scalars[index] == "$", index + 1 < scalars.count, scalars[index + 1] == "(" {
            return parenthesizedEnd(scalars, at: index)
        }
        return nil
    }

    // MARK: expanding

    /// Replaces every `$(…)`, `` `…` `` and `$((…))` of `text` by what it evaluates to.
    ///
    /// `command` runs the script between `$(` and `)` or between the backquotes and returns
    /// what it printed; its trailing newlines are removed here. `arithmetic` evaluates the
    /// text of a `$((…))`. The rest of `text` is copied as written, so `$…` references and
    /// quotes are left to the word splitter.
    ///
    /// The result is written as data. Outside quotes it is split on whitespace and every
    /// piece is backslash-escaped, so `a$(echo "b c")d` becomes `a\b\ c\d` — two words, as in
    /// bash — except in the value of a leading `NAME=` word, where it stays one word
    /// (`X=$(echo a b)` gives `X='a b'`). Inside double quotes it is inserted literally,
    /// with `"`, `\`, `$` and `` ` `` escaped, so one argument keeps its internal newlines.
    /// Single-quoted text is opaque.
    public static func expand(_ text: String,
                              command: (String) throws -> String,
                              arithmetic: (String) throws -> Int64) throws -> String {
        let scalars = Array(text.unicodeScalars)
        var output: [Unicode.Scalar] = []
        var quote: Unicode.Scalar? = nil
        var i = 0
        // Where the current word began, whether a substitution in it lands in the value of a
        // `NAME=` word, and whether such words may still follow.
        var wordStart = 0
        var inAssignmentValue = false
        var assignmentsAllowed = true

        while i < scalars.count {
            let c = scalars[i]

            // Inside single quotes nothing is replaced.
            if quote == "'" {
                output.append(c)
                if c == "'" { quote = nil }
                i += 1
                continue
            }

            // Inside double quotes only the three forms are replaced; the text is copied as written.
            if quote == "\"" {
                if c == "\\", i + 1 < scalars.count {
                    output.append(c)
                    output.append(scalars[i + 1])
                    i += 2
                    continue
                }
                if c == "\"" {
                    quote = nil
                    output.append(c)
                    i += 1
                    continue
                }
                if c == "`" {
                    guard let end = backquoteEnd(scalars, at: i) else {
                        throw ShellSyntaxError.unterminatedSubstitution
                    }
                    let result = trimmed(try command(stringFromScalars(scalars[(i + 1)..<(end - 1)])))
                    output.append(contentsOf: quotedForDoubleQuotes(result).unicodeScalars)
                    i = end
                    continue
                }
                if c == "$", i + 1 < scalars.count, scalars[i + 1] == "(" {
                    guard let end = parenthesizedEnd(scalars, at: i) else {
                        throw ShellSyntaxError.unterminatedSubstitution
                    }
                    let result = try value(scalars, from: i, to: end, command: command, arithmetic: arithmetic)
                    output.append(contentsOf: quotedForDoubleQuotes(result).unicodeScalars)
                    i = end
                    continue
                }
                output.append(c)
                i += 1
                continue
            }

            switch c {
            case "'":
                quote = "'"
                output.append(c)
                i += 1
            case "\"":
                quote = "\""
                output.append(c)
                i += 1
            case "\\" where i + 1 < scalars.count:
                output.append(c)
                output.append(scalars[i + 1])
                i += 2
            case "`":
                guard let end = backquoteEnd(scalars, at: i) else {
                    throw ShellSyntaxError.unterminatedSubstitution
                }
                let result = trimmed(try command(stringFromScalars(scalars[(i + 1)..<(end - 1)])))
                append(result, asWords: !inAssignmentValue, to: &output)
                i = end
            case "$" where i + 1 < scalars.count && scalars[i + 1] == "(":
                guard let end = parenthesizedEnd(scalars, at: i) else {
                    throw ShellSyntaxError.unterminatedSubstitution
                }
                let result = try value(scalars, from: i, to: end, command: command, arithmetic: arithmetic)
                append(result, asWords: !inAssignmentValue, to: &output)
                i = end
            default:
                if isShellSpace(c) {
                    output.append(c)
                    i += 1
                    wordStart = i
                    inAssignmentValue = false
                } else {
                    if i == wordStart {
                        let role = wordRole(at: i, scalars: scalars, assignmentsAllowed: assignmentsAllowed)
                        assignmentsAllowed = role.allowed
                        inAssignmentValue = role.assignment
                    }
                    output.append(c)
                    i += 1
                }
            }
        }
        return String(String.UnicodeScalarView(output))
    }

    /// What the construct from `start` (its `$`) to `end` (just past its `)`) evaluates to:
    /// a number for `$((…))`, the output of a command otherwise.
    private static func value(_ scalars: [Unicode.Scalar], from start: Int, to end: Int,
                              command: (String) throws -> String,
                              arithmetic: (String) throws -> Int64) throws -> String {
        // What stands between the parentheses; `$((…))` has a pair of its own inside.
        let inner = scalars[(start + 2)..<(end - 1)]
        if inner.count >= 2, inner.first == "(", inner.last == ")" {
            return String(try arithmetic(stringFromScalars(inner.dropFirst().dropLast())))
        }
        return trimmed(try command(stringFromScalars(inner)))
    }

    /// Whether a word that starts at `index` is a `NAME=` word, and whether such words may
    /// still follow it: after the command word only `export` and its relatives accept them.
    private static func wordRole(at index: Int, scalars: [Unicode.Scalar],
                                 assignmentsAllowed: Bool) -> (allowed: Bool, assignment: Bool) {
        guard assignmentsAllowed else { return (false, false) }
        if assignmentLength(at: index, scalars: scalars) != nil { return (true, true) }
        if scalars[index] == "-" { return (true, false) } // an option of `export` changes nothing
        let first = ScriptTokenizer.rawWords(stringFromScalars(scalars[index...])).first
        let name = first.flatMap { WordSplitter.literal($0.raw).first } ?? ""
        return (assignmentKeywords.contains(name), false)
    }

    /// The commands whose `NAME=value` arguments are assignments too.
    private static let assignmentKeywords: Set<String> = ["export", "declare", "local", "readonly"]

    /// How many scalars the `NAME=` at `index` spans, or `nil` when there is none.
    private static func assignmentLength(at index: Int, scalars: [Unicode.Scalar]) -> Int? {
        guard index < scalars.count, isNameStart(scalars[index]) else { return nil }
        var i = index + 1
        while i < scalars.count, isNameChar(scalars[i]) { i += 1 }
        guard i < scalars.count, scalars[i] == "=" else { return nil }
        return i + 1 - index
    }

    /// A command's output without its trailing newlines, as bash reads a substitution.
    private static func trimmed(_ result: String) -> String {
        var text = result
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    /// Adds a result to unquoted text: each whitespace-separated piece on its own, quoted;
    /// or the whole of it as one piece.
    private static func append(_ result: String, asWords: Bool, to output: inout [Unicode.Scalar]) {
        var pieces: [String] = []
        if asWords {
            var current = String.UnicodeScalarView()
            for scalar in result.unicodeScalars {
                if isShellSpace(scalar) {
                    if !current.isEmpty {
                        pieces.append(String(current))
                        current = String.UnicodeScalarView()
                    }
                } else {
                    current.append(scalar)
                }
            }
            if !current.isEmpty { pieces.append(String(current)) }
        } else if !result.isEmpty {
            pieces = [result]
        }
        for (n, piece) in pieces.enumerated() {
            if n > 0 { output.append(" ") }
            output.append(contentsOf: (asWords ? escaped(piece) : quoted(piece)).unicodeScalars)
        }
    }

    /// `word` as one word for the tokenizer, the word splitter, ios_system and the shims:
    /// single quotes, with an inner `'` written as the usual `'\''`. Used for a value
    /// (`NAME=…`), which is read by the word splitter alone and may hold newlines.
    static func quoted(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// `word` as a piece of unquoted command text for the tokenizer, the word splitter and
    /// ios_system: every character that could end the word, expand, split or be read as an
    /// operator gets a backslash. A backslash and not quotes: the piece sits inside a word
    /// (`wc -$(echo l)` is `wc -l`), and ios_system strips quotes only at the start of an
    /// argument — mid-word it keeps them, and wc was handed `-'l'` ("illegal option -- '").
    /// The tokenizer and the word splitter read `\x` as `x` anywhere, and ios_system
    /// strips the backslashes of any argument that does not start with a quote.
    static func escaped(_ word: String) -> String {
        var result = ""
        for scalar in word.unicodeScalars {
            if escapedScalars.contains(scalar) { result.append("\\") }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    /// What has to be escaped in unquoted text: blanks, quotes, the substitution and operator
    /// characters, and the ones that would make the piece an assignment, a comment, a tilde
    /// or a glob.
    private static let escapedScalars: Set<Unicode.Scalar> = Set(" \t\n'\"\\$`|&;<>(){}[]*?~#!=".unicodeScalars)

    /// `text` for insertion inside double quotes: `"`, `\`, `$` and `` ` `` are escaped,
    /// everything else (newlines included) stays as it is.
    static func quotedForDoubleQuotes(_ text: String) -> String {
        var result = ""
        for character in text {
            if character == "\\" || character == "\"" || character == "$" || character == "`" {
                result.append("\\")
            }
            result.append(character)
        }
        return result
    }
}

// MARK: - Arithmetic

/// `$((…))`: bash's arithmetic on 64-bit signed integers, which wrap on overflow.
///
/// The C-like subset bash has: `+ - * / %`, parentheses, comparisons, `&& || !`, the bitwise
/// operators, unary `+ -`, `**`, the ternary `? :` and the comma; numbers in bases 2–64
/// (`2#101`, hex `0x`, octal `0`); variables with or without `$`. Variables are read-only
/// here, so an assignment (`x = 5`) is an error. Errors are reported in bash's own words.
public enum ShellArithmetic {
    /// Why an expression could not be evaluated.
    public struct Failure: Error, Equatable, Sendable {
        public enum Reason: Equatable, Sendable {
            case divisionByZero
            case exponentNegative
            /// An operand where an operator belonged (`a b`).
            case unexpectedToken
            /// An operator where an operand belonged (`1 +`).
            case operandExpected
            /// A character that is never part of an expression (`.`, `;`, …).
            case invalidOperator
            case valueTooGreatForBase
            /// `64#`: no digit after the base.
            case invalidConstant
            /// `2#101#1`, `0#5`.
            case invalidNumber
            /// `1#1`, `65#1`.
            case invalidBase
            case recursionLimit
            /// `1 ? 2`.
            case missingColon
            /// `1 ?`.
            case missingExpression
            /// `x = 5`: variables are read-only here.
            case assignment
            case missingParenthesis
            /// `${x`, `${ x }`.
            case badSubstitution

            public var text: String {
                switch self {
                case .divisionByZero: return "division by 0"
                case .exponentNegative: return "exponent less than 0"
                case .unexpectedToken: return "syntax error in expression"
                case .operandExpected: return "syntax error: operand expected"
                case .invalidOperator: return "syntax error: invalid arithmetic operator"
                case .valueTooGreatForBase: return "value too great for base"
                case .invalidConstant: return "invalid integer constant"
                case .invalidNumber: return "invalid number"
                case .invalidBase: return "invalid arithmetic base"
                case .recursionLimit: return "expression recursion level exceeded"
                case .missingColon: return "`:' expected for conditional expression"
                case .missingExpression: return "expression expected"
                case .assignment: return "attempted assignment to non-variable"
                case .missingParenthesis: return "missing `)'"
                case .badSubstitution: return "bad substitution"
                }
            }
        }

        /// The expression as it was written.
        public let expression: String
        public let reason: Reason
        /// The rest of the expression from the offending token, as bash reports it; `nil`
        /// when bash names none.
        public let token: String?

        /// Bash's message without its `bash:` prefix: `1/0: division by 0 (error token is "0")`.
        public var message: String {
            var text = "\(expression): \(reason.text)"
            if let token { text += " (error token is \"\(token)\")" }
            return text
        }
    }

    /// How far one variable may refer to others before the evaluation gives up (a cycle
    /// would never end otherwise).
    public static let maximumRecursion = 64

    private typealias Lookup = (String) -> String?

    /// Evaluates `text` with bash's rules. `variables` gives a variable's value, or `nil`
    /// when it is not set; an unset or empty variable is 0. A variable named without `$` has
    /// its value evaluated as an expression of its own (`x='2 + 3'` makes `$((x * 10))` 50),
    /// while `$x` and `${x}` put the value in place before the expression is read.
    public static func evaluate(_ text: String, variables: (String) -> String?) throws -> Int64 {
        try run(text, lookup: variables, depth: 0)
    }

    private static func run(_ text: String, lookup: Lookup, depth: Int) throws -> Int64 {
        var lexer = Lexer(expression: text)
        try lexer.run(lookup)
        var parser = Parser(text: lexer.text, tokens: lexer.tokens, expression: text, depth: depth)
        return try parser.run(lookup)
    }

    // MARK: tokens

    private enum Token: Equatable {
        case number(Int64)
        case name(String)
        case op(String)
        case end
    }

    /// A token and where it begins in the text the tokens were read from.
    private struct Lexed {
        let token: Token
        let start: Int
    }

    /// Value of `scalar` as a digit of `base`, in bash's order: `0-9`, `a-z` (10–35) and
    /// for bases above 36 `A-Z` (36–61), `@` (62) and `_` (63). Up to base 36 the case of a
    /// letter does not matter (`16#FF` is 255). `nil` when it is not one, or is too great
    /// for the base.
    private static func digit(_ scalar: Unicode.Scalar, base: Int) -> Int? {
        let value: Int
        switch scalar.value {
        case 0x30...0x39: value = Int(scalar.value - 0x30)
        case 0x61...0x7A: value = Int(scalar.value - 0x61 + 10)
        case 0x41...0x5A: value = Int(scalar.value - 0x41 + (base <= 36 ? 10 : 36))
        case 0x40: value = 62
        case 0x5F: value = 63
        default: return nil
        }
        return value < base ? value : nil
    }

    /// A letter, digit, `_` or `@`: what can continue a number and make it invalid.
    private static func isDigitLike(_ scalar: Unicode.Scalar) -> Bool {
        isASCIIDigit(scalar) || isNameStart(scalar) || scalar == "@"
    }

    /// The digits of `spelling` in `base`, wrapping around.
    private static func value(of spelling: [Unicode.Scalar], base: Int) -> Int64 {
        var value: Int64 = 0
        for scalar in spelling {
            value = value &* Int64(base) &+ Int64(digit(scalar, base: base) ?? 0)
        }
        return value
    }

    /// `base ** exponent` by squaring, so that even a huge exponent ends at once; wrapping around.
    private static func power(_ base: Int64, _ exponent: Int64) -> Int64 {
        var result: Int64 = 1
        var factor = base
        var remaining = exponent
        while remaining > 0 {
            if remaining & 1 == 1 { result = result &* factor }
            factor = factor &* factor
            remaining >>= 1
        }
        return result
    }

    /// The rest of `scalars` from `index`, as bash quotes the "error token".
    private static func remainder(_ scalars: [Unicode.Scalar], from index: Int) -> String {
        guard index < scalars.count else { return "" }
        return stringFromScalars(scalars[index...])
    }

    // MARK: lexer

    /// Reads the expression into tokens. A `$name` or `${name}` is replaced by the
    /// variable's value first, as bash does, so that the value is read as part of the
    /// expression; double quotes are dropped. The positions of the tokens are those of the
    /// expression with the references replaced, which is what bash's "error token" shows.
    private struct Lexer {
        /// The expression with its `$…` references replaced as they are met.
        private var source: [Unicode.Scalar]
        /// The same, once lexing is over, for the parser's error tokens.
        var text: [Unicode.Scalar] {
            source
        }
        /// The expression as it was written, for the messages.
        private let original: String
        var tokens: [Lexed] = []
        private var index = 0

        init(expression: String) {
            source = Array(expression.unicodeScalars)
            original = expression
        }

        mutating func run(_ lookup: Lookup) throws {
            while index < source.count {
                let c = source[index]
                if isShellSpace(c) || c == "\"" {
                    // Whitespace, and a quote bash does not insist on here.
                    index += 1
                } else if c == "#" {
                    // A comment runs to the end of the line.
                    while index < source.count, source[index] != "\n" { index += 1 }
                } else if isASCIIDigit(c) {
                    try number()
                } else if isNameStart(c) {
                    let start = index
                    while index < source.count, isNameChar(source[index]) { index += 1 }
                    tokens.append(Lexed(token: .name(stringFromScalars(source[start..<index])), start: start))
                } else if c == "$" {
                    try reference(lookup)
                } else if let failure = operatorToken(c) {
                    throw failure
                }
            }
            tokens.append(Lexed(token: .end, start: source.count))
        }

        private func failure(_ reason: Failure.Reason, token: String?) -> Failure {
            Failure(expression: original, reason: reason, token: token)
        }

        /// The rest of the expression (references replaced) from the current position, which
        /// is how bash quotes the "error token".
        private func rest() -> String {
            ShellArithmetic.remainder(source, from: index)
        }

        /// The scalar after the one at `index` (`index` is at a `$` or an operator there).
        private func next(_ offset: Int = 1) -> Unicode.Scalar? {
            let position = index + offset
            return position < source.count ? source[position] : nil
        }

        /// The scalar the lexer stands on: what a number may continue with.
        private var upcoming: Unicode.Scalar? {
            index < source.count ? source[index] : nil
        }

        /// Copies the digit-like scalars that follow into `spelling` (for an error token).
        private mutating func absorb(_ spelling: inout String) {
            while index < source.count, ShellArithmetic.isDigitLike(source[index]) {
                spelling.unicodeScalars.append(source[index])
                index += 1
            }
        }

        /// Copies what follows a second `#` (`2#101#1`).
        private mutating func absorbNumberEnd(_ spelling: inout String) {
            while index < source.count, ShellArithmetic.isDigitLike(source[index]) || source[index] == "#" {
                spelling.unicodeScalars.append(source[index])
                index += 1
            }
        }

        private mutating func number() throws {
            let start = index
            var spelling = ""
            var digits: [Unicode.Scalar] = []
            while index < source.count, isASCIIDigit(source[index]) {
                digits.append(source[index])
                spelling.unicodeScalars.append(source[index])
                index += 1
            }
            var value = ShellArithmetic.value(of: digits, base: 10)

            if upcoming == "#" {
                // `base#digits`.
                let base = Int(String(String.UnicodeScalarView(digits))) ?? 65
                spelling.unicodeScalars.append(source[index])
                index += 1
                if base == 0 {
                    absorbNumberEnd(&spelling)
                    throw failure(.invalidNumber, token: spelling)
                }
                if base < 2 || base > 64 {
                    absorbNumberEnd(&spelling)
                    throw failure(.invalidBase, token: spelling)
                }
                value = 0
                var count = 0
                while let c = upcoming, let digit = ShellArithmetic.digit(c, base: base) {
                    value = value &* Int64(base) &+ Int64(digit)
                    spelling.unicodeScalars.append(source[index])
                    index += 1
                    count += 1
                }
                if upcoming.map(ShellArithmetic.isDigitLike) == true {
                    // A digit too great for the base (`2#102`), or no digit at all (`3#_1`).
                    absorb(&spelling)
                    throw failure(.valueTooGreatForBase, token: spelling)
                }
                if upcoming == "#" {
                    absorbNumberEnd(&spelling)
                    throw failure(.invalidNumber, token: spelling)
                }
                if count == 0 {
                    // `64#`, `2#-101`.
                    throw failure(.invalidConstant, token: spelling)
                }
            } else if digits == ["0"], upcoming == "x" || upcoming == "X" {
                // Hexadecimal; `0x` alone is 0, as in bash.
                spelling.unicodeScalars.append(source[index])
                index += 1
                var hex: [Unicode.Scalar] = []
                while let c = upcoming, ShellArithmetic.digit(c, base: 16) != nil {
                    hex.append(source[index])
                    spelling.unicodeScalars.append(source[index])
                    index += 1
                }
                value = ShellArithmetic.value(of: hex, base: 16)
                if upcoming.map(ShellArithmetic.isDigitLike) == true {
                    absorb(&spelling)
                    throw failure(.valueTooGreatForBase, token: spelling)
                }
            } else if digits.count > 1, digits.first == "0" {
                // Octal.
                if digits.allSatisfy({ $0.value <= 0x37 }) {
                    value = ShellArithmetic.value(of: digits, base: 8)
                } else {
                    absorb(&spelling)
                    throw failure(.valueTooGreatForBase, token: spelling)
                }
            }
            // A name glued to a number (`12abc`, `1e3`, `0b101`, `1_0`).
            if upcoming.map(ShellArithmetic.isDigitLike) == true {
                absorb(&spelling)
                throw failure(.valueTooGreatForBase, token: spelling)
            }
            tokens.append(Lexed(token: .number(value), start: start))
        }

        /// `$name`, `${name}`: the value takes the reference's place and is read from there.
        private mutating func reference(_ lookup: Lookup) throws {
            let referenceStart = index
            var name: String
            if next() == "{" {
                guard let closing = source[(index + 2)...].firstIndex(of: "}") else {
                    throw failure(.badSubstitution, token: nil)
                }
                name = stringFromScalars(source[(index + 2)..<closing])
                guard !name.isEmpty, !name.unicodeScalars.contains(where: isShellSpace) else {
                    throw failure(.badSubstitution, token: nil)
                }
                index = closing + 1
            } else if next().map(isNameStart) == true {
                var end = index + 1
                while end < source.count, isNameChar(source[end]) { end += 1 }
                name = stringFromScalars(source[(index + 1)..<end])
                index = end
            } else if let c = next(), "?#$!-@*".unicodeScalars.contains(c) || isASCIIDigit(c) {
                name = String(c)
                index += 2
            } else {
                // A lone `$`: no operand where one is expected, an invalid operator after one.
                let afterOperand = tokens.last.map { last -> Bool in
                    switch last.token {
                    case .number, .name: return true
                    case .op(")"): return true
                    default: return false
                    }
                } ?? false
                throw failure(afterOperand ? .invalidOperator : .operandExpected, token: rest())
            }
            source.replaceSubrange(referenceStart..<index, with: (lookup(name) ?? "").unicodeScalars)
            index = referenceStart
        }

        /// An operator token, or the failure a character asks for; `nil` when the token was read.
        private mutating func operatorToken(_ c: Unicode.Scalar) -> Failure? {
            let two = next().map { String(String.UnicodeScalarView([c, $0])) } ?? ""
            let three = next(2).map { two + String($0) } ?? ""
            if ["<<=", ">>=", "**="].contains(three) {
                // Variables are read-only here, so an assignment is refused.
                return failure(.assignment, token: rest())
            }
            if ["<=", ">=", "==", "!=", "&&", "||", "<<", ">>", "**"].contains(two) {
                index += 2
                tokens.append(Lexed(token: .op(two), start: index - 2))
                return nil
            }
            if c == "=" || ["+=", "-=", "*=", "/=", "%=", "&=", "^=", "|="].contains(two) {
                return failure(.assignment, token: rest())
            }
            if "+-*/%~!(),?:&|^<>".unicodeScalars.contains(c) {
                index += 1
                tokens.append(Lexed(token: .op(String(c)), start: index - 1))
                return nil
            }
            if c == "'" {
                return failure(.operandExpected, token: rest())
            }
            return failure(.invalidOperator, token: rest())
        }
    }

    // MARK: parser

    /// Recursive descent over the tokens, lowest precedence first. `live` is `false` for a
    /// branch that cannot change the result (`0 && 1/0`): it is still read, but nothing in
    /// it is evaluated or reported. The variable lookup travels as an argument: a closure
    /// the caller did not let escape cannot be kept in a struct.
    private struct Parser {
        let text: [Unicode.Scalar]
        let tokens: [Lexed]
        let expression: String
        let depth: Int
        var position = 0
        var previous: Lexed?

        private var current: Lexed { tokens[position] }

        private func failure(_ reason: Failure.Reason, at index: Int) -> Failure {
            Failure(expression: expression, reason: reason,
                    token: ShellArithmetic.remainder(text, from: index))
        }

        private mutating func advance() {
            previous = current
            position += 1
        }

        private mutating func match(_ op: String) -> Bool {
            guard case .op(let found) = current.token, found == op else { return false }
            advance()
            return true
        }

        mutating func run(_ lookup: Lookup) throws -> Int64 {
            if current.token == .end { return 0 }
            let value = try comma(true, lookup)
            guard current.token == .end else { throw failure(.unexpectedToken, at: current.start) }
            return value
        }

        private mutating func comma(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            var value = try ternary(live, lookup)
            while match(",") { value = try ternary(live, lookup) }
            return value
        }

        private mutating func ternary(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            let condition = try logicalOr(live, lookup)
            guard current.token == .op("?") else { return condition }
            let question = current.start
            advance()
            guard current.token != .end else { throw failure(.missingExpression, at: question) }
            let thenStart = current.start
            let thenValue = try comma(live && condition != 0, lookup)
            guard match(":") else { throw failure(.missingColon, at: thenStart) }
            let elseValue = try ternary(live && condition == 0, lookup)
            return condition != 0 ? thenValue : elseValue
        }

        private mutating func logicalOr(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            let left = try logicalAnd(live, lookup)
            guard match("||") else { return left }
            let right = try logicalOr(live && left == 0, lookup)
            return (left != 0 || right != 0) ? 1 : 0
        }

        private mutating func logicalAnd(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            let left = try bitor(live, lookup)
            guard match("&&") else { return left }
            let right = try logicalAnd(live && left != 0, lookup)
            return (left != 0 && right != 0) ? 1 : 0
        }

        private mutating func bitor(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            var value = try bitxor(live, lookup)
            while match("|") {
                let right = try bitxor(live, lookup)
                value |= right
            }
            return value
        }

        private mutating func bitxor(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            var value = try bitand(live, lookup)
            while match("^") {
                let right = try bitand(live, lookup)
                value ^= right
            }
            return value
        }

        private mutating func bitand(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            var value = try equality(live, lookup)
            while match("&") {
                let right = try equality(live, lookup)
                value &= right
            }
            return value
        }

        private mutating func equality(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            var value = try relational(live, lookup)
            while true {
                if match("==") {
                    let right = try relational(live, lookup)
                    value = (value == right) ? 1 : 0
                } else if match("!=") {
                    let right = try relational(live, lookup)
                    value = (value != right) ? 1 : 0
                } else {
                    return value
                }
            }
        }

        private mutating func relational(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            var value = try shift(live, lookup)
            while true {
                let right: Int64
                if match("<") {
                    right = try shift(live, lookup)
                    value = (value < right) ? 1 : 0
                } else if match("<=") {
                    right = try shift(live, lookup)
                    value = (value <= right) ? 1 : 0
                } else if match(">") {
                    right = try shift(live, lookup)
                    value = (value > right) ? 1 : 0
                } else if match(">=") {
                    right = try shift(live, lookup)
                    value = (value >= right) ? 1 : 0
                } else {
                    return value
                }
            }
        }

        /// A shift goes by the low six bits of its count, which is what bash's `intmax_t`
        /// shift does on the machines it runs on (`1 << 64` is 1, `1 << 63` is the minimum).
        private mutating func shift(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            var value = try additive(live, lookup)
            while true {
                if match("<<") {
                    let count = try additive(live, lookup)
                    value = live ? value << (count & 63) : 0
                } else if match(">>") {
                    let count = try additive(live, lookup)
                    value = live ? value >> (count & 63) : 0
                } else {
                    return value
                }
            }
        }

        private mutating func additive(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            var value = try multiplicative(live, lookup)
            while true {
                if match("+") {
                    let right = try multiplicative(live, lookup)
                    value = value &+ right
                } else if match("-") {
                    let right = try multiplicative(live, lookup)
                    value = value &- right
                } else {
                    return value
                }
            }
        }

        private mutating func multiplicative(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            var value = try power(live, lookup)
            while true {
                if match("*") {
                    let right = try power(live, lookup)
                    value = value &* right
                } else if match("/") {
                    let divisorStart = current.start
                    let divisor = try power(live, lookup)
                    guard !live || divisor != 0 else { throw failure(.divisionByZero, at: divisorStart) }
                    // The minimum divided by -1 wraps around, as it does in bash.
                    value = value.dividedReportingOverflow(by: divisor).partialValue
                } else if match("%") {
                    let divisorStart = current.start
                    let divisor = try power(live, lookup)
                    guard !live || divisor != 0 else { throw failure(.divisionByZero, at: divisorStart) }
                    value = value.remainderReportingOverflow(dividingBy: divisor).partialValue
                } else {
                    return value
                }
            }
        }

        /// Right-associative, and below the unary operators: `-2 ** 2` is 4, as in bash.
        private mutating func power(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            let base = try unary(live, lookup)
            guard match("**") else { return base }
            let exponentStart = current.start
            let exponent = try power(live, lookup)
            guard !live || exponent >= 0 else { throw failure(.exponentNegative, at: exponentStart) }
            return live ? ShellArithmetic.power(base, exponent) : 0
        }

        private mutating func unary(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            if match("!") {
                let operand = try unary(live, lookup)
                return operand == 0 ? 1 : 0
            }
            if match("~") {
                let operand = try unary(live, lookup)
                return ~operand
            }
            if match("-") {
                let operand = try unary(live, lookup)
                return 0 &- operand
            }
            if match("+") {
                return try unary(live, lookup)
            }
            return try primary(live, lookup)
        }

        private mutating func primary(_ live: Bool, _ lookup: Lookup) throws -> Int64 {
            let token = current
            switch token.token {
            case .number(let value):
                advance()
                return value
            case .name(let name):
                advance()
                return try variable(name, live: live, lookup: lookup)
            case .op("("):
                advance()
                let value = try comma(live, lookup)
                guard match(")") else { throw failure(.missingParenthesis, at: current.start) }
                return value
            case .op, .end:
                // At the end of the expression bash names the operator that lacks its operand.
                let at = current.token == .end ? (previous?.start ?? token.start) : token.start
                throw failure(.operandExpected, at: at)
            }
        }

        /// A variable's value is an expression of its own, evaluated in its turn.
        private func variable(_ name: String, live: Bool, lookup: Lookup) throws -> Int64 {
            guard live, let value = lookup(name),
                  !value.trimmingCharacters(in: .whitespaces).isEmpty else {
                return 0
            }
            guard depth < ShellArithmetic.maximumRecursion else {
                throw Failure(expression: value, reason: .recursionLimit, token: name)
            }
            return try ShellArithmetic.run(value, lookup: lookup, depth: depth + 1)
        }
    }
}
