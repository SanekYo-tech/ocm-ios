import Foundation

// MARK: - Character helpers shared by the tokenizer and the word splitter

func isShellSpace(_ scalar: Unicode.Scalar) -> Bool {
    scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
}

func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x61...0x7A, 0x41...0x5A:
        return true
    default:
        return false
    }
}

func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
    (0x30...0x39).contains(scalar.value)
}

func isNameStart(_ scalar: Unicode.Scalar) -> Bool {
    isASCIILetter(scalar) || scalar == "_"
}

func isNameChar(_ scalar: Unicode.Scalar) -> Bool {
    isNameStart(scalar) || isASCIIDigit(scalar)
}

func stringFromScalars(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
    var view = String.UnicodeScalarView()
    view.append(contentsOf: scalars)
    return String(view)
}

// MARK: - Model

/// A leading `NAME=value` word of a command (`FOO=bar cmd`).
public struct ShellAssignment: Sendable, Equatable {
    public let name: String
    /// The value exactly as written, quotes preserved. Dequote and expand it
    /// with `WordSplitter.argv(_:environment:)` when the value is needed.
    public let value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// One command exactly as it was written in the script.
public struct ShellCommand: Sendable, Equatable {
    /// The command with quotes preserved, line continuations and comments
    /// removed, and surrounding whitespace trimmed. This is what an external
    /// executor receives.
    public var text: String
    /// The first non-assignment word with quotes removed; `""` when the command
    /// consists of assignments only.
    public var name: String
    /// Contains a single `|` (not `||`).
    public var hasPipe: Bool
    /// Contains `>`, `>>`, `<`, `2>&1` or `&>`.
    public var hasRedirect: Bool
    /// Ends with a single `&` (not `&&`).
    public var hasBackground: Bool
    /// Body of the heredoc that followed the command line, if any.
    public var stdin: String?
    /// Leading `NAME=value` words.
    public var assignments: [ShellAssignment]

    public init(text: String,
                name: String? = nil,
                hasPipe: Bool = false,
                hasRedirect: Bool = false,
                hasBackground: Bool = false,
                stdin: String? = nil,
                assignments: [ShellAssignment]? = nil) {
        let head = ScriptTokenizer.head(of: text)
        self.text = text
        self.name = name ?? head.name
        self.hasPipe = hasPipe
        self.hasRedirect = hasRedirect
        self.hasBackground = hasBackground
        self.stdin = stdin
        self.assignments = assignments ?? head.assignments
    }

    /// `text` without its leading `NAME=value` words (`""` when the command
    /// consists of assignments only). Executors that cannot parse a
    /// `NAME=value` prefix should receive this.
    public var textWithoutAssignments: String {
        let head = ScriptTokenizer.head(of: text)
        return String(text[head.argumentsStart...])
    }
}

/// A script after tokenizing: commands separated by the list operators.
public enum ShellToken: Sendable, Equatable {
    case command(ShellCommand)
    /// `&&`: run the next command only after a success.
    case and
    /// `||`: run the next command only after a failure.
    case or
    /// `;` or a newline: always run the next command.
    case seq
}

/// Syntax the tokenizer refuses before anything executes.
public enum ShellSyntaxError: Error, Equatable, Sendable {
    case unterminatedQuote
    /// A `$(…)`, `` `…` `` or `$((…))` that never closes.
    case unterminatedSubstitution
    case unsupportedGrouping
    case unterminatedHeredoc

    /// App-level message (Russian).
    public var message: String {
        switch self {
        case .unterminatedQuote:
            return "незакрытая кавычка"
        case .unterminatedSubstitution:
            return "незакрытая подстановка `$(…)` или `` `…` ``"
        case .unsupportedGrouping:
            return "группировка команд не поддерживается"
        case .unterminatedHeredoc:
            return "heredoc не закрыт"
        }
    }
}

// MARK: - Tokenizer

/// Turns script text into `[ShellToken]`.
///
/// The tokenizer only decides where commands begin and end. It keeps each
/// command's text verbatim (quotes included), records the pipe, redirect and
/// background flags, attaches heredoc bodies, and splits off leading
/// `NAME=value` words. A `$(…)`, `` `…` `` or `$((…))` is part of its word: the
/// tokenizer steps over the whole construct, so nothing in it is read as an
/// operator, and leaves it to the runner. Anything it cannot represent safely
/// (groups, unterminated quotes, substitutions or heredocs) is an error, so
/// that nothing executes.
public enum ScriptTokenizer {
    /// `heredocBodies` are bodies an earlier tokenization of the same text already read
    /// (a command that was expanded after it was tokenized): the n-th heredoc of
    /// `script` takes the n-th of them instead of reading the lines that follow.
    public static func tokenize(_ script: String, heredocBodies: [String] = []) throws -> [ShellToken] {
        var scanner = TokenScanner()
        return try scanner.scan(script, heredocBodies: heredocBodies)
    }

    /// The command name, the leading assignment words of `text`, and where the
    /// rest of the command line begins.
    static func head(of text: String) -> (name: String,
                                          assignments: [ShellAssignment],
                                          argumentsStart: String.Index) {
        var assignments: [ShellAssignment] = []
        var name = ""
        var argumentsStart = text.endIndex
        for word in rawWords(text) {
            if let assignment = assignmentWord(word.raw) {
                assignments.append(assignment)
                continue
            }
            name = WordSplitter.literal(word.raw).first ?? word.raw
            argumentsStart = word.range.lowerBound
            break
        }
        return (name, assignments, argumentsStart)
    }

    /// A word of a command line exactly as written, and where it is in the line.
    struct Word {
        let raw: String
        let range: Range<String.Index>
    }

    /// Quote-aware split into raw words (quotes and escapes preserved). A `$(…)`,
    /// `` `…` `` or `$((…))` is one piece of its word, whatever it contains.
    static func rawWords(_ text: String) -> [Word] {
        let scalars = Array(text.unicodeScalars)
        var words: [Word] = []
        var current: [Unicode.Scalar] = []
        var start = 0
        var quote: Unicode.Scalar? = nil
        var i = 0
        func endWord(_ end: Int) {
            guard !current.isEmpty else { return }
            let lower = text.unicodeScalars.index(text.startIndex, offsetBy: start)
            let upper = text.unicodeScalars.index(text.startIndex, offsetBy: end)
            words.append(Word(raw: stringFromScalars(current[...]), range: lower..<upper))
            current = []
        }
        while i < scalars.count {
            let c = scalars[i]
            if quote == nil, isShellSpace(c) {
                endWord(i)
                i += 1
                continue
            }
            if current.isEmpty {
                start = i
            }
            if let active = quote {
                // `$(…)` and `` `…` `` inside double quotes are stepped over as a whole.
                if active == "\"", let end = Substitution.spanEnd(scalars, at: i) {
                    current.append(contentsOf: scalars[i..<end])
                    i = end
                    continue
                }
                current.append(c)
                if c == "\\", active == "\"", i + 1 < scalars.count {
                    current.append(scalars[i + 1])
                    i += 2
                    continue
                }
                if c == active { quote = nil }
                i += 1
                continue
            }
            if c == "'" || c == "\"" {
                quote = c
                current.append(c)
                i += 1
                continue
            }
            if c == "\\", i + 1 < scalars.count {
                current.append(c)
                current.append(scalars[i + 1])
                i += 2
                continue
            }
            if let end = Substitution.spanEnd(scalars, at: i) {
                current.append(contentsOf: scalars[i..<end])
                i = end
                continue
            }
            current.append(c)
            i += 1
        }
        endWord(scalars.count)
        return words
    }

    /// `NAME=value`, where `NAME` is unquoted `[A-Za-z_][A-Za-z0-9_]*`.
    private static func assignmentWord(_ raw: String) -> ShellAssignment? {
        let scalars = Array(raw.unicodeScalars)
        guard let first = scalars.first, isNameStart(first) else { return nil }
        var i = 1
        while i < scalars.count, isNameChar(scalars[i]) {
            i += 1
        }
        guard i < scalars.count, scalars[i] == "=" else { return nil }
        return ShellAssignment(name: stringFromScalars(scalars[0..<i]),
                               value: stringFromScalars(scalars[(i + 1)...]))
    }
}

/// Single-pass scanner implementing `ScriptTokenizer.tokenize`.
private struct TokenScanner {
    private struct PendingHeredoc {
        var owner: Int?
        let delimiter: String
        let stripTabs: Bool
    }

    private static let heredocTerminators: Set<Unicode.Scalar> = [
        ";", "&", "|", "<", ">", "(", ")", "`", "\n", "\r", " ", "\t", "$", "\\", "\"", "'",
    ]

    private var scalars: [Unicode.Scalar] = []
    private var index = 0
    private var quote: Unicode.Scalar? = nil
    private var text: [Unicode.Scalar] = []
    /// A non-space character has been appended to the current command.
    private var started = false
    /// The next character would start a new word (where `#` begins a comment).
    private var atWordStart = true
    /// The previous scalar was appended as a backslash escape, which makes a
    /// following `(` part of the word (`echo \$(ls)`).
    private var lastWasEscaped = false
    private var hasPipe = false
    private var hasRedirect = false
    private var hasBackground = false
    private var tokens: [ShellToken] = []
    private var heredocs: [PendingHeredoc] = []
    /// Bodies of heredocs already read elsewhere, taken in order by `consumeHeredocs`.
    private var preReadBodies: [String] = []

    mutating func scan(_ script: String, heredocBodies: [String]) throws -> [ShellToken] {
        scalars = Array(script.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars)
        preReadBodies = heredocBodies
        while index < scalars.count {
            let c = scalars[index]
            if let active = quote {
                try scanQuoted(active, c)
                continue
            }
            switch c {
            case "'":
                quote = "'"
                append(c)
            case "\"":
                quote = "\""
                append(c)
            case "\\":
                started = true
                if index + 1 < scalars.count, scalars[index + 1] == "\n" {
                    // Line continuation: removed.
                    index += 2
                    lastWasEscaped = false
                } else if index + 1 < scalars.count {
                    text.append(c)
                    text.append(scalars[index + 1])
                    index += 2
                    atWordStart = false
                    lastWasEscaped = true
                } else {
                    text.append(c)
                    index += 1
                    atWordStart = false
                    lastWasEscaped = false
                }
            case "\n":
                try endStatement()
            case ";":
                flushCommand()
                emit(.seq)
                index += 1
            case "&":
                if index + 1 < scalars.count, scalars[index + 1] == "&" {
                    flushCommand()
                    emit(.and)
                    index += 2
                } else if index + 1 < scalars.count, scalars[index + 1] == ">" {
                    // `&>` is a redirect, not a background operator. Both
                    // characters are kept as written.
                    hasRedirect = true
                    text.append(c)
                    text.append(scalars[index + 1])
                    index += 2
                    started = true
                    atWordStart = false
                    lastWasEscaped = false
                } else if let last = text.last, last == ">" || last == "<" {
                    // `>&` / `<&`: file-descriptor duplication.
                    append(c)
                } else {
                    hasBackground = true
                    text.append(c)
                    index += 1
                    started = true
                    atWordStart = true
                    lastWasEscaped = false
                }
            case "|":
                if index + 1 < scalars.count, scalars[index + 1] == "|" {
                    flushCommand()
                    emit(.or)
                    index += 2
                } else {
                    hasPipe = true
                    text.append(c)
                    index += 1
                    started = true
                    atWordStart = true
                    lastWasEscaped = false
                }
            case "<":
                try scanInputRedirect()
            case ">":
                hasRedirect = true
                append(c)
            case "#":
                if atWordStart {
                    skipToEndOfLine()
                } else {
                    append(c)
                }
            case "$" where index + 1 < scalars.count && scalars[index + 1] == "(":
                try appendSubstitution(Substitution.parenthesizedEnd(scalars, at: index))
            case "`":
                try appendSubstitution(Substitution.backquoteEnd(scalars, at: index))
            case "$":
                append(c)
            case "(":
                // Unquoted `(` is a group or a substitution unless it continues
                // an escaped word (`echo \$(ls)`).
                guard lastWasEscaped else { throw ShellSyntaxError.unsupportedGrouping }
                append(c)
            case "{":
                guard started else { throw ShellSyntaxError.unsupportedGrouping }
                append(c)
            default:
                text.append(c)
                index += 1
                lastWasEscaped = false
                if isShellSpace(c) {
                    atWordStart = true
                } else {
                    started = true
                    atWordStart = false
                }
            }
        }
        if quote != nil {
            throw ShellSyntaxError.unterminatedQuote
        }
        flushCommand()
        try consumeHeredocs()
        // `a &&` with nothing after it: the dangling operator separates nothing.
        if let last = tokens.last, TokenScanner.isListOperator(last) {
            tokens.removeLast()
        }
        return tokens
    }

    private static func isListOperator(_ token: ShellToken) -> Bool {
        switch token {
        case .command:
            return false
        case .and, .or, .seq:
            return true
        }
    }

    // MARK: Quoted text

    /// Consumes the scalar at `index` while inside quotes (two, when the
    /// scalar is a backslash escape inside double quotes).
    private mutating func scanQuoted(_ active: Unicode.Scalar, _ c: Unicode.Scalar) throws {
        if active == "'" {
            // Nothing is special inside single quotes, not even a backslash.
            text.append(c)
            lastWasEscaped = false
            if c == "'" { quote = nil }
            index += 1
            return
        }
        // Inside double quotes a backslash escapes only `$`, `` ` ``, `"` and
        // `\`, and joins lines before a newline. The escape is kept as written;
        // the escaped character is never special.
        if c == "\\" {
            if index + 1 < scalars.count, scalars[index + 1] == "\n" {
                // Trailing backslash inside double quotes joins the lines.
                index += 2
                lastWasEscaped = false
                return
            }
            if index + 1 < scalars.count {
                text.append(c)
                text.append(scalars[index + 1])
                index += 2
                lastWasEscaped = true
                return
            }
            text.append(c)
            index += 1
            lastWasEscaped = false
            return
        }
        // `$(…)`, `` `…` `` and `$((…))` stay inside the quotes as a whole; one that never
        // closes is an error, not a literal `$`.
        if c == "`" || (c == "$" && index + 1 < scalars.count && scalars[index + 1] == "(") {
            try appendSubstitution(Substitution.spanEnd(scalars, at: index))
            return
        }
        text.append(c)
        lastWasEscaped = false
        if c == "\"" { quote = nil }
        index += 1
    }

    /// Copies a whole `$(…)`, `` `…` `` or `$((…))` into the command as written: what is
    /// inside is tokenized when the command runs, not here. `end` is nil when the
    /// construct never closes, which is an error.
    private mutating func appendSubstitution(_ end: Int?) throws {
        guard let end else { throw ShellSyntaxError.unterminatedSubstitution }
        text.append(contentsOf: scalars[index..<end])
        index = end
        started = true
        atWordStart = false
        lastWasEscaped = false
    }

    // MARK: Heredocs

    /// Consumes a `<`; recognises `<<EOF`, `<<-EOF`, `<<'EOF'` and `<<"EOF"`.
    private mutating func scanInputRedirect() throws {
        if index + 1 < scalars.count, scalars[index + 1] == "<", let heredoc = parseHeredoc() {
            for scalar in scalars[index..<heredoc.end] {
                text.append(scalar)
            }
            heredocs.append(PendingHeredoc(owner: nil, delimiter: heredoc.delimiter, stripTabs: heredoc.stripTabs))
            hasRedirect = true
            index = heredoc.end
            started = true
            atWordStart = false
            lastWasEscaped = false
            return
        }
        hasRedirect = true
        append("<")
    }

    private func parseHeredoc() -> (delimiter: String, stripTabs: Bool, end: Int)? {
        var cursor = index + 2
        var stripTabs = false
        if cursor < scalars.count, scalars[cursor] == "-" {
            stripTabs = true
            cursor += 1
        }
        while cursor < scalars.count, scalars[cursor] == " " || scalars[cursor] == "\t" {
            cursor += 1
        }
        guard cursor < scalars.count else { return nil }
        var delimiter: String
        if scalars[cursor] == "'" || scalars[cursor] == "\"" {
            let closing = scalars[cursor]
            var end = cursor + 1
            while end < scalars.count, scalars[end] != closing {
                end += 1
            }
            guard end < scalars.count else { return nil }
            delimiter = stringFromScalars(scalars[(cursor + 1)..<end])
            cursor = end + 1
        } else {
            var end = cursor
            while end < scalars.count, !TokenScanner.heredocTerminators.contains(scalars[end]) {
                end += 1
            }
            delimiter = stringFromScalars(scalars[cursor..<end])
            cursor = end
        }
        guard !delimiter.isEmpty else { return nil }
        return (delimiter, stripTabs, cursor)
    }

    /// Reads the bodies of the heredocs attached to the line that just ended.
    /// The first body line starts at `index`.
    private mutating func consumeHeredocs() throws {
        guard !heredocs.isEmpty else { return }
        var position = index
        for heredoc in heredocs {
            var body = ""
            var terminated = false
            if let ready = preReadBodies.first {
                // Already read by an earlier tokenization: the lines after this one are not its body.
                body = ready
                terminated = true
                preReadBodies.removeFirst()
            }
            while !terminated, position < scalars.count {
                var lineEnd = position
                while lineEnd < scalars.count, scalars[lineEnd] != "\n" {
                    lineEnd += 1
                }
                var line = stringFromScalars(scalars[position..<lineEnd])
                position = lineEnd + 1
                if heredoc.stripTabs {
                    while line.hasPrefix("\t") {
                        line.removeFirst()
                    }
                }
                if line == heredoc.delimiter {
                    terminated = true
                    break
                }
                body += line + "\n"
            }
            guard terminated else { throw ShellSyntaxError.unterminatedHeredoc }
            if let owner = heredoc.owner, tokens.indices.contains(owner),
               case .command(var command) = tokens[owner] {
                command.stdin = body
                tokens[owner] = .command(command)
            }
        }
        heredocs.removeAll()
        index = min(position, scalars.count)
    }

    // MARK: Statements

    /// A newline ended the line: finish the command, consume heredoc bodies, separate.
    private mutating func endStatement() throws {
        index += 1
        flushCommand()
        emit(.seq)
        try consumeHeredocs()
    }

    /// Emits the command being collected, if it is not empty.
    private mutating func flushCommand() {
        let commandText = TokenScanner.trimmed(text)
        let pipe = hasPipe
        let redirect = hasRedirect
        let background = hasBackground
        text.removeAll(keepingCapacity: true)
        started = false
        atWordStart = true
        lastWasEscaped = false
        hasPipe = false
        hasRedirect = false
        hasBackground = false
        guard !commandText.isEmpty else { return }
        let head = ScriptTokenizer.head(of: commandText)
        let command = ShellCommand(text: commandText,
                                   name: head.name,
                                   hasPipe: pipe,
                                   hasRedirect: redirect,
                                   hasBackground: background,
                                   stdin: nil,
                                   assignments: head.assignments)
        tokens.append(.command(command))
        let tokenIndex = tokens.count - 1
        for i in heredocs.indices where heredocs[i].owner == nil {
            heredocs[i].owner = tokenIndex
        }
    }

    /// List operators are only meaningful between two commands: a leading or
    /// doubled operator is dropped together with its empty statement.
    private mutating func emit(_ token: ShellToken) {
        guard let last = tokens.last, case .command = last else { return }
        tokens.append(token)
    }

    private mutating func append(_ scalar: Unicode.Scalar) {
        text.append(scalar)
        index += 1
        started = true
        atWordStart = false
        lastWasEscaped = false
    }

    private mutating func skipToEndOfLine() {
        while index < scalars.count, scalars[index] != "\n" {
            index += 1
        }
    }

    private static func trimmed(_ buffer: [Unicode.Scalar]) -> String {
        var start = 0
        var end = buffer.count
        while start < end, isShellSpace(buffer[start]) {
            start += 1
        }
        while end > start, isShellSpace(buffer[end - 1]) {
            end -= 1
        }
        return stringFromScalars(buffer[start..<end])
    }
}
