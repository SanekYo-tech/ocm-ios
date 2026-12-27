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

// The parser is a recursive descent parser written as a stack of frames: each construct
// that contains other commands is a frame, and one loop drives the frame on top of the
// stack until it is complete, whereupon it hands its result to the frame below. Which
// words are reserved words is decided where the command position is known. The manual:
// "The following words are recognized as reserved when unquoted and the first word of a
// command: if then elif else fi time for in until while do done case esac coproc select
// function { } [[ ]] !".
//
// A frame never waits inside the C stack: when it needs the next token it says so and
// returns, and the loop calls it again once the token is there. So the stack the parser
// uses does not grow with the nesting of the script: a thousand nested groups cost what
// one does.

/// What a frame asks for after a step.
enum BashStep {
    /// Run the next step with the same token.
    case again
    /// Make the token after `current` the current one, as `advance` does, and run the next step.
    case next
    /// Fetch the token after `current` without touching `previous` (after arithmetic text
    /// was taken as a whole), and run the next step.
    case fetch
    /// Make sure `distance` tokens beyond `current` are in the stash, and run the next step.
    case peek(Int)
    /// Read the operand of `=~` as the current token, and run the next step.
    case regexOperand
    /// Scan the arithmetic text that begins after a `((`, keep the result for the frame,
    /// and run the next step.
    case arithmetic(contentStart: Int, openPosition: BashSourcePosition, allowEmpty: Bool)
    /// The frame is complete: drop it and hand `result` to the frame below.
    case done(BashFrameResult)
}

/// What a completed frame hands to the frame below it.
enum BashFrameResult {
    case program(BashProgram)
    case complete(BashCompleteCommand, separated: Bool)
    case andOr(BashAndOrList)
    case pipeline(BashPipeline)
    case pipeSequence(commands: [BashCommand], pipes: [BashPipe], position: BashSourcePosition)
    case command(BashCommand)
    case compound(BashCompoundCommand)
    case inWords([BashWord]?)
}

protocol BashParseFrame: AnyObject {
    /// Reads `current` and either completes, pushes a frame, or asks the driver for a token.
    func step(_ parser: BashTokenParser) throws -> BashStep
    /// Called when the frame is dropped because an error unwinds the stack.
    func abort(_ parser: BashTokenParser)
}

extension BashParseFrame {
    func abort(_ parser: BashTokenParser) {}
}

/// The driver: the token stream and the stack of frames.
final class BashTokenParser {
    let lexer: BashLexer
    var current: BashToken
    /// The token before `current`: what decides the message for a `((` after a command.
    var previous: BashToken?
    /// Tokens read ahead and pushed back; the parser takes them before lexing more.
    var stash: [BashToken] = []
    /// The frames still being parsed, the innermost last.
    var frames: [BashParseFrame] = []
    /// What the frame that completed last hands to the frame below it.
    var result: BashFrameResult?
    /// The result of the arithmetic scan the driver ran last.
    var scan: BashArithmeticScan?
    /// The arithmetic text the driver took last, as `takeArithmeticText` read it.
    var arithmeticText = ""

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

    // MARK: Driving

    /// Parses a list of complete commands up to a terminator or the end of the input.
    func parseProgram(terminators: [String], requireNonEmpty: Bool) throws -> BashProgram {
        try run(ProgramFrame(terminators: terminators, requireNonEmpty: requireNonEmpty)).0
    }

    /// The body of `$( … )` or `<( … )`: the program up to the `)` that closes it.
    func parseNestedBody() throws -> (BashProgram, BashToken) {
        let (program, close) = try run(ProgramFrame(terminators: [")"], requireNonEmpty: false))
        if close.isEndOfInput { throw BashSyntaxError("syntax error: unexpected end of file", at: close.position) }
        return (program, close)
    }

    /// Runs `frame` and the frames it pushes until it is complete.
    func run(_ frame: BashParseFrame) throws -> (BashProgram, BashToken) {
        frames.append(frame)
        while let top = frames.last {
            let step: BashStep
            do {
                step = try top.step(self)
            } catch {
                // Nothing below may see a half-parsed frame, and a frame that changed
                // the lexer (`[[ ]]`) puts it back.
                while let dropped = frames.last {
                    dropped.abort(self)
                    frames.removeLast()
                    if dropped === frame { break }
                }
                result = nil
                throw error
            }
            switch step {
            case .again:
                continue
            case .next:
                previous = current
                current = try nextToken()
            case .fetch:
                current = try nextToken()
            case .peek(let distance):
                while stash.count < distance { stash.append(try lexer.nextToken()) }
            case .regexOperand:
                current = try lexer.readRegexOperand()
            case .arithmetic(let contentStart, let openPosition, let allowEmpty):
                scan = try lexer.scanArithmetic(contentStart: contentStart, openPosition: openPosition, allowEmpty: allowEmpty)
            case .done(let completed):
                frames.removeLast()
                if frames.isEmpty { return (completedProgram(completed), current) }
                result = completed
            }
        }
        fatalError("unreachable")
    }

    private func completedProgram(_ result: BashFrameResult) -> BashProgram {
        guard case .program(let program) = result else { fatalError("the outermost frame must produce a program") }
        return program
    }

    /// The token after `current`: one that was looked at ahead, or the next the lexer reads.
    private func nextToken() throws -> BashToken {
        if stash.isEmpty { return try lexer.nextToken() }
        return stash.removeFirst()
    }

    // MARK: Results of completed frames

    /// Takes what the frame completed last produced.
    private func take<T>(_ unwrap: (BashFrameResult) -> T?) -> T {
        guard let result = result, let value = unwrap(result) else { fatalError("a frame completed without a result for the frame below") }
        self.result = nil
        return value
    }

    var programResult: BashProgram { take { if case .program(let p) = $0 { return p }; return nil } }
    var commandResult: BashCommand { take { if case .command(let c) = $0 { return c }; return nil } }
    var compoundResult: BashCompoundCommand { take { if case .compound(let c) = $0 { return c }; return nil } }
    var pipelineResult: BashPipeline { take { if case .pipeline(let p) = $0 { return p }; return nil } }
    var inWordsResult: [BashWord]? { take { if case .inWords(let w) = $0 { return w }; return nil } }

    var completeResult: (BashCompleteCommand, separated: Bool) {
        take { if case .complete(let c, let s) = $0 { return (c, s) }; return nil }
    }

    var andOrResult: BashAndOrList {
        take { if case .andOr(let l) = $0 { return l }; return nil }
    }

    var pipeSequenceResult: (commands: [BashCommand], pipes: [BashPipe], position: BashSourcePosition) {
        take { if case .pipeSequence(let c, let p, let at) = $0 { return (c, p, at) }; return nil }
    }

    // MARK: Tokens

    var keyword: String? {
        if case .word(let word) = current.kind { return word.keyword }
        return nil
    }

    func isKeyword(_ text: String) -> Bool { keyword == text }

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

    func isCompoundKeyword(_ keyword: String?) -> Bool {
        guard let keyword = keyword else { return false }
        return BashTokenParser.compoundKeywords.contains(keyword)
    }

    var isNewline: Bool {
        if case .newline = current.kind { return true }
        return false
    }

    /// Whether a list may end here: at a newline, a `;` or the end of the input.
    var endsList: Bool {
        if current.isEndOfInput || isNewline { return true }
        if case .operator(.semicolon) = current.kind { return true }
        return false
    }

    /// A compound command with the redirections written after it: `while …; done > file`.
    static func withRedirections(_ command: BashCompoundCommand, _ redirections: [BashRedirection]) -> BashCommand {
        .compound(BashCompoundStatement(command: command, redirections: redirections))
    }

    /// Takes the text of the arithmetic `(( … ))` that `scan` describes: the lexer moves
    /// past it and the frame asks for the token after it (`.fetch`), the text being kept
    /// in `arithmeticText` for the frame's next step.
    func takeArithmeticText(_ scan: BashArithmeticScan, at openPosition: BashSourcePosition) throws -> BashStep {
        guard let end = scan.end else { throw scan.unterminatedError(at: openPosition) }
        let rawArithmetic = lexer.text(from: scan.contentStart.index, to: end.index - 2)
        BashArithmeticSourceStore.record(rawArithmetic)
        arithmeticText = BashText.trimmed(rawArithmetic)
        lexer.setState(end)
        lexer.discardTokens(before: end.index)
        stash = []
        return .fetch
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

    /// Pushes the frame that parses the compound command at `current`, which must begin
    /// one (a reserved word that opens a compound command, or `(`).
    func pushCompoundFrame() {
        if case .operator(.leftParen) = current.kind {
            if lexer.scalar(at: current.startIndex + 1) == "(" {
                frames.append(ArithmeticCommandFrame())
            } else {
                frames.append(SubshellFrame())
            }
            return
        }
        switch keyword {
        case "{": frames.append(BraceGroupFrame())
        case "if": frames.append(IfFrame())
        case "for": frames.append(ForFrame())
        case "while": frames.append(WhileFrame(until: false))
        case "until": frames.append(WhileFrame(until: true))
        case "case": frames.append(CaseFrame())
        case "select": frames.append(SelectFrame())
        case "[[": frames.append(ConditionalFrame())
        case "function": frames.append(FunctionFrame())
        case "coproc": frames.append(CoprocFrame())
        default: fatalError("not a compound command: \(keyword ?? current.text)")
        }
    }
}

// MARK: - Lists

/// A list of complete commands, up to a terminator or the end of the input.
final class ProgramFrame: BashParseFrame {
    let terminators: [String]
    let requireNonEmpty: Bool
    var commands: [BashCompleteCommand] = []
    var state: State = .start

    init(terminators: [String], requireNonEmpty: Bool) {
        self.terminators = terminators
        self.requireNonEmpty = requireNonEmpty
    }

    enum State { case start, body, afterCommand }

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            // "A sequence of one or more newlines may appear in a list to delimit
            // commands, equivalent to a semicolon."
            if parser.isNewline { return .next }
            if requireNonEmpty, parser.isTerminator(terminators) || parser.current.isEndOfInput { throw parser.unexpected() }
            state = .body
            return .again
        case .body:
            if parser.isNewline { return .next }
            if parser.current.isEndOfInput || parser.isTerminator(terminators) { return .done(.program(BashProgram(commands: commands))) }
            parser.frames.append(CompleteFrame())
            state = .afterCommand
            return .again
        case .afterCommand:
            let (command, separated) = parser.completeResult
            commands.append(command)
            if separated || parser.isNewline {
                state = .body
                return .again
            }
            if !parser.current.isEndOfInput, !parser.isTerminator(terminators) { throw try parser.unexpectedAfterCommand() }
            return .done(.program(BashProgram(commands: commands)))
        }
    }
}

/// A list that may end with `&` or `;`.
final class CompleteFrame: BashParseFrame {
    enum State { case start, afterList, afterSeparator }
    var state: State = .start
    var start: BashSourcePosition?
    var list = BashAndOrList(first: BashPipeline(commands: [], position: BashSourcePosition(line: 0, column: 0)))
    var background = false
    var separated = false

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            start = parser.current.position
            parser.frames.append(AndOrFrame())
            state = .afterList
            return .again
        case .afterList:
            list = parser.andOrResult
            switch parser.current.kind {
            case .operator(.background):
                background = true
                separated = true
                state = .afterSeparator
                return .next
            case .operator(.semicolon):
                separated = true
                state = .afterSeparator
                return .next
            default:
                return .done(.complete(BashCompleteCommand(list: list, background: false, redirections: [], position: start!), separated: false))
            }
        case .afterSeparator:
            return .done(.complete(BashCompleteCommand(list: list, background: background, redirections: [], position: start!), separated: separated))
        }
    }
}

/// `pipeline [ ('&&' | '||') pipeline ] …`
final class AndOrFrame: BashParseFrame {
    enum State { case start, afterPipeline, afterOperator }
    var state: State = .start
    var list: BashAndOrList?
    var operator_: BashAndOr?

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            parser.frames.append(PipelineFrame())
            state = .afterPipeline
            return .again
        case .afterPipeline:
            let pipeline = parser.pipelineResult
            if let operator_ = operator_ {
                list?.rest.append((operator_, pipeline))
                self.operator_ = nil
            } else {
                list = BashAndOrList(first: pipeline)
            }
            switch parser.current.kind {
            case .operator(.and): operator_ = .and
            case .operator(.or): operator_ = .or
            default: return .done(.andOr(list!))
            }
            state = .afterOperator
            return .next
        case .afterOperator:
            if parser.isNewline { return .next }
            parser.frames.append(PipelineFrame())
            state = .afterPipeline
            return .again
        }
    }
}

/// `[time [-p]] [!] command1 [ | or |& command2 ] …`. `time` is a reserved word only
/// as the first word of a pipeline: after `|` it is an ordinary command.
final class PipelineFrame: BashParseFrame {
    enum State { case bangs, timeOptions, timeBangs, afterSequence, afterTimedSequence }
    var state: State = .bangs
    var bangPosition: BashSourcePosition?
    var negated = false
    var sawBang = false
    var timePosition: BashSourcePosition?
    var portable = false
    var sawEnd = false
    var innerBangPosition: BashSourcePosition?
    var innerNegated = false

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .bangs:
            if parser.isKeyword("!") {
                sawBang = true
                if bangPosition == nil { bangPosition = parser.current.position }
                negated.toggle()
                return .next
            }
            if sawBang, parser.endsList {
                // `! ;`, `! !`, `if ! ; then …`: there is nothing to negate, and bash takes it.
                return .done(.pipeline(BashPipeline(negated: negated, commands: [], position: bangPosition ?? parser.current.position)))
            }
            if parser.isKeyword("time") {
                timePosition = parser.current.position
                state = .timeOptions
                return .next
            }
            parser.frames.append(PipeSequenceFrame())
            state = .afterSequence
            return .again
        case .timeOptions:
            // `time [-p]`: `-p` selects the POSIX format and `--` ends the options, each at
            // most once. Bash 5.2 also drops a `-p` that is the first word of the pipeline
            // when `-p` was not an option (`time -- -p ls`).
            if case .word(let word) = parser.current.kind, word.keyword == "-p" || word.keyword == "--" {
                if word.keyword == "-p", !portable {
                    portable = true
                    return .next
                }
                if word.keyword == "--", !sawEnd {
                    sawEnd = true
                    return .next
                }
            }
            state = .timeBangs
            return .again
        case .timeBangs:
            if parser.isKeyword("!") {
                if innerBangPosition == nil { innerBangPosition = parser.current.position }
                innerNegated.toggle()
                return .next
            }
            if parser.endsList {
                // `time` by itself reports the shell's own times; `time !` times nothing, negated.
                let inner = innerNegated ? BashPipeline(negated: true, commands: [], position: innerBangPosition ?? timePosition!) : nil
                return finish(timed: inner)
            }
            parser.frames.append(PipeSequenceFrame())
            state = .afterTimedSequence
            return .again
        case .afterTimedSequence:
            let (commands, pipes, position) = parser.pipeSequenceResult
            // Negation applies to the timed pipeline.
            let inner = BashPipeline(negated: negated != innerNegated, commands: commands, pipes: pipes,
                                     position: innerBangPosition ?? position)
            return finish(timed: inner)
        case .afterSequence:
            let (commands, pipes, position) = parser.pipeSequenceResult
            return .done(.pipeline(BashPipeline(negated: negated, commands: commands, pipes: pipes, position: bangPosition ?? position)))
        }
    }

    private func finish(timed inner: BashPipeline?) -> BashStep {
        let statement = BashCompoundStatement(command: .timed(pipeline: inner, portable: portable))
        // `! time ls`: the negation is the timed pipeline's; `! time` keeps it here.
        let outerNegated = negated && inner == nil
        return .done(.pipeline(BashPipeline(negated: outerNegated, commands: [.compound(statement)], position: bangPosition ?? timePosition!)))
    }
}

/// `command1 [ | or |& command2 ] …`
final class PipeSequenceFrame: BashParseFrame {
    enum State { case start, afterCommand, afterPipe }
    var state: State = .start
    var commands: [BashCommand] = []
    var pipes: [BashPipe] = []
    var pipe: BashPipe?
    var position: BashSourcePosition?

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            position = parser.current.position
            parser.frames.append(CommandFrame(afterPipe: false))
            state = .afterCommand
            return .again
        case .afterCommand:
            commands.append(parser.commandResult)
            switch parser.current.kind {
            case .operator(.pipe): pipe = .standard
            case .operator(.outputAndErrorPipe): pipe = .outputAndError
            default: return .done(.pipeSequence(commands: commands, pipes: pipes, position: position!))
            }
            state = .afterPipe
            return .next
        case .afterPipe:
            if parser.isNewline { return .next }
            pipes.append(pipe!)
            pipe = nil
            parser.frames.append(CommandFrame(afterPipe: true))
            state = .afterCommand
            return .again
        }
    }
}

// MARK: - Commands

/// One command of a pipeline: a compound command with its redirections, or a simple command.
final class CommandFrame: BashParseFrame {
    enum State { case start, afterCompound, compoundRedirections, afterSimple }
    let afterPipe: Bool
    var state: State = .start
    var compound: BashCompoundCommand?
    var redirections: [BashRedirection] = []

    init(afterPipe: Bool) {
        self.afterPipe = afterPipe
    }

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            if afterPipe && parser.isKeyword("!") { throw parser.unexpected() }
            if let keyword = parser.keyword {
                switch keyword {
                case "if", "for", "while", "until", "case", "select", "[[", "function", "coproc", "{":
                    parser.pushCompoundFrame()
                    state = .afterCompound
                    return .again
                case "time":
                    // Only the first word of a pipeline: after `|`, `time` is an ordinary
                    // command (`echo hi | time cat`).
                    break
                default:
                    if BashTokenParser.misplacedKeywords.contains(keyword) { throw parser.unexpected() }
                }
            }
            switch parser.current.kind {
            case .operator(.leftParen):
                parser.pushCompoundFrame()
                state = .afterCompound
                return .again
            case .word, .redirection:
                parser.frames.append(SimpleCommandFrame())
                state = .afterSimple
                return .again
            default:
                throw parser.unexpected()
            }
        case .afterCompound:
            compound = parser.compoundResult
            state = .compoundRedirections
            return .again
        case .compoundRedirections:
            guard case .redirection(let redirection) = parser.current.kind else {
                return .done(.command(BashTokenParser.withRedirections(compound!, redirections)))
            }
            redirections.append(redirection)
            return .next
        case .afterSimple:
            return .done(parser.result!)
        }
    }
}

/// Words, assignments and redirections in any order; an assignment only before the
/// first word. `name() compound-command` defines a function when the name is the
/// first thing in the command.
final class SimpleCommandFrame: BashParseFrame {
    enum State {
        case start, loop, functionCheck, functionOpen, functionClose, functionBodyNewlines
        case afterFunctionBody, functionRedirections
    }
    var state: State = .start
    var position: BashSourcePosition?
    var assignments: [BashAssignment] = []
    var words: [BashWord] = []
    var redirections: [BashRedirection] = []
    var definition: BashFunctionDefinition?

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            position = parser.current.position
            state = .loop
            return .again
        case .loop:
            switch parser.current.kind {
            case .redirection(let redirection):
                redirections.append(redirection)
                return .next
            case .arithmetic:
                throw parser.unexpected()
            case .word(let word):
                if words.isEmpty, assignments.isEmpty, redirections.isEmpty, word.assignment == nil {
                    state = .functionCheck
                    return .peek(1)
                }
                return try append(word, parser)
            default:
                return .done(.command(.simple(BashSimpleCommand(assignments: assignments, words: words, redirections: redirections,
                                                                  position: position!))))
            }
        case .functionCheck:
            guard case .word(let word) = parser.current.kind else { fatalError("the word is still current") }
            if case .operator(.leftParen) = parser.stash.first?.kind {
                // `name(` begins a function definition, whatever follows the
                // parenthesis: bash takes it and wants `)` next, so `f (x)` fails at
                // `x` and `f (` at the end of the input at a newline. The name is kept
                // as the first word until the definition is built.
                words.append(word.word)
                state = .functionOpen
                return .next
            }
            state = .loop
            return try append(word, parser)
        case .functionOpen:
            state = .functionClose
            return .next
        case .functionClose:
            guard case .operator(.rightParen) = parser.current.kind else { throw parser.unexpectedRequired() }
            state = .functionBodyNewlines
            return .next
        case .functionBodyNewlines:
            // `f()<newline>{ …; }`: newlines may separate the header from the body.
            if parser.isNewline { return .next }
            parser.frames.append(FunctionBodyFrame())
            state = .afterFunctionBody
            return .again
        case .afterFunctionBody:
            definition = BashFunctionDefinition(name: words[0].plainText, body: parser.compoundResult, position: position!)
            state = .functionRedirections
            return .again
        case .functionRedirections:
            guard case .redirection(let redirection) = parser.current.kind else {
                return .done(.command(BashTokenParser.withRedirections(.function(definition!), redirections)))
            }
            redirections.append(redirection)
            return .next
        }
    }

    /// An assignment before the first word, or a word; the word is consumed (`.next`)
    /// and the loop goes on. A compound assignment that may not be written there is
    /// an error.
    private func append(_ word: BashLexedWord, _ parser: BashTokenParser) throws -> BashStep {
        if words.isEmpty, let assignment = word.assignment {
            if word.compoundAssignmentUnterminated {
                throw BashSyntaxError("unexpected EOF while looking for matching `)'", at: word.compoundParenPosition ?? word.position)
            }
            assignments.append(BashAssignment(name: assignment.name, value: parser.assignmentValue(assignment), append: assignment.append,
                                              position: word.position))
        } else if let assignment = word.assignment, assignment.compoundWords != nil {
            // `a=(x)` after a command name is a syntax error, except after the
            // assignment builtins, where bash accepts it among the arguments.
            if words.count >= 1, BashTokenParser.assignmentBuiltins.contains(words[0].plainText) {
                if word.compoundAssignmentUnterminated {
                    throw BashSyntaxError("unexpected EOF while looking for matching `)'", at: word.compoundParenPosition ?? word.position)
                }
                words.append(parser.assignmentValue(assignment))
            } else {
                throw BashSyntaxError("syntax error near unexpected token `('", at: word.compoundParenPosition ?? word.position)
            }
        } else {
            words.append(word.word)
        }
        return .next
    }
}

/// "The body of the function is the compound command": a group, a subshell, a loop,
/// a conditional, `[[ … ]]` or `(( … ))`. `function`, `coproc`, `time` and `!` are not
/// compound commands there (`foo() time ls` is a syntax error).
final class FunctionBodyFrame: BashParseFrame {
    var pushed = false

    func step(_ parser: BashTokenParser) throws -> BashStep {
        if pushed { return .done(.compound(parser.compoundResult)) }
        guard parser.startsCompoundCommand(parser.current) else { throw parser.unexpected() }
        parser.pushCompoundFrame()
        pushed = true
        return .again
    }
}

/// `(( expression ))`: arithmetic when the parenthesis that closes the inner one is
/// followed at once by another. Otherwise the text is `( ( … ) … )`, a subshell in a
/// subshell (`(( 1 ); echo; )`, which bash 5.2 accepts); but when a newline or the end
/// of the input follows that parenthesis (`(( 1 )`), bash wants `))` and names it.
final class ArithmeticCommandFrame: BashParseFrame {
    enum State { case start, scanned, afterText, afterSubshell }
    var state: State = .start

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            state = .scanned
            return .arithmetic(contentStart: parser.current.startIndex + 2, openPosition: parser.current.position, allowEmpty: false)
        case .scanned:
            let scan = parser.scan!
            if scan.complete {
                state = .afterText
                return try parser.takeArithmeticText(scan, at: parser.current.position)
            }
            guard let end = scan.end else { throw scan.unterminatedError(at: parser.current.position) }
            // `(( 1 )` at the end of a line: bash wants `))` and names the parenthesis it found.
            // `(())` and `(()` are subshells in a subshell, and fail as empty subshells do.
            if scan.content, parser.lexer.lineEnds(after: end.index) { throw scan.unmatchedParenthesisError() }
            parser.frames.append(SubshellFrame())
            state = .afterSubshell
            return .again
        case .afterText:
            return .done(.compound(.arithmetic(parser.arithmeticText)))
        case .afterSubshell:
            return .done(.compound(parser.compoundResult))
        }
    }
}

/// `( list )`: a subshell.
final class SubshellFrame: BashParseFrame {
    enum State { case start, body, afterBody, afterClose }
    var state: State = .start
    var body = BashProgram()

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            state = .body
            return .next
        case .body:
            parser.frames.append(ProgramFrame(terminators: [")"], requireNonEmpty: true))
            state = .afterBody
            return .again
        case .afterBody:
            body = parser.programResult
            guard case .operator(.rightParen) = parser.current.kind else { throw parser.unexpected() }
            state = .afterClose
            return .next
        case .afterClose:
            return .done(.compound(.subshell(body)))
        }
    }
}

/// `{ list; }`: the braces are reserved words, so they must stand alone.
final class BraceGroupFrame: BashParseFrame {
    enum State { case start, body, afterBody, afterClose }
    var state: State = .start
    var body = BashProgram()

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            state = .body
            return .next
        case .body:
            parser.frames.append(ProgramFrame(terminators: ["}"], requireNonEmpty: true))
            state = .afterBody
            return .again
        case .afterBody:
            body = parser.programResult
            guard parser.isKeyword("}") else { throw parser.unexpected() }
            state = .afterClose
            return .next
        case .afterClose:
            return .done(.compound(.group(body)))
        }
    }
}

/// `if list then list [elif list then list]… [else list] fi`
final class IfFrame: BashParseFrame {
    enum State { case start, condition, afterCondition, thenBody, elifCheck, elifCondition, afterElifCondition, elifBody, elseCheck, elseBody, afterElseBody, fiCheck, afterFi }
    var state: State = .start
    var branches: [BashConditionBranch] = []
    var condition = BashProgram()
    var elseBody: BashProgram?

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            state = .condition
            return .next
        case .condition:
            parser.frames.append(ProgramFrame(terminators: ["then"], requireNonEmpty: true))
            state = .afterCondition
            return .again
        case .afterCondition:
            condition = parser.programResult
            guard parser.isKeyword("then") else { throw parser.unexpected() }
            state = .thenBody
            return .next
        case .thenBody:
            parser.frames.append(ProgramFrame(terminators: ["elif", "else", "fi"], requireNonEmpty: true))
            state = .elifCheck
            return .again
        case .elifCheck:
            // The body that just completed (the `then` body, or an `elif` body) goes with
            // the condition read before it.
            branches.append(BashConditionBranch(condition: condition, body: parser.programResult))
            guard parser.isKeyword("elif") else {
                state = .elseCheck
                return .again
            }
            state = .elifCondition
            return .next
        case .elifCondition:
            parser.frames.append(ProgramFrame(terminators: ["then"], requireNonEmpty: true))
            state = .afterElifCondition
            return .again
        case .afterElifCondition:
            condition = parser.programResult
            guard parser.isKeyword("then") else { throw parser.unexpected() }
            state = .elifBody
            return .next
        case .elifBody:
            parser.frames.append(ProgramFrame(terminators: ["elif", "else", "fi"], requireNonEmpty: true))
            state = .elifCheck
            return .again
        case .elseCheck:
            guard parser.isKeyword("else") else {
                state = .fiCheck
                return .again
            }
            state = .elseBody
            return .next
        case .elseBody:
            parser.frames.append(ProgramFrame(terminators: ["fi"], requireNonEmpty: true))
            state = .afterElseBody
            return .again
        case .afterElseBody:
            elseBody = parser.programResult
            state = .fiCheck
            return .again
        case .fiCheck:
            guard parser.isKeyword("fi") else { throw parser.unexpected() }
            state = .afterFi
            return .next
        case .afterFi:
            return .done(.compound(.condition(branches: branches, elseBody: elseBody)))
        }
    }
}

/// `while` / `until cond do list done`
final class WhileFrame: BashParseFrame {
    enum State { case start, condition, afterCondition, body, afterBody, afterDone }
    let until: Bool
    var state: State = .start
    var condition = BashProgram()
    var body = BashProgram()

    init(until: Bool) {
        self.until = until
    }

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            state = .condition
            return .next
        case .condition:
            parser.frames.append(ProgramFrame(terminators: ["do"], requireNonEmpty: true))
            state = .afterCondition
            return .again
        case .afterCondition:
            condition = parser.programResult
            guard parser.isKeyword("do") else { throw parser.unexpected() }
            state = .body
            return .next
        case .body:
            parser.frames.append(ProgramFrame(terminators: ["done"], requireNonEmpty: true))
            state = .afterBody
            return .again
        case .afterBody:
            body = parser.programResult
            guard parser.isKeyword("done") else { throw parser.unexpected() }
            state = .afterDone
            return .next
        case .afterDone:
            return .done(.compound(.whileLoop(condition: condition, body: body, until: until)))
        }
    }
}

/// The commands up to `done`, which must have at least one.
final class LoopBodyFrame: BashParseFrame {
    enum State { case start, afterBody, afterDone }
    var state: State = .start
    var body = BashProgram()

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            parser.frames.append(ProgramFrame(terminators: ["done"], requireNonEmpty: true))
            state = .afterBody
            return .again
        case .afterBody:
            body = parser.programResult
            guard parser.isKeyword("done") else { throw parser.unexpected() }
            state = .afterDone
            return .next
        case .afterDone:
            return .done(.program(body))
        }
    }
}

/// The `in words ;` of `for` and `select`: nil when left out (`"$@"`). Bash allows
/// newlines before `in`, and an empty list before a newline (`for x in<newline>do …`),
/// but no word after that newline.
final class InWordsFrame: BashParseFrame {
    enum State { case skip, afterIn, words, end, doneWords, doneNil, skipToDo, doCheck }
    var state: State = .skip
    var words: [BashWord] = []

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .skip:
            if parser.isNewline { return .next }
            if parser.isKeyword("in") {
                state = .afterIn
                return .next
            }
            // `for x; do`, `for x do`, `for x<newline>do`: the words are `"$@"`.
            if case .operator(.semicolon) = parser.current.kind {
                state = .doneNil
                return .next
            }
            return .done(.inWords(nil))
        case .afterIn:
            if parser.isNewline {
                state = .skipToDo
                return .next
            }
            state = .words
            return .again
        case .words:
            guard case .word(let word) = parser.current.kind else {
                state = .end
                return .again
            }
            words.append(word.word)
            return .next
        case .end:
            // The list ends with `;` or a newline.
            if case .operator(.semicolon) = parser.current.kind {
                state = .doneWords
                return .next
            }
            if !parser.isNewline { throw parser.unexpected() }
            return .done(.inWords(words))
        case .doneWords:
            return .done(.inWords(words))
        case .doneNil:
            return .done(.inWords(nil))
        case .skipToDo:
            if parser.isNewline { return .next }
            state = .doCheck
            return .again
        case .doCheck:
            guard parser.isKeyword("do") else { throw parser.unexpected() }
            return .done(.inWords(words))
        }
    }
}

/// `for name [ [in words …] ; ] do commands ; done` and `for (( expr1 ; expr2 ; expr3 )) [;] do commands ; done`.
/// Bash also takes `for (( … )) { commands; }`, with the group as the body and no `do`.
final class ForFrame: BashParseFrame {
    enum State { case start, afterKeyword, scanned, afterText, afterSeparator, afterName, inWords, skipNewlines, doCheck, doBody, afterLoopBody, done, afterBraceBody }
    var state: State = .start
    var open: BashSourcePosition?
    var parts: (initial: String?, condition: String?, update: String?)?
    var variable = ""
    var words: [BashWord]?
    var hadSeparator = false
    var body = BashProgram()

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            state = .afterKeyword
            return .next
        case .afterKeyword:
            if case .operator(.leftParen) = parser.current.kind {
                // The C-style form has no variable.
                guard parser.lexer.scalar(at: parser.current.startIndex + 1) == "(" else { throw parser.unexpected() }
                open = parser.current.position
                state = .scanned
                return .arithmetic(contentStart: parser.current.startIndex + 2, openPosition: open!, allowEmpty: false)
            }
            guard case .word(let name) = parser.current.kind else { throw parser.unexpectedRequired() }
            variable = name.word.plainText
            state = .afterName
            return .next
        case .scanned:
            let scan = parser.scan!
            if scan.end == nil { throw scan.unterminatedError(at: open!) }
            // `for (( ; ; ) )`: bash wants `))` and names the parenthesis it found.
            guard scan.complete else { throw scan.unmatchedParenthesisError() }
            state = .afterText
            return try parser.takeArithmeticText(scan, at: open!)
        case .afterText:
            parts = try BashTokenParser.splitArithmeticFor(parser.arithmeticText, at: open!)
            if case .operator(.semicolon) = parser.current.kind {
                hadSeparator = true
                state = .afterSeparator
                return .next
            }
            state = .afterSeparator
            return .again
        case .afterSeparator:
            if parser.isNewline { return .next }
            if parser.isKeyword("{") {
                parser.frames.append(BraceGroupFrame())
                state = .afterBraceBody
                return .again
            }
            // After a `;` bash reads `((1))` as one arithmetic token and names its text,
            // as after any command; right after `))` it names the `(`.
            guard parser.isKeyword("do") else { throw hadSeparator ? try parser.unexpectedAfterCommand() : parser.unexpected() }
            state = .doBody
            return .next
        case .doBody:
            parser.frames.append(LoopBodyFrame())
            state = .afterLoopBody
            return .again
        case .afterBraceBody:
            // `{ list; }`: the braces are a reserved word, so the body is a group.
            guard case .group(let program) = parser.compoundResult else { fatalError("a brace group was pushed") }
            return .done(.compound(.loop(kind: .arithmetic(init: parts!.initial, condition: parts!.condition, update: parts!.update), body: program)))
        case .afterLoopBody:
            body = parser.programResult
            state = .done
            return .again
        case .done:
            let kind: BashLoopKind = parts.map { .arithmetic(init: $0.initial, condition: $0.condition, update: $0.update) }
                ?? .inValues(variable: variable, words: words)
            return .done(.compound(.loop(kind: kind, body: body)))
        case .afterName:
            parser.frames.append(InWordsFrame())
            state = .inWords
            return .again
        case .inWords:
            words = parser.inWordsResult
            state = .skipNewlines
            return .again
        case .skipNewlines:
            if parser.isNewline { return .next }
            state = .doCheck
            return .again
        case .doCheck:
            guard parser.isKeyword("do") else { throw parser.unexpected() }
            state = .doBody
            return .next
        }
    }
}

/// `select name [in words …]; do commands ; done`: the syntax of `for`, without the
/// arithmetic form.
final class SelectFrame: BashParseFrame {
    enum State { case start, afterKeyword, afterName, inWords, skipNewlines, doCheck, doBody, afterLoopBody }
    var state: State = .start
    var variable = ""
    var words: [BashWord]?

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            state = .afterKeyword
            return .next
        case .afterKeyword:
            guard case .word(let name) = parser.current.kind else { throw parser.unexpectedRequired() }
            variable = name.word.plainText
            state = .afterName
            return .next
        case .afterName:
            parser.frames.append(InWordsFrame())
            state = .inWords
            return .again
        case .inWords:
            words = parser.inWordsResult
            state = .skipNewlines
            return .again
        case .skipNewlines:
            if parser.isNewline { return .next }
            state = .doCheck
            return .again
        case .doCheck:
            guard parser.isKeyword("do") else { throw parser.unexpected() }
            state = .doBody
            return .next
        case .doBody:
            parser.frames.append(LoopBodyFrame())
            state = .afterLoopBody
            return .again
        case .afterLoopBody:
            return .done(.compound(.select(variable: variable, words: words, body: parser.programResult)))
        }
    }
}

/// `case word in [ [(] pattern [| pattern]…) command-list ;;]… esac`. Each clause ends
/// with `;;`, `;&` or `;;&`; the last one may have no terminator; a clause may have no
/// commands. A clause's patterns are its `|`-separated words, each of which matches
/// on its own.
final class CaseFrame: BashParseFrame {
    enum State {
        case start, afterKeyword, afterWord, inCheck, itemStart, afterOpenParen, pattern, afterPattern, bodyNewlines
        case body, afterBody, terminator, afterTerminator, esacCheck, afterEsac
    }
    var state: State = .start
    var word = BashWord([])
    var items: [BashCaseItem] = []
    /// The pattern words of the clause being read; `|` separates them.
    var alternatives: [BashWord] = []
    var body: BashProgram?

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            state = .afterKeyword
            return .next
        case .afterKeyword:
            guard case .word(let word) = parser.current.kind else { throw parser.unexpectedRequired() }
            self.word = word.word
            state = .afterWord
            return .next
        case .afterWord:
            if parser.isNewline { return .next }
            state = .inCheck
            return .again
        case .inCheck:
            guard parser.isKeyword("in") else { throw parser.unexpected() }
            state = .itemStart
            return .next
        case .itemStart:
            if parser.isNewline { return .next }
            if parser.isKeyword("esac") || parser.current.isEndOfInput {
                state = .esacCheck
                return .again
            }
            if case .operator(.leftParen) = parser.current.kind {
                state = .afterOpenParen
                return .next
            }
            state = .pattern
            return .again
        case .afterOpenParen:
            state = .pattern
            return .again
        case .pattern:
            guard case .word(let pattern) = parser.current.kind else { throw parser.unexpected() }
            alternatives.append(pattern.word)
            state = .afterPattern
            return .next
        case .afterPattern:
            guard case .operator(.pipe) = parser.current.kind else {
                guard case .operator(.rightParen) = parser.current.kind else { throw parser.unexpectedRequired() }
                state = .bodyNewlines
                return .next
            }
            state = .pattern
            return .next
        case .bodyNewlines:
            if parser.isNewline { return .next }
            state = .body
            return .again
        case .body:
            switch parser.current.kind {
            case .operator(.caseSeparator), .operator(.caseFallThrough), .operator(.caseContinueMatching):
                body = nil
                state = .terminator
                return .again
            default:
                if parser.isKeyword("esac") {
                    body = nil
                    state = .terminator
                    return .again
                }
                parser.frames.append(ProgramFrame(terminators: [";;", ";&", ";;&", "esac"], requireNonEmpty: false))
                state = .afterBody
                return .again
            }
        case .afterBody:
            body = parser.programResult
            state = .terminator
            return .again
        case .terminator:
            var terminator = BashCaseTerminator.break
            var terminated = false
            switch parser.current.kind {
            case .operator(.caseFallThrough):
                terminator = .fallThrough
                terminated = true
            case .operator(.caseContinueMatching):
                terminator = .continueMatching
                terminated = true
            case .operator(.caseSeparator):
                terminated = true
            default:
                break
            }
            items.append(BashCaseItem(patterns: [alternatives], body: body, terminator: terminator))
            alternatives = []
            body = nil
            if terminated {
                state = .afterTerminator
                return .next
            }
            state = .itemStart
            return .again
        case .afterTerminator:
            state = .itemStart
            return .again
        case .esacCheck:
            guard parser.isKeyword("esac") else { throw parser.unexpected() }
            state = .afterEsac
            return .next
        case .afterEsac:
            return .done(.compound(.match(word: word, items: items)))
        }
    }
}

/// `function fname [()] compound-command [redirections]`: after `function` any word is
/// the name (reserved words are not reserved there), but `((` is not a word.
final class FunctionFrame: BashParseFrame {
    enum State { case start, name, afterName, closeParen, bodyNewlines, afterBody }
    var state: State = .start
    var position: BashSourcePosition?
    var name = ""

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            position = parser.current.position
            state = .name
            return .next
        case .name:
            guard case .word(let word) = parser.current.kind else { throw parser.unexpectedRequired() }
            name = word.word.plainText
            state = .afterName
            return .next
        case .afterName:
            if case .operator(.leftParen) = parser.current.kind {
                state = .closeParen
                return .next
            }
            state = .bodyNewlines
            return .again
        case .closeParen:
            guard case .operator(.rightParen) = parser.current.kind else { throw parser.unexpectedRequired() }
            state = .bodyNewlines
            return .next
        case .bodyNewlines:
            // `function f ()<newline>{ …; }`: newlines may separate the header from the body.
            if parser.isNewline { return .next }
            parser.frames.append(FunctionBodyFrame())
            state = .afterBody
            return .again
        case .afterBody:
            return .done(.compound(.function(BashFunctionDefinition(name: name, body: parser.compoundResult, position: position!))))
        }
    }
}

/// `coproc [NAME] command`: the word after `coproc` is the name when it is a plain
/// word (not an assignment, not a reserved word but `time`, which bash does not reserve
/// there) and a compound command follows it; "if command is a simple command, NAME is
/// not allowed" and the coprocess is named COPROC.
final class CoprocFrame: BashParseFrame {
    enum State { case start, afterKeyword, peeking, afterPeek, afterNameNewlines, dispatch, afterBody, afterSimple }
    var state: State = .start
    var name: String?
    /// How far past `current` the lookahead has gone, newlines not counting.
    var peekDistance = 1

    func step(_ parser: BashTokenParser) throws -> BashStep {
        switch state {
        case .start:
            state = .afterKeyword
            return .next
        case .afterKeyword:
            if parser.current.isEndOfInput || parser.isNewline { throw parser.unexpectedRequired() }
            if case .word(let word) = parser.current.kind, word.assignment == nil, !parser.isCompoundKeyword(word.keyword),
               word.keyword == "time" || !BashTokenParser.reservedWords.contains(word.keyword ?? "") {
                state = .peeking
                return .again
            }
            state = .dispatch
            return .again
        case .peeking:
            // The first token after the word that is not a newline.
            if parser.stash.count < peekDistance { return .peek(peekDistance) }
            if case .newline = parser.stash[peekDistance - 1].kind {
                peekDistance += 1
                return .again
            }
            state = .afterPeek
            return .again
        case .afterPeek:
            if parser.startsCompoundCommand(parser.stash[peekDistance - 1]) {
                guard case .word(let word) = parser.current.kind else { fatalError("the name is still current") }
                name = word.word.plainText
                state = .afterNameNewlines
                return .next
            }
            state = .dispatch
            return .again
        case .afterNameNewlines:
            if parser.isNewline { return .next }
            state = .dispatch
            return .again
        case .dispatch:
            if parser.startsCompoundCommand(parser.current) {
                parser.frames.append(FunctionBodyFrame())
                state = .afterBody
                return .again
            }
            if let keyword = parser.keyword, keyword != "time", BashTokenParser.reservedWords.contains(keyword) {
                throw parser.unexpected()
            }
            // A simple command, or assignments alone (`coproc a=1`): the coprocess is named
            // COPROC. The tree has no form for a simple command as a coprocess body, so
            // it is wrapped in a group.
            parser.frames.append(SimpleCommandFrame())
            state = .afterSimple
            return .again
        case .afterBody:
            return .done(.compound(.coprocess(name: name, body: parser.compoundResult)))
        case .afterSimple:
            guard case .simple(let simple) = parser.commandResult, !(simple.words.isEmpty && simple.assignments.isEmpty) else { throw parser.unexpected() }
            let complete = BashCompleteCommand(list: BashAndOrList(first: .single(.simple(simple), position: simple.position)), position: simple.position)
            return .done(.compound(.coprocess(name: nil, body: .group(BashProgram(commands: [complete])))))
        }
    }
}
