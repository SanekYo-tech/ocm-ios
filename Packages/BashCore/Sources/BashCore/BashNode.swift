import Foundation

// The syntax tree of the shell language. The parser produces it, the expander and the
// executor read it. Every node is a value: a script can be parsed once and run many
// times, and a subshell gets its own copy of everything it runs.

/// Where a node begins in the script text, for error messages and `$LINENO`.
public struct BashSourcePosition: Equatable, Hashable, Sendable {
    /// One-based line, counted from the start of the script.
    public var line: Int
    /// One-based column, in characters.
    public var column: Int

    public init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }
}

/// One piece of a word. A word is a sequence of parts, and the quoting of each part
/// survives until expansion: that is what makes `"a b"` one field and `a b` two.
public indirect enum BashWordPart: Equatable, Sendable {
    /// Text outside quotes. It is subject to every expansion, then to word splitting
    /// and to pathname expansion. Backslash escapes are already resolved, except that a
    /// backslash quoting a `$`, a backtick, a quote or a newline is removed by the parser
    /// and one before any other character is kept as the character itself.
    case literal(String)
    /// Text in single quotes: exactly these characters, nothing expanded, never split.
    case singleQuoted(String)
    /// Text in double quotes: expanded, but never split or globbed.
    case doubleQuoted([BashWordPart])
    /// Text in `$'…'`: the escapes are resolved by the parser, the result never split.
    case ansiCQuoted(String)
    /// A parameter expansion: `$name`, `${name}`, `${name[word]}`, `${name:-word}`, …
    case parameter(BashParameter)
    /// A command substitution `$(…)`; the program is parsed, not a string.
    case commandSubstitution(BashProgram)
    /// A command substitution in backticks; the text is kept as written (backslash rules
    /// inside backticks differ from everywhere else) and parsed after unescaping.
    case backtickSubstitution(String)
    /// An arithmetic expansion `$((…))`; the expression is kept as source text.
    case arithmetic(String)
    /// A process substitution: `<(…)` gives the command a path to read from, `>(…)` one
    /// to write to.
    case processSubstitution(BashProgram, output: Bool)
    /// A tilde with the user name it names: `~` alone, or `~user`.
    case tilde(String)
}

/// A word as the parser saw it: zero or more parts. An empty word can only be written
/// with quotes (`""`), and that is the difference from no word at all.
public struct BashWord: Equatable, Sendable {
    public var parts: [BashWordPart]

    public init(_ parts: [BashWordPart]) {
        self.parts = parts
    }

    public init(literal text: String) {
        self.parts = [.literal(text)]
    }

    public static let empty = BashWord([])

    /// True when the word is quoted text only, with nothing that could expand: the
    /// argument of a here-document delimiter, a `case` pattern or the right-hand side
    /// of `[[ x == pattern ]]` is taken literally then.
    public var isQuoted: Bool {
        parts.allSatisfy { part in
            switch part {
            case .literal, .tilde: return false
            case .singleQuoted, .ansiCQuoted: return true
            case .doubleQuoted(let inner): return inner.allSatisfy { if case .literal = $0 { return true } else { return false } }
            default: return false
            }
        }
    }
}

/// What a parameter expansion names.
public struct BashParameter: Equatable, Sendable {
    /// A variable, or one of the special parameters `*`, `@`, `#`, `?`, `-`, `$`, `!`, `0`…`9`,
    /// or `_`. For `${!prefix*}` and `${!array[@]}` it is the prefix or the array name.
    public var name: String
    /// The subscript of an array element, as source text: `0`, `i+1`, `@`, `*`. Nil for a
    /// plain variable. Whether the subscript was quoted matters for `"${a[@]}"`.
    public var index: String?
    public var indexQuoted: Bool
    /// What `${parameter…}` does with the value (`${p-word}`, `${p:1:2}`, `${#p}`, …);
    /// nil for `$name` and `${name}`.
    public var operation: BashParameterOperation?

    public init(name: String, index: String? = nil, indexQuoted: Bool = false, operation: BashParameterOperation? = nil) {
        self.name = name
        self.index = index
        self.indexQuoted = indexQuoted
        self.operation = operation
    }

    /// `$1` … `$9`, `$*`, `$@`, `$#`, `$?`, `$-`, `$$`, `$!`, `$0`, `$_`: one character.
    public var isSpecial: Bool { name.count == 1 && !name.first!.isLetter && name != "_" }
}

/// What `${parameter…}` does with the value.
public indirect enum BashParameterOperation: Equatable, Sendable {
    /// `${p-word}` / `${p:-word}`: `word` when the parameter is unset (or empty, with the colon).
    case useDefault(BashWord, colon: Bool)
    /// `${p=word}` / `${p:=word}`: as above, and `word` is assigned to the parameter.
    case assignDefault(BashWord, colon: Bool)
    /// `${p?word}` / `${p:?word}`: `word` is the error message when the parameter is unset
    /// (or empty); an empty word means bash's own message.
    case error(BashWord, colon: Bool)
    /// `${p+word}` / `${p:+word}`: `word` when the parameter is set (and non-empty, with the colon).
    case alternate(BashWord, colon: Bool)
    /// `${p:offset}` / `${p:offset:length}`; negative counts are written with a leading
    /// space (`${p: -1}`), which the parser has already made unambiguous.
    case substring(offset: String, length: String?)
    /// `${#p}`: the length, or the number of elements.
    case length
    /// `${p#pattern}` / `${p##pattern}`: the shortest or longest matching prefix is removed.
    case removePrefix(pattern: BashWord, longest: Bool)
    /// `${p%pattern}` / `${p%%pattern}`: the same for a suffix.
    case removeSuffix(pattern: BashWord, longest: Bool)
    /// `${p/pattern/word}`: one replacement; `//` for all; `/#` anchored at the start,
    /// `/%` at the end. An omitted word is the empty word.
    case substitute(pattern: BashWord, word: BashWord, all: Bool, anchorStart: Bool, anchorEnd: Bool)
    /// `${p^pattern}` `^^` `,` `,,`: change the case of what matches; no pattern is the whole value.
    case changeCase(upper: Bool, all: Bool, pattern: BashWord?)
    /// `${p@Q}` `@E` `@A` `@P` `@a` `@u`: quote, expand, assign, prompt, attributes, first
    /// letter upcased; `@U` `@L` change the whole value's case; `@K` `@k` quote arrays as pairs.
    case transform(BashParameterTransform)
    /// `${!p}`: the value of the parameter whose name is the value of `p`.
    case indirect
    /// `${!prefix*}` / `${!prefix@}`: the names of the parameters that start with `prefix`.
    case names(prefix: String, expanded: Bool)
    /// `${!array[*]}` / `${!array[@]}`: the keys of the array.
    case keys(expanded: Bool)
}

public enum BashParameterTransform: String, Equatable, Sendable {
    /// `@Q`: quoted so that the result can be read back as a word.
    case quote = "Q"
    /// `@P`: expanded as if it were a prompt string.
    case prompt = "P"
    /// `@A`: an assignment statement that would recreate the value.
    case assign = "A"
    /// `@a`: the attributes of the parameter as option letters.
    case attributes = "a"
    /// `@u`: the value with its first letter changed to upper case.
    case unsets = "u"
    /// `@E`: the value with escape sequences processed.
    case escape = "E"
    /// `@U`: the value with lowercase letters changed to upper case.
    case uppercase = "U"
    /// `@L`: the value with uppercase letters changed to lower case.
    case lowercase = "L"
    /// `@K`: like `@Q`, with arrays as a sequence of quoted key-value pairs.
    case quotedPairs = "K"
    /// `@k`: like `@K`, with keys and values as separate words.
    case pairs = "k"
}

/// A redirection. The file descriptor is the one the operator applies to: 0 for input,
/// 1 for output, unless a number is written in front of the operator.
public struct BashRedirection: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// `<`: open for reading.
        case input
        /// `>`: write, truncating; `>|` also when `noclobber` is set; `>>` append.
        case output(append: Bool, force: Bool)
        /// `<>`: open for reading and writing.
        case inputOutput
        /// `>&word` (output) or `<&word` (input): duplicate a descriptor; the word is a
        /// number, `-` to close, or a name to look up.
        case duplicate(output: Bool)
        /// `&>word` and `&>>word`: both output streams into one file (sugar for `>word 2>&1`).
        case outputAndError(append: Bool)
        /// `<<word` and `<<-word`: a here-document; the body is the text between the
        /// delimiter line and the closing line, before any expansion.
        case hereDocument(delimiter: String, stripTabs: Bool)
        /// `<<<word`: a here-string, a word followed by a newline.
        case hereString
    }

    public var fd: Int32?
    /// `{varname}` written in front of the operator (`{fd}>file`): the shell allocates a
    /// descriptor and assigns it to the variable instead of using a number.
    public var fdVariable: String?
    public var kind: Kind
    /// The target: a file name, a descriptor, a delimiter — or, for a here-string, the text.
    public var target: BashWord
    /// The body of a here-document, verbatim; nil for every other kind.
    public var body: String?
    public var position: BashSourcePosition

    public init(fd: Int32?, kind: Kind, target: BashWord, body: String? = nil, position: BashSourcePosition,
                fdVariable: String? = nil) {
        self.fd = fd
        self.fdVariable = fdVariable
        self.kind = kind
        self.target = target
        self.body = body
        self.position = position
    }

    /// The descriptor the operator applies to when none is written.
    public var effectiveFD: Int32 {
        if let fd { return fd }
        switch kind {
        case .input, .duplicate(output: false), .hereDocument, .hereString, .inputOutput: return 0
        default: return 1
        }
    }

    /// The operator as written, for error messages.
    var operatorText: String {
        let prefix: String
        if let fd { prefix = String(fd) } else if let fdVariable { prefix = "{" + fdVariable + "}" } else { prefix = "" }
        switch kind {
        case .input: return prefix + "<"
        case .output(let append, let force): return prefix + (force ? ">|" : append ? ">>" : ">")
        case .inputOutput: return prefix + "<>"
        case .duplicate(let output): return prefix + (output ? ">&" : "<&")
        case .outputAndError(let append): return prefix + (append ? "&>>" : "&>")
        case .hereDocument(_, let stripTabs): return prefix + (stripTabs ? "<<-" : "<<")
        case .hereString: return prefix + "<<<"
        }
    }
}

/// `name=value` in front of a command, or on a line of its own. The name may carry an
/// array subscript (`a[2]=x`), and `+=` appends.
public struct BashAssignment: Equatable, Sendable {
    public var name: String
    public var value: BashWord
    public var append: Bool
    public var position: BashSourcePosition

    public init(name: String, value: BashWord, append: Bool, position: BashSourcePosition) {
        self.name = name
        self.value = value
        self.append = append
        self.position = position
    }
}

/// A command with words: `ls -l dir`, `VAR=x cmd`, or only assignments.
public struct BashSimpleCommand: Equatable, Sendable {
    public var assignments: [BashAssignment]
    public var words: [BashWord]
    public var redirections: [BashRedirection]
    public var position: BashSourcePosition

    public init(assignments: [BashAssignment] = [], words: [BashWord] = [], redirections: [BashRedirection] = [],
                position: BashSourcePosition) {
        self.assignments = assignments
        self.words = words
        self.redirections = redirections
        self.position = position
    }
}

/// A compound command: one that contains other commands, or tests a condition.
public indirect enum BashCompoundCommand: Equatable, Sendable {
    /// `{ …; }`: the commands run in the current shell.
    case group(BashProgram)
    /// `( … )`: the commands run in a subshell, with a copy of the state.
    case subshell(BashProgram)
    /// `if` / `elif` branches with their bodies, then the `else` body, if any.
    case condition(branches: [BashConditionBranch], elseBody: BashProgram?)
    /// `for name in words` (words nil for `for name; do …`, which is `"$@"`), or
    /// `for ((init; cond; update))`.
    case loop(kind: BashLoopKind, body: BashProgram)
    /// `while` / `until cond`: the body runs while the condition succeeds (or fails).
    case whileLoop(condition: BashProgram, body: BashProgram, until: Bool)
    /// `case word in pattern) commands ;; … esac`.
    case match(word: BashWord, items: [BashCaseItem])
    /// `select name in words`: a menu; the loop body runs for each choice.
    case select(variable: String, words: [BashWord]?, body: BashProgram)
    /// `[[ … ]]`: a conditional expression; no word splitting, no globbing.
    case conditional(BashConditionalExpression)
    /// `(( … ))`: an arithmetic command; its status is 0 when the value is non-zero.
    case arithmetic(String)
    /// `name() { …; }` or `function name { …; }`.
    case function(BashFunctionDefinition)
    /// `coproc [name] { …; }`: the body runs with its output in a pipe, read through
    /// `${name[0]}` and written through `${name[1]}`.
    case coprocess(name: String?, body: BashCompoundCommand)
    /// `time [-p] pipeline`: the pipeline runs and its times are printed.
    case timed(pipeline: BashPipeline?, portable: Bool)
}

public enum BashLoopKind: Equatable, Sendable {
    case inValues(variable: String, words: [BashWord]?)
    /// `for ((init; condition; update))`: each part is source text and may be empty.
    case arithmetic(init: String?, condition: String?, update: String?)
}

public struct BashConditionBranch: Equatable, Sendable {
    public var condition: BashProgram
    public var body: BashProgram

    public init(condition: BashProgram, body: BashProgram) {
        self.condition = condition
        self.body = body
    }
}

/// One `pattern) commands` arm of a `case`. A pattern is a list of words separated by `|`,
/// each of which matches on its own.
public struct BashCaseItem: Equatable, Sendable {
    public var patterns: [[BashWord]]
    /// Nil for an arm without commands (`pattern) ;;`).
    public var body: BashProgram?
    /// How the arm ends: `;;` leaves the `case`, `;&` runs the next arm too, `;;&` tries
    /// the next patterns.
    public var terminator: BashCaseTerminator

    public init(patterns: [[BashWord]], body: BashProgram?, terminator: BashCaseTerminator) {
        self.patterns = patterns
        self.body = body
        self.terminator = terminator
    }
}

public enum BashCaseTerminator: Equatable, Sendable {
    case `break`
    case fallThrough
    case continueMatching
}

public struct BashFunctionDefinition: Equatable, Sendable {
    public var name: String
    public var body: BashCompoundCommand
    public var position: BashSourcePosition

    public init(name: String, body: BashCompoundCommand, position: BashSourcePosition) {
        self.name = name
        self.body = body
        self.position = position
    }
}

/// The expression inside `[[ … ]]`. It is made of words, but read with operator
/// precedence and without splitting: `"a b" == "a b"` compares two words.
public indirect enum BashConditionalExpression: Equatable, Sendable {
    case not(BashConditionalExpression)
    case and(BashConditionalExpression, BashConditionalExpression)
    case or(BashConditionalExpression, BashConditionalExpression)
    case group(BashConditionalExpression)
    /// `-f word`, `-z word`, `-n word`, `-v word`, …
    case unary(operator: String, operand: BashWord)
    /// `==`, `!=`, `=~`, `<`, `>`, `-eq`, `-nt`, `-ef`, …
    case binary(operator: String, left: BashWord, right: BashWord)
    /// A word on its own: true when it expands to something non-empty.
    case word(BashWord)
}

/// A compound command with the redirections written after it: `while …; done > file`.
public struct BashCompoundStatement: Equatable, Sendable {
    public var command: BashCompoundCommand
    public var redirections: [BashRedirection]

    public init(command: BashCompoundCommand, redirections: [BashRedirection] = []) {
        self.command = command
        self.redirections = redirections
    }
}

/// One command of a pipeline.
public enum BashCommand: Equatable, Sendable {
    case simple(BashSimpleCommand)
    case compound(BashCompoundStatement)
}

/// What joins two commands of a pipeline.
public enum BashPipe: Equatable, Sendable {
    /// `|`: the standard output of the left command into the standard input of the right one.
    case standard
    /// `|&`: standard output and standard error both.
    case outputAndError
}

/// A pipeline: one or more commands joined by `|` or `|&`, optionally negated with `!`.
public struct BashPipeline: Equatable, Sendable {
    public var negated: Bool
    /// One more than `pipes`.
    public var commands: [BashCommand]
    public var pipes: [BashPipe]
    public var position: BashSourcePosition

    public init(negated: Bool = false, commands: [BashCommand], pipes: [BashPipe] = [], position: BashSourcePosition) {
        self.negated = negated
        self.commands = commands
        self.pipes = pipes
        self.position = position
    }

    public static func single(_ command: BashCommand, position: BashSourcePosition) -> BashPipeline {
        BashPipeline(commands: [command], position: position)
    }
}

/// `&&` or `||`: whether the right side runs when the left one succeeds or fails.
public enum BashAndOr: Equatable, Sendable {
    case and
    case or
}

/// A list joined with `&&` and `||`, evaluated left to right.
public struct BashAndOrList: Equatable, Sendable {
    public var first: BashPipeline
    public var rest: [(operator: BashAndOr, pipeline: BashPipeline)]

    public init(first: BashPipeline, rest: [(operator: BashAndOr, pipeline: BashPipeline)] = []) {
        self.first = first
        self.rest = rest
    }

    public static func == (left: BashAndOrList, right: BashAndOrList) -> Bool {
        left.first == right.first && left.rest.count == right.rest.count
            && zip(left.rest, right.rest).allSatisfy { $0.operator == $1.operator && $0.pipeline == $1.pipeline }
    }
}

/// A complete command: a list that may run in the background with `&`. The redirections
/// are those written after the `&`.
public struct BashCompleteCommand: Equatable, Sendable {
    public var list: BashAndOrList
    public var background: Bool
    public var redirections: [BashRedirection]
    public var position: BashSourcePosition

    public init(list: BashAndOrList, background: Bool = false, redirections: [BashRedirection] = [],
                position: BashSourcePosition) {
        self.list = list
        self.background = background
        self.redirections = redirections
        self.position = position
    }
}

/// A script, or the body of a compound command: the complete commands in order. Comments
/// and blank lines are not part of it.
public struct BashProgram: Equatable, Sendable {
    public var commands: [BashCompleteCommand]

    public init(commands: [BashCompleteCommand] = []) {
        self.commands = commands
    }

    public var isEmpty: Bool { commands.isEmpty }
}

/// What went wrong while reading a script: where, and bash's own wording where it has one.
public struct BashSyntaxError: Error, Equatable, Sendable {
    public var message: String
    public var position: BashSourcePosition

    public init(_ message: String, at position: BashSourcePosition) {
        self.message = message
        self.position = position
    }
}
