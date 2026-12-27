import Foundation

/// Parses scripts into the `BashNode` tree.
public enum BashParser {
    /// Parses a script into its commands. Heredoc bodies are read from the lines after
    /// the command that asks for them. Throws `BashSyntaxError` with bash's wording.
    public static func parse(_ script: String, options: BashParserOptions = BashParserOptions()) throws -> BashProgram {
        let lexer = BashLexer(scalars: normalizedScalars(script), extendedGlobbing: options.extendedGlobbing)
        let parser = try BashTokenParser(lexer: lexer)
        return try parser.parseProgram(terminators: [], requireNonEmpty: false)
    }

    /// `\r\n` and `\r` become `\n`; a byte order mark is skipped.
    static func normalizedScalars(_ script: String) -> [Unicode.Scalar] {
        var result: [Unicode.Scalar] = []
        result.reserveCapacity(script.unicodeScalars.count)
        var pendingCarriageReturn = false
        var first = true
        for scalar in script.unicodeScalars {
            if first {
                first = false
                if scalar == "\u{FEFF}" { continue }
            }
            if pendingCarriageReturn {
                pendingCarriageReturn = false
                result.append("\n")
                if scalar == "\n" { continue }
            }
            if scalar == "\r" {
                pendingCarriageReturn = true
                continue
            }
            result.append(scalar)
        }
        if pendingCarriageReturn { result.append("\n") }
        return result
    }
}

/// The shell options that change the grammar, as `shopt` had set them before the script
/// was read (a `-c` string is parsed in whole before anything runs).
public struct BashParserOptions: Sendable {
    /// `extglob`: "several extended pattern matching operators are recognized" in words,
    /// `case` patterns and the operands of `[[ == ]]` and `[[ =~ ]]`. It changes the
    /// grammar: `!(b)` is then a pattern, not the negation of a subshell.
    public var extendedGlobbing: Bool

    public init(extendedGlobbing: Bool = false) {
        self.extendedGlobbing = extendedGlobbing
    }
}

/// The recursive descent parser. Which words are reserved words is decided here, where
/// the command position is known. The manual: "The following words are recognized as
/// reserved when unquoted and the first word of a command: if then elif else fi time
/// for in until while do done case esac coproc select function { } [[ ]] !".
final class BashTokenParser {
    let lexer: BashLexer
    var current: BashToken
    /// The token before `current`: what decides the message for a `((` after a command.
    var previous: BashToken?
    /// Tokens read ahead and pushed back; the parser takes them before lexing more.
    var stash: [BashToken] = []

    /// Reserved words that only end a construct: at command position they are a syntax error.
    static let misplacedKeywords: Set<String> = ["]]", "in", "then", "do", "done", "fi", "esac", "else", "elif", "}", "!"]
    /// The reserved words that begin a compound command.
    static let compoundKeywords: Set<String> = ["{", "if", "for", "while", "until", "case", "select", "[["]
    /// Every reserved word: none of them can be the name of a coprocess.
    static let reservedWords: Set<String> = [
        "if", "then", "elif", "else", "fi", "time", "for", "in", "until", "while", "do", "done", "case", "esac",
        "coproc", "select", "function", "{", "}", "[[", "]]", "!",
    ]
    /// The commands after which bash accepts a compound assignment as an argument.
    static let assignmentBuiltins: Set<String> = ["declare", "typeset", "export", "readonly", "local", "alias", "let"]

    init(lexer: BashLexer) throws {
        self.lexer = lexer
        self.current = try lexer.nextToken()
    }

    // MARK: Tokens

    func advance() throws {
        previous = current
        if stash.isEmpty {
            current = try lexer.nextToken()
        } else {
            current = stash.removeFirst()
        }
    }

    /// The token `distance` places after the current one; tokens looked at this way are
    /// consumed in order.
    func peek(_ distance: Int = 1) throws -> BashToken {
        while stash.count < distance { stash.append(try lexer.nextToken()) }
        return stash[distance - 1]
    }

    /// The first token after the current one that is not a newline.
    func peekPastNewlines() throws -> BashToken {
        var distance = 1
        while true {
            let token = try peek(distance)
            if case .newline = token.kind {
                distance += 1
                continue
            }
            return token
        }
    }

    var keyword: String? {
        if case .word(let word) = current.kind { return word.keyword }
        return nil
    }

    func isKeyword(_ text: String) -> Bool { keyword == text }

    func skipNewlines() throws {
        while case .newline = current.kind { try advance() }
    }

    func unexpected() -> BashSyntaxError { lexer.unexpectedToken(current) }

    /// A token a construct requires (the name after `for`, the `)` after `name(`): at the
    /// end of the input bash reports a newline, which it adds to a last line without one.
    func unexpectedRequired() -> BashSyntaxError {
        if current.isEndOfInput {
            return BashSyntaxError("syntax error near unexpected token `newline'", at: current.position)
        }
        return unexpected()
    }

    /// What bash says of a token that may not follow a command. `((` right after a compound
    /// command (`fi ((1))`) is read by its lexer as one arithmetic token and named by its
    /// text; after a simple command it names the `(` (`echo ((1))`).
    func unexpectedAfterCommand() throws -> BashSyntaxError {
        if case .operator(.leftParen) = current.kind, lexer.scalar(at: current.startIndex + 1) == "(", !isWordOrRedirection(previous) {
            let scan = try lexer.scanArithmetic(contentStart: current.startIndex + 2, openPosition: current.position, allowEmpty: false)
            if let end = scan.end {
                if scan.closed {
                    let text = lexer.text(from: current.startIndex + 2, to: end.index - 2)
                    return BashSyntaxError("syntax error near unexpected token `\(text)'", at: BashSourcePosition(line: scan.contentStart.line, column: scan.contentStart.column))
                }
            } else {
                throw scan.unterminatedError(at: current.position)
            }
        }
        return unexpected()
    }

    /// A word of a simple command: a plain word or an assignment, not a reserved word that
    /// ended a compound command (`fi ((1))` names the arithmetic text, `echo ((1))` the `(`).
    private func isWordOrRedirection(_ token: BashToken?) -> Bool {
        guard let token = token else { return false }
        switch token.kind {
        case .redirection: return true
        case .word(let word): return !isReservedWord(word.keyword)
        default: return false
        }
    }

    private func isReservedWord(_ keyword: String?) -> Bool {
        keyword.map { BashTokenParser.reservedWords.contains($0) } ?? false
    }

    func isTerminator(_ terminators: [String]) -> Bool {
        switch current.kind {
        case .operator(let op): return terminators.contains(op.rawValue)
        case .word(let word): return word.keyword.map { terminators.contains($0) } ?? false
        default: return false
        }
    }

    func startsCompoundCommand(_ token: BashToken) -> Bool {
        switch token.kind {
        case .operator(.leftParen): return true
        case .word(let word): return word.keyword.map { BashTokenParser.compoundKeywords.contains($0) } ?? false
        default: return false
        }
    }

    private func isCompoundKeyword(_ keyword: String?) -> Bool {
        guard let keyword = keyword else { return false }
        return BashTokenParser.compoundKeywords.contains(keyword)
    }

    /// The redirections written after a command: `while …; done > file`.
    func withRedirections(_ command: BashCompoundCommand) throws -> BashCommand {
        var redirections: [BashRedirection] = []
        while case .redirection(let redirection) = current.kind {
            redirections.append(redirection)
            try advance()
        }
        return .compound(BashCompoundStatement(command: command, redirections: redirections))
    }

    /// The body of `$( … )` or `<( … )`: the program up to the `)` that closes it.
    func parseNestedBody(openPosition: BashSourcePosition) throws -> (BashProgram, BashToken) {
        let program = try parseProgram(terminators: [")"], requireNonEmpty: false)
        if current.isEndOfInput { throw BashSyntaxError("unexpected EOF while looking for matching `)'", at: openPosition) }
        return (program, current)
    }

    // MARK: Programs and lists

    /// A list of complete commands, up to a terminator or the end of the input.
    func parseProgram(terminators: [String], requireNonEmpty: Bool) throws -> BashProgram {
        var commands: [BashCompleteCommand] = []
        try skipNewlines()
        if requireNonEmpty, isTerminator(terminators) || current.isEndOfInput { throw unexpected() }
        while true {
            // "A sequence of one or more newlines may appear in a list to delimit
            // commands, equivalent to a semicolon."
            try skipNewlines()
            if current.isEndOfInput || isTerminator(terminators) { break }
            let (command, separated) = try parseCompleteCommand()
            commands.append(command)
            if separated || isNewline { continue }
            break
        }
        if !current.isEndOfInput, !isTerminator(terminators) { throw try unexpectedAfterCommand() }
        return BashProgram(commands: commands)
    }

    var isNewline: Bool {
        if case .newline = current.kind { return true }
        return false
    }

    func parseCompleteCommand() throws -> (command: BashCompleteCommand, separated: Bool) {
        let start = current.position
        let list = try parseAndOrList()
        var background = false
        var separated = false
        switch current.kind {
        case .operator(.background):
            background = true
            separated = true
            try advance()
        case .operator(.semicolon):
            separated = true
            try advance()
        default:
            break
        }
        return (BashCompleteCommand(list: list, background: background, redirections: [], position: start), separated)
    }

    func parseAndOrList() throws -> BashAndOrList {
        var list = BashAndOrList(first: try parsePipeline())
        while true {
            let op: BashAndOr
            switch current.kind {
            case .operator(.and): op = .and
            case .operator(.or): op = .or
            default: return list
            }
            try advance()
            try skipNewlines()
            list.rest.append((op, try parsePipeline()))
        }
    }

    /// `[time [-p]] [!] command1 [ | or |& command2 ] …`. `time` is a reserved word only
    /// as the first word of a pipeline: after `|` it is an ordinary command.
    func parsePipeline() throws -> BashPipeline {
        var bangPosition: BashSourcePosition?
        var negated = false
        var sawBang = false
        while isKeyword("!") {
            sawBang = true
            if bangPosition == nil { bangPosition = current.position }
            negated.toggle()
            try advance()
        }
        if sawBang, endsList {
            // `! ;`, `! !`, `if ! ; then …`: there is nothing to negate, and bash takes it.
            return BashPipeline(negated: negated, commands: [], position: bangPosition ?? current.position)
        }
        if isKeyword("time") {
            let timePosition = current.position
            try advance()
            let portable = try parseTimeOptions()
            var innerBangPosition: BashSourcePosition?
            var innerNegated = false
            while isKeyword("!") {
                if innerBangPosition == nil { innerBangPosition = current.position }
                innerNegated.toggle()
                try advance()
            }
            let inner: BashPipeline?
            if endsList {
                // `time` by itself reports the shell's own times; `time !` times nothing, negated.
                inner = innerNegated ? BashPipeline(negated: true, commands: [], position: innerBangPosition ?? timePosition) : nil
            } else {
                let sequence = try parsePipeSequence()
                // Negation applies to the timed pipeline.
                inner = BashPipeline(negated: negated != innerNegated, commands: sequence.commands, pipes: sequence.pipes,
                                     position: innerBangPosition ?? sequence.position)
            }
            let statement = BashCompoundStatement(command: .timed(pipeline: inner, portable: portable))
            // `! time ls`: the negation is the timed pipeline's; `! time` keeps it here.
            let outerNegated = negated && inner == nil
            return BashPipeline(negated: outerNegated, commands: [.compound(statement)], position: bangPosition ?? timePosition)
        }
        let sequence = try parsePipeSequence()
        return BashPipeline(negated: negated, commands: sequence.commands, pipes: sequence.pipes, position: bangPosition ?? sequence.position)
    }

    /// Whether a list may end here: at a newline, a `;` or the end of the input.
    var endsList: Bool {
        if current.isEndOfInput || isNewline { return true }
        if case .operator(.semicolon) = current.kind { return true }
        return false
    }

    /// `time [-p]`: `-p` selects the POSIX format and `--` ends the options, each at most
    /// once. Bash 5.2 also drops a `-p` that is the first word of the pipeline when `-p`
    /// was not an option (`time -- -p ls`).
    func parseTimeOptions() throws -> Bool {
        var portable = false
        var sawEnd = false
        while case .word(let word) = current.kind, word.keyword == "-p" || word.keyword == "--" {
            if word.keyword == "-p", !portable {
                portable = true
                try advance()
                continue
            }
            if word.keyword == "--", !sawEnd {
                sawEnd = true
                try advance()
                continue
            }
            break
        }
        return portable
    }

    func parsePipeSequence() throws -> (commands: [BashCommand], pipes: [BashPipe], position: BashSourcePosition) {
        let position = current.position
        var commands = [try parseCommand(afterPipe: false)]
        var pipes: [BashPipe] = []
        while true {
            let pipe: BashPipe
            switch current.kind {
            case .operator(.pipe): pipe = .standard
            case .operator(.outputAndErrorPipe): pipe = .outputAndError
            default: return (commands, pipes, position)
            }
            try advance()
            try skipNewlines()
            pipes.append(pipe)
            commands.append(try parseCommand(afterPipe: true))
        }
    }

    // MARK: Commands

    func parseCommand(afterPipe: Bool) throws -> BashCommand {
        if afterPipe && isKeyword("!") { throw unexpected() }
        if let keyword = keyword {
            switch keyword {
            case "if": return try withRedirections(parseIf())
            case "for": return try withRedirections(parseFor())
            case "while": return try withRedirections(parseWhile(until: false))
            case "until": return try withRedirections(parseWhile(until: true))
            case "case": return try withRedirections(parseCase())
            case "select": return try withRedirections(parseSelect())
            case "[[": return try withRedirections(.conditional(try parseConditional()))
            case "function": return try withRedirections(parseFunction())
            case "coproc": return try withRedirections(parseCoproc())
            case "{": return try withRedirections(parseBraceGroup())
            case "time":
                // Only the first word of a pipeline: after `|`, `time` is an ordinary
                // command (`echo hi | time cat`).
                break
            default:
                if BashTokenParser.misplacedKeywords.contains(keyword) { throw unexpected() }
            }
        }
        switch current.kind {
        case .operator(.leftParen):
            if lexer.scalar(at: current.startIndex + 1) == "(" { return try withRedirections(try parseArithmeticCommand()) }
            return try withRedirections(try parseSubshell())
        case .word, .redirection:
            return try parseSimpleCommand()
        default:
            throw unexpected()
        }
    }

    /// `(( expression ))`: arithmetic when the parenthesis that closes the inner one is
    /// followed at once by another. Otherwise the text is `( ( … ) … )`, a subshell in a
    /// subshell (`(( 1 ); echo; )`, which bash 5.2 accepts); but when a newline or the end
    /// of the input follows that parenthesis (`(( 1 )`), bash wants `))` and names it.
    func parseArithmeticCommand() throws -> BashCompoundCommand {
        let scan = try lexer.scanArithmetic(contentStart: current.startIndex + 2, openPosition: current.position, allowEmpty: false)
        if scan.complete { return .arithmetic(try takeArithmeticText(scan)) }
        guard let end = scan.end else { throw scan.unterminatedError(at: current.position) }
        // `(( 1 )` at the end of a line: bash wants `))` and names the parenthesis it found.
        // `(())` and `(()` are subshells in a subshell, and fail as empty subshells do.
        if scan.content, lexer.lineEnds(after: end.index) { throw scan.unmatchedParenthesisError() }
        return try parseSubshell()
    }

    /// Takes the text of the arithmetic command `(( … ))` that `scan` describes, and reads
    /// the token after it.
    private func takeArithmeticText(_ scan: BashArithmeticScan) throws -> String {
        guard let end = scan.end else { throw scan.unterminatedError(at: current.position) }
        let text = BashText.trimmed(lexer.text(from: scan.contentStart.index, to: end.index - 2))
        lexer.setState(end)
        lexer.discardTokens(before: end.index)
        stash = []
        current = try lexer.nextToken()
        return text
    }

    func parseSubshell() throws -> BashCompoundCommand {
        try advance()
        let body = try parseProgram(terminators: [")"], requireNonEmpty: true)
        guard case .operator(.rightParen) = current.kind else { throw unexpected() }
        try advance()
        return .subshell(body)
    }

    /// `{ list; }`: the braces are reserved words, so they must stand alone.
    func parseBraceGroup() throws -> BashCompoundCommand {
        try advance()
        let body = try parseProgram(terminators: ["}"], requireNonEmpty: true)
        guard isKeyword("}") else { throw unexpected() }
        try advance()
        return .group(body)
    }

    func parseIf() throws -> BashCompoundCommand {
        try advance()
        var branches: [BashConditionBranch] = []
        let condition = try parseProgram(terminators: ["then"], requireNonEmpty: true)
        guard isKeyword("then") else { throw unexpected() }
        try advance()
        let body = try parseProgram(terminators: ["elif", "else", "fi"], requireNonEmpty: true)
        branches.append(BashConditionBranch(condition: condition, body: body))
        while isKeyword("elif") {
            try advance()
            let more = try parseProgram(terminators: ["then"], requireNonEmpty: true)
            guard isKeyword("then") else { throw unexpected() }
            try advance()
            let consequent = try parseProgram(terminators: ["elif", "else", "fi"], requireNonEmpty: true)
            branches.append(BashConditionBranch(condition: more, body: consequent))
        }
        var elseBody: BashProgram?
        if isKeyword("else") {
            try advance()
            elseBody = try parseProgram(terminators: ["fi"], requireNonEmpty: true)
        }
        guard isKeyword("fi") else { throw unexpected() }
        try advance()
        return .condition(branches: branches, elseBody: elseBody)
    }

    func parseWhile(until: Bool) throws -> BashCompoundCommand {
        try advance()
        let condition = try parseProgram(terminators: ["do"], requireNonEmpty: true)
        guard isKeyword("do") else { throw unexpected() }
        try advance()
        let body = try parseProgram(terminators: ["done"], requireNonEmpty: true)
        guard isKeyword("done") else { throw unexpected() }
        try advance()
        return .whileLoop(condition: condition, body: body, until: until)
    }

    /// `for name [ [in words …] ; ] do commands ; done` and `for (( expr1 ; expr2 ; expr3 )) [;] do commands ; done`.
    /// Bash also takes `for (( … )) { commands; }`, with the group as the body and no `do`.
    func parseFor() throws -> BashCompoundCommand {
        try advance()
        if case .operator(.leftParen) = current.kind {
            // The C-style form has no variable.
            guard lexer.scalar(at: current.startIndex + 1) == "(" else { throw unexpected() }
            let open = current.position
            let scan = try lexer.scanArithmetic(contentStart: current.startIndex + 2, openPosition: open, allowEmpty: false)
            if scan.end == nil { throw scan.unterminatedError(at: open) }
            // `for (( ; ; ) )`: bash wants `))` and names the parenthesis it found.
            guard scan.complete else { throw scan.unmatchedParenthesisError() }
            let parts = try BashTokenParser.splitArithmeticFor(try takeArithmeticText(scan), at: open)
            var hadSeparator = false
            if case .operator(.semicolon) = current.kind {
                hadSeparator = true
                try advance()
            }
            try skipNewlines()
            let body: BashProgram
            if case .group(let group) = try parseBraceGroupIfPresent() {
                body = group
            } else {
                // After a `;` bash reads `((1))` as one arithmetic token and names its text,
                // as after any command; right after `))` it names the `(`.
                guard isKeyword("do") else { throw hadSeparator ? try unexpectedAfterCommand() : unexpected() }
                try advance()
                body = try parseLoopBody()
            }
            return .loop(kind: .arithmetic(init: parts.initial, condition: parts.condition, update: parts.update), body: body)
        }
        guard case .word(let name) = current.kind else { throw unexpectedRequired() }
        let variable = name.word.plainText
        try advance()
        let words = try parseInWords()
        try skipNewlines()
        guard isKeyword("do") else { throw unexpected() }
        try advance()
        return .loop(kind: .inValues(variable: variable, words: words), body: try parseLoopBody())
    }

    /// The commands up to `done`, which must have at least one.
    private func parseLoopBody() throws -> BashProgram {
        let body = try parseProgram(terminators: ["done"], requireNonEmpty: true)
        guard isKeyword("done") else { throw unexpected() }
        try advance()
        return body
    }

    /// `{ list; }` when `current` is the reserved word `{`, otherwise nil.
    private func parseBraceGroupIfPresent() throws -> BashCompoundCommand? {
        if isKeyword("{") { return try parseBraceGroup() }
        return nil
    }

    /// The `in words ;` of `for` and `select`: nil when left out (`"$@"`). Bash allows
    /// newlines before `in`, and an empty list before a newline (`for x in<newline>do …`),
    /// but no word after that newline.
    private func parseInWords() throws -> [BashWord]? {
        try skipNewlines()
        if isKeyword("in") {
            try advance()
            var words: [BashWord] = []
            if isNewline {
                try skipNewlines()
                guard isKeyword("do") else { throw unexpected() }
            } else {
                while case .word(let word) = current.kind {
                    words.append(word.word)
                    try advance()
                }
                // The list ends with `;` or a newline.
                if case .operator(.semicolon) = current.kind {
                    try advance()
                } else if !isNewline {
                    throw unexpected()
                }
            }
            return words
        }
        // `for x; do`, `for x do`, `for x<newline>do`: the words are `"$@"`.
        if case .operator(.semicolon) = current.kind { try advance() }
        return nil
    }

    /// `for ((a;b))` is "arithmetic expression required" and `for ((a;b;c;d))` is "`;'
    /// unexpected": bash splits the text at the semicolons outside quotes and
    /// substitutions and wants exactly two. Parentheses do not protect a semicolon.
    static func splitArithmeticFor(_ text: String, at position: BashSourcePosition) throws -> (initial: String?, condition: String?, update: String?) {
        let scalars = Array(text.unicodeScalars)
        var parts: [[Unicode.Scalar]] = [[]]
        var index = 0
        while index < scalars.count {
            let c = scalars[index]
            switch c {
            case ";":
                parts.append([])
                index += 1
            case "\\":
                parts[parts.count - 1].append(c)
                if index + 1 < scalars.count { parts[parts.count - 1].append(scalars[index + 1]) }
                index += 2
            case "'", "\"":
                let quote = c
                parts[parts.count - 1].append(c)
                index += 1
                while index < scalars.count {
                    let d = scalars[index]
                    index += 1
                    parts[parts.count - 1].append(d)
                    if d == "\\", quote == "\"", index < scalars.count {
                        parts[parts.count - 1].append(scalars[index])
                        index += 1
                    } else if d == quote {
                        break
                    }
                }
            case "`":
                parts[parts.count - 1].append(c)
                index += 1
                while index < scalars.count {
                    let d = scalars[index]
                    index += 1
                    parts[parts.count - 1].append(d)
                    if d == "\\", index < scalars.count {
                        parts[parts.count - 1].append(scalars[index])
                        index += 1
                    } else if d == "`" {
                        break
                    }
                }
            case "$":
                if index + 1 < scalars.count, scalars[index + 1] == "(" || scalars[index + 1] == "{" {
                    let open = scalars[index + 1]
                    let close: Unicode.Scalar = open == "(" ? ")" : "}"
                    var depth = 0
                    while index < scalars.count {
                        let d = scalars[index]
                        index += 1
                        parts[parts.count - 1].append(d)
                        if d == open { depth += 1 }
                        if d == close {
                            depth -= 1
                            if depth == 0 { break }
                        }
                    }
                } else {
                    parts[parts.count - 1].append(c)
                    index += 1
                }
            default:
                parts[parts.count - 1].append(c)
                index += 1
            }
        }
        guard parts.count == 3 else {
            throw BashSyntaxError(parts.count < 3 ? "syntax error: arithmetic expression required" : "syntax error: `;' unexpected", at: position)
        }
        let texts = parts.map { BashText.trimmed(BashText.string(from: ArraySlice($0))) }
        return (texts[0].isEmpty ? nil : texts[0], texts[1].isEmpty ? nil : texts[1], texts[2].isEmpty ? nil : texts[2])
    }

    /// `select name [in words …]; do commands ; done`: the syntax of `for`, without the
    /// arithmetic form.
    func parseSelect() throws -> BashCompoundCommand {
        try advance()
        guard case .word(let name) = current.kind else { throw unexpectedRequired() }
        let variable = name.word.plainText
        try advance()
        let words = try parseInWords()
        try skipNewlines()
        guard isKeyword("do") else { throw unexpected() }
        try advance()
        return .select(variable: variable, words: words, body: try parseLoopBody())
    }

    /// `case word in [ [(] pattern [| pattern]…) command-list ;;]… esac`. Each clause ends
    /// with `;;`, `;&` or `;;&`; the last one may have no terminator; a clause may have no
    /// commands. A clause's patterns are its `|`-separated words, each of which matches
    /// on its own.
    func parseCase() throws -> BashCompoundCommand {
        try advance()
        guard case .word(let word) = current.kind else { throw unexpectedRequired() }
        try advance()
        try skipNewlines()
        guard isKeyword("in") else { throw unexpected() }
        try advance()
        var items: [BashCaseItem] = []
        while true {
            try skipNewlines()
            if isKeyword("esac") || current.isEndOfInput { break }
            if case .operator(.leftParen) = current.kind { try advance() }
            var alternatives: [BashWord] = []
            while true {
                guard case .word(let pattern) = current.kind else { throw unexpected() }
                alternatives.append(pattern.word)
                try advance()
                guard case .operator(.pipe) = current.kind else { break }
                try advance()
            }
            guard case .operator(.rightParen) = current.kind else { throw unexpectedRequired() }
            try advance()
            try skipNewlines()
            var body: BashProgram?
            switch current.kind {
            case .operator(.caseSeparator), .operator(.caseFallThrough), .operator(.caseContinueMatching):
                body = nil
            default:
                if isKeyword("esac") {
                    body = nil
                } else {
                    body = try parseProgram(terminators: [";;", ";&", ";;&", "esac"], requireNonEmpty: false)
                }
            }
            var terminator = BashCaseTerminator.break
            switch current.kind {
            case .operator(.caseFallThrough):
                terminator = .fallThrough
                try advance()
            case .operator(.caseContinueMatching):
                terminator = .continueMatching
                try advance()
            case .operator(.caseSeparator):
                try advance()
            default:
                break
            }
            items.append(BashCaseItem(patterns: [alternatives], body: body, terminator: terminator))
        }
        guard isKeyword("esac") else { throw unexpected() }
        try advance()
        return .match(word: word.word, items: items)
    }

    /// `function fname [()] compound-command [redirections]`: after `function` any word is
    /// the name (reserved words are not reserved there), but `((` is not a word.
    func parseFunction() throws -> BashCompoundCommand {
        let position = current.position
        try advance()
        guard case .word(let name) = current.kind else { throw unexpectedRequired() }
        try advance()
        if case .operator(.leftParen) = current.kind {
            try advance()
            guard case .operator(.rightParen) = current.kind else { throw unexpectedRequired() }
            try advance()
        }
        // `function f ()<newline>{ …; }`: newlines may separate the header from the body.
        try skipNewlines()
        let body = try parseFunctionBody()
        return .function(BashFunctionDefinition(name: name.word.plainText, body: body, position: position))
    }

    /// "The body of the function is the compound command": a group, a subshell, a loop,
    /// a conditional, `[[ … ]]` or `(( … ))`. `function`, `coproc`, `time` and `!` are not
    /// compound commands there (`foo() time ls` is a syntax error).
    func parseFunctionBody() throws -> BashCompoundCommand {
        if let keyword = keyword {
            switch keyword {
            case "{": return try parseBraceGroup()
            case "if": return try parseIf()
            case "for": return try parseFor()
            case "while": return try parseWhile(until: false)
            case "until": return try parseWhile(until: true)
            case "case": return try parseCase()
            case "select": return try parseSelect()
            case "[[": return .conditional(try parseConditional())
            default: break
            }
        }
        if case .operator(.leftParen) = current.kind {
            if lexer.scalar(at: current.startIndex + 1) == "(" { return try parseArithmeticCommand() }
            return try parseSubshell()
        }
        throw unexpected()
    }

    /// `coproc [NAME] command`: the word after `coproc` is the name when it is a plain
    /// word (not an assignment, not a reserved word but `time`, which bash does not reserve
    /// there) and a compound command follows it; "if command is a simple command, NAME is
    /// not allowed" and the coprocess is named COPROC.
    func parseCoproc() throws -> BashCompoundCommand {
        try advance()
        if current.isEndOfInput || isNewline { throw unexpectedRequired() }
        var name: String?
        if case .word(let word) = current.kind, word.assignment == nil, !isCompoundKeyword(word.keyword),
           word.keyword == "time" || !isReservedWord(word.keyword) {
            let after = try peekPastNewlines()
            if startsCompoundCommand(after) {
                name = word.word.plainText
                try advance()
                try skipNewlines()
            }
        }
        if startsCompoundCommand(current) {
            return .coprocess(name: name, body: try parseFunctionBody())
        }
        if let keyword = keyword, keyword != "time", isReservedWord(keyword) {
            throw unexpected()
        }
        // A simple command, or assignments alone (`coproc a=1`): the coprocess is named
        // COPROC. The tree has no form for a simple command as a coprocess body, so it is
        // wrapped in a group.
        let command = try parseSimpleCommand()
        guard case .simple(let simple) = command, !(simple.words.isEmpty && simple.assignments.isEmpty) else { throw unexpected() }
        let complete = BashCompleteCommand(list: BashAndOrList(first: .single(command, position: simple.position)), position: simple.position)
        return .coprocess(name: nil, body: .group(BashProgram(commands: [complete])))
    }

    /// Words, assignments and redirections in any order; an assignment only before the
    /// first word. `name() compound-command` defines a function when the name is the
    /// first thing in the command.
    func parseSimpleCommand() throws -> BashCommand {
        let position = current.position
        var assignments: [BashAssignment] = []
        var words: [BashWord] = []
        var redirections: [BashRedirection] = []
        while true {
            switch current.kind {
            case .redirection(let redirection):
                redirections.append(redirection)
                try advance()
            case .arithmetic:
                throw unexpected()
            case .word(let word):
                if words.isEmpty, assignments.isEmpty, redirections.isEmpty, word.assignment == nil {
                    let next = try peek(1)
                    if case .operator(.leftParen) = next.kind {
                        // `name(` begins a function definition, whatever follows the
                        // parenthesis: bash takes it and wants `)` next, so `f (x)` fails at
                        // `x` and `f (` at the end of the input at a newline.
                        try advance()
                        try advance()
                        guard case .operator(.rightParen) = current.kind else { throw unexpectedRequired() }
                        try advance()
                        // `f()<newline>{ …; }`: newlines may separate the header from the body.
                        try skipNewlines()
                        let body = try parseFunctionBody()
                        let definition = BashFunctionDefinition(name: word.word.plainText, body: body, position: position)
                        return try withRedirections(.function(definition))
                    }
                }
                if words.isEmpty, let assignment = word.assignment {
                    if word.compoundAssignmentUnterminated {
                        throw BashSyntaxError("unexpected EOF while looking for matching `)'", at: word.compoundParenPosition ?? word.position)
                    }
                    assignments.append(BashAssignment(name: assignment.name, value: assignmentValue(assignment), append: assignment.append,
                                                      position: word.position))
                } else if let assignment = word.assignment, assignment.compoundWords != nil {
                    // `a=(x)` after a command name is a syntax error, except after the
                    // assignment builtins, where bash accepts it among the arguments.
                    if words.count >= 1, BashTokenParser.assignmentBuiltins.contains(words[0].plainText) {
                        if word.compoundAssignmentUnterminated {
                            throw BashSyntaxError("unexpected EOF while looking for matching `)'", at: word.compoundParenPosition ?? word.position)
                        }
                        words.append(assignmentValue(assignment))
                    } else {
                        throw BashSyntaxError("syntax error near unexpected token `('", at: word.compoundParenPosition ?? word.position)
                    }
                } else {
                    words.append(word.word)
                }
                try advance()
            default:
                return .simple(BashSimpleCommand(assignments: assignments, words: words, redirections: redirections, position: position))
            }
        }
    }

    /// The value of an assignment. A compound assignment `a=(x y)`, which the tree has no
    /// form of its own, is one word: `(`, the words separated by literal blanks, `)`.
    func assignmentValue(_ assignment: BashLexedAssignment) -> BashWord {
        guard let compound = assignment.compoundWords else { return BashWord(assignment.valueParts) }
        var parts: [BashWordPart] = [.literal("(")]
        for (index, word) in compound.enumerated() {
            if index > 0 { parts.append(.literal(" ")) }
            parts.append(contentsOf: word.parts)
        }
        parts.append(.literal(")"))
        parts.append(contentsOf: assignment.valueParts)
        return BashWord(parts)
    }
}
