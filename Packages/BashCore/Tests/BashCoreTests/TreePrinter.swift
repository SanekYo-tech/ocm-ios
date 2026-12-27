import Foundation
@testable import BashCore

// Prints a tree as one line of text, so that a test can state the tree it expects.
//
//   (program (cmd) (cmd &))                     one entry per complete command; ` &` when background
//   cmd: pipeline, or `a && b || c`; a pipeline is `![a | b]@1:1`, or `a@1:1` alone
//   (simple a=<b> c=<"d e"> cmd arg >f 2>&1 @1:1)
//   (group (program …)) (subshell …) (if (program) then (program) else (program))
//   (for x in a b (program)) (for ((a;b;c)) (program)) (while (program) do (program))
//   (case <w> (item a|b (program) ;;) …) (select x in a (program))
//   ([[ expr ]]) (( text )) (function name@1:1 (compound)) (coproc name (compound))
//   (time -p pipeline)  (time nil)
//
// A word is `<parts>`; a single literal part is printed bare when it has no special
// character. Parts: "text" (quoted literal), 'text', "text", $'text', ${x}, ${x:-<w>},
// $(cmd), `raw`, $((text)), <(cmd), >(cmd), ~user.
enum TreePrinter {
    static let safeLiterals: Set<Unicode.Scalar> = [
        "-", "/", ".", ",", ":", "=", "+", "%", "_",
    ]

    static func isSafe(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for scalar in text.unicodeScalars {
            if scalar.isASCIIHexDigit || scalar.isASCIILetter || safeLiterals.contains(scalar) { continue }
            return false
        }
        return true
    }

    static func printed(_ program: BashProgram) -> String {
        "(program" + program.commands.map { " " + complete($0) }.joined() + ")"
    }

    static func complete(_ command: BashCompleteCommand) -> String {
        // A lone pipeline needs no frame of its own; a list, or a background command, has one.
        if command.list.rest.isEmpty && !command.background { return pipeline(command.list.first) }
        return "(" + andOr(command.list) + (command.background ? " & @" + position(command.position) : "") + ")"
    }

    static func andOr(_ list: BashAndOrList) -> String {
        var text = pipeline(list.first)
        for item in list.rest {
            text += item.operator == .and ? " && " : " || "
            text += pipeline(item.pipeline)
        }
        return text
    }

    static func pipeline(_ pipeline: BashPipeline) -> String {
        let body: String
        if pipeline.commands.isEmpty {
            // `! ;`: nothing is negated.
            body = "[]"
        } else if pipeline.commands.count == 1, case .simple(let simple) = pipeline.commands[0] {
            body = "(" + simpleItems(simple) + ")"
        } else if pipeline.commands.count == 1, case .compound(let statement) = pipeline.commands[0] {
            // The position comes before the redirections written after the compound command.
            return compound(statement, position: pipeline.position, negated: pipeline.negated)
        } else {
            var text = command(pipeline.commands[0])
            for (index, pipe) in pipeline.pipes.enumerated() {
                text += (pipe == .standard ? " | " : " |& ") + command(pipeline.commands[index + 1])
            }
            body = "[" + text + "]"
        }
        return (pipeline.negated ? "!" : "") + body + "@" + position(pipeline.position)
    }

    static func command(_ command: BashCommand) -> String {
        switch command {
        case .simple(let simple): return "(" + simpleItems(simple) + ")"
        case .compound(let statement): return compound(statement, position: nil, negated: false)
        }
    }

    static func simpleItems(_ simple: BashSimpleCommand) -> String {
        var items: [String] = []
        items += simple.assignments.map(assignment)
        items += simple.words.map(word)
        items += simple.redirections.map(redirection)
        return items.joined(separator: " ")
    }

    static func assignment(_ assignment: BashAssignment) -> String {
        "\(assignment.name)\(assignment.append ? "+" : "")=\(word(assignment.value))"
    }

    static func redirection(_ redirection: BashRedirection) -> String {
        let prefix: String
        if let fd = redirection.fd {
            prefix = String(fd)
        } else if let variable = redirection.fdVariable {
            prefix = "{\(variable)}"
        } else {
            prefix = ""
        }
        let core: String
        switch redirection.kind {
        case .input: core = "<" + word(redirection.target)
        case .output(let append, let force): core = (force ? ">|" : append ? ">>" : ">") + word(redirection.target)
        case .inputOutput: core = "<>" + word(redirection.target)
        case .duplicate(let output): core = (output ? ">&" : "<&") + word(redirection.target)
        case .outputAndError(let append): core = (append ? "&>>" : "&>") + word(redirection.target)
        case .hereDocument(_, let stripTabs):
            let body = redirection.body.map { "{" + escaped($0, quote: "\"") + "}" } ?? "<nil>"
            core = (stripTabs ? "<<-" : "<<") + word(redirection.target) + body
        case .hereString: core = "<<<" + word(redirection.target)
        }
        return prefix + core
    }

    static func compound(_ statement: BashCompoundStatement, position pipelinePosition: BashSourcePosition?, negated: Bool) -> String {
        // `[[ … ]]` and `(( … ))` are bracketed already.
        let needsBrackets: Bool
        switch statement.command {
        case .conditional, .arithmetic: needsBrackets = false
        default: needsBrackets = true
        }
        var text = compoundCommand(statement.command)
        if needsBrackets { text = "(" + text + ")" }
        if let pipelinePosition = pipelinePosition { text = (negated ? "!" : "") + text + "@" + self.position(pipelinePosition) }
        for redirection in statement.redirections { text += " " + self.redirection(redirection) }
        return text
    }

    static func compoundCommand(_ command: BashCompoundCommand) -> String {
        switch command {
        case .group(let body): return "group " + printed(body)
        case .subshell(let body): return "subshell " + printed(body)
        case .condition(let branches, let elseBody):
            var text = "if " + printed(branches[0].condition) + " then " + printed(branches[0].body)
            for branch in branches.dropFirst() { text += " elif " + printed(branch.condition) + " then " + printed(branch.body) }
            if let elseBody = elseBody { text += " else " + printed(elseBody) }
            return text
        case .loop(let kind, let body):
            switch kind {
            case .inValues(let variable, let words):
                return "for \(variable) " + wordList(words) + " " + printed(body)
            case .arithmetic(let initial, let condition, let update):
                return "for ((\(initial ?? "nil");\(condition ?? "nil");\(update ?? "nil"))) " + printed(body)
            }
        case .whileLoop(let condition, let body, let until):
            return (until ? "until " : "while ") + printed(condition) + " do " + printed(body)
        case .match(let word, let items):
            return "case " + self.word(word) + (items.map(item).joined(separator: " "))
        case .select(let variable, let words, let body):
            return "select \(variable) " + wordList(words) + " " + printed(body)
        case .conditional(let expression): return "[[ " + conditional(expression) + " ]]"
        case .arithmetic(let text): return "(( \(text) ))"
        case .function(let definition):
            return "function \(definition.name)@\(position(definition.position)) " + compound(BashCompoundStatement(command: definition.body), position: nil, negated: false)
        case .coprocess(let name, let body):
            return "coproc \(name ?? "nil") " + compound(BashCompoundStatement(command: body), position: nil, negated: false)
        case .timed(let timedPipeline, let portable):
            return "time\(portable ? " -p" : "") " + (timedPipeline.map { pipeline($0) } ?? "nil")
        }
    }

    /// `in <a> <b>`, or `<nil>` for `for x; do … done` (the words are `"$@"` then).
    static func wordList(_ words: [BashWord]?) -> String {
        guard let words = words else { return "<nil>" }
        return "in" + (words.isEmpty ? "" : " " + words.map(word).joined(separator: " "))
    }

    static func item(_ item: BashCaseItem) -> String {
        let patterns = item.patterns.map { $0.map(word).joined(separator: "|") }.joined(separator: " ")
        let terminator: String
        switch item.terminator {
        case .break: terminator = ";;"
        case .fallThrough: terminator = ";&"
        case .continueMatching: terminator = ";;&"
        }
        return "(item \(patterns) \(item.body.map(printed) ?? "nil") \(terminator))"
    }

    static func conditional(_ expression: BashConditionalExpression) -> String {
        switch expression {
        case .not(let inner): return "!" + conditional(inner)
        case .and(let left, let right): return "(\(conditional(left)) && \(conditional(right)))"
        case .or(let left, let right): return "(\(conditional(left)) || \(conditional(right)))"
        case .group(let inner): return "(\(conditional(inner)))"
        case .unary(let op, let operand): return "(\(op) \(word(operand)))"
        case .binary(let op, let left, let right): return "(\(word(left)) \(op) \(word(right)))"
        case .word(let value): return word(value)
        }
    }

    /// A word: a single literal part is printed bare (quoted when it has a special
    /// character); a single self-delimiting part (`${x}`, `<(…)`, `$'…'`, `` `…` ``)
    /// stands alone; anything else is `<parts>`.
    static func word(_ word: BashWord) -> String {
        if word.parts.count == 1 {
            switch word.parts[0] {
            case .literal(let text): return literalText(text)
            case .parameter, .processSubstitution, .ansiCQuoted, .backtickSubstitution, .arithmetic, .tilde, .commandSubstitution:
                return part(word.parts[0])
            default: break
            }
        }
        return "<" + word.parts.map(part).joined() + ">"
    }

    static func literalText(_ text: String) -> String {
        isSafe(text) ? text : "\"" + escaped(text, quote: "\"") + "\""
    }

    static func part(_ part: BashWordPart) -> String {
        switch part {
        case .literal(let text): return literalText(text)
        case .singleQuoted(let text): return "'" + escaped(text, quote: "'") + "'"
        case .doubleQuoted(let inner): return "\"" + inner.map(doubleQuotedPart).joined() + "\""
        case .ansiCQuoted(let text): return "$'" + escaped(text, quote: "'") + "'"
        case .parameter(let parameter): return parameterText(parameter)
        case .commandSubstitution(let program): return "$(" + printed(program) + ")"
        case .backtickSubstitution(let raw): return "`" + raw + "`"
        case .arithmetic(let source): return "$(( " + source + " ))"
        case .processSubstitution(let program, let output): return (output ? ">(" : "<(") + printed(program) + ")"
        case .tilde(let user): return "~" + user
        }
    }

    /// Inside double quotes a literal needs no quotes of its own.
    static func doubleQuotedPart(_ part: BashWordPart) -> String {
        if case .literal(let text) = part { return escaped(text, quote: "\"") }
        return TreePrinter.part(part)
    }

    static func parameterText(_ parameter: BashParameter) -> String {
        var text = "${" + parameter.name
        if let index = parameter.index { text += "[\(index)\(parameter.indexQuoted ? ",quoted" : "")]" }
        if let operation = parameter.operation { text += " " + operationText(operation) }
        return text + "}"
    }

    static func operationText(_ operation: BashParameterOperation) -> String {
        switch operation {
        case .useDefault(let word, let colon): return (colon ? ":-" : "-") + self.word(word)
        case .assignDefault(let word, let colon): return (colon ? ":=" : "=") + self.word(word)
        case .error(let word, let colon): return (colon ? ":?" : "?") + self.word(word)
        case .alternate(let word, let colon): return (colon ? ":+" : "+") + self.word(word)
        case .substring(let offset, let length): return ": \(offset)\(length.map { ":\($0)" } ?? "")"
        case .length: return "#"
        case .removePrefix(let pattern, let longest): return (longest ? "##" : "#") + word(pattern)
        case .removeSuffix(let pattern, let longest): return (longest ? "%%" : "%") + word(pattern)
        case .substitute(let pattern, let replacement, let all, let anchorStart, let anchorEnd):
            return "/\(all ? "/" : "")\(anchorStart ? "#" : "")\(anchorEnd ? "%" : "")\(word(pattern))/\(word(replacement))"
        case .changeCase(let upper, let all, let pattern):
            return (upper ? "^" : ",") + (all ? (upper ? "^" : ",") : "") + (pattern.map(word) ?? "")
        case .transform(let transform): return "@\(transform.rawValue)"
        case .indirect: return "indirect"
        case .names(let prefix, let expanded): return "names \(prefix)\(expanded ? "@" : "*")"
        case .keys(let expanded): return "keys \(expanded ? "@" : "*")"
        }
    }

    /// Text with backslashes, the quote, newlines, tabs and control characters escaped.
    static func escaped(_ text: String, quote: Character) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\t": result += "\\t"
            case "\r": result += "\\r"
            case "'" where quote == "'": result += "\\'"
            case "\"" where quote == "\"": result += "\\\""
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    result += String(format: "\\x%02x", scalar.value)
                } else if scalar.value > 0x7E {
                    result += String(format: "\\u{%x}", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result
    }

    static func quoted(_ text: String) -> String { "\"" + escaped(text, quote: "\"") + "\"" }

    static func position(_ position: BashSourcePosition) -> String { "\(position.line):\(position.column)" }
}
