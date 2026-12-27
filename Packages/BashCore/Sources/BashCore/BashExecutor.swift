import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Stage 3: the executor. Walks the syntax tree, applies bash's status, errexit,
// trap and redirection rules, and runs builtins, functions and external commands.

private final class StageResults: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int32?]

    init(count: Int) {
        values = Array(repeating: nil, count: count)
    }

    func set(_ index: Int, _ value: Int32) {
        lock.lock()
        values[index] = value
        lock.unlock()
    }

    func get(_ index: Int) -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        return values[index] ?? 0
    }
}

extension BashInterpreter {

    // MARK: - Programs and lists

    func executeProgram(_ program: BashProgram, topLevel: Bool) throws {
        for complete in program.commands {
            try processPendingSignals()
            if let pending = pendingTrapExit {
                pendingTrapExit = nil
                throw pending
            }
            try executeCompleteCommand(complete, topLevel: topLevel)
        }
    }

    func executeCompleteCommand(_ complete: BashCompleteCommand, topLevel: Bool) throws {
        state.lineNumber = complete.position.line
        if complete.background {
            let commandText = describeAndOrList(complete.list)
            _ = launchBackgroundProcess(commandText: commandText) { child in
                child.state.lineNumber = complete.position.line
                child.redirectBackgroundStdin()
                if !complete.redirections.isEmpty {
                    guard let result = try? child.applyRedirections(complete.redirections, persistent: true) else {
                        return 1
                    }
                    if !result.ok { return 1 }
                }
                do {
                    let status = try child.executeAndOrList(complete.list)
                    if let pending = child.pendingTrapExit {
                        child.pendingTrapExit = nil
                        switch pending {
                        case .exit(let code): return code & 0xFF
                        default: break
                        }
                    }
                    return status
                } catch let exit as BashExit {
                    switch exit {
                    case .exit(let code): return code & 0xFF
                    case .return(let code): return code & 0xFF
                    default: return child.state.lastStatus
                    }
                } catch let error as BashRuntimeError {
                    switch error {
                    case .fatal(let code), .status(let code, _): return code
                    }
                } catch {
                    return 1
                }
            }
            state.lastStatus = 0
            state.pipeStatus = [0]
            return
        }
        if !complete.redirections.isEmpty {
            let (scope, ok) = try applyRedirections(complete.redirections, persistent: false)
            if !ok {
                restoreRedirections(scope)
                state.lastStatus = 1
                return
            }
            defer { restoreRedirections(scope) }
            _ = try executeAndOrList(complete.list)
            return
        }
        let status = try executeAndOrList(complete.list)
        state.lastStatus = status
        if state.monitor { checkMonitorNotifications() }
    }

    func redirectBackgroundStdin() {
        let (fd, _) = openFileDescriptor(path: "/dev/null", flags: O_RDONLY)
        guard fd >= 0 else { return }
        descriptors[0]?.close()
        descriptors[0] = BashDescriptor(fd: fd)
    }

    func executeAndOrList(_ list: BashAndOrList) throws -> Int32 {
        var entries: [(BashAndOr?, BashPipeline)] = [(nil, list.first)]
        for item in list.rest {
            entries.append((item.operator, item.pipeline))
        }
        var status = state.lastStatus
        var ranAny = false
        for (offset, entry) in entries.enumerated() {
            let isLast = offset == entries.count - 1
            if let op = entry.0 {
                switch op {
                case .and:
                    if status != 0 { continue }
                case .or:
                    if status == 0 { continue }
                }
            }
            let pipeline = entry.1
            let exempt = !isLast || pipeline.negated || errexitSuppressed > 0
            let savedSuppressed = errexitSuppressed
            if exempt { errexitSuppressed += 1 }
            state.lineNumber = pipeline.position.line
            let pipelineStatus: Int32
            do {
                pipelineStatus = try executePipeline(pipeline)
            } catch {
                errexitSuppressed = savedSuppressed
                throw error
            }
            errexitSuppressed = savedSuppressed
            status = pipelineStatus
            state.lastStatus = status
            ranAny = true
            if !isLast { continue }
            if status != 0 && !pipeline.negated && errexitSuppressed == 0 {
                if !runningTrap {
                    triggerErrTrap(status)
                    if let pending = pendingTrapExit {
                        pendingTrapExit = nil
                        if case .exit(let code) = pending { throw BashExit.exit(code) }
                        throw pending
                    }
                }
                if state.options.errexit && !runningTrap {
                    throw BashExit.exit(status)
                }
            }
        }
        _ = ranAny
        return status
    }

    // MARK: - Pipelines

    func executePipeline(_ pipeline: BashPipeline) throws -> Int32 {
        let commands = pipeline.commands
        if commands.count == 1 {
            let status = try executePipelineCommand(commands[0])
            state.pipeStatus = [status]
            let finalStatus = pipeline.negated ? (status == 0 ? 1 : 0) : status
            state.lastStatus = finalStatus
            return finalStatus
        }
        let count = commands.count
        let useLastpipe = state.options.lastpipe && !state.monitor
        var pipePairs: [(read: Int32, write: Int32)] = []
        for _ in 0..<(count - 1) {
            guard let pair = makeKernelPipe() else {
                throw BashRuntimeError.status(1)
            }
            pipePairs.append(pair)
        }
        var children: [BashInterpreter] = []
        for index in 0..<count {
            let child = makeSubshell()
            child.errexitSuppressed = errexitSuppressed + (index == count - 1 ? 0 : 1)
            child.loopDepth = loopDepth
            child.isRoot = false
            if index > 0 {
                child.descriptors[0]?.close()
                child.descriptors[0] = BashDescriptor(fd: pipePairs[index - 1].read)
            }
            if index < count - 1 {
                let writeDescriptor = BashDescriptor(fd: pipePairs[index].write)
                child.descriptors[1]?.close()
                child.descriptors[1] = writeDescriptor
                if pipeline.pipes[index] == .outputAndError {
                    child.descriptors[2]?.close()
                    child.descriptors[2] = writeDescriptor.duplicate()
                }
            }
            children.append(child)
        }
        let results = StageResults(count: count)
        let group = DispatchGroup()
        for index in 0..<(count - 1) {
            let child = children[index]
            let command = commands[index]
            group.enter()
            Thread.detachNewThread {
                let status = child.runPipelineStageCommand(command)
                child.closeAllDescriptors()
                results.set(index, status)
                group.leave()
            }
        }
        var lastStatus: Int32 = 0
        if useLastpipe {
            let readDescriptor = BashDescriptor(fd: pipePairs[count - 2].read)
            let savedInput = descriptors[0]
            descriptors[0] = readDescriptor
            do {
                lastStatus = try runCommandInCurrentShellForLastpipe(commands[count - 1])
            } catch {
                descriptors[0]?.close()
                if let savedInput = savedInput {
                    descriptors[0] = savedInput
                } else {
                    descriptors.removeValue(forKey: 0)
                }
                restoreTempDescriptorsForPipeline(children)
                _ = group.wait(timeout: .now() + 30)
                throw error
            }
            descriptors[0]?.close()
            if let savedInput = savedInput {
                descriptors[0] = savedInput
            } else {
                descriptors.removeValue(forKey: 0)
            }
        } else {
            let child = children[count - 1]
            lastStatus = child.runPipelineStageCommand(commands[count - 1])
            child.closeAllDescriptors()
        }
        _ = group.wait(timeout: .now() + 300)
        var statuses: [Int32] = []
        for index in 0..<(count - 1) {
            statuses.append(results.get(index))
        }
        statuses.append(lastStatus)
        state.pipeStatus = statuses
        var finalStatus = lastStatus
        if state.options.pipefail {
            finalStatus = 0
            for status in statuses.reversed() where status != 0 {
                finalStatus = status
                break
            }
        }
        if pipeline.negated {
            finalStatus = finalStatus == 0 ? 1 : 0
        }
        state.lastStatus = finalStatus
        return finalStatus
    }

    private func restoreTempDescriptorsForPipeline(_ children: [BashInterpreter]) {
        for child in children {
            child.closeAllDescriptors()
        }
    }

    func runPipelineStageCommand(_ command: BashCommand) -> Int32 {
        do {
            let status = try executeCommand(command)
            return status
        } catch let exit as BashExit {
            switch exit {
            case .exit(let code): return code & 0xFF
            case .return(let code): return code & 0xFF
            default: return state.lastStatus
            }
        } catch let error as BashRuntimeError {
            switch error {
            case .fatal(let code), .status(let code, _): return code
            }
        } catch {
            return 1
        }
    }

    func runCommandInCurrentShellForLastpipe(_ command: BashCommand) throws -> Int32 {
        return try executeCommand(command)
    }

    // MARK: - Commands

    func executePipelineCommand(_ command: BashCommand) throws -> Int32 {
        let status = try executeCommand(command)
        state.lastStatus = status
        return status
    }

    func executeCommand(_ command: BashCommand) throws -> Int32 {
        switch command {
        case .simple(let simple):
            return try executeSimpleCommand(simple)
        case .compound(let statement):
            return try executeCompoundStatement(statement)
        }
    }

    func executeCompoundStatement(_ statement: BashCompoundStatement) throws -> Int32 {
        if statement.redirections.isEmpty {
            return try executeCompoundCommand(statement.command)
        }
        let (scope, ok) = try applyRedirections(statement.redirections, persistent: false)
        if !ok {
            restoreRedirections(scope)
            return 1
        }
        defer { restoreRedirections(scope) }
        return try executeCompoundCommand(statement.command)
    }

    func executeCompoundCommand(_ command: BashCompoundCommand) throws -> Int32 {
        let status: Int32
        switch command {
        case .group(let program):
            try executeProgram(program, topLevel: false)
            status = state.lastStatus

        case .subshell(let program):
            status = runInSubshell(program)
            state.lastStatus = status

        case .condition(let branches, let elseBody):
            status = try executeIf(branches: branches, elseBody: elseBody)

        case .loop(let kind, let body):
            switch kind {
            case .inValues(let variable, let words):
                status = try executeForLoop(variable: variable, words: words, body: body)
            case .arithmetic(let initial, let condition, let update):
                status = try executeArithmeticLoop(initial: initial, condition: condition, update: update, body: body)
            }

        case .whileLoop(let condition, let body, let until):
            status = try executeWhileLoop(condition: condition, body: body, until: until)

        case .match(let word, let items):
            status = try executeCase(word: word, items: items)

        case .select(let variable, let words, let body):
            status = try executeSelect(variable: variable, words: words, body: body)

        case .conditional(let expression):
            status = try evaluateConditionalCommand(expression)

        case .arithmetic(let text):
            if state.options.xtrace {
                traceLine("(( \(text) ))")
            }
            status = evaluateArithmeticCommand(text).status

        case .function(let definition):
            state.functions[definition.name] = definition
            status = 0

        case .coprocess(let name, let body):
            status = try executeCoproc(name: name, body: body)

        case .timed(let pipeline, let portable):
            status = try executeTimed(pipeline: pipeline, portable: portable)
        }
        state.lastStatus = status
        return status
    }

    // MARK: - if / loops / case / select

    private func executeIf(branches: [BashConditionBranch], elseBody: BashProgram?) throws -> Int32 {
        for branch in branches {
            let saved = errexitSuppressed
            errexitSuppressed += 1
            let conditionStatus: Int32
            do {
                try executeProgram(branch.condition, topLevel: false)
                conditionStatus = state.lastStatus
            } catch {
                errexitSuppressed = saved
                throw error
            }
            errexitSuppressed = saved
            if conditionStatus == 0 {
                try executeProgram(branch.body, topLevel: false)
                return state.lastStatus
            }
        }
        if let elseBody = elseBody {
            try executeProgram(elseBody, topLevel: false)
            return state.lastStatus
        }
        return 0
    }

    private func executeWhileLoop(condition: BashProgram, body: BashProgram, until: Bool) throws -> Int32 {
        var lastBodyStatus: Int32 = 0
        var ranBody = false
        loopDepth += 1
        defer { loopDepth -= 1 }
        while true {
            try processPendingSignals()
            let saved = errexitSuppressed
            errexitSuppressed += 1
            let conditionStatus: Int32
            do {
                try executeProgram(condition, topLevel: false)
                conditionStatus = state.lastStatus
            } catch {
                errexitSuppressed = saved
                throw error
            }
            errexitSuppressed = saved
            let keepGoing = until ? (conditionStatus != 0) : (conditionStatus == 0)
            if !keepGoing { break }
            do {
                try executeProgram(body, topLevel: false)
                lastBodyStatus = state.lastStatus
                ranBody = true
            } catch let flow as BashExit {
                switch flow {
                case .break(let levels):
                    if levels > 1 { throw BashExit.break(levels - 1) }
                    return 0
                case .continue(let levels):
                    if levels > 1 { throw BashExit.continue(levels - 1) }
                    continue
                default:
                    throw flow
                }
            }
        }
        return ranBody ? lastBodyStatus : 0
    }

    private func executeForLoop(variable: String, words: [BashWord]?, body: BashProgram) throws -> Int32 {
        var values: [String] = []
        if let words = words {
            for word in words {
                values.append(contentsOf: try expandWord(word))
            }
        } else {
            values = state.positionals
        }
        var lastBodyStatus: Int32 = 0
        var ranBody = false
        loopDepth += 1
        defer { loopDepth -= 1 }
        for value in values {
            try processPendingSignals()
            do {
                try assignScalar(variable, value)
            } catch let error as BashVariableError {
                reportError(error.text)
                throw BashRuntimeError.fatal(1)
            }
            if state.options.xtrace {
                traceLine("for \(variable) in \(values.map { xtraceQuote($0) }.joined(separator: " "))")
            }
            do {
                try executeProgram(body, topLevel: false)
                lastBodyStatus = state.lastStatus
                ranBody = true
            } catch let flow as BashExit {
                switch flow {
                case .break(let levels):
                    if levels > 1 { throw BashExit.break(levels - 1) }
                    return 0
                case .continue(let levels):
                    if levels > 1 { throw BashExit.continue(levels - 1) }
                    continue
                default:
                    throw flow
                }
            }
        }
        return ranBody ? lastBodyStatus : 0
    }

    private func executeArithmeticLoop(initial: String?, condition: String?, update: String?, body: BashProgram) throws -> Int32 {
        if let initial = initial, !initial.isEmpty {
            _ = try evaluateArithmetic(initial)
        }
        var lastBodyStatus: Int32 = 0
        var ranBody = false
        loopDepth += 1
        defer { loopDepth -= 1 }
        while true {
            try processPendingSignals()
            if let condition = condition, !condition.isEmpty {
                let value = try evaluateArithmetic(condition)
                if value == 0 { break }
            }
            do {
                try executeProgram(body, topLevel: false)
                lastBodyStatus = state.lastStatus
                ranBody = true
            } catch let flow as BashExit {
                switch flow {
                case .break(let levels):
                    if levels > 1 { throw BashExit.break(levels - 1) }
                    return 0
                case .continue(let levels):
                    if levels > 1 { throw BashExit.continue(levels - 1) }
                default:
                    throw flow
                }
            }
            if let update = update, !update.isEmpty {
                _ = try evaluateArithmetic(update)
            }
        }
        return ranBody ? lastBodyStatus : 0
    }

    private func executeCase(word: BashWord, items: [BashCaseItem]) throws -> Int32 {
        let subject = try evaluateWord(word)
        if state.options.xtrace {
            traceLine("case \(subject) in")
        }
        let subjectElements = expansionElements(subject)
        var index = 0
        var forceBody = false
        var lastStatus: Int32 = 0
        var matchedAny = false
        while index < items.count {
            let item = items[index]
            var matched = forceBody
            if !matched {
                let alternatives = item.patterns.flatMap { $0 }
                for patternWord in alternatives {
                    let pattern = try compileWordPattern(patternWord)
                    if pattern.matches(subjectElements) {
                        matched = true
                        break
                    }
                }
            }
            if matched {
                matchedAny = true
                if let body = item.body {
                    try executeProgram(body, topLevel: false)
                    lastStatus = state.lastStatus
                } else {
                    lastStatus = 0
                }
                switch item.terminator {
                case .break:
                    return lastStatus
                case .fallThrough:
                    forceBody = true
                    index += 1
                case .continueMatching:
                    forceBody = false
                    index += 1
                }
            } else {
                index += 1
            }
        }
        return matchedAny ? lastStatus : 0
    }

    private func executeSelect(variable: String, words: [BashWord]?, body: BashProgram) throws -> Int32 {
        var values: [String] = []
        if let words = words {
            for word in words { values.append(contentsOf: try expandWord(word)) }
        } else {
            values = state.positionals
        }
        let prompt = scalarString(rawVariable("PS3")) ?? "#? "
        var menu = ""
        for (index, value) in values.enumerated() {
            menu += "\(index + 1)) \(value)\n"
        }
        writeChecked(menu, to: 2, builtin: "select")
        var lastStatus: Int32 = 0
        loopDepth += 1
        defer { loopDepth -= 1 }
        while true {
            try processPendingSignals()
            writeChecked(prompt, to: 2, builtin: "select")
            guard let line = readLineRaw(from: 0) else {
                writeChecked("\n", to: 1, builtin: "select")
                return 1
            }
            let trimmed = line.hasSuffix("\n") ? String(line.dropLast()) : line
            if trimmed.isEmpty {
                writeChecked(menu, to: 2, builtin: "select")
                continue
            }
            try assignScalar("REPLY", trimmed)
            let number = Int(trimmed)
            if let number = number, number >= 1, number <= values.count {
                try assignScalar(variable, values[number - 1])
            } else {
                try assignScalar(variable, "")
            }
            do {
                try executeProgram(body, topLevel: false)
                lastStatus = state.lastStatus
            } catch let flow as BashExit {
                switch flow {
                case .break(let levels):
                    if levels > 1 { throw BashExit.break(levels - 1) }
                    return lastStatus
                case .continue(let levels):
                    if levels > 1 { throw BashExit.continue(levels - 1) }
                    continue
                default:
                    throw flow
                }
            }
        }
    }

    // MARK: - coproc and time

    private func executeCoproc(name: String?, body: BashCompoundCommand) throws -> Int32 {
        let variableName = name ?? "COPROC"
        guard let inPipe = makeKernelPipe(), let outPipe = makeKernelPipe() else {
            return 1
        }
        let child = makeSubshell()
        child.descriptors[0]?.close()
        child.descriptors[0] = BashDescriptor(fd: inPipe.read)
        child.descriptors[1]?.close()
        child.descriptors[1] = BashDescriptor(fd: outPipe.write)
        // Parent ends.
        let readFD = findFreeDescriptor()
        let writeFD = findFreeDescriptor(startingAt: readFD + 1)
        descriptors[readFD] = BashDescriptor(fd: outPipe.read)
        descriptors[writeFD] = BashDescriptor(fd: inPipe.write)
        let entries: [Int: String] = [0: String(readFD), 1: String(writeFD)]
        var variable = rawVariable(variableName) ?? BashVariable(value: .indexed([:]))
        variable.value = .indexed(entries)
        writeRawVariable(variableName, variable)
        let process = BashBackgroundProcess(identifier: runtime.nextPID())
        runtime.register(process)
        state.lastBackgroundIdentifier = process.identifier
        backgroundProcesses[process.identifier] = process
        child.currentBackgroundProcess = process
        Thread.detachNewThread {
            var status: Int32 = 0
            do {
                status = try child.executeCompoundCommand(body)
            } catch let exit as BashExit {
                switch exit {
                case .exit(let code): status = code & 0xFF
                case .return(let code): status = code & 0xFF
                default: status = child.state.lastStatus
                }
            } catch let error as BashRuntimeError {
                switch error {
                case .fatal(let code), .status(let code, _): status = code
                }
            } catch {
                status = 1
            }
            if child.state.traps[.exit] != nil {
                status = child.runExitTrap(status)
            }
            child.closeAllDescriptors()
            process.finish(status: status)
        }
        return 0
    }

    private func executeTimed(pipeline: BashPipeline?, portable: Bool) throws -> Int32 {
        let start = Date()
        var status: Int32 = 0
        if let pipeline = pipeline {
            status = try executePipeline(pipeline)
        }
        let elapsed = Date().timeIntervalSince(start)
        let format: String
        if let variable = rawVariable("TIMEFORMAT"), let value = scalarString(variable) {
            format = value
        } else {
            format = "\nreal\t%3lR\nuser\t%3lU\nsys\t%3lS"
        }
        if format.isEmpty { return status }
        let output = expandTimeFormat(format, real: elapsed, user: elapsed * 0.5, sys: elapsed * 0.1)
        if let output = output {
            writeChecked(output + "\n", to: 2, builtin: "time")
        }
        return status
    }

    private func expandTimeFormat(_ format: String, real: Double, user: Double, sys: Double) -> String? {
        let scalars = Array(format.unicodeScalars)
        var output = ""
        var index = 0
        func formatTime(_ value: Double, minutesLength: Bool, width: Int?, precision: Int?) -> String {
            if minutesLength {
                let minutes = Int(value) / 60
                let seconds = value - Double(minutes * 60)
                let digits = precision ?? 3
                return String(format: "%dm%.\(digits)fs", minutes, seconds)
            }
            return String(format: "%.\(precision ?? 3)f", value)
        }
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar != "%" {
                output.unicodeScalars.append(scalar)
                index += 1
                continue
            }
            index += 1
            if index >= scalars.count { break }
            // Flags and width.
            var width: Int?
            var precision: Int?
            var minutesLength = false
            while index < scalars.count {
                let c = scalars[index]
                if c == "-" || c == "+" || c == " " || c == "0" || c == "#" || c == "'" {
                    index += 1
                } else {
                    break
                }
            }
            var widthDigits = ""
            while index < scalars.count, scalars[index].isASCIIDigit {
                widthDigits.unicodeScalars.append(scalars[index])
                index += 1
            }
            if !widthDigits.isEmpty { width = Int(widthDigits) }
            if index < scalars.count, scalars[index] == "." {
                index += 1
                var digits = ""
                while index < scalars.count, scalars[index].isASCIIDigit {
                    digits.unicodeScalars.append(scalars[index])
                    index += 1
                }
                precision = Int(digits)
            }
            guard index < scalars.count else { break }
            let spec = scalars[index]
            index += 1
            if spec == "%" {
                output += "%"
                continue
            }
            if spec == "l" {
                minutesLength = true
                guard index < scalars.count else { break }
                let next = scalars[index]
                index += 1
                switch next {
                case "R": output += formatTime(real, minutesLength: true, width: width, precision: precision)
                case "U": output += formatTime(user, minutesLength: true, width: width, precision: precision)
                case "S": output += formatTime(sys, minutesLength: true, width: width, precision: precision)
                default:
                    reportBuiltinLineError("TIMEFORMAT", "`\(next)': invalid format character")
                    return nil
                }
                continue
            }
            switch spec {
            case "R":
                var text = formatTime(real, minutesLength: minutesLength, width: width, precision: precision)
                if let width = width { text = pad(text, width: width) }
                output += text
            case "U":
                var text = formatTime(user, minutesLength: minutesLength, width: width, precision: precision)
                if let width = width { text = pad(text, width: width) }
                output += text
            case "S":
                var text = formatTime(sys, minutesLength: minutesLength, width: width, precision: precision)
                if let width = width { text = pad(text, width: width) }
                output += text
            case "P":
                let percent = real > 0 ? (user + sys) / real * 100 : 0
                output += String(format: "%.\(precision ?? 2)f", percent)
            default:
                reportBuiltinLineError("TIMEFORMAT", "`\(spec)': invalid format character")
                return nil
            }
        }
        return output
    }

    private func pad(_ text: String, width: Int) -> String {
        if text.count >= width { return text }
        return String(repeating: " ", count: width - text.count) + text
    }

    // MARK: - Function calls

    func callFunction(_ definition: BashFunctionDefinition, arguments: [String]) throws -> Int32 {
        let savedPositionals = state.positionals
        let savedTraps = state.traps
        let savedLine = state.lineNumber
        state.positionals = arguments
        state.functionStack.insert(definition.name, at: 0)
        state.callLines.insert(state.lineNumber, at: 0)
        state.localScopes.append([:])
        functionDepth += 1
        var removedTraps = Set<BashTrap>()
        if !state.errtrace {
            if state.traps.removeValue(forKey: .err) != nil { removedTraps.insert(.err) }
        }
        if !state.functrace {
            if state.traps.removeValue(forKey: .debug) != nil { removedTraps.insert(.debug) }
            if state.traps.removeValue(forKey: .return) != nil { removedTraps.insert(.return) }
        }
        if state.functrace || (state.shopts["extdebug"] ?? false) {
            triggerDebugTrap()
            if let pending = pendingTrapExit {
                pendingTrapExit = nil
                if case .exit(let code) = pending {
                    state.localScopes.removeLast()
                    state.functionStack.removeFirst()
                    state.callLines.removeFirst()
                    state.positionals = savedPositionals
                    state.traps = savedTraps
                    throw BashExit.exit(code)
                }
            }
        }
        var status: Int32 = 0
        var thrown: Error?
        do {
            status = try executeCompoundCommand(definition.body)
        } catch let exit as BashExit {
            switch exit {
            case .return(let code):
                status = code & 0xFF
            default:
                thrown = exit
            }
        } catch {
            thrown = error
        }
        if thrown == nil, !runningTrap, let returnTrap = state.traps[.return] {
            runningTrap = true
            let savedStatus = state.lastStatus
            state.lastStatus = status
            do {
                try executeProgram(returnTrap, topLevel: false)
            } catch let exit as BashExit {
                if case .exit(let code) = exit {
                    thrown = BashExit.exit(code)
                }
            } catch {
                thrown = error
            }
            runningTrap = false
            state.lastStatus = savedStatus
        }
        let currentTraps = state.traps
        if state.localScopes.count > 1 {
            state.localScopes.removeLast()
        } else {
            state.localScopes.removeAll()
        }
        functionDepth -= 1
        state.positionals = savedPositionals
        if !state.functionStack.isEmpty { state.functionStack.removeFirst() }
        if !state.callLines.isEmpty { state.callLines.removeFirst() }
        state.traps = savedTraps
        for (key, program) in currentTraps where savedTraps[key] != program {
            state.traps[key] = program
        }
        for key in savedTraps.keys where currentTraps[key] == nil && !removedTraps.contains(key) {
            state.traps.removeValue(forKey: key)
        }
        state.lineNumber = savedLine
        state.lastStatus = status
        if let thrown = thrown { throw thrown }
        return status
    }

    // MARK: - Simple commands

    func executeSimpleCommand(_ original: BashSimpleCommand) throws -> Int32 {
        var command = original
        state.lineNumber = command.position.line

        if let expanded = expandAliasesInCommand(command) {
            command = expanded
        }
        if let converted = convertSubscriptAssignmentWord(command) ?? convertSpacedSubscriptAssignment(command) {
            command = converted
        }

        // DEBUG trap before the command runs (bash fires it for simple commands,
        // assignments and function calls alike).
        triggerDebugTrap()
        if let pending = pendingTrapExit {
            pendingTrapExit = nil
            if case .exit(let code) = pending { throw BashExit.exit(code) }
            throw pending
        }

        lastCommandSubstitutionStatus = nil

        // 1. Expand the command words first: they see the shell state before any
        //    assignment prefix is applied.
        var argv: [String] = []
        for word in command.words {
            let fields = try expandWord(word)
            argv.append(contentsOf: fields)
        }

        // 2. No command word: assignments persist in the current shell.
        if argv.isEmpty {
            var assignmentTrace: [String] = []
            for assignment in command.assignments {
                if let words = compoundElementWords(assignment.value.parts) {
                    do {
                        try assignCompoundAssignment(name: assignment.name, elementWords: words, append: assignment.append)
                    } catch let error as BashVariableError {
                        reportError(error.text)
                        throw BashRuntimeError.fatal(1)
                    } catch let error as BashRuntimeError {
                        if case .fatal = error { throw error }
                        state.lastStatus = 1
                    }
                    assignmentTrace.append("\(assignment.name)=\(assignment.value.plainText)")
                    continue
                }
                let value = try evaluateAssignmentValue(assignment)
                assignmentTrace.append("\(assignment.name)=\(xtraceQuote(value))")
                do {
                    try assignScalar(assignment.name, value, append: assignment.append)
                } catch let error as BashVariableError {
                    reportError(error.text)
                    throw BashRuntimeError.fatal(1)
                } catch let error as BashRuntimeError {
                    if case .fatal = error { throw error }
                    state.lastStatus = 1
                }
            }
            if state.options.xtrace {
                traceLine(assignmentTrace.joined(separator: " "))
            }
            var scope = RedirectionScope()
            var ok = true
            if !command.redirections.isEmpty {
                let result = try applyRedirections(command.redirections, persistent: false)
                scope = result.scope
                ok = result.ok
                if !ok {
                    restoreRedirections(scope)
                    closeDeferredProcessSubstitutionFDs()
                    state.lastStatus = 1
                    return 1
                }
            }
            restoreRedirections(scope)
            closeDeferredProcessSubstitutionFDs()
            let status: Int32
            if let substitutionStatus = lastCommandSubstitutionStatus {
                status = substitutionStatus
            } else {
                status = 0
            }
            state.lastStatus = status
            state.pipeStatus = [status]
            return status
        }

        let name = argv[0]
        let arguments = Array(argv.dropFirst())

        // 3. Evaluate assignment prefixes sequentially: later ones see earlier ones.
        var tempSnapshots: [VariableSnapshot] = []
        var tempEnv: [String: String] = [:]
        var assignmentFailed = false
        var appliedNames = Set<String>()
        var assignmentTrace: [String] = []
        let savedTempOrder = tempEnvOrder
        tempEnvOrder = []
        defer { tempEnvOrder = savedTempOrder }
        for assignment in command.assignments {
            let parsedName = parseNameWithSubscript(assignment.name)?.name ?? assignment.name
            if !appliedNames.contains(parsedName) {
                let snapshot = snapshotVariable(parsedName)
                tempSnapshots.append(snapshot)
                appliedNames.insert(parsedName)
            }
            let value: String
            do {
                value = try evaluateAssignmentValue(assignment)
            } catch {
                restoreVariableSnapshots(tempSnapshots)
                throw error
            }
            assignmentTrace.append("\(assignment.name)=\(xtraceQuote(value))")
            do {
                try assignScalar(assignment.name, value, append: assignment.append)
                if parseNameWithSubscript(assignment.name)?.index != nil {
                    // index assignment: not part of the command environment
                } else {
                    tempEnv[parsedName] = value
                    if let existing = tempEnvOrder.firstIndex(of: parsedName) {
                        tempEnvOrder.remove(at: existing)
                    }
                    tempEnvOrder.append(parsedName)
                }
            } catch let error as BashVariableError {
                reportError(error.text)
                assignmentFailed = true
                if case .message = error {
                    // continue: bash reports and still runs the command
                }
            } catch let error as BashRuntimeError {
                restoreVariableSnapshots(tempSnapshots)
                if case .fatal = error { throw error }
                reportError("assignment error")
                assignmentFailed = true
            }
        }

        // Trace before redirections are applied: xtrace goes to the shell's own stderr.
        if state.options.xtrace {
            var traceParts = assignmentTrace
            traceParts.append(contentsOf: argv.map { xtraceQuote($0) })
            traceLine(traceParts.joined(separator: " "))
        }

        // 4. Redirections. `exec` redirections persist beyond the command.
        let isExecBuiltin = name == "exec" && state.functions[name] == nil
            && builtinNames.contains("exec") && !state.disabledBuiltins.contains("exec")
        var scope = RedirectionScope()
        if !command.redirections.isEmpty {
            let result = try applyRedirections(command.redirections, persistent: isExecBuiltin)
            scope = result.scope
            if !result.ok {
                if !isExecBuiltin { restoreRedirections(scope) }
                restoreVariableSnapshots(tempSnapshots)
                closeDeferredProcessSubstitutionFDs()
                state.lastStatus = 1
                state.pipeStatus = [1]
                return 1
            }
        }

        // 5. Run the command.
        var status: Int32 = 0
        var restoreAfter = true
        do {
            if state.posix && isSpecialBuiltin(name) && state.functions[name] == nil {
                status = try dispatchCommand(name: name, arguments: arguments, skipFunctions: false,
                                             tempEnv: tempEnv, builtinOnly: false)
                if !assignmentFailed {
                    restoreAfter = false
                }
            } else {
                status = try dispatchCommand(name: name, arguments: arguments, skipFunctions: false,
                                             tempEnv: tempEnv, builtinOnly: false)
            }
            if brokenPipeExit {
                brokenPipeExit = false
                throw BashExit.exit(141)
            }
        } catch {
            if !isExecBuiltin { restoreRedirections(scope) }
            if restoreAfter { restoreVariableSnapshots(tempSnapshots) }
            closeDeferredProcessSubstitutionFDs()
            throw error
        }
        if !isExecBuiltin { restoreRedirections(scope) }
        if restoreAfter {
            restoreVariableSnapshots(tempSnapshots)
        }
        closeDeferredProcessSubstitutionFDs()
        lastArgumentForUnderscore = arguments.last ?? name
        if arguments.isEmpty {
            setUnderscore(name)
        } else if let last = arguments.last {
            setUnderscore(last)
        }
        state.lastStatus = status
        state.pipeStatus = [status]
        return status
    }

    func setUnderscore(_ value: String) {
        if var variable = state.variables["_"] {
            variable.value = .scalar(value)
            state.variables["_"] = variable
        } else {
            state.variables["_"] = BashVariable(value: .scalar(value), attributes: .exported)
        }
    }

    func evaluateAssignmentValue(_ assignment: BashAssignment) throws -> String {
        do {
            let raw = try expandPartsRaw(assignment.value.parts, inQuotes: false)
            return joinRawFields(raw)
        } catch let error as BashRuntimeError {
            throw error
        } catch let error as BashVariableError {
            reportError(error.text)
            throw BashRuntimeError.fatal(1)
        }
    }

    // MARK: - Compound array assignments `a=(x y)`, `a+=([1]=x)`

    func compoundElementWords(_ parts: [BashWordPart]) -> [BashWord]? {
        guard let first = parts.first, case .literal(let firstText) = first, firstText == "(",
              let last = parts.last, case .literal(let lastText) = last, lastText == ")" else {
            return nil
        }
        let inner = Array(parts[1..<(parts.count - 1)])
        var words: [BashWord] = []
        var current: [BashWordPart] = []
        for part in inner {
            if case .literal(let text) = part, text == " " {
                if !current.isEmpty {
                    words.append(BashWord(current))
                    current = []
                }
            } else {
                current.append(part)
            }
        }
        if !current.isEmpty { words.append(BashWord(current)) }
        return words
    }

    func assignCompoundAssignment(name: String, elementWords: [BashWord], append: Bool) throws {
        let resolved = try resolveNameref(name)
        let targetName = resolved.name
        var variable = rawVariable(targetName) ?? BashVariable(value: .indexed([:]))
        if variable.attributes.contains(.readonly) {
            throw BashVariableError.readonly(targetName)
        }
        var isAssoc = false
        switch variable.value {
        case .associative: isAssoc = true
        case .indexed: isAssoc = false
        case .scalar(let old):
            if old.isEmpty {
                variable.value = .indexed([:])
            } else {
                variable.value = .indexed([0: old])
            }
            isAssoc = false
        }
        if append {
            // Keep existing elements.
        } else if isAssoc {
            variable.value = .associative([:])
        } else {
            variable.value = .indexed([:])
        }
        var indexed: [Int: String] = [:]
        var assoc: [String: String] = [:]
        if case .indexed(let existing) = variable.value { indexed = existing }
        if case .associative(let existing) = variable.value { assoc = existing }
        var nextIndex = (indexed.keys.max() ?? -1) + 1

        for word in elementWords {
            var valueWord = word
            var keyText: String?
            if let first = word.parts.first, case .literal(let text) = first, text.hasPrefix("["),
               let close = text.firstIndex(of: "]"), close < text.index(before: text.endIndex),
               text[text.index(after: close)] == "=" {
                keyText = String(text[text.index(after: text.startIndex)..<close])
                let remainder = String(text[text.index(after: text.index(after: close))...])
                var newParts: [BashWordPart] = []
                if !remainder.isEmpty { newParts.append(.literal(remainder)) }
                newParts.append(contentsOf: word.parts.dropFirst())
                valueWord = BashWord(newParts)
            }
            if let keyText = keyText {
                let value = try evaluateWord(valueWord)
                let finalValue = transformValueForAttributes(value, attributes: variable.attributes)
                if isAssoc {
                    let key = try expandAssociativeSubscript(keyText)
                    assoc[key] = finalValue
                } else {
                    let indexValue = try evaluateArithmetic(keyText)
                    var index = Int(indexValue)
                    if index < 0 {
                        index = (indexed.keys.max() ?? -1) + 1 + index
                        if index < 0 { index = 0 }
                    }
                    indexed[index] = finalValue
                    nextIndex = max(nextIndex, index + 1)
                }
            } else {
                let fields = try expandWord(valueWord)
                for field in fields {
                    let finalValue = transformValueForAttributes(field, attributes: variable.attributes)
                    if isAssoc {
                        assoc[field] = ""
                    } else {
                        indexed[nextIndex] = finalValue
                        nextIndex += 1
                    }
                }
            }
        }
        if isAssoc {
            variable.value = .associative(assoc)
        } else {
            variable.value = .indexed(indexed)
        }
        variable.attributes.remove(.nameref)
        writeRawVariable(targetName, variable)
    }

    // MARK: - Variable snapshots for temporary assignments

    struct VariableSnapshot {
        var name: String
        var existedLocally: Bool
        var localScopeIndex: Int?
        var oldValue: BashVariable?
        var existedGlobally: Bool
    }

    func snapshotVariable(_ name: String) -> VariableSnapshot {
        for index in stride(from: state.localScopes.count - 1, through: 0, by: -1) {
            if state.localScopes[index][name] != nil {
                return VariableSnapshot(name: name, existedLocally: true, localScopeIndex: index,
                                        oldValue: state.localScopes[index][name] ?? nil, existedGlobally: false)
            }
        }
        let old = state.variables[name]
        return VariableSnapshot(name: name, existedLocally: false, localScopeIndex: nil, oldValue: old,
                                existedGlobally: old != nil)
    }

    func restoreVariableSnapshots(_ snapshots: [VariableSnapshot]) {
        for snapshot in snapshots.reversed() {
            if snapshot.existedLocally, let index = snapshot.localScopeIndex, index < state.localScopes.count {
                state.localScopes[index][snapshot.name] = snapshot.oldValue
            } else {
                if snapshot.existedGlobally {
                    state.variables[snapshot.name] = snapshot.oldValue
                } else {
                    state.variables.removeValue(forKey: snapshot.name)
                }
            }
        }
    }

    // MARK: - Alias expansion

    func expandAliasesInCommand(_ original: BashSimpleCommand) -> BashSimpleCommand? {
        guard state.options.expandAliases || (state.shopts["expand_aliases"] ?? false) else { return nil }
        var command = original
        var changed = false
        var seen = Set<String>()
        for _ in 0..<32 {
            guard let first = command.words.first, first.parts.count == 1,
                  case .literal(let rawName) = first.parts[0] else { break }
            let name = rawName
            guard !seen.contains(name) else { break }
            guard let aliasText = aliasesText[name] else { break }
            let generation = state.aliasGeneration[name] ?? 0
            let definitionLine = state.aliasDefinitionLine[name] ?? 0
            let allowed = generation < parserGeneration || definitionLine < command.position.line
            guard allowed else { break }
            guard let program = try? BashParser.parse(aliasText, options: BashParserOptions(extendedGlobbing: state.options.extglob)) else { break }
            guard program.commands.count == 1, let complete = program.commands.first,
                  !complete.background, complete.redirections.isEmpty,
                  complete.list.rest.isEmpty,
                  complete.list.first.commands.count == 1,
                  case .simple(let aliasCommand) = complete.list.first.commands[0],
                  !aliasCommand.words.isEmpty else { break }
            seen.insert(name)
            var merged = aliasCommand
            merged.words.append(contentsOf: command.words.dropFirst())
            merged.assignments = command.assignments + merged.assignments
            merged.redirections = merged.redirections + command.redirections
            merged.position = command.position
            command = merged
            changed = true
        }
        return changed ? command : nil
    }

    /// Recognise an assignment whose subscript contains quoting or an expansion
    /// (`m['a b']=1`, `m[$k]=v`), which the parser does not mark as an assignment.
    func convertSubscriptAssignmentWord(_ command: BashSimpleCommand) -> BashSimpleCommand? {
        guard command.assignments.isEmpty, command.words.count == 1 else { return nil }
        let word = command.words[0]
        var prefixText = ""
        var valueParts: [BashWordPart]? = nil
        for part in word.parts {
            switch part {
            case .literal(let text):
                if let equals = text.firstIndex(of: "=") {
                    let before = String(text[..<equals])
                    let after = String(text[text.index(after: equals)...])
                    prefixText += before
                    var rest: [BashWordPart] = []
                    if !after.isEmpty { rest.append(.literal(after)) }
                    valueParts = rest
                } else {
                    prefixText += BashWordPart.literal(text).plainText
                }
            case .parameter(let parameter):
                prefixText += parameter.sourceText
            case .singleQuoted(let text), .ansiCQuoted(let text):
                prefixText += text
            case .doubleQuoted(let inner):
                prefixText += inner.map { $0.plainText }.joined()
            default:
                if valueParts == nil { return nil }
            }
            if valueParts != nil { break }
        }
        guard var remainingValue = valueParts, let parsed = parseNameWithSubscript(prefixText), parsed.index != nil else {
            return nil
        }
        // Append the remaining parts after the part that held '='.
        var foundEqualsPart = false
        var collected: [BashWordPart] = []
        for part in word.parts {
            if foundEqualsPart {
                collected.append(part)
                continue
            }
            if case .literal(let text) = part, text.contains("=") {
                foundEqualsPart = true
            }
        }
        remainingValue.append(contentsOf: collected)
        let assignment = BashAssignment(name: prefixText, value: BashWord(remainingValue), append: false, position: command.position)
        return BashSimpleCommand(assignments: [assignment], words: [], redirections: command.redirections, position: command.position)
    }

    /// The parser splits `m[c d]=2` at the blank because a subscript with spaces is
    /// only allowed in assignments. Re-join the pieces when the pattern matches.
    func convertSpacedSubscriptAssignment(_ command: BashSimpleCommand) -> BashSimpleCommand? {
        guard command.assignments.isEmpty, command.words.count >= 2 else { return nil }
        var texts: [String] = []
        for word in command.words {
            for part in word.parts {
                switch part {
                case .literal(let text):
                    if text.contains("$") || text.contains("`") { return nil }
                    texts.append(text)
                default:
                    return nil
                }
            }
        }
        let joined = texts.joined(separator: " ")
        guard let equals = joined.firstIndex(of: "=") else { return nil }
        let lhs = String(joined[..<equals])
        guard lhs.contains("["), lhs.hasSuffix("]") else { return nil }
        let base = String(lhs[..<lhs.firstIndex(of: "[")!])
        guard BashText.isName(base) else { return nil }
        let value = String(joined[joined.index(after: equals)...])
        let assignment = BashAssignment(name: lhs, value: BashWord(literal: value), append: false, position: command.position)
        return BashSimpleCommand(assignments: [assignment], words: [], redirections: command.redirections, position: command.position)
    }

    // MARK: - Command dispatch

    func isSpecialBuiltin(_ name: String) -> Bool {
        return ["!", ":", ".", "break", "continue", "eval", "exec", "exit", "export", "readonly", "return",
                "set", "shift", "times", "trap", "unset"].contains(name)
    }

    enum ExternalResolution {
        case found(String)
        case notFound
        case noSuchFile
        case permissionDenied(String)
        case tooManyFiles
    }

    func currentPATH() -> String? {
        if let variable = rawVariable("PATH"), let value = scalarString(variable) {
            return normalString(value)
        }
        return nil
    }

    func resolveExternalCommand(_ name: String, useHash: Bool = true, pathValue: String? = nil) -> ExternalResolution {
        if name.isEmpty { return .notFound }
        if name.contains("/") {
            let fsPath = normalString(resolveShellPath(name))
            var info = stat()
            if stat(fsPath, &info) != 0 {
                if errno == EACCES { return .permissionDenied(name) }
                return .notFound
            }
            if (info.st_mode & S_IFMT) == S_IFDIR {
                return .permissionDenied(name)
            }
            if access(fsPath, X_OK) != 0 {
                return .permissionDenied(name)
            }
            return .found(name)
        }
        if useHash, pathValue == nil, state.hashall, let hashed = state.hashTable[name] {
            let path = normalString(resolveShellPath(hashed))
            if access(path, X_OK) == 0 {
                return .found(hashed)
            }
            state.hashTable.removeValue(forKey: name)
            state.hashHits.removeValue(forKey: name)
        }
        let pathString: String?
        if let pathValue = pathValue {
            pathString = pathValue
        } else if let variable = rawVariable("PATH"), let value = scalarString(variable) {
            pathString = normalString(value)
        } else {
            pathString = nil
        }
        if pathString == nil || pathString == "" {
            // With PATH unset or empty the shell tries the name in the current dir.
            let fsPath = normalString(resolveShellPath(name))
            var info = stat()
            if stat(fsPath, &info) == 0 {
                if (info.st_mode & S_IFMT) == S_IFDIR { return .notFound }
                if access(fsPath, X_OK) == 0 { return .found(name) }
                return .permissionDenied("./" + name)
            }
            if let platform = filesystem.commandPath(name, inDirectory: ".") { return .found(platform) }
            return .noSuchFile
        }
        var permissionPath: String?
        for component in pathString!.split(separator: ":", omittingEmptySubsequences: false) {
            let directory = component.isEmpty ? "." : String(component)
            let candidate = directory.hasSuffix("/") ? directory + name : directory + "/" + name
            let fsCandidate = normalString(resolveShellPath(candidate))
            var info = stat()
            if stat(fsCandidate, &info) == 0, (info.st_mode & S_IFMT) != S_IFDIR {
                if access(fsCandidate, X_OK) == 0 {
                    return .found(candidate)
                }
                if permissionPath == nil { permissionPath = candidate }
            }
            if let platform = filesystem.commandPath(name, inDirectory: directory) {
                return .found(platform)
            }
        }
        if let permissionPath = permissionPath {
            return .permissionDenied(permissionPath)
        }
        return .notFound
    }

    /// Execute `name arguments` honouring functions, builtins, and external commands.
    func dispatchCommand(name: String, arguments: [String], skipFunctions: Bool, tempEnv: [String: String],
                         builtinOnly: Bool, argv0Override: String? = nil, functionOverrideAllowed: Bool = true) throws -> Int32 {
        if !builtinOnly && !skipFunctions, state.functions[name] != nil, !isSpecialBuiltin(name) {
            return try callFunction(state.functions[name]!, arguments: arguments)
        }
        if builtinNames.contains(name) && !state.disabledBuiltins.contains(name) {
            if state.functions[name] == nil || skipFunctions || isSpecialBuiltin(name) || builtinOnly {
                return try runBuiltin(name: name, arguments: arguments)
            }
        }
        if builtinOnly {
            reportBuiltin("builtin", "\(name): not a shell builtin")
            return 1
        }
        if !skipFunctions, state.functions[name] != nil {
            return try callFunction(state.functions[name]!, arguments: arguments)
        }
        return try runExternalCommand(name: name, arguments: arguments, tempEnv: tempEnv, argv0Override: argv0Override)
    }

    func runExternalCommand(name: String, arguments: [String], tempEnv: [String: String],
                            argv0Override: String? = nil, clearEnvironment: Bool = false,
                            forcePath: String? = nil) throws -> Int32 {
        let pathValue = currentPATH()
        let resolution: ExternalResolution
        if let forcePath = forcePath {
            resolution = resolveExternalCommand(name, useHash: false, pathValue: forcePath)
        } else {
            resolution = resolveExternalCommand(name, useHash: tempEnv["PATH"] == nil, pathValue: tempEnv["PATH"])
        }
        let executable: String
        switch resolution {
        case .found(let path):
            executable = path
        case .notFound:
            if name.contains("/") {
                reportError("\(name): No such file or directory")
            } else {
                reportError("\(name): command not found")
            }
            state.lastStatus = 127
            return 127
        case .noSuchFile:
            reportError("\(name): No such file or directory")
            state.lastStatus = 127
            return 127
        case .permissionDenied(let path):
            // Distinguish a directory from a non-executable file.
            let checkPath = path.contains("/") ? normalString(resolveShellPath(path)) : normalString(resolveShellPath(path))
            var info = stat()
            if stat(checkPath, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR {
                reportError("\(name.contains("/") ? name : path): Is a directory")
                state.lastStatus = 126
                return 126
            }
            reportError("\(path): Permission denied")
            state.lastStatus = 126
            return 126
        case .tooManyFiles:
            reportError("\(name): Too many open files")
            state.lastStatus = 126
            return 126
        }
        // Hash the resolved path for commands found through PATH and count hits.
        if !name.contains("/"), tempEnv["PATH"] == nil, state.hashall {
            if state.hashTable[name] != nil {
                state.hashHits[name] = (state.hashHits[name] ?? 0) + 1
            } else {
                state.hashTable[name] = executable
                state.hashHits[name] = 1
            }
        }
        let argv: [String]
        if let argv0 = argv0Override {
            argv = [argv0] + arguments
        } else {
            argv = [name] + arguments
        }
        var environment = clearEnvironment ? [String]() : exportedEnvironment(extra: tempEnv, extraOrder: tempEnvOrder.isEmpty ? nil : tempEnvOrder)
        if clearEnvironment {
            environment = tempEnv.map { "\($0.key)=\($0.value)" }.sorted()
        }
        let prepared = try prepareDescriptorsForSpawn()
        defer { prepared.cleanup() }
        let request = BashCommandRequest(executable: executable, arguments: argv, environment: environment,
                                         directory: normalString(state.directory),
                                         standardInput: prepared.stdin, standardOutput: prepared.stdout,
                                         standardError: prepared.stderr)
        let rawStatus: Int32
        do {
            rawStatus = try runForegroundExternal(request)
        } catch let error as BashSpawnError {
            prepared.cleanup()
            switch error {
            case .notFound:
                if name.contains("/") {
                    reportError("\(name): No such file or directory")
                } else {
                    reportError("\(name): command not found")
                }
                state.lastStatus = 127
                return 127
            case .permission(let path):
                reportError("\(path): Permission denied")
                state.lastStatus = 126
                return 126
            case .tooManyFiles:
                reportError("\(name): Too many open files")
                state.lastStatus = 126
                return 126
            case .failed(let message):
                reportError("\(name): \(message)")
                state.lastStatus = 126
                return 126
            }
        }
        prepared.finish()
        let status = decodeWaitStatus(rawStatus)
        state.lastStatus = status
        return status
    }

    func decodeWaitStatus(_ raw: Int32) -> Int32 {
        let signal = raw & 0x7F
        if signal != 0 {
            return 128 + signal
        }
        return (raw >> 8) & 0xFF
    }

    // MARK: - Descriptor materialization for spawning

    struct PreparedDescriptors {
        var stdin: Int32
        var stdout: Int32
        var stderr: Int32
        var cleanup: () -> Void
        var finish: () -> Void
    }

    func prepareDescriptorsForSpawn() throws -> PreparedDescriptors {
        var tempFiles: [(path: String, fd: Int32, buffer: BashBuffer?)] = []
        var openedFds: [Int32] = []
        var postActions: [() -> Void] = []

        func materializeInput(fd: Int32) -> Int32 {
            guard let descriptor = descriptors[fd], !descriptor.isClosed else { return -1 }
            if let kernel = descriptor.kernelFD {
                return kernel
            }
            if let buffer = descriptor.channel.buffer {
                let bytes = buffer.readToEnd()
                let tempPath = makeTemporaryFile(prefix: "in")
                let (fileFD, _) = openFileDescriptor(path: tempPath, flags: O_RDWR | O_CREAT | O_TRUNC, mode: 0o600)
                guard fileFD >= 0 else { return -1 }
                _ = bytes.withUnsafeBytes { raw -> Int in
                    #if canImport(Glibc)
                    return Glibc.write(fileFD, raw.baseAddress, raw.count)
                    #else
                    return Darwin.write(fileFD, raw.baseAddress, raw.count)
                    #endif
                }
                lseek(fileFD, 0, SEEK_SET)
                tempFiles.append((tempPath, fileFD, nil))
                openedFds.append(fileFD)
                FileHandle.standardError.write(Data("[fd] materialized stdin fd \(fileFD) in pid \(getpid())\n".utf8))
                return fileFD
            }
            return -1
        }

        func materializeOutput(fd: Int32) -> Int32 {
            guard let descriptor = descriptors[fd], !descriptor.isClosed else { return -1 }
            if let kernel = descriptor.kernelFD {
                return kernel
            }
            if let buffer = descriptor.channel.buffer {
                let tempPath = makeTemporaryFile(prefix: "out")
                let (fileFD, _) = openFileDescriptor(path: tempPath, flags: O_RDWR | O_CREAT | O_TRUNC, mode: 0o600)
                guard fileFD >= 0 else { return -1 }
                tempFiles.append((tempPath, fileFD, buffer))
                openedFds.append(fileFD)
                postActions.append {
                    lseek(fileFD, 0, SEEK_SET)
                    var data: [UInt8] = []
                    var chunk = [UInt8](repeating: 0, count: 4096)
                    while true {
                        let n = read(fileFD, &chunk, chunk.count)
                        if n <= 0 { break }
                        data.append(contentsOf: chunk[0..<n])
                    }
                    if !data.isEmpty { buffer.write(data) }
                }
                return fileFD
            }
            return -1
        }

        let stdinFD = materializeInput(fd: 0)
        let stdoutFD = materializeOutput(fd: 1)
        let stderrFD = materializeOutput(fd: 2)
        let files = tempFiles
        let fdsToClose = openedFds
        var finished = false
        let finish = {
            if finished { return }
            finished = true
            for action in postActions { action() }
        }
        let cleanup = {
            for fd in fdsToClose {
                if fd >= 0 {
                    FileHandle.standardError.write(Data("[fd] prepared cleanup closing \(fd)\n".utf8))
                    systemClose(fd)
                }
            }
            for file in files {
                unlink(file.path)
            }
        }
        return PreparedDescriptors(stdin: stdinFD, stdout: stdoutFD, stderr: stderrFD, cleanup: cleanup, finish: finish)
    }

    /// Read a raw line from a descriptor (for select and history-style input).
    func readLineRaw(from fd: Int32) -> String? {
        guard let descriptor = descriptors[fd], !descriptor.isClosed else { return nil }
        var bytes: [UInt8] = []
        var sawAny = false
        while true {
            let (chunk, error) = descriptor.readWithError(1)
            if let error = error {
                _ = error
                break
            }
            if chunk.isEmpty {
                break
            }
            sawAny = true
            bytes.append(chunk[0])
            if chunk[0] == 0x0A { break }
        }
        if !sawAny { return nil }
        return stringFromBytes(bytes, utf8: state.utf8Locale)
    }

    // MARK: - Traces

    func traceLine(_ text: String) {
        let ps4Raw = scalarString(rawVariable("PS4")) ?? "+ "
        let ps4Expanded = (try? expandHereDocumentText(ps4Raw)) ?? ps4Raw
        let prefix = expandPromptString(ps4Expanded)
        let line = prefix + text
        if let onTrace = onTrace {
            onTrace(line)
        } else {
            // xtrace goes to the shell's own stderr (or BASH_XTRACEFD).
            var fd: Int32 = 2
            if let variable = rawVariable("BASH_XTRACEFD"), let value = scalarString(variable), let number = Int32(value) {
                fd = number
            }
            if let descriptor = descriptors[fd], !descriptor.isClosed {
                write(line + "\n", to: fd)
            } else {
                write(line + "\n", to: 2)
            }
        }
    }

    func reportBuiltin(_ command: String, _ message: String) {
        reportBuiltinError(command, message)
    }
}
