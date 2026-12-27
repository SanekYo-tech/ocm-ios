import Foundation

// Rendering commands and functions back to text: for `set -x` traces, `jobs` command
// columns, `type`/`declare -f` function bodies and `$BASH_COMMAND`.

extension BashInterpreter {

    func xtraceQuote(_ word: String) -> String {
        if word.isEmpty { return "''" }
        var needsQuote = false
        let safe = "_@%+=:,./-".unicodeScalars
        for scalar in word.unicodeScalars {
            if scalar.isASCIILetter || scalar.isASCIIDigit { continue }
            if safe.contains(scalar) { continue }
            needsQuote = true
            break
        }
        if !needsQuote { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Quote a word for reconstructing a command in `declare -f` or `jobs`.
    func shellWordQuote(_ word: String) -> String {
        if word.isEmpty { return "''" }
        var needsQuote = false
        let safe = "_@%+=:,./-".unicodeScalars
        for scalar in word.unicodeScalars {
            if scalar.isASCIILetter || scalar.isASCIIDigit { continue }
            if safe.contains(scalar) { continue }
            needsQuote = true
            break
        }
        if !needsQuote { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func describeWord(_ word: BashWord) -> String {
        let text = word.plainText
        return shellWordQuote(text)
    }

    func describeRedirections(_ redirections: [BashRedirection]) -> String {
        var parts: [String] = []
        for redirection in redirections {
            let operatorText: String
            if let fd = redirection.fd {
                operatorText = "\(fd)" + redirection.operatorText.drop(while: { $0.isNumber || $0 == "{" || $0 == "}" })
            } else {
                operatorText = redirection.operatorText
            }
            let target = redirection.target.plainText
            switch redirection.kind {
            case .hereDocument(let delimiter, _):
                parts.append("\(operatorText)\(delimiter)")
            case .hereString:
                parts.append("\(operatorText)\(shellWordQuote(target))")
            default:
                parts.append("\(operatorText)\(shellWordQuote(target))")
            }
        }
        return parts.joined(separator: " ")
    }

    func describeSimpleCommand(_ command: BashSimpleCommand) -> String {
        var parts: [String] = []
        for assignment in command.assignments {
            parts.append("\(assignment.name)\(assignment.append ? "+=" : "=")\(assignment.value.plainText)")
        }
        for word in command.words {
            parts.append(describeWord(word))
        }
        if !command.redirections.isEmpty {
            parts.append(describeRedirections(command.redirections))
        }
        return parts.joined(separator: " ")
    }

    func describeCommand(_ command: BashCommand) -> String {
        switch command {
        case .simple(let simple):
            return describeSimpleCommand(simple)
        case .compound(let statement):
            var text = describeCompoundCommand(statement.command)
            if !statement.redirections.isEmpty {
                text += " " + describeRedirections(statement.redirections)
            }
            return text
        }
    }

    func describePipeline(_ pipeline: BashPipeline) -> String {
        var text = pipeline.negated ? "! " : ""
        var body = ""
        for (index, command) in pipeline.commands.enumerated() {
            if index > 0 {
                let pipe = index - 1 < pipeline.pipes.count ? pipeline.pipes[index - 1] : .standard
                body += pipe == .outputAndError ? " |& " : " | "
            }
            body += describeCommand(command)
        }
        return text + body
    }

    func describeAndOrList(_ list: BashAndOrList) -> String {
        var text = describePipeline(list.first)
        for item in list.rest {
            text += item.operator == .and ? " && " : " || "
            text += describePipeline(item.pipeline)
        }
        return text
    }

    func describeProgram(_ program: BashProgram) -> String {
        return program.commands.map { command -> String in
            var text = describeAndOrList(command.list)
            if command.background { text += " &" }
            return text
        }.joined(separator: "; ")
    }

    func describeCompoundCommand(_ command: BashCompoundCommand) -> String {
        switch command {
        case .group(let program):
            return "{ \(describeProgram(program)); }"
        case .subshell(let program):
            return "( \(describeProgram(program)) )"
        case .condition(let branches, let elseBody):
            var text = ""
            for (index, branch) in branches.enumerated() {
                text += index == 0 ? "if " : "elif "
                text += describeProgram(branch.condition) + "; then " + describeProgram(branch.body) + "; "
            }
            if let elseBody = elseBody {
                text += "else " + describeProgram(elseBody) + "; "
            }
            return text + "fi"
        case .loop(let kind, let body):
            switch kind {
            case .inValues(let variable, let words):
                let list = words.map { $0.map { $0.plainText }.joined(separator: " ") } ?? "$@"
                return "for \(variable) in \(list); do \(describeProgram(body)); done"
            case .arithmetic(let initial, let condition, let update):
                return "for ((\(initial ?? ""); \(condition ?? ""); \(update ?? ""))); do \(describeProgram(body)); done"
            }
        case .whileLoop(let condition, let body, let until):
            return "\(until ? "until" : "while") \(describeProgram(condition)); do \(describeProgram(body)); done"
        case .match(let word, let items):
            var text = "case \(word.plainText) in "
            for item in items {
                let patterns = item.patterns.flatMap { $0 }.map { $0.plainText }.joined(separator: "|")
                text += "\(patterns)) \(item.body.map { describeProgram($0) } ?? "");; "
            }
            return text + "esac"
        case .select(let variable, let words, let body):
            let list = words.map { $0.map { $0.plainText }.joined(separator: " ") } ?? "$@"
            return "select \(variable) in \(list); do \(describeProgram(body)); done"
        case .conditional(let expression):
            return "[[ \(describeConditional(expression)) ]]"
        case .arithmetic(let text):
            return "(( \(text) ))"
        case .function(let definition):
            return functionDefinitionText(definition)
        case .coprocess(let name, let body):
            return "coproc \(name.map { $0 + " " } ?? "")\(describeCompoundCommand(body))"
        case .timed(let pipeline, let portable):
            return "time \(portable ? "-p " : "")\(pipeline.map { describePipeline($0) } ?? "")"
        }
    }

    func describeConditional(_ expression: BashConditionalExpression) -> String {
        switch expression {
        case .not(let inner): return "! " + describeConditional(inner)
        case .and(let left, let right): return "\(describeConditional(left)) && \(describeConditional(right))"
        case .or(let left, let right): return "\(describeConditional(left)) || \(describeConditional(right))"
        case .group(let inner): return "( \(describeConditional(inner)) )"
        case .unary(let op, let operand): return "\(op) \(operand.plainText)"
        case .binary(let op, let left, let right): return "\(left.plainText) \(op) \(right.plainText)"
        case .word(let word): return word.plainText
        }
    }

    // MARK: - Function definition printing (declare -f, type)

    func functionDefinitionText(_ definition: BashFunctionDefinition) -> String {
        return functionDefinitionText(name: definition.name, body: definition.body)
    }

    func functionDefinitionText(name: String, body: BashCompoundCommand) -> String {
        var lines: [String] = []
        lines.append("\(name) () ")
        let bodyLines = compoundBodyLines(body, indent: 4)
        if let first = bodyLines.first {
            // Replace the opening line of a brace group with `{ `.
            if case .group = body {
                lines.append("{ ")
                lines.append(contentsOf: bodyLines.dropFirst().dropLast())
                lines.append("}")
            } else if case .subshell = body {
                lines.append("( ")
                lines.append(contentsOf: bodyLines.dropFirst().dropLast())
                lines.append(")")
            } else {
                lines.append(first)
                lines.append(contentsOf: bodyLines.dropFirst())
            }
        } else {
            lines.append("{ ")
            lines.append("}")
        }
        return lines.joined(separator: "\n")
    }

    private func indent(_ count: Int) -> String {
        return String(repeating: " ", count: count)
    }

    func compoundBodyLines(_ command: BashCompoundCommand, indent spaces: Int) -> [String] {
        let pad = indent(spaces)
        switch command {
        case .group(let program):
            var lines = ["{ "]
            lines.append(contentsOf: programBodyLines(program, indent: spaces))
            lines.append("}")
            return lines
        case .subshell(let program):
            var lines = ["( "]
            lines.append(contentsOf: programBodyLines(program, indent: spaces))
            lines.append(")")
            return lines
        case .condition(let branches, let elseBody):
            return [pad + describeCompoundCommand(command)]
        case .loop(let kind, let body):
            if case .inValues(let variable, let words) = kind {
                var lines: [String] = []
                let list = words.map { $0.map { $0.plainText }.joined(separator: " ") } ?? "$@"
                lines.append("for \(variable) in \(list); do ")
                lines.append(contentsOf: programBodyLines(body, indent: spaces + 4))
                lines.append("done")
                return lines
            }
            return [pad + describeCompoundCommand(command)]
        case .whileLoop(let condition, let body, let until):
            var lines: [String] = []
            lines.append("\(until ? "until" : "while") \(describeProgram(condition)); do ")
            lines.append(contentsOf: programBodyLines(body, indent: spaces + 4))
            lines.append("done")
            return lines
        default:
            return [pad + describeCompoundCommand(command)]
        }
    }

    func programBodyLines(_ program: BashProgram, indent spaces: Int) -> [String] {
        let pad = indent(spaces)
        var lines: [String] = []
        for complete in program.commands {
            var text = describeAndOrList(complete.list)
            if complete.background { text += " &" }
            if !complete.redirections.isEmpty {
                text += " " + describeRedirections(complete.redirections)
            }
            lines.append(pad + text)
        }
        return lines
    }
}
