import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// MARK: - Runtime shared state and background processes

/// A process that is not an OS child of the shell: a background subshell, a coproc
/// body, or a process substitution running in its own thread. It presents the same
/// BashProcess interface so `$!`, `wait` and `kill` work uniformly.
final class BashBackgroundProcess: BashProcess, @unchecked Sendable {
    let identifier: Int32
    private let condition = NSCondition()
    private var finished = false
    private var rawStatus: Int32 = 0
    private var children: [BashProcess] = []
    private var terminated = false
    private var killed = false

    init(identifier: Int32) {
        self.identifier = identifier
    }

    func attach(_ process: BashProcess) {
        condition.lock()
        children.append(process)
        let shouldTerminate = terminated
        let shouldKill = killed
        condition.unlock()
        if shouldKill {
            process.kill()
        } else if shouldTerminate {
            process.terminate()
        }
    }

    func finish(status: Int32) {
        condition.lock()
        if !finished {
            finished = true
            rawStatus = status << 8
        }
        condition.broadcast()
        condition.unlock()
    }

    func wait() -> Int32 {
        condition.lock()
        while !finished { condition.wait() }
        let status = rawStatus
        condition.unlock()
        return status
    }

    var hasEnded: Bool {
        condition.lock()
        defer { condition.unlock() }
        if finished { return true }
        if !children.isEmpty && children.allSatisfy({ $0.hasEnded }) { return true }
        return false
    }

    func terminate() {
        condition.lock()
        terminated = true
        let current = children
        condition.unlock()
        for process in current { process.terminate() }
    }

    func kill() {
        condition.lock()
        killed = true
        let current = children
        condition.unlock()
        for process in current { process.kill() }
    }
}

final class BashRuntimeShared: @unchecked Sendable {
    let lock = NSLock()
    var pendingSignals: [Int32] = []
    var background: [Int32: BashProcess] = [:]
    var nextVirtualPID: Int32 = 900_000
    var temporaryDirectory: String?
    var foregroundProcess: BashProcess?
    var foregroundProcessLock = NSLock()
    var interruptCount = 0
    var spawnLock = NSLock()
    var activePathFDs: Set<Int32> = []
    var nextTempFileID = 0
    /// Use FIFOs in the temporary directory for process substitution instead of `/dev/fd/N`.
    var namedPipeProcessSubstitution = false

    func nextPID() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        nextVirtualPID += 1
        return nextVirtualPID
    }

    func register(_ process: BashProcess) {
        lock.lock()
        background[process.identifier] = process
        lock.unlock()
    }

    func unregister(_ identifier: Int32) {
        lock.lock()
        background.removeValue(forKey: identifier)
        lock.unlock()
    }

    func process(for identifier: Int32) -> BashProcess? {
        lock.lock()
        defer { lock.unlock() }
        return background[identifier]
    }

    func queueSignal(_ signo: Int32) {
        lock.lock()
        pendingSignals.append(signo)
        lock.unlock()
    }

    func popSignal() -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        if pendingSignals.isEmpty { return nil }
        return pendingSignals.removeFirst()
    }

    func hasPendingSignals() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !pendingSignals.isEmpty
    }

    func makeTemporaryDirectory() -> String {
        lock.lock()
        defer { lock.unlock() }
        if let directory = temporaryDirectory { return directory }
        let base = NSTemporaryDirectory()
        let name = "bashcore-\(getpid())-\(UInt32.random(in: 0..<UInt32.max))"
        let path = (base as NSString).appendingPathComponent(name)
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        temporaryDirectory = path
        return path
    }

    func cleanUpTemporaryFiles() {
        lock.lock()
        let directory = temporaryDirectory
        temporaryDirectory = nil
        lock.unlock()
        if let directory = directory {
            try? FileManager.default.removeItem(atPath: directory)
        }
    }
}

// MARK: - Errors

enum BashRuntimeError: Error {
    /// A fatal expansion or runtime error: already printed; the script exits with this status.
    case fatal(Int32)
    /// A non-fatal command error (status 1...), already printed.
    case status(Int32, message: String? = nil)
}

enum BashVariableError: Error {
    case readonly(String)
    case invalidName(String)
    case notFound(String)
    case message(String)

    var text: String {
        switch self {
        case .readonly(let name): return "\(name): readonly variable"
        case .invalidName(let text): return "`\(text)': not a valid identifier"
        case .notFound(let name): return "\(name): not found"
        case .message(let text): return text
        }
    }
}

// MARK: - The interpreter

public final class BashInterpreter: @unchecked Sendable {
    public var state: BashState
    public var descriptors: [Int32: BashDescriptor]
    public let spawner: BashProcessSpawner
    public let filesystem: BashFileSystem
    public let facts: BashHostFacts
    public var onTrace: ((String) -> Void)?

    let runtime: BashRuntimeShared
    var isRoot = true
    var loopDepth = 0
    var functionDepth = 0
    var errexitSuppressed = 0
    var runningTrap = false
    var evaluatingCondition = 0
    var lastCommandSubstitutionStatus: Int32?
    var closedDescriptorHook: [Int32] = []
    var aliasesText: [String: String] = [:]
    var activeProcessSubstitutions: [String] = []
    var foregroundWait: Bool = false
    var processingDebug: Bool = false
    var lastPipelineText: String = ""
    var parserGeneration: Int = 0
    var commandPositionLine: Int = 0
    var specialBuiltinContext = false
    var lastArgumentForUnderscore: String?
    var tempFileCounter: Int = 0
    var inSubshell = false
    var sourcedFileStack: [String] = []
    var deferredProcessSubstitutionFDs: [Int32] = []
    var backgroundProcesses: [Int32: BashProcess] = [:]
    var notifiedJobs: Set<Int32> = []
    var currentBackgroundProcess: BashBackgroundProcess?
    var brokenPipeExit = false
    var tempEnvOrder: [String] = []

    public init(state: BashState, spawner: BashProcessSpawner, filesystem: BashFileSystem, facts: BashHostFacts) {
        self.state = state
        self.spawner = spawner
        self.filesystem = filesystem
        self.facts = facts
        self.runtime = BashRuntimeShared()
        let input = BashBuffer([], closed: true)
        let output = BashBuffer()
        let errors = BashBuffer()
        self.descriptors = [
            0: BashDescriptor(buffer: input),
            1: BashDescriptor(buffer: output),
            2: BashDescriptor(buffer: errors),
        ]
        if self.state.sourceStack.isEmpty { self.state.sourceStack = ["environment"] }
        self.state.shellFlagsExtra.insert("c")
        if self.state.shellName.isEmpty { self.state.shellName = "/bin/bash" }
        bootstrapIfNeeded()
    }

    /// Internal initializer sharing the runtime hub (used for subshells).
    init(copying other: BashInterpreter, state: BashState, descriptors: [Int32: BashDescriptor], isRoot: Bool) {
        self.state = state
        self.spawner = other.spawner
        self.filesystem = other.filesystem
        self.facts = other.facts
        self.runtime = other.runtime
        self.descriptors = descriptors
        self.isRoot = isRoot
        self.aliasesText = other.aliasesText
        self.parserGeneration = other.parserGeneration
        self.sourcedFileStack = other.sourcedFileStack
        self.onTrace = other.onTrace
    }

    private func bootstrapIfNeeded() {
        if state.variables.isEmpty {
            for (name, value) in facts.environment {
                state.variables[name] = BashVariable(value: .scalar(value), attributes: .exported)
            }
            if state.directory.isEmpty { state.directory = facts.homeDirectory }
            if state.variables["PWD"] == nil {
                state.variables["PWD"] = BashVariable(value: .scalar(state.directory), attributes: .exported)
            }
            ensureDefaultVariables()
        }
        // Learn the locale from the environment.
        let locale = scalarString(state.variables["LC_ALL"]) ?? scalarString(state.variables["LANG"])
        if let locale = locale {
            let upper = locale.uppercased()
            state.utf8Locale = upper.contains("UTF-8") || upper.contains("UTF8")
        }
    }

    func ensureDefaultVariables() {
        if state.variables["IFS"] == nil {
            state.variables["IFS"] = BashVariable(value: .scalar(" \t\n"))
        }
        if state.variables["OPTIND"] == nil {
            state.variables["OPTIND"] = BashVariable(value: .scalar("1"))
        }
        if state.variables["PS4"] == nil {
            state.variables["PS4"] = BashVariable(value: .scalar("+ "))
        }
        if state.variables["PS2"] == nil {
            state.variables["PS2"] = BashVariable(value: .scalar("> "))
        }
        if state.variables["PS3"] == nil {
            state.variables["PS3"] = BashVariable(value: .scalar("#? "))
        }
        if state.variables["BASH"] == nil {
            state.variables["BASH"] = BashVariable(value: .scalar(state.shellName), attributes: .exported)
        }
        if state.variables["_"] == nil {
            state.variables["_"] = BashVariable(value: .scalar(state.shellName), attributes: .exported)
        }
        if state.variables["BASH_VERSION"] == nil {
            state.variables["BASH_VERSION"] = BashVariable(value: .scalar("5.2.21(1)-release"))
        }
        if state.variables["BASH_VERSINFO"] == nil {
            state.variables["BASH_VERSINFO"] = BashVariable(value: .indexed([0: "5", 1: "2", 2: "21", 3: "1", 4: "release", 5: "x86_64-pc-linux-gnu"]))
        }
        if state.variables["SHLVL"] == nil {
            state.variables["SHLVL"] = BashVariable(value: .scalar("1"), attributes: .exported)
        }
        if state.variables["PPID"] == nil {
            state.variables["PPID"] = BashVariable(value: .scalar(String(getppid())))
        }
        if state.variables["HOSTNAME"] == nil {
            state.variables["HOSTNAME"] = BashVariable(value: .scalar(facts.hostName))
        }
        if state.variables["HOME"] == nil {
            state.variables["HOME"] = BashVariable(value: .scalar(facts.homeDirectory))
        }
        if state.variables["UID"] == nil {
            state.variables["UID"] = BashVariable(value: .scalar(String(getuid())))
        }
        if state.variables["EUID"] == nil {
            state.variables["EUID"] = BashVariable(value: .scalar(String(geteuid())))
        }
    }

    // MARK: - Basic output and error helpers

    func scalarString(_ variable: BashVariable?) -> String? {
        guard let variable = variable else { return nil }
        switch variable.value {
        case .scalar(let text): return text
        case .indexed(let elements): return elements[0]
        case .associative(let map): return map["0"]
        }
    }

    /// Write text to the descriptor `fd`, converting the internal string form to raw bytes.
    public func write(_ text: String, to fd: Int32) {
        guard let descriptor = descriptors[fd], !descriptor.isClosed else { return }
        let bytes = rawBytes(of: text)
        do {
            try descriptor.write(bytes)
        } catch {
            // A closed pipe is not fatal to the shell; builtins report it themselves.
        }
    }

    func writeError(_ text: String) {
        write(text, to: 2)
    }

    /// `bashcorpus: line N: message`
    func reportError(_ message: String) {
        let prefix = "\(state.scriptName): line \(state.lineNumber): "
        writeError(prefix + message + "\n")
    }

    /// `bashcorpus: line N: command: message`
    func reportBuiltinError(_ command: String, _ message: String) {
        writeError("\(state.scriptName): line \(state.lineNumber): \(command): \(message)\n")
    }

    /// `bashcorpus: line N: command: message` for some builtins (history, kill, read...).
    func reportBuiltinLineError(_ command: String, _ message: String) {
        writeError("\(state.scriptName): line \(state.lineNumber): \(command): \(message)\n")
    }

    /// The descriptor for `fd`, if open.
    func descriptor(_ fd: Int32) -> BashDescriptor? {
        if let descriptor = descriptors[fd], !descriptor.isClosed { return descriptor }
        return nil
    }

    // MARK: - Subshells and descriptors

    func duplicateDescriptors() -> [Int32: BashDescriptor] {
        var copy: [Int32: BashDescriptor] = [:]
        for (fd, descriptor) in descriptors {
            copy[fd] = descriptor.duplicate()
        }
        return copy
    }

    /// Closes every open descriptor of this shell (the embedder calls it after a run so
    /// pipe readers see EOF).
    public func closeAllDescriptors() {
        for (_, descriptor) in descriptors {
            descriptor.close()
        }
        descriptors.removeAll()
        for fd in closedDescriptorHook {
            systemClose(fd)
        }
        closedDescriptorHook.removeAll()
    }

    /// A copy of this interpreter representing a subshell: its own state and descriptor
    /// table, sharing the runtime (processes, signals) and platform seams.
    func makeSubshell(clearTraps: Bool = true) -> BashInterpreter {
        var copyState = state
        if clearTraps {
            copyState.traps.removeValue(forKey: .exit)
            if !state.errtrace { copyState.traps.removeValue(forKey: .err) }
            if !state.functrace { copyState.traps.removeValue(forKey: .debug); copyState.traps.removeValue(forKey: .return) }
            copyState.traps = copyState.traps.filter { key, value in
                if case .signal = key { return false }
                return true
            }
            // Keep ignored signals ignored.
            for (key, program) in state.traps where program.isEmpty {
                if case .signal = key { copyState.traps[key] = program }
            }
        }
        let child = BashInterpreter(copying: self, state: copyState, descriptors: duplicateDescriptors(), isRoot: false)
        child.inSubshell = true
        child.currentBackgroundProcess = currentBackgroundProcess
        return child
    }

    func terminateSubshell(_ child: BashInterpreter) {
        child.closeAllDescriptors()
    }

    // MARK: - Entry points

    /// Run a whole script: traps and `errexit` at top level.
    public func run(_ program: BashProgram) -> Int32 {
        var status: Int32 = state.lastStatus
        do {
            try executeProgram(program, topLevel: true)
            status = state.lastStatus
            try processPendingSignals()
        } catch let exit as BashExit {
            switch exit {
            case .exit(let code):
                status = code & 0xFF
            case .return(let code):
                status = code & 0xFF
            case .break, .continue:
                status = state.lastStatus
            }
        } catch let error as BashRuntimeError {
            switch error {
            case .fatal(let code): status = code
            case .status(let code, _): status = code
            }
        } catch {
            status = 1
        }
        if isRoot {
            status = runExitTrap(status)
        }
        state.lastStatus = status
        return status
    }

    /// Parse and run a script; parse errors print bash's message and return 2.
    public func run(text: String) -> Int32 {
        parserGeneration += 1
        // A byte order mark is not skipped by bash: it is part of the first word.
        if text.hasPrefix("\u{FEFF}") {
            let rest = String(text.dropFirst())
            let tokenScalars = rest.unicodeScalars.prefix { !$0.isShellBlank && $0 != "\n" && !$0.isShellMetacharacter }
            let token = String(String.UnicodeScalarView(tokenScalars))
            reportError("$'\\357\\273\\277\(token)': command not found")
            state.lastStatus = 127
            return 127
        }
        var sourceText = text
        if !state.utf8Locale {
            sourceText = escapeUnicodeANSIEscapes(sourceText)
        }
        if sourceText.contains("\r") {
            sourceText = sourceText.replacingOccurrences(of: "\r", with: "\u{0001}")
        }
        sourceText = preprocessCompoundAssignmentsForParser(sourceText)
        var program: BashProgram
        do {
            program = try BashParser.parse(sourceText, options: BashParserOptions(extendedGlobbing: state.options.extglob))
        } catch let error as BashSyntaxError {
            // The parser reports some things bash only reports at run time.
            if error.message.hasSuffix(": bad substitution") || error.message.hasSuffix(": invalid indirect expansion")
                || error.message == "bad substitution" {
                writeError("\(state.scriptName): line \(error.position.line): \(error.message)\n")
                state.lastStatus = 1
                return 1
            }
            if error.message.hasPrefix("here-document at line ") {
                return recoverUnterminatedHeredoc(text: text, message: error.message, line: error.position.line)
            }
            if let reparsed = try? BashParser.parse(sourceText, options: BashParserOptions(extendedGlobbing: true)) {
                program = reparsed
            } else {
                writeError("\(state.scriptName): -c: line \(error.position.line): \(error.message)\n")
                state.lastStatus = 2
                return 2
            }
        } catch {
            writeError("\(state.scriptName): -c: line 1: \(error)\n")
            return 2
        }
        return run(program)
    }

    /// The parser drops the variable name of a compound assignment that appears as an
    /// argument to `declare`/`local`/… (`declare -a a=(1 2)` becomes just `(1 2)` in
    /// the tree, which is what the parser's own tests expect). Rewrite such an
    /// argument into a quoted ordinary word before parsing so the builtin receives
    /// `a=(1 2)`; the runtime then applies the array assignment itself.
    func preprocessCompoundAssignmentsForParser(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        let count = scalars.count
        var result = String.UnicodeScalarView()
        var index = 0
        var inSingle = false
        var inDouble = false
        var escaped = false
        var commandWords: [String] = []
        let assignmentBuiltins: Set<String> = ["declare", "typeset", "local", "export", "readonly", "alias", "let"]
        let commandResetWords: Set<String> = ["then", "do", "else", "elif", "fi", "done", "esac", "in"]

        func appendScalar(_ scalar: Unicode.Scalar) { result.append(scalar) }

        while index < count {
            let scalar = scalars[index]
            if inSingle {
                appendScalar(scalar)
                index += 1
                if scalar == "'" { inSingle = false }
                continue
            }
            if inDouble {
                appendScalar(scalar)
                index += 1
                if escaped { escaped = false; continue }
                if scalar == "\\" { escaped = true; continue }
                if scalar == "\"" { inDouble = false }
                continue
            }
            if scalar == "\\" {
                appendScalar(scalar)
                index += 1
                if index < count { appendScalar(scalars[index]); index += 1 }
                continue
            }
            if scalar == "'" { inSingle = true; appendScalar(scalar); index += 1; continue }
            if scalar == "\"" { inDouble = true; appendScalar(scalar); index += 1; continue }
            if scalar == "#", index == 0 || scalars[index - 1].isShellBlank || scalars[index - 1] == "\n" {
                while index < count, scalars[index] != "\n" { appendScalar(scalars[index]); index += 1 }
                continue
            }
            if scalar == "(" || scalar == ")" || scalar == ";" || scalar == "&" || scalar == "|" || scalar == "{" || scalar == "}" {
                appendScalar(scalar)
                index += 1
                commandWords = []
                continue
            }
            if scalar == "\n" {
                appendScalar(scalar)
                index += 1
                commandWords = []
                continue
            }
            if scalar.isShellBlank {
                appendScalar(scalar)
                index += 1
                continue
            }
            if scalar == "<" || scalar == ">" {
                appendScalar(scalar)
                index += 1
                continue
            }
            // Read one word token, keeping parentheses balanced after `=(`.
            var token = String.UnicodeScalarView()
            var tokenSingle = false
            var tokenDouble = false
            var tokenEscaped = false
            var depth = 0
            var compoundParen = false
            while index < count {
                let s = scalars[index]
                if tokenSingle {
                    token.append(s); index += 1
                    if s == "'" { tokenSingle = false }
                    continue
                }
                if tokenDouble {
                    token.append(s); index += 1
                    if tokenEscaped { tokenEscaped = false; continue }
                    if s == "\\" { tokenEscaped = true; continue }
                    if s == "\"" { tokenDouble = false }
                    continue
                }
                if s == "'" { tokenSingle = true; token.append(s); index += 1; continue }
                if s == "\"" { tokenDouble = true; token.append(s); index += 1; continue }
                if s == "\\" {
                    token.append(s); index += 1
                    if index < count { token.append(scalars[index]); index += 1 }
                    continue
                }
                if depth > 0 {
                    token.append(s)
                    if s == "(" { depth += 1 }
                    else if s == ")" { depth -= 1 }
                    index += 1
                    continue
                }
                if s == "=", index + 1 < count, scalars[index + 1] == "(" {
                    compoundParen = true
                    token.append("=")
                    token.append("(")
                    index += 2
                    depth = 1
                    continue
                }
                if s.isShellBlank || s == "\n" || s == ";" || s == "&" || s == "|" || s == "(" || s == ")" || s == "<" || s == ">" {
                    break
                }
                token.append(s)
                index += 1
            }
            let tokenText = String(token)
            if compoundParen, depth == 0, tokenText.hasSuffix(")"), !tokenText.isEmpty,
               let firstWord = commandWords.first, assignmentBuiltins.contains(firstWord) {
                var rewritten = "\""
                for s in tokenText.unicodeScalars {
                    if s == "\\" { rewritten += "\\\\" }
                    else if s == "\"" { rewritten += "\\\"" }
                    else if s == "`" { rewritten += "\\`" }
                    else { rewritten.unicodeScalars.append(s) }
                }
                rewritten += "\""
                result.append(contentsOf: rewritten.unicodeScalars)
                commandWords.append("__compound__")
            } else {
                result.append(contentsOf: tokenText.unicodeScalars)
                if commandWords.isEmpty, commandResetWords.contains(tokenText) {
                    commandWords = []
                } else {
                    commandWords.append(tokenText)
                }
            }
            _ = commandResetWords
        }
        return String(result)
    }

    /// In the C locale `\u` and `\U` escapes inside `$'…'` are not interpreted.
    private func escapeUnicodeANSIEscapes(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            if scalars[index] == "$", index + 1 < scalars.count, scalars[index + 1] == "'" {
                result.append(scalars[index])
                result.append(scalars[index + 1])
                index += 2
                while index < scalars.count {
                    let scalar = scalars[index]
                    if scalar == "\\", index + 1 < scalars.count {
                        let next = scalars[index + 1]
                        if next == "u" || next == "U" {
                            result.append("\\")
                            result.append("\\")
                            result.append(next)
                            index += 2
                            continue
                        }
                        if next == "'" || next == "\\" {
                            result.append("\\")
                            result.append(next)
                            index += 2
                            continue
                        }
                        result.append("\\")
                        result.append(next)
                        index += 2
                        continue
                    }
                    result.append(scalar)
                    index += 1
                    if scalar == "'" { break }
                }
                continue
            }
            result.append(scalars[index])
            index += 1
        }
        return String(result)
    }

    private func recoverUnterminatedHeredoc(text: String, message: String, line: Int) -> Int32 {
        // message: here-document at line N delimited by end-of-file (wanted `EOF')
        var delimiter = ""
        if let start = message.range(of: "(wanted `")?.upperBound,
           let end = message.range(of: "')", range: start..<message.endIndex)?.lowerBound {
            delimiter = String(message[start..<end])
        }
        let newlines = text.unicodeScalars.filter { $0 == "\n" }.count
        let warningLine = newlines + (text.hasSuffix("\n") ? 0 : 1)
        if warningLine >= 1 {
            writeError("\(state.scriptName): line \(max(warningLine, 1)): warning: \(message)\n")
        }
        let patched = text + (text.hasSuffix("\n") ? "" : "\n") + delimiter + "\n"
        parserGeneration += 1
        do {
            let program = try BashParser.parse(patched, options: BashParserOptions(extendedGlobbing: state.options.extglob))
            return run(program)
        } catch let error as BashSyntaxError {
            writeError("\(state.scriptName): -c: line \(error.position.line): \(error.message)\n")
            return 2
        } catch {
            return 2
        }
    }

    /// Run a sourced file or eval text in the current shell (no EXIT trap).
    func runInCurrentShell(_ program: BashProgram) throws {
        try executeProgram(program, topLevel: false)
    }

    /// Source a script file in the current shell; returns its exit status.
    public func source(_ path: String, arguments: [String]) -> Int32 {
        do {
            return try sourceInternal(path, arguments: arguments)
        } catch let exit as BashExit {
            switch exit {
            case .exit(let code):
                state.lastStatus = code & 0xFF
                return code & 0xFF
            case .return(let code):
                state.lastStatus = code & 0xFF
                return code & 0xFF
            default:
                return state.lastStatus
            }
        } catch let error as BashRuntimeError {
            switch error {
            case .fatal(let code):
                state.lastStatus = code
                return code
            case .status(let code, _):
                state.lastStatus = code
                return code
            }
        } catch {
            return 1
        }
    }

    func sourceInternal(_ path: String, arguments: [String]) throws -> Int32 {
        var resolved = path
        let hasSlash = path.contains("/")
        if !hasSlash {
            if let found = findFileInPath(path) {
                resolved = found
            }
        }
        guard let data = readFileBytes(resolved) else {
            reportError("\(path): No such file or directory")
            return 1
        }
        let text = String(decoding: data, as: UTF8.self)
        let savedPositionals = state.positionals
        let restorePositionals = !arguments.isEmpty
        if !arguments.isEmpty { state.positionals = arguments }
        let pushedFunction = !state.functionStack.isEmpty
        if pushedFunction {
            state.functionStack.insert("source", at: 0)
            state.callLines.insert(state.lineNumber, at: 0)
        }
        state.sourceStack.append(path)
        let savedTraps = state.traps
        if !state.functrace {
            state.traps.removeValue(forKey: .debug)
            state.traps.removeValue(forKey: .return)
        }
        let result: Int32
        do {
            let program: BashProgram
            do {
                program = try BashParser.parse(preprocessCompoundAssignmentsForParser(text))
            } catch let error as BashSyntaxError {
                writeError("\(state.scriptName): \(path): line \(error.position.line): \(error.message)\n")
                throw BashRuntimeError.status(1)
            }
            parserGeneration += 1
            try runInCurrentShell(program)
            result = state.lastStatus
        } catch let exit as BashExit {
            switch exit {
            case .return(let code): result = code
            case .exit(let code):
                restoreAfterSource(savedPositionals, savedTraps, pushedFunction: pushedFunction, restorePositionals: restorePositionals)
                throw BashExit.exit(code)
            case .break, .continue:
                restoreAfterSource(savedPositionals, savedTraps, pushedFunction: pushedFunction, restorePositionals: restorePositionals)
                throw exit
            }
        } catch let error as BashRuntimeError {
            if case .fatal(let code) = error {
                restoreAfterSource(savedPositionals, savedTraps, pushedFunction: pushedFunction, restorePositionals: restorePositionals)
                throw BashExit.exit(code)
            }
            result = state.lastStatus
        } catch {
            result = 1
        }
        if let returnTrap = state.traps[.return], !returnTrap.isEmpty, !runningTrap {
            runningTrap = true
            state.lastStatus = result
            _ = try? runInCurrentShell(returnTrap)
            runningTrap = false
        }
        restoreAfterSource(savedPositionals, savedTraps, pushedFunction: pushedFunction, restorePositionals: restorePositionals)
        return result
    }

    private func restoreAfterSource(_ savedPositionals: [String], _ savedTraps: [BashTrap: BashProgram], pushedFunction: Bool, restorePositionals: Bool) {
        if restorePositionals { state.positionals = savedPositionals }
        state.sourceStack.removeLast()
        if pushedFunction {
            state.functionStack.removeFirst()
            state.callLines.removeFirst()
        }
        state.traps = savedTraps
    }

    func readFileBytes(_ path: String) -> [UInt8]? {
        let fsPath = normalString(resolveShellPath(path))
        guard let handle = FileHandle(forReadingAtPath: fsPath) else { return nil }
        defer { try? handle.close() }
        return Array(handle.readDataToEndOfFile())
    }

    func writeFileBytes(_ path: String, bytes: [UInt8], append: Bool) -> Bool {
        let fsPath = normalString(resolveShellPath(path))
        if append {
            if !FileManager.default.fileExists(atPath: fsPath) {
                FileManager.default.createFile(atPath: fsPath, contents: nil)
            }
            guard let handle = FileHandle(forWritingAtPath: fsPath) else { return false }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            handle.write(Data(bytes))
            return true
        } else {
            return FileManager.default.createFile(atPath: fsPath, contents: Data(bytes))
        }
    }

    /// Resolve a shell path (relative to the shell's current directory) to the
    /// absolute path used for file-system operations.
    func resolveShellPath(_ path: String) -> String {
        if path.hasPrefix("/") { return path }
        if state.directory == "/" { return "/" + path }
        return state.directory + "/" + path
    }

    /// The filesystem path for a string that may carry C-locale byte markers.
    func normalString(_ text: String) -> String {
        if state.utf8Locale { return text }
        return String(decoding: rawBytes(of: text), as: UTF8.self)
    }

    func findFileInPath(_ name: String) -> String? {
        let pathValue = scalarString(readVariableValue("PATH")) ?? "/usr/local/bin:/usr/bin:/bin"
        for directory in pathValue.split(separator: ":", omittingEmptySubsequences: false) {
            let dir = directory.isEmpty ? "." : String(directory)
            let candidate = dir == "." ? name : dir + "/" + name
            let resolved = normalString(resolveShellPath(candidate))
            if filesystem.isDirectory(resolved) { continue }
            if filesystem.isReadable(resolved) || filesystem.exists(resolved) {
                if filesystem.isDirectory(resolved) { continue }
                return candidate
            }
        }
        return nil
    }

    /// A subshell body run in the current thread with a copy of the state and descriptors.
    public func subshell(_ body: (BashInterpreter) -> Int32) -> Int32 {
        let child = makeSubshell()
        var status = body(child)
        if child.state.traps[.exit] != nil {
            status = child.runExitTrap(status)
        }
        child.closeAllDescriptors()
        state.lastStatus = status
        state.pipeStatus = [status]
        return status
    }

    /// Run a program body in a fresh subshell interpreter (used by `( … )`, pipelines,
    /// command substitution and background jobs).
    func runInSubshell(_ program: BashProgram, runExitTrap shouldRunExitTrap: Bool = true,
                       setup: ((BashInterpreter) -> Void)? = nil) -> Int32 {
        let child = makeSubshell()
        setup?(child)
        var status: Int32 = 0
        do {
            try child.executeProgram(program, topLevel: false)
            status = child.state.lastStatus
            try child.processPendingSignals()
        } catch let exit as BashExit {
            switch exit {
            case .exit(let code): status = code & 0xFF
            case .return(let code): status = code & 0xFF
            case .break, .continue: status = child.state.lastStatus
            }
        } catch let error as BashRuntimeError {
            switch error {
            case .fatal(let code): status = code == 127 ? 1 : code
            case .status(let code, _): status = code
            }
        } catch {
            status = 1
        }
        if shouldRunExitTrap, child.state.traps[.exit] != nil {
            status = child.runExitTrap(status)
        }
        child.closeAllDescriptors()
        return status
    }

    /// Ctrl-C.
    public func interrupt() {
        runtime.lock.lock()
        runtime.interruptCount += 1
        let process = runtime.foregroundProcess
        runtime.lock.unlock()
        process?.terminate()
        runtime.queueSignal(SIGINT)
    }

    // MARK: - Pending signals and traps

    func processPendingSignals() throws {
        guard isRoot else { return }
        while let signo = runtime.popSignal() {
            let trapKey = BashTrap.signal(signo)
            if let program = state.traps[trapKey] {
                if program.isEmpty { continue } // ignored
                try runTrapProgram(program, status: state.lastStatus)
            } else {
                // Default action: the shell dies from the signal; bash reports 128+signum.
                throw BashExit.exit(128 + (signo & 0x7f))
            }
        }
    }

    func runTrapProgram(_ program: BashProgram, status: Int32) throws {
        let savedStatus = state.lastStatus
        let savedLine = state.lineNumber
        state.lastStatus = status
        runningTrap = true
        defer {
            runningTrap = false
            state.lineNumber = savedLine
        }
        try executeProgram(program, topLevel: false)
        state.lastStatus = savedStatus
    }

    func runExitTrap(_ status: Int32) -> Int32 {
        guard let program = state.traps[.exit] else { return status }
        state.traps.removeValue(forKey: .exit)
        if program.isEmpty { return status }
        state.lastStatus = status
        runningTrap = true
        var result = status
        do {
            try executeProgram(program, topLevel: false)
        } catch let exit as BashExit {
            switch exit {
            case .exit(let code): result = code & 0xFF
            case .return(let code): result = code & 0xFF
            default: break
            }
        } catch let error as BashRuntimeError {
            if case .fatal(let code) = error { result = code }
        } catch {
            // keep status
        }
        runningTrap = false
        return result
    }

    func triggerErrTrap(_ status: Int32) {
        guard let program = state.traps[.err], !runningTrap else { return }
        runningTrap = true
        let savedStatus = state.lastStatus
        state.lastStatus = status
        do {
            try executeProgram(program, topLevel: false)
        } catch let exit as BashExit {
            // `exit` in an ERR trap propagates
            if case .exit = exit {
                runningTrap = false
                state.lastStatus = savedStatus
                // Re-throw by storing? Propagate via side channel is awkward; emulate exit.
                pendingTrapExit = exit
            }
        } catch {}
        runningTrap = false
        state.lastStatus = savedStatus
    }

    var pendingTrapExit: BashExit?

    func triggerDebugTrap() {
        guard let program = state.traps[.debug], !runningTrap, !processingDebug else { return }
        processingDebug = true
        runningTrap = true
        let savedStatus = state.lastStatus
        do {
            try executeProgram(program, topLevel: false)
        } catch let exit as BashExit {
            if case .exit = exit { pendingTrapExit = exit }
        } catch {}
        runningTrap = false
        processingDebug = false
        state.lastStatus = savedStatus
    }

    // MARK: - JSON/plain helpers used by the runtime

    /// A unique temporary file path for descriptor materialization.
    func makeTemporaryFile(prefix: String = "bf") -> String {
        let directory = runtime.makeTemporaryDirectory()
        runtime.lock.lock()
        runtime.nextTempFileID += 1
        let identifier = runtime.nextTempFileID
        runtime.lock.unlock()
        return (directory as NSString).appendingPathComponent("\(prefix)-\(identifier)")
    }

    /// Process substitution on a platform without `/dev/fd`: named pipes in the runtime's
    /// temporary directory. Shared with every subshell of this interpreter.
    public func enableNamedPipeProcessSubstitution() {
        runtime.namedPipeProcessSubstitution = true
    }

    /// Removes temporary files created for descriptor materialization and named pipes.
    public func cleanUpTemporaryFiles() {
        runtime.cleanUpTemporaryFiles()
    }

    /// Whether `name` is one of the shell's builtins (for app-side helpers such as `which`).
    public static func isBuiltinName(_ name: String) -> Bool {
        return builtinNames.contains(name)
    }

    // MARK: - Arithmetic entry point

    public func arithmetic(_ text: String) -> Int64 {
        do {
            return try evaluateArithmetic(text)
        } catch {
            if let failure = error as? BashArithmeticFailure {
                reportError(failure.formatted(expression: text))
            }
            return 0
        }
    }
}
