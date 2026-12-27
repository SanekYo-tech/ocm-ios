import Foundation

// The lexer reads the script as tokens for the parser. It knows nothing of command
// position: a word is a word, and the parser decides whether `if`, `[[` or `{` are
// reserved words there. This keeps the lexer free of context, which is what lets it
// read ahead to the end of a line when a here-document asks for a body.

/// A control operator, as bash's manual defines it: a newline or `||`, `&&`, `&`, `;`,
/// `;;`, `;&`, `;;&`, `|`, `|&`, `(`, `)`. `;;`, `;&` and `;;&` are recognised
/// everywhere and rejected outside a `case` by the parser, as bash does.
enum BashOperator: String {
    case pipe = "|"
    case outputAndErrorPipe = "|&"
    case and = "&&"
    case or = "||"
    case background = "&"
    case semicolon = ";"
    case caseSeparator = ";;"
    case caseFallThrough = ";&"
    case caseContinueMatching = ";;&"
    case leftParen = "("
    case rightParen = ")"
}

/// A word as the lexer read it, with what the parser needs to know about its form.
struct BashLexedWord {
    var parts: [BashWordPart]
    var position: BashSourcePosition
    var startIndex: Int
    /// Some part of the word was quoted or escaped: it is never a reserved word then.
    /// The manual: reserved words "are recognized as reserved when unquoted".
    var isQuoted: Bool
    /// The `name=` or `name+=` the word begins with, when it begins with one.
    var assignment: BashLexedAssignment?
    /// Where the parenthesis of a compound assignment `name=(…)` is, for error messages.
    var compoundParenPosition: BashSourcePosition?
    /// The `)` of a compound assignment was not found; whether that is an error is for the
    /// parser to say (`echo a=(x` fails at the `(`, `a=(x` at the end of the input).
    var compoundAssignmentUnterminated = false

    /// The text of the word when it is one unquoted run of characters: the form a
    /// reserved word must have. `if`, `[[`, `{`, `!` … or nil.
    var keyword: String? {
        guard !isQuoted, assignment == nil, parts.count == 1, case .literal(let text) = parts[0] else { return nil }
        return text
    }

    init(parts: [BashWordPart], position: BashSourcePosition, startIndex: Int, isQuoted: Bool, assignment: BashLexedAssignment?,
         compoundParenPosition: BashSourcePosition? = nil, compoundAssignmentUnterminated: Bool = false) {
        self.parts = parts
        self.position = position
        self.startIndex = startIndex
        self.isQuoted = isQuoted
        self.assignment = assignment
        self.compoundParenPosition = compoundParenPosition
        self.compoundAssignmentUnterminated = compoundAssignmentUnterminated
    }

    /// The word as the tree sees it.
    var word: BashWord { BashWord(parts) }

    /// The descriptor of a redirection when the word is a bare number written right
    /// before `<` or `>`: `2>&1` (not `-2`, nor `"2"`).
    var descriptorPrefix: Int32? {
        guard !isQuoted, assignment == nil, parts.count == 1, case .literal(let text) = parts[0], !text.isEmpty,
              text.count <= 10, text.unicodeScalars.allSatisfy({ $0.isASCIIDigit }), let number = Int32(text) else { return nil }
        return number
    }
}

struct BashLexedAssignment {
    var name: String
    var append: Bool
    /// The parts of the word after the `=`.
    var valueParts: [BashWordPart]
    /// The words between the parentheses of a compound assignment, if any.
    var compoundWords: [BashWord]?
}

enum BashTokenKind {
    case word(BashLexedWord)
    case redirection(BashRedirection)
    case `operator`(BashOperator)
    /// `(( expression ))` at command position; the expression is kept as source text.
    case arithmetic(String)
    case newline
    case eof
}

struct BashToken {
    var kind: BashTokenKind
    var position: BashSourcePosition
    var startIndex: Int
    /// The index just after the token.
    var endIndex: Int

    /// The text bash names in "syntax error near unexpected token `X'".
    var text: String {
        switch kind {
        case .word(let word): return word.word.plainText
        case .redirection(let redirection): return redirection.operatorText
        case .operator(let op): return op.rawValue
        case .arithmetic: return "("
        case .newline: return "newline"
        case .eof: return "end of file"
        }
    }

    var isEndOfInput: Bool {
        if case .eof = kind { return true }
        return false
    }
}

/// A here-document whose body is still to be read from the lines after the current one.
final class BashPendingHeredoc {
    var redirection: BashRedirection
    /// The line the `<<` is on, for the error message.
    let startLine: Int
    let delimiter: String
    let stripTabs: Bool
    /// False when any part of the delimiter word is quoted: the body is then literal.
    /// The expander reads the same fact off the target word.
    let expands: Bool

    init(redirection: BashRedirection, startLine: Int, delimiter: String, stripTabs: Bool, expands: Bool) {
        self.redirection = redirection
        self.startLine = startLine
        self.delimiter = delimiter
        self.stripTabs = stripTabs
        self.expands = expands
    }
}

/// A position of the lexer in the scalar array, with the line and column it stands for.
struct BashLexerState {
    var index: Int
    var line: Int
    var column: Int
}

final class BashLexer {
    let scalars: [Unicode.Scalar]
    /// The `extglob` option: the extended pattern operators are recognised in words.
    let extendedGlobbing: Bool
    var index: Int
    var line: Int
    var column: Int
    var pendingHeredocs: [BashPendingHeredoc] = []
    /// Tokens read ahead of the parser: the rest of a line that asked for a here-document,
    /// or what a nested parse read beyond its closing parenthesis.
    var queued: [BashToken] = []
    var queuedStart = 0
    /// How many of the queued tokens came from a nested parse: those are stale when the
    /// text they were read from has been consumed since.
    var splicedTokens = 0
    /// Where to continue once `queued` is exhausted: after a here-document body that a
    /// nested parse read beyond its own closing parenthesis.
    var resume: BashLexerState?
    /// True while reading to the end of a line for a here-document.
    var isReadingAhead = false
    /// True while reading the right operand of `=~` in `[[ … ]]`: `(` and `)` are then
    /// word characters, so that `^(a)$` is one word.
    var isRegexOperand = false
    /// True while a `[[ … ]]` is being parsed: a here-document met there is an error, and
    /// its body is not read (`[[ a <<EOF ]]` names the operator, as bash does).
    var isConditional = false
    /// Inside a parse of `$( … )` or `<( … )`: the parentheses still open there. A
    /// run-ahead for a here-document stops at the `)` that closes the substitution, since
    /// the text beyond belongs to the word the outer lexer is still reading.
    var openParens = 0

    init(scalars: [Unicode.Scalar], extendedGlobbing: Bool = false) {
        self.scalars = scalars
        self.extendedGlobbing = extendedGlobbing
        index = 0
        line = 1
        column = 1
    }

    // MARK: Position

    var current: Unicode.Scalar? { index < scalars.count ? scalars[index] : nil }
    var next: Unicode.Scalar? { index + 1 < scalars.count ? scalars[index + 1] : nil }
    var position: BashSourcePosition { BashSourcePosition(line: line, column: column) }

    func scalar(at offset: Int) -> Unicode.Scalar? { offset < scalars.count ? scalars[offset] : nil }

    var state: BashLexerState { BashLexerState(index: index, line: line, column: column) }

    /// Jumps to a position whose line and column are known.
    func setState(_ state: BashLexerState) {
        index = state.index
        line = state.line
        column = state.column
    }

    /// Drops the queued tokens that start before `position`: they were read from text
    /// that has just been consumed as a whole.
    func discardTokens(before position: Int) {
        guard queuedStart < queued.count else {
            queued = []
            queuedStart = 0
            splicedTokens = 0
            return
        }
        let remaining = Array(queued[queuedStart...])
        let kept = remaining.filter { $0.startIndex >= position }
        splicedTokens = max(0, splicedTokens - (remaining.count - kept.count))
        queued = kept
        queuedStart = 0
    }

    @discardableResult
    func consume() -> Unicode.Scalar? {
        guard let scalar = current else { return nil }
        index += 1
        if scalar == "\n" {
            line += 1
            column = 1
        } else {
            column += 1
        }
        return scalar
    }

    /// Moves to `newIndex`, counting lines and columns.
    func advance(to newIndex: Int) {
        while index < newIndex { consume() }
    }

    func text(from start: Int, to end: Int) -> String {
        BashText.string(from: scalars[start..<end])
    }

    // MARK: State

    struct SavedState {
        var position: BashLexerState
        var pendingHeredocs: [BashPendingHeredoc]
        var queued: [BashToken]
        var queuedStart: Int
        var splicedTokens: Int
        var resume: BashLexerState?
        var isReadingAhead: Bool
        var isRegexOperand: Bool
        var openParens: Int
    }

    func saveState() -> SavedState {
        SavedState(position: BashLexerState(index: index, line: line, column: column), pendingHeredocs: pendingHeredocs,
                   queued: queued, queuedStart: queuedStart, splicedTokens: splicedTokens, resume: resume, isReadingAhead: isReadingAhead,
                   isRegexOperand: isRegexOperand, openParens: openParens)
    }

    func restoreState(_ state: SavedState) {
        index = state.position.index
        line = state.position.line
        column = state.position.column
        pendingHeredocs = state.pendingHeredocs
        queued = state.queued
        queuedStart = state.queuedStart
        splicedTokens = state.splicedTokens
        resume = state.resume
        isReadingAhead = state.isReadingAhead
        isRegexOperand = state.isRegexOperand
        openParens = state.openParens
    }

    func apply(_ state: BashLexerState) {
        advance(to: state.index)
        line = state.line
        column = state.column
    }

    // MARK: Tokens

    /// The next token for the parser.
    func nextToken() throws -> BashToken {
        // Tokens a nested parse read ahead are stale when the text they were read from
        // has been consumed since, by a word the outer lexer was still reading.
        while queuedStart < queued.count, splicedTokens > 0, queued[queuedStart].startIndex < index {
            queuedStart += 1
            splicedTokens -= 1
        }
        if queuedStart < queued.count {
            queuedStart += 1
            if splicedTokens > 0 { splicedTokens -= 1 }
            return queued[queuedStart - 1]
        }
        if let resume = resume {
            self.resume = nil
            queued = []
            queuedStart = 0
            splicedTokens = 0
            apply(resume)
        }
        return try lexToken()
    }

    func lexToken() throws -> BashToken {
        while true {
            skipBlanksAndContinuations()
            let start = index
            let position = self.position
            guard let scalar = current else {
                try readPendingHeredocBodies()
                return BashToken(kind: .eof, position: position, startIndex: start, endIndex: start)
            }
            if scalar == "\n" {
                consume()
                try readPendingHeredocBodies()
                return BashToken(kind: .newline, position: position, startIndex: start, endIndex: index)
            }
            // The manual: "a word beginning with `#` introduces a comment … A word begins
            // at the beginning of a line, after unquoted whitespace, or after an operator."
            if scalar == "#" {
                while let c = current, c != "\n" { consume() }
                continue
            }
            switch scalar {
            case "<", ">":
                if next == "(" { return try wordToken() }
                let (token, pending) = try redirectionToken(fd: nil, fdVariable: nil, position: position, start: start)
                if let pending = pending, !isReadingAhead { return try readAheadForHeredoc(token, pending) }
                return token
            case "{":
                if let name = varnameRedirectionAhead() {
                    consume()
                    while let c = current, c != "}" { consume() }
                    consume()
                    let (token, pending) = try redirectionToken(fd: nil, fdVariable: name, position: position, start: start)
                    if let pending = pending, !isReadingAhead { return try readAheadForHeredoc(token, pending) }
                    return token
                }
                return try wordToken()
            case "(":
                consume()
                return BashToken(kind: .operator(.leftParen), position: position, startIndex: start, endIndex: index)
            case ")":
                consume()
                return BashToken(kind: .operator(.rightParen), position: position, startIndex: start, endIndex: index)
            case "|":
                consume()
                if current == "|" {
                    consume()
                    return BashToken(kind: .operator(.or), position: position, startIndex: start, endIndex: index)
                }
                let op: BashOperator = current == "&" ? .outputAndErrorPipe : .pipe
                if op == .outputAndErrorPipe { consume() }
                return BashToken(kind: .operator(op), position: position, startIndex: start, endIndex: index)
            case "&":
                consume()
                if current == "&" {
                    consume()
                    return BashToken(kind: .operator(.and), position: position, startIndex: start, endIndex: index)
                }
                if current == ">" {
                    consume()
                    let append = current == ">"
                    if append { consume() }
                    let redirection = BashRedirection(fd: nil, kind: .outputAndError(append: append),
                                                      target: try readRedirectionTarget(operator: ">", fdVariable: nil).word,
                                                      position: position)
                    return BashToken(kind: .redirection(redirection), position: position, startIndex: start, endIndex: index)
                }
                return BashToken(kind: .operator(.background), position: position, startIndex: start, endIndex: index)
            case ";":
                consume()
                if current == ";" {
                    consume()
                    if current == "&" {
                        consume()
                        return BashToken(kind: .operator(.caseContinueMatching), position: position, startIndex: start, endIndex: index)
                    }
                    return BashToken(kind: .operator(.caseSeparator), position: position, startIndex: start, endIndex: index)
                }
                if current == "&" {
                    consume()
                    return BashToken(kind: .operator(.caseFallThrough), position: position, startIndex: start, endIndex: index)
                }
                return BashToken(kind: .operator(.semicolon), position: position, startIndex: start, endIndex: index)
            default:
                return try wordToken()
            }
        }
    }

    func wordToken() throws -> BashToken {
        let start = index
        let position = self.position
        let word = try readWord()
        // A number written right before `<` or `>` is the descriptor of the redirection.
        if let descriptor = word.descriptorPrefix, let c = current, c == "<" || c == ">" {
            let (token, pending) = try redirectionToken(fd: descriptor, fdVariable: nil, position: position, start: start)
            if let pending = pending, !isReadingAhead { return try readAheadForHeredoc(token, pending) }
            return token
        }
        return BashToken(kind: .word(word), position: position, startIndex: start, endIndex: index)
    }

    /// `{varname}` in front of a redirection operator: "Each redirection that may be
    /// preceded by a file descriptor number may instead be preceded by a word of the form
    /// `{ varname }`", when the closing brace is followed directly by `<` or `>`.
    func varnameRedirectionAhead() -> String? {
        var offset = index + 1
        guard let first = scalar(at: offset), first.isNameStarter else { return nil }
        offset += 1
        while let c = scalar(at: offset), c.isNameCharacter { offset += 1 }
        // `{arr[1]}>file` names an array element holding the descriptor number.
        if scalar(at: offset) == "[" {
            var depth = 0
            while let c = scalar(at: offset) {
                if c == "[" { depth += 1 }
                else if c == "]" {
                    depth -= 1
                    if depth == 0 { offset += 1; break }
                }
                offset += 1
            }
        }
        guard scalar(at: offset) == "}", let after = scalar(at: offset + 1), after == "<" || after == ">" else { return nil }
        return text(from: index + 1, to: offset)
    }

    func skipBlanksAndContinuations() {
        while let c = current {
            if c.isShellBlank {
                consume()
            } else if c == "\\", next == "\n" {
                consume()
                consume()
            } else {
                break
            }
        }
    }

    // MARK: Redirections

    func redirectionToken(fd: Int32?, fdVariable: String?, position: BashSourcePosition, start: Int) throws -> (BashToken, BashPendingHeredoc?) {
        // The operator begins with `<` or `>`, which is always there.
        let opening = consume() ?? "<"
        var kind: BashRedirection.Kind
        if opening == "<" {
            if current == "<" {
                consume()
                if current == "-" {
                    consume()
                    kind = .hereDocument(delimiter: "", stripTabs: true)
                } else if current == "<" {
                    consume()
                    kind = .hereString
                } else {
                    kind = .hereDocument(delimiter: "", stripTabs: false)
                }
            } else if current == ">" {
                consume()
                kind = .inputOutput
            } else if current == "&" {
                consume()
                kind = .duplicate(output: false)
            } else {
                kind = .input
            }
        } else {
            if current == ">" {
                consume()
                kind = .output(append: true, force: false)
            } else if current == "|" {
                consume()
                kind = .output(append: false, force: true)
            } else if current == "&" {
                consume()
                kind = .duplicate(output: true)
            } else {
                kind = .output(append: false, force: false)
            }
        }
        let targetWord = try readRedirectionTarget(operator: opening, fdVariable: fdVariable)
        if case .hereDocument(_, let strip) = kind {
            kind = .hereDocument(delimiter: targetWord.word.plainText, stripTabs: strip)
        }
        let redirection = BashRedirection(fd: fd, kind: kind, target: targetWord.word, position: position, fdVariable: fdVariable)
        var pending: BashPendingHeredoc?
        if case .hereDocument(let delimiter, let strip) = kind, !isConditional {
            let heredoc = BashPendingHeredoc(redirection: redirection, startLine: position.line, delimiter: delimiter, stripTabs: strip,
                                             expands: !targetWord.isQuoted)
            pendingHeredocs.append(heredoc)
            pending = heredoc
        }
        return (BashToken(kind: .redirection(redirection), position: position, startIndex: start, endIndex: index), pending)
    }

    /// The word after the redirection operator `opening`, which applies to `{fdVariable}`
    /// when that is written. Bash: "syntax error near unexpected token `newline'" when there
    /// is none. A word beginning with `#` is a comment here too, as the target begins a
    /// word. After `{varname}` a process substitution may be the target, without a blank
    /// (`{fd}<(`), as bash reads it.
    func readRedirectionTarget(operator opening: Unicode.Scalar, fdVariable: String?) throws -> BashLexedWord {
        skipBlanksAndContinuations()
        if let c = current {
            if c == "#" {
                while let n = current, n != "\n" { consume() }
            }
            if current == nil || current == "\n" {
                throw BashSyntaxError("syntax error near unexpected token `newline'", at: position)
            }
            if c == "(", fdVariable != nil {
                let start = index
                let at = position
                let part = try readProcessSubstitution(output: opening == ">")
                return BashLexedWord(parts: [part], position: at, startIndex: start, isQuoted: false, assignment: nil)
            }
            if c.isShellMetacharacter && !((c == "<" || c == ">") && next == "(") {
                throw unexpectedOperator()
            }
        }
        if current == nil {
            throw BashSyntaxError("syntax error near unexpected token `newline'", at: position)
        }
        return try readWord()
    }

    /// Whether nothing but blanks, line continuations and a newline or the end of the input
    /// follows `index`.
    func lineEnds(after index: Int) -> Bool {
        var offset = index
        while offset < scalars.count {
            let c = scalars[offset]
            if c == " " || c == "\t" {
                offset += 1
            } else if c == "\\", offset + 1 < scalars.count, scalars[offset + 1] == "\n" {
                offset += 2
            } else {
                return c == "\n"
            }
        }
        return true
    }

    /// The operator at the current position, named as bash names it; an error further on
    /// (an unterminated quote, say) must not hide it.
    private func unexpectedOperator() -> BashSyntaxError {
        let at = position
        let fallback = current.map { String($0) } ?? " "
        let saved = saveState()
        let text: String
        if let token = try? lexToken() {
            text = token.text
        } else {
            text = fallback
        }
        restoreState(saved)
        return BashSyntaxError("syntax error near unexpected token `\(text)'", at: at)
    }

    /// The right operand of `=~` in `[[ … ]]`. Bash reads it as one word in which
    /// parentheses are ordinary characters, so that `^(a)$` is a single operand; a
    /// parenthesis that closes nothing ends the word (and is then an error). An operator
    /// where the pattern should be is named by bash (`[[ x =~ ; ]]`); a newline or the end
    /// of the input is reported as the missing argument.
    func readRegexOperand() throws -> BashToken {
        skipBlanksAndContinuations()
        guard let c = current else {
            return BashToken(kind: .eof, position: position, startIndex: index, endIndex: index)
        }
        if c == "#" {
            while let n = current, n != "\n" { consume() }
            return try lexToken()
        }
        if c.isShellMetacharacter && c != "(" && c != "|" && c != "\n" {
            let token = try lexToken()
            throw BashSyntaxError("syntax error in conditional expression: unexpected token `\(token.text)'", at: token.position)
        }
        if c == "\n" { return try lexToken() }
        let start = index
        let position = self.position
        let result = try readParts(mode: BashWordMode(regexParens: true))
        let word = BashLexedWord(parts: result.parts, position: position, startIndex: start, isQuoted: result.isQuoted,
                                  assignment: result.assignment, compoundParenPosition: result.compoundParenPosition,
                                  compoundAssignmentUnterminated: result.compoundAssignmentUnterminated)
        return BashToken(kind: .word(word), position: position, startIndex: start, endIndex: index)
    }

    func unexpectedToken(_ token: BashToken) -> BashSyntaxError {
        if token.isEndOfInput { return BashSyntaxError("syntax error: unexpected end of file", at: token.position) }
        // A word is named as written, quotes included (`fi "a"`); `$'…'` and `$"…"` lose
        // the `$`, as bash keeps them.
        if case .word = token.kind {
            var text = self.text(from: token.startIndex, to: token.endIndex)
            if text.hasPrefix("$'") || text.hasPrefix("$\"") { text.removeFirst() }
            return BashSyntaxError("syntax error near unexpected token `\(text)'", at: token.position)
        }
        return BashSyntaxError("syntax error near unexpected token `\(token.text)'", at: token.position)
    }

    // MARK: Here-documents

    /// Reads the rest of the line, so that the bodies of its here-documents are known
    /// before the parser sees the redirections.
    private func readAheadForHeredoc(_ token: BashToken, _ pending: BashPendingHeredoc) throws -> BashToken {
        queued = [token]
        queuedStart = 0
        splicedTokens = 0
        try runAheadToEndOfLine(queuedHeredocs: [pending])
        return try nextToken()
    }

    /// Lexes to the end of the line, queueing the tokens, and reads the bodies of the
    /// here-documents when the newline comes. Inside a substitution the run-ahead stops at
    /// the `)` that closes it: the text beyond belongs to the outer word. The here-document
    /// tokens queued (those given, and those met) are completed in order.
    private func runAheadToEndOfLine(queuedHeredocs initial: [BashPendingHeredoc]) throws {
        isReadingAhead = true
        var queuedHeredocs = initial
        var parenDepth = openParens
        while true {
            let next = try lexToken()
            queued.append(next)
            if case .redirection(let redirection) = next.kind, case .hereDocument = redirection.kind, let last = pendingHeredocs.last {
                queuedHeredocs.append(last)
            }
            switch next.kind {
            case .newline, .eof:
                isReadingAhead = false
                completeQueuedHeredocs(queuedHeredocs)
                return
            case .operator(.leftParen):
                parenDepth += 1
            case .operator(.rightParen):
                parenDepth -= 1
                if parenDepth <= 0 {
                    // The bodies are still to be read: that happens from the lines after
                    // the outer command's line, once the outer word is complete.
                    isReadingAhead = false
                    return
                }
            default:
                break
            }
        }
    }

    /// Puts the bodies, now read, into the queued here-document redirections.
    private func completeQueuedHeredocs(_ heredocs: [BashPendingHeredoc]) {
        var remaining = heredocs
        for position in queued.indices {
            if case .redirection(let redirection) = queued[position].kind, case .hereDocument = redirection.kind, !remaining.isEmpty {
                queued[position].kind = .redirection(remaining.removeFirst().redirection)
            }
        }
    }

    /// Called when a word is complete. A substitution inside it may have ended before
    /// the here-document it asked for could be read (`"$(cat <<EOF)"` on one line, the
    /// body on the next): the rest of the line is read now and the body patched into
    /// the program embedded in the word.
    func readHeredocsPendingInWord(_ parts: inout [BashWordPart]) throws {
        guard !pendingHeredocs.isEmpty, !isReadingAhead else { return }
        let carried = pendingHeredocs
        queued = []
        queuedStart = 0
        splicedTokens = 0
        try runAheadToEndOfLine(queuedHeredocs: [])
        for heredoc in carried {
            BashHeredocPatch.apply(heredoc.redirection, to: &parts)
        }
    }

    /// Reads the bodies of the pending here-documents from the lines that follow.
    func readPendingHeredocBodies() throws {
        guard !pendingHeredocs.isEmpty else { return }
        let pendings = pendingHeredocs
        pendingHeredocs = []
        for pending in pendings {
            pending.redirection.body = try readHeredocBody(pending)
        }
    }

    private func readHeredocBody(_ pending: BashPendingHeredoc) throws -> String {
        var body: [Unicode.Scalar] = []
        var terminated = false
        while index < scalars.count {
            var logical: [Unicode.Scalar] = []
            var line: [Unicode.Scalar] = []
            // A line ending in a backslash-newline is joined with the next one when the
            // delimiter is unquoted, "before the check for the ending delimiter, so joined
            // lines can form the end delimiter".
            repeat {
                let part = try readPhysicalHeredocLine(pending)
                line.append(contentsOf: part.content)
                logical.append(contentsOf: part.contentWithoutNewline)
                // The join removes the backslash and the newline it escapes.
                if pending.expands, hasOddTrailingBackslashes(logical), index < scalars.count {
                    logical.removeLast()
                } else {
                    break
                }
            } while true
            if BashText.string(from: ArraySlice(logical)) == pending.delimiter {
                terminated = true
                break
            }
            body.append(contentsOf: line)
        }
        guard terminated else {
            throw BashSyntaxError("here-document at line \(pending.startLine) delimited by end-of-file (wanted `\(pending.delimiter)')",
                                  at: pending.redirection.position)
        }
        return BashText.string(from: ArraySlice(body))
    }

    /// One line of a here-document, with its newline, stripped of leading tabs when the
    /// operator is `<<-`; and the same without the newline.
    private func readPhysicalHeredocLine(_ pending: BashPendingHeredoc) throws -> (content: [Unicode.Scalar], contentWithoutNewline: [Unicode.Scalar]) {
        let lineStart = index
        let lineEnd = scalars[index...].firstIndex(of: "\n") ?? scalars.count
        advance(to: lineEnd < scalars.count ? lineEnd + 1 : scalars.count)
        var content = Array(scalars[lineStart..<index])
        let hasNewline = content.last == "\n"
        if hasNewline { content.removeLast() }
        if pending.stripTabs { while content.first == "\t" { content.removeFirst() } }
        let withNewline = hasNewline ? content + ["\n"] : content
        return (withNewline, content)
    }

    private func hasOddTrailingBackslashes(_ line: [Unicode.Scalar]) -> Bool {
        var count = 0
        for scalar in line.reversed() {
            if scalar == "\\" { count += 1 } else { break }
        }
        return count % 2 == 1
    }
}
