import Foundation

// A here-document asked for inside `$( … )` whose body could only be read after the
// outer command's line was complete is patched, once read, into the program that was
// built in the meantime. The redirection is found by its position, which is unique.

enum BashHeredocPatch {
    static func apply(_ redirection: BashRedirection, to parts: inout [BashWordPart]) {
        for index in parts.indices {
            switch parts[index] {
            case .commandSubstitution(var program):
                apply(redirection, to: &program)
                parts[index] = .commandSubstitution(program)
            case .processSubstitution(var program, let output):
                apply(redirection, to: &program)
                parts[index] = .processSubstitution(program, output: output)
            case .doubleQuoted(var inner):
                apply(redirection, to: &inner)
                parts[index] = .doubleQuoted(inner)
            case .parameter(var parameter):
                if var operation = parameter.operation {
                    apply(redirection, to: &operation)
                    parameter.operation = operation
                    parts[index] = .parameter(parameter)
                }
            default:
                break
            }
        }
    }

    static func apply(_ redirection: BashRedirection, to word: inout BashWord) {
        apply(redirection, to: &word.parts)
    }

    private static func apply(_ redirection: BashRedirection, to operation: inout BashParameterOperation) {
        switch operation {
        case .useDefault(var word, let colon):
            apply(redirection, to: &word)
            operation = .useDefault(word, colon: colon)
        case .assignDefault(var word, let colon):
            apply(redirection, to: &word)
            operation = .assignDefault(word, colon: colon)
        case .error(var word, let colon):
            apply(redirection, to: &word)
            operation = .error(word, colon: colon)
        case .alternate(var word, let colon):
            apply(redirection, to: &word)
            operation = .alternate(word, colon: colon)
        case .removePrefix(var pattern, let longest):
            apply(redirection, to: &pattern)
            operation = .removePrefix(pattern: pattern, longest: longest)
        case .removeSuffix(var pattern, let longest):
            apply(redirection, to: &pattern)
            operation = .removeSuffix(pattern: pattern, longest: longest)
        case .substitute(var pattern, var word, let all, let anchorStart, let anchorEnd):
            apply(redirection, to: &pattern)
            apply(redirection, to: &word)
            operation = .substitute(pattern: pattern, word: word, all: all, anchorStart: anchorStart, anchorEnd: anchorEnd)
        case .changeCase(let upper, let all, var pattern):
            if var current = pattern {
                apply(redirection, to: &current)
                pattern = current
            }
            operation = .changeCase(upper: upper, all: all, pattern: pattern)
        case .length, .substring, .transform, .indirect, .names, .keys:
            break
        }
    }

    static func apply(_ redirection: BashRedirection, to program: inout BashProgram) {
        for index in program.commands.indices {
            apply(redirection, to: &program.commands[index])
        }
    }

    private static func apply(_ redirection: BashRedirection, to command: inout BashCompleteCommand) {
        command.redirections = completed(redirection, in: command.redirections)
        var list = command.list
        apply(redirection, to: &list)
        command.list = list
    }

    private static func apply(_ redirection: BashRedirection, to list: inout BashAndOrList) {
        apply(redirection, to: &list.first)
        for index in list.rest.indices {
            var pipeline = list.rest[index].pipeline
            apply(redirection, to: &pipeline)
            list.rest[index].pipeline = pipeline
        }
    }

    private static func apply(_ redirection: BashRedirection, to pipeline: inout BashPipeline) {
        for index in pipeline.commands.indices {
            apply(redirection, to: &pipeline.commands[index])
        }
    }

    private static func apply(_ redirection: BashRedirection, to command: inout BashCommand) {
        switch command {
        case .simple(var simple):
            simple.redirections = completed(redirection, in: simple.redirections)
            for index in simple.words.indices {
                apply(redirection, to: &simple.words[index])
            }
            for index in simple.assignments.indices {
                apply(redirection, to: &simple.assignments[index].value)
            }
            command = .simple(simple)
        case .compound(var statement):
            apply(redirection, to: &statement)
            command = .compound(statement)
        }
    }

    private static func apply(_ redirection: BashRedirection, to statement: inout BashCompoundStatement) {
        statement.redirections = completed(redirection, in: statement.redirections)
        apply(redirection, to: &statement.command)
    }

    private static func apply(_ redirection: BashRedirection, to command: inout BashCompoundCommand) {
        switch command {
        case .group(var program):
            apply(redirection, to: &program)
            command = .group(program)
        case .subshell(var program):
            apply(redirection, to: &program)
            command = .subshell(program)
        case .condition(var branches, let elseBody):
            for index in branches.indices {
                apply(redirection, to: &branches[index].condition)
                apply(redirection, to: &branches[index].body)
            }
            var elseProgram = elseBody
            if var body = elseProgram {
                apply(redirection, to: &body)
                elseProgram = body
            }
            command = .condition(branches: branches, elseBody: elseProgram)
        case .loop(let kind, var body):
            var newKind = kind
            if case .inValues(let variable, let words) = kind, let words = words {
                var patched = words
                for index in patched.indices { apply(redirection, to: &patched[index]) }
                newKind = .inValues(variable: variable, words: patched)
            }
            apply(redirection, to: &body)
            command = .loop(kind: newKind, body: body)
        case .whileLoop(var condition, var body, let until):
            apply(redirection, to: &condition)
            apply(redirection, to: &body)
            command = .whileLoop(condition: condition, body: body, until: until)
        case .match(let word, var items):
            var caseWord = word
            apply(redirection, to: &caseWord)
            for index in items.indices {
                for pattern in items[index].patterns.indices {
                    var alternatives = items[index].patterns[pattern]
                    for alternative in alternatives.indices { apply(redirection, to: &alternatives[alternative]) }
                    items[index].patterns[pattern] = alternatives
                }
                if var body = items[index].body {
                    apply(redirection, to: &body)
                    items[index].body = body
                }
            }
            command = .match(word: caseWord, items: items)
        case .select(let variable, let words, var body):
            var newWords = words
            if let words = words {
                var patched = words
                for index in patched.indices { apply(redirection, to: &patched[index]) }
                newWords = patched
            }
            apply(redirection, to: &body)
            command = .select(variable: variable, words: newWords, body: body)
        case .conditional, .arithmetic:
            break
        case .function(var definition):
            apply(redirection, to: &definition.body)
            command = .function(definition)
        case .coprocess(let name, var body):
            apply(redirection, to: &body)
            command = .coprocess(name: name, body: body)
        case .timed(let pipeline, let portable):
            var timed = pipeline
            if var inner = timed {
                apply(redirection, to: &inner)
                timed = inner
            }
            command = .timed(pipeline: timed, portable: portable)
        }
    }

    private static func completed(_ redirection: BashRedirection, in redirections: [BashRedirection]) -> [BashRedirection] {
        redirections.map { candidate in
            if candidate.position == redirection.position && candidate.body == nil { return redirection }
            var copy = candidate
            apply(redirection, to: &copy.target)
            return copy
        }
    }
}
