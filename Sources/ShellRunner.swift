import Combine
import Darwin
import Foundation
import ShellCore

// MARK: - Result

/// What one script run produced.
struct ShellResult: Sendable, Equatable {
    /// Status of the last command that ran: 124 after a timeout, 130 when stopped.
    var code: Int32
    /// Everything the script printed, bounded; ends with the stop notice when there was one.
    var output: String
    /// The directory the script ended in.
    var cwd: String
    var timedOut: Bool
    var killed: Bool
    /// A command ignored the stop and was left running on its own, cut off from the terminal.
    /// The status is still 130 or 124, but the notice says what really happened.
    var abandoned: Bool = false
}

// MARK: - Activity

/// Which jobs hold the shell. It changes on the main thread; observe it to show that the agent is busy.
final class ShellActivity: ObservableObject, @unchecked Sendable {
    /// Jobs that are running or waiting for their turn.
    @Published private(set) var activeJobIDs: Set<UUID> = []
    /// The job that holds the console right now, if any.
    @Published private(set) var runningJobID: UUID?

    var isBusy: Bool { !activeJobIDs.isEmpty }

    fileprivate func add(_ id: UUID) {
        DispatchQueue.main.async { self.activeJobIDs.insert(id) }
    }

    fileprivate func markRunning(_ id: UUID) {
        DispatchQueue.main.async { self.runningJobID = id }
    }

    fileprivate func remove(_ id: UUID) {
        DispatchQueue.main.async {
            self.activeJobIDs.remove(id)
            if self.runningJobID == id { self.runningJobID = nil }
        }
    }
}

// MARK: - Runner

/// Runs shell scripts. ShellCore tokenizes and plans them, its builtins run here in Swift, python and
/// git go to the app's shims, and everything else goes to ios_system on its console thread.
///
/// Jobs are queued because ios_system has a single session: only one job runs at a time. Each job owns
/// its working directory and its variables, so nothing carries over from one call to the next except
/// what was `export`ed. A job whose caller gives up while it is still waiting is skipped, never run later.
final class ShellRunner: @unchecked Sendable {
    static let shared = ShellRunner()

    /// The terminal observes this to show that the agent is using the shell.
    let activity = ShellActivity()

    private static let environmentBuiltins: Set<String> = ["export", "unset", "set"]
    private static let pathBuiltins: Set<String> = ["cd", "pwd"]
    private static let pythonNames: Set<String> = ["python3", "python", "python3.13"]
    /// The package installer of the embedded Python, `python3 -m pip` under its own name.
    private static let pipNames: Set<String> = ["pip", "pip3"]

    private let lock = NSLock()
    private var waiting: [ShellJob] = []
    private var running: ShellJob?
    private let worker = DispatchQueue(label: "app.opencodemob.shell.jobs", qos: .utility)

    private static let initLock = NSLock()
    private static var initialized = false

    private init() {}

    var isBusy: Bool { activity.isBusy }

    // MARK: public API

    /// Runs `command` as one job and returns when it has ended.
    ///
    /// `cwd` is where the script starts and may be nil for the workspace; the result carries the
    /// directory it ends in. `timeout` counts from the moment the job starts, not from the call.
    /// `onOutput` receives text while commands are still running; the result holds the bounded whole.
    /// Cancelling the calling Task skips the job while it waits and stops it while it runs.
    func run(_ command: String, cwd: String?, timeout: TimeInterval = 90,
             onOutput: (@Sendable (String) -> Void)? = nil) async -> ShellResult {
        let job = ShellJob(command: command, cwd: cwd, timeout: timeout, onOutput: onOutput)
        enqueue(job)
        return await withTaskCancellationHandler(operation: { await job.value() },
                                                onCancel: { ShellRunner.shared.cancel(job) })
    }

    /// The synchronous form, for callers that are already on a background thread. It refuses to wait
    /// on the main thread: use `await run(...)` there.
    func run(_ command: String, cwd: String? = nil, timeout: TimeInterval = 90) -> (code: Int32, output: String) {
        if Thread.isMainThread {
            return (ExitStatus.usage, "shell: run() cannot wait on the main thread; use `await run(...)`\n")
        }
        let job = ShellJob(command: command, cwd: cwd, timeout: timeout, onOutput: nil)
        enqueue(job)
        guard let result = job.wait(seconds: timeout + 30) else {
            cancel(job)
            return (ExitStatus.timeout, OutputPolicy.timeoutNotice() + "\n")
        }
        return (result.code, result.output)
    }

    /// Stops the running job and drops every job that is still waiting.
    func cancelAll() {
        lock.lock()
        let queued = waiting
        let current = running
        lock.unlock()
        for job in queued {
            cancel(job)
        }
        if let current {
            cancel(current)
        }
    }

    // MARK: queue

    private func enqueue(_ job: ShellJob) {
        lock.lock()
        waiting.append(job)
        lock.unlock()
        activity.add(job.id)
        pump()
    }

    private func cancel(_ job: ShellJob) {
        job.state.cancel()
        lock.lock()
        let index = waiting.firstIndex { $0 === job }
        if let index {
            waiting.remove(at: index)
        }
        lock.unlock()
        if index != nil {
            // It never ran and never will.
            finish(job, ShellRunner.skipped(startDirectory: job.startDirectory))
        } else {
            job.interrupt(.cancelled)
        }
    }

    /// Starts the next job unless one is already running.
    private func pump() {
        lock.lock()
        guard running == nil, let next = waiting.first else {
            lock.unlock()
            return
        }
        waiting.removeFirst()
        running = next
        lock.unlock()
        activity.markRunning(next.id)
        worker.async { [self] in
            finish(next, perform(next))
        }
    }

    private func finish(_ job: ShellJob, _ result: ShellResult) {
        lock.lock()
        if running === job { running = nil }
        lock.unlock()
        // Bookkeeping first: the job's caller resumes only once the shell no longer counts as busy.
        activity.remove(job.id)
        job.complete(result)
        pump()
    }

    private static func skipped(startDirectory: String) -> ShellResult {
        ShellResult(code: ExitStatus.killed, output: OutputPolicy.killedNotice() + "\n",
                    cwd: startDirectory, timedOut: false, killed: true)
    }

    private static func ensureInitialized() {
        initLock.lock()
        defer { initLock.unlock() }
        guard !initialized else { return }
        AgentPaths.prepare()
        OCMShellInit(AgentPaths.workspace.path)
        initialized = true
    }

    // MARK: one job

    private func perform(_ job: ShellJob) -> ShellResult {
        job.begin()
        if job.state.isCancelled {
            return ShellRunner.skipped(startDirectory: job.startDirectory)
        }
        ShellRunner.ensureInitialized()
        let output = JobOutput(onOutput: job.onOutput)
        var context = ShellRunner.makeContext(startDirectory: job.startDirectory)
        var code = ExitStatus.ok
        do {
            let tokens = try ScriptTokenizer.tokenize(job.command)
            code = try ExecutionPlan.run(tokens, state: job.state) { command in
                let status = try self.execute(command, context: &context, job: job, output: output)
                context.environment.lastStatus = status
                return status
            }
        } catch let error as ShellSyntaxError {
            // Nothing has run: the whole script is refused.
            output.print(error.message + "\n")
            code = ExitStatus.usage
        } catch let exit as ShellExit {
            code = exit.status
        } catch {
            output.print("shell: \(error.localizedDescription)\n")
            code = ExitStatus.general
        }

        var text = output.finish()
        let abandoned = job.hadAbandonedCommand
        var timedOut = false
        var killed = false
        switch job.interruption {
        case .cancelled:
            killed = true
            code = ExitStatus.killed
        case .timeout:
            timedOut = true
            code = ExitStatus.timeout
        case nil:
            // The plan stopped in front of a command because the state changed in between.
            if code == ExitStatus.timeout && job.state.isTimedOut { timedOut = true }
            if code == ExitStatus.killed && job.state.isCancelled { killed = true }
        }
        if abandoned {
            // The stop was asked for and never happened: this notice replaces the ones that
            // would claim it did.
            text = ShellRunner.append(OutputPolicy.abandonedNotice(), to: text)
        } else {
            if timedOut { text = ShellRunner.append(OutputPolicy.timeoutNotice(), to: text) }
            if killed { text = ShellRunner.append(OutputPolicy.killedNotice(), to: text) }
        }
        return ShellResult(code: code, output: text, cwd: context.cwd.path, timedOut: timedOut, killed: killed,
                           abandoned: abandoned)
    }

    private static func append(_ notice: String, to text: String) -> String {
        guard !text.isEmpty else { return notice + "\n" }
        return text + (text.hasSuffix("\n") ? "" : "\n") + notice + "\n"
    }

    /// The workspace as the shell sees it, with the environment external commands see.
    private static func makeContext(startDirectory: String) -> ShellContext {
        let workspace = AgentPaths.workspace
        return ShellContext(cwd: URL(fileURLWithPath: startDirectory),
                            workspace: workspace,
                            environment: ShellEnvironment(variables: OCMShellEnvironment(),
                                                          pid: Int32(ProcessInfo.processInfo.processIdentifier),
                                                          home: workspace.path),
                            system: systemInfo)
    }

    /// What the device really reports, for `uname` and `id`.
    private static let systemInfo: SystemInfo = {
        var info = SystemInfo.iPhone
        info.uid = Int32(getuid())
        info.gid = Int32(getgid())
        var kernel = utsname()
        _ = uname(&kernel)
        info.nodeName = cString(kernel.nodename)
        info.kernelRelease = cString(kernel.release)
        info.kernelVersion = cString(kernel.version)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        info.osVersion = "iOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        return info
    }()

    /// A NUL-terminated C array as imported from `utsname` (a tuple of `Int8`), as a string.
    private static func cString(_ field: Any) -> String {
        var text = ""
        for element in Mirror(reflecting: field).children {
            guard let byte = element.value as? Int8, byte != 0 else { break }
            text.append(Character(UnicodeScalar(UInt8(bitPattern: byte))))
        }
        return text
    }

    // MARK: one command

    private enum ShimRoute { case none, python, git }

    /// Runs one command of a script and returns its status; its output goes through `output`.
    private func execute(_ command: ShellCommand, context: inout ShellContext, job: ShellJob,
                         output: JobOutput) throws -> Int32 {
        if command.hasBackground {
            // A command that outlives the call would keep writing into pipes that are gone.
            output.print("shell: background commands (&) are not supported\n")
            return ExitStatus.usage
        }
        let name = command.name
        let plumbing = command.hasPipe || command.hasRedirect

        // A pipeline goes to ios_system as a whole and its stages never pass through here, so
        // a shell behind a pipe would reach ios_system's `dash`, which is not embedded.
        if command.hasPipe, let shell = ShellScript.atPipeEnd(of: command.textWithoutAssignments) {
            return ShellRunner.refuseShellScript(shell, output: output)
        }

        // `pip` is the package installer of the embedded Python: `python3 -m pip`.
        if ShellRunner.pipNames.contains(name) {
            let arguments = String(command.textWithoutAssignments.dropFirst(name.count))
            var module = command
            module.text = "python3 -m pip" + (arguments.isEmpty || arguments.hasPrefix(" ") ? "" : " ") + arguments
            guard !plumbing else {
                output.print("shell: \(name): pipes and redirects are not supported for python\n")
                return ExitStatus.usage
            }
            return runShim(.python, command: module, context: context, job: job, output: output)
        }

        // python and git are the app's own implementations; they never go through ios_system.
        let route = ShellRunner.shimRoute(command)
        if route != .none {
            guard !plumbing else {
                let what = route == .python ? "python" : "git"
                output.print("shell: \(name): pipes and redirects are not supported for \(what)\n")
                return ExitStatus.usage
            }
            return runShim(route, command: command, context: context, job: job, output: output)
        }

        if !plumbing, ShellRunner.environmentBuiltins.contains(name) {
            return runEnvironmentBuiltin(command, context: &context, output: output)
        }
        // `sleep` and `which` need the job and the command list, so they live here, not in ShellCore.
        if !plumbing, name == "sleep" {
            return runSleep(command, context: context, job: job, output: output)
        }
        if !plumbing, name == "which" {
            return runWhich(command, context: context, output: output)
        }
        // `nc` runs directly on POSIX sockets so `-w` bounds connect as well as idle reads
        // and Stop interrupts it immediately.
        if !plumbing, name == "nc" {
            let argv = ShellRunner.withAssignments(command, context: &context) { context in
                context.arguments(command.textWithoutAssignments, expandTilde: true)
            }
            return NetcatBuiltin.run(argv,
                                     isCancelled: { job.state.isCancelled || job.state.isTimedOut },
                                     output: { output.print($0) })
        }
        // `tail -f FILE` waits for a file to change, which cannot be interrupted in a program
        // of its own: followed here instead, where Stop and the deadline reach it.
        if !plumbing, name == "tail" {
            let argv = ShellRunner.withAssignments(command, context: &context) { context in
                ShellRunner.rebasingPaths(context.arguments(command.textWithoutAssignments, expandTilde: true),
                                          workspacePath: context.workspace.path)
            }
            if let follow = TailFollow.parse(argv) {
                return runTailFollow(follow, context: context, job: job, output: output)
            }
        }
        // `sh`, `bash`, `dash` and `zsh` run their script on this shell. ios_system would hand
        // it to `dash`, which is not embedded; here the commands are the same ones either way.
        if ShellScript.names.contains(name) {
            guard !plumbing else { return ShellRunner.refuseShellScript(name, output: output) }
            return ShellRunner.withAssignments(command, context: &context) { context in
                runShellScript(command, name: name, context: &context, job: job, output: output)
            }
        }
        if Builtins.canHandle(command) {
            return try runBuiltin(command, context: &context, output: output)
        }
        if !plumbing, name == "ls", let status = runLs(command, context: &context, output: output) {
            return status
        }
        return runExternal(command, context: context, job: job, output: output)
    }

    private static func shimRoute(_ command: ShellCommand) -> ShimRoute {
        let text = command.textWithoutAssignments
        if pythonNames.contains(command.name) || OCMPythonIsCommand(text) { return .python }
        if OCMGitIsCommand(text) { return .git }
        return .none
    }

    // MARK: builtins

    private func runBuiltin(_ command: ShellCommand, context: inout ShellContext, output: JobOutput) throws -> Int32 {
        let result: BuiltinResult
        if let builtin = Builtins.lookup(name: command.name), ShellRunner.pathBuiltins.contains(command.name) {
            result = ShellRunner.withAssignments(command, context: &context) { context in
                let argv = context.arguments(command.textWithoutAssignments, expandTilde: true)
                let paths = ShellRunner.rebasingPaths(argv, workspacePath: context.workspace.path)
                return builtin.run(paths, context: &context)
            }
        } else {
            result = Builtins.run(command, context: &context)
                ?? BuiltinResult(status: ExitStatus.notFound, output: "shell: \(command.name): command not found\n",
                                 stdoutOnly: false)
        }
        output.print(OutputPolicy.normalize(result.output))
        if result.shouldExit {
            throw ShellExit(status: result.status)
        }
        return result.status
    }

    /// `ls` in Swift when its flags are covered; nil tells the caller to use the real `ls`.
    private func runLs(_ command: ShellCommand, context: inout ShellContext, output: JobOutput) -> Int32? {
        let arguments = ShellRunner.withAssignments(command, context: &context) { context in
            context.arguments(command.textWithoutAssignments, expandTilde: true)
        }
        let argv = ShellRunner.rebasingPaths(arguments, workspacePath: context.workspace.path)
        guard LsBuiltin.isSupported(argv) else { return nil }
        let result = LsBuiltin.run(argv, context: &context)
        output.print(OutputPolicy.normalize(result.output))
        return result.status
    }

    /// `cd /sub` means `<workspace>/sub`: an absolute operand outside the workspace is re-rooted in it.
    /// ShellCore still enforces the sandbox afterwards, for `..` and for symlinks. Options are left
    /// alone, and so is everything that follows `--`.
    static func rebasingPaths(_ argv: [String], workspacePath: String) -> [String] {
        guard argv.count > 1 else { return argv }
        var result = [argv[0]]
        var operandsOnly = false
        for argument in argv.dropFirst() {
            if !operandsOnly {
                if argument == "--" {
                    operandsOnly = true
                    result.append(argument)
                    continue
                }
                if argument.hasPrefix("-") {
                    result.append(argument)
                    continue
                }
            }
            result.append(ShellRunner.rebased(argument, workspacePath: workspacePath))
        }
        return result
    }

    private static func rebased(_ operand: String, workspacePath: String) -> String {
        guard operand.hasPrefix("/") else { return operand }
        // `AgentPaths.relative` returns the full path when the URL is not below the workspace.
        if !AgentPaths.relative(URL(fileURLWithPath: operand)).hasPrefix("/") { return operand }
        return workspacePath + "/" + String(operand.dropFirst())
    }

    /// Runs `body` with the command's leading `NAME=value` words in effect, then undoes them.
    static func withAssignments<Result>(_ command: ShellCommand, context: inout ShellContext,
                                        _ body: (inout ShellContext) -> Result) -> Result {
        guard !command.assignments.isEmpty else { return body(&context) }
        var previous: [String: String] = [:]
        var added: Set<String> = []
        for assignment in command.assignments {
            let value = WordSplitter.argv(assignment.value, environment: context.environment).first ?? ""
            if let existing = context.environment.variables[assignment.name] {
                previous[assignment.name] = existing
            } else {
                added.insert(assignment.name)
            }
            context.environment[assignment.name] = value
        }
        let result = body(&context)
        for (name, value) in previous {
            context.environment.variables[name] = value
        }
        for name in added {
            context.environment.variables[name] = nil
        }
        return result
    }

    // MARK: export / unset / set

    private func runEnvironmentBuiltin(_ command: ShellCommand, context: inout ShellContext,
                                       output: JobOutput) -> Int32 {
        let status: Int32
        let text: String
        (status, text) = ShellRunner.withAssignments(command, context: &context) { context in
            let arguments = Array(context.arguments(command.textWithoutAssignments).dropFirst())
            switch command.name {
            case "export":
                return ShellRunner.runExport(arguments, context: &context)
            case "unset":
                return ShellRunner.runUnset(arguments, context: &context)
            default:
                return ShellRunner.runSet(arguments, context: context)
            }
        }
        output.print(text)
        return status
    }

    /// `export` lists the variables; `export NAME=value` and `export NAME` export to external commands.
    private static func runExport(_ arguments: [String], context: inout ShellContext) -> (Int32, String) {
        if arguments.isEmpty || arguments == ["-p"] {
            return (ExitStatus.ok, variableLines(context.environment))
        }
        var errors = ""
        for argument in arguments {
            if argument.hasPrefix("-"), argument.count > 1 {
                if argument != "-p" {
                    return (ExitStatus.usage, "export: \(argument): invalid option\n")
                }
                continue
            }
            let name: String
            let value: String?
            if let equals = argument.firstIndex(of: "=") {
                name = String(argument[..<equals])
                value = String(argument[argument.index(after: equals)...])
            } else {
                name = argument
                value = context.environment[argument]
            }
            guard isName(name) else {
                errors += "export: `\(argument)': not a valid identifier\n"
                continue
            }
            // A variable that was never set is only marked for export.
            if let value {
                context.environment[name] = value
                OCMShellSetEnvironmentValue(name, value)
            }
        }
        return (errors.isEmpty ? ExitStatus.ok : ExitStatus.general, errors)
    }

    private static func runUnset(_ arguments: [String], context: inout ShellContext) -> (Int32, String) {
        var errors = ""
        for argument in arguments {
            guard isName(argument) else {
                errors += "unset: `\(argument)': not a valid identifier\n"
                continue
            }
            context.environment.variables[argument] = nil
            OCMShellUnsetEnvironmentValue(argument)
        }
        return (errors.isEmpty ? ExitStatus.ok : ExitStatus.general, errors)
    }

    /// `set` lists the variables; its options are not supported and say so.
    private static func runSet(_ arguments: [String], context: ShellContext) -> (Int32, String) {
        guard let option = arguments.first else {
            return (ExitStatus.ok, variableLines(context.environment))
        }
        return (ExitStatus.general, "set: \(option): options are not supported\n")
    }

    /// `NAME=value` for every variable, sorted by name.
    private static func variableLines(_ environment: ShellEnvironment) -> String {
        let names = environment.variables.keys.sorted()
        guard !names.isEmpty else { return "" }
        return names.map { "\($0)=\(environment.variables[$0] ?? "")" }.joined(separator: "\n") + "\n"
    }

    /// `[A-Za-z_][A-Za-z0-9_]*`
    private static func isName(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.first, isLetter(first) || first == "_" else { return false }
        return scalars.dropFirst().allSatisfy { isLetter($0) || isDigit($0) || $0 == "_" }
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        (0x61...0x7A).contains(scalar.value) || (0x41...0x5A).contains(scalar.value)
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        (0x30...0x39).contains(scalar.value)
    }

    // MARK: sleep / which

    /// Commands implemented here rather than in ShellCore, because they need the job or the
    /// device's command list.
    private static let appBuiltins: Set<String> = ["ls", "sleep", "which"]

    /// `sleep N`: waits in short slices, so Stop and the job deadline interrupt it at once.
    private func runSleep(_ command: ShellCommand, context: ShellContext, job: ShellJob,
                          output: JobOutput) -> Int32 {
        let arguments = context.arguments(command.textWithoutAssignments).dropFirst()
        guard let first = arguments.first, let seconds = Double(first), seconds.isFinite, seconds >= 0 else {
            output.print("usage: sleep number_of_seconds\n")
            return ExitStatus.usage
        }
        guard arguments.count == 1 else {
            output.print("sleep: too many arguments\n")
            return ExitStatus.usage
        }
        let end = Date(timeIntervalSinceNow: min(seconds, 86_400))
        while true {
            if job.state.isCancelled { return ExitStatus.killed }
            let remaining = end.timeIntervalSinceNow
            if remaining <= 0 { break }
            if job.state.isTimedOut { return ExitStatus.timeout }
            Thread.sleep(forTimeInterval: min(0.25, remaining))
        }
        return ExitStatus.ok
    }

    /// `which name…`: prints every name this shell can run; exit 1 when some of them cannot.
    private func runWhich(_ command: ShellCommand, context: ShellContext, output: JobOutput) -> Int32 {
        let names = context.arguments(command.textWithoutAssignments).dropFirst()
        guard !names.isEmpty else {
            output.print("usage: which name...\n")
            return ExitStatus.usage
        }
        var missing = 0
        for name in names {
            if ShellRunner.canRun(name) {
                output.print(name + "\n")
            } else {
                missing += 1
            }
        }
        return missing == 0 ? ExitStatus.ok : ExitStatus.general
    }

    // MARK: tail -f

    /// The last lines of the file, then whatever is appended to it, until the job is stopped.
    /// The file is looked at every quarter of a second: that is the longest a stop takes.
    private func runTailFollow(_ follow: TailFollow, context: ShellContext, job: ShellJob,
                               output: JobOutput) -> Int32 {
        let spelled = follow.file.hasPrefix("/") ? follow.file : context.cwd.path + "/" + follow.file
        guard let url = AgentPaths.resolve(spelled) else {
            output.print("tail: \(follow.file): No such file or directory\n")
            return ExitStatus.notFound
        }
        let path = url.path
        var descriptor = open(path, O_RDONLY)
        if descriptor < 0 {
            output.print("tail: \(follow.file): \(String(cString: strerror(errno)))\n")
            return ExitStatus.general
        }
        defer { if descriptor >= 0 { close(descriptor) } }

        var offset: off_t = 0
        if let data = FileManager.default.contents(atPath: path) {
            var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
            let endsWithNewline = data.last == 0x0A
            if endsWithNewline, let last = lines.last, last.isEmpty { lines.removeLast() }
            if lines.count > follow.lines { lines.removeFirst(lines.count - follow.lines) }
            if !lines.isEmpty {
                var shown: [UInt8] = []
                for (position, line) in lines.enumerated() {
                    shown.append(contentsOf: line)
                    if endsWithNewline || position < lines.count - 1 { shown.append(0x0A) }
                }
                output.print(OutputPolicy.decode(shown))
            }
            offset = off_t(data.count)
        }

        var pending: [UInt8] = []
        while true {
            if job.state.isCancelled { return ExitStatus.killed }
            if job.state.isTimedOut { return ExitStatus.timeout }
            // Gone, or given up above: wait for the file to come back and start over.
            if descriptor < 0 {
                descriptor = open(path, O_RDONLY)
                offset = 0
                if descriptor < 0 { Thread.sleep(forTimeInterval: 0.25); continue }
            }
            var opened = stat()
            var current = stat()
            if fstat(descriptor, &opened) == 0, stat(path, &current) == 0,
               opened.st_ino != current.st_ino || current.st_size < offset {
                // Replaced or truncated: read it again from the start, as `tail -F` does.
                close(descriptor)
                descriptor = -1
                continue
            }
            let size = lseek(descriptor, 0, SEEK_END)
            if size > offset {
                lseek(descriptor, offset, SEEK_SET)
                let capacity = Int(min(size - offset, 256 * 1024))
                var buffer = [UInt8](repeating: 0, count: capacity)
                let count = read(descriptor, &buffer, capacity)
                if count > 0 {
                    offset += off_t(count)
                    pending.append(contentsOf: buffer[..<count])
                    // Whole lines only: a character can be cut in two between two reads.
                    if let last = pending.lastIndex(of: 0x0A) {
                        output.print(OutputPolicy.decode(Array(pending[...last])))
                        pending.removeSubrange(...last)
                    }
                } else if count < 0, errno != EINTR {
                    break
                }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        if !pending.isEmpty { output.print(OutputPolicy.decode(pending) + "\n") }
        return ExitStatus.general
    }

    // MARK: shell scripts

    /// Why a shell script cannot be combined with a pipe or a redirect, and what to do instead.
    static func refuseShellScript(_ name: String, output: JobOutput) -> Int32 {
        output.print("shell: \(name): pipes and redirects are not supported around a shell script; "
                     + "use `\(name) file.sh` or `\(name) -c \"…\"`\n")
        return ExitStatus.usage
    }

    /// `sh`, `bash`, `dash` and `zsh`: the script named on the command line, run on this shell.
    private func runShellScript(_ command: ShellCommand, name: String, context: inout ShellContext,
                                job: ShellJob, output: JobOutput) -> Int32 {
        let argv = context.arguments(command.textWithoutAssignments, expandTilde: true)
        let shell = argv.first ?? name
        switch ShellScript.parse(argv) {
        case .inline(let script):
            return runScript(script, context: &context, job: job, output: output)
        case .file(let path):
            // Relative to the job's directory; the sandbox gate is the same as for every path.
            let spelled = path.hasPrefix("/") ? path : context.cwd.path + "/" + path
            guard let url = AgentPaths.resolve(spelled),
                  let script = try? String(contentsOf: url, encoding: .utf8) else {
                output.print("\(shell): \(path): No such file or cannot be read\n")
                return ExitStatus.notFound
            }
            return runScript(script, context: &context, job: job, output: output)
        case .interactive:
            output.print("shell: \(shell): an interactive shell is not supported; give it a script file or -c \"…\"\n")
            return ExitStatus.usage
        case .missingScript:
            output.print("shell: \(shell): -c needs a script\n")
            return ExitStatus.usage
        }
    }

    /// Runs `script` on a copy of `context`, as a subshell: the directory and the variables it
    /// changes stay inside. Its exit status becomes the caller's `$?`.
    private func runScript(_ script: String, context: inout ShellContext, job: ShellJob,
                           output: JobOutput) -> Int32 {
        var subshell = context
        var status = ExitStatus.ok
        do {
            let tokens = try ScriptTokenizer.tokenize(script)
            status = try ExecutionPlan.run(tokens, state: job.state) { command in
                let cmdStatus = try self.execute(command, context: &subshell, job: job, output: output)
                subshell.environment.lastStatus = cmdStatus
                return cmdStatus
            }
        } catch let error as ShellSyntaxError {
            output.print("shell: \(error.message)\n")
            status = ExitStatus.usage
        } catch let exit as ShellExit {
            status = exit.status
        } catch {
            output.print("shell: \(error.localizedDescription)\n")
            status = ExitStatus.general
        }
        context.environment.lastStatus = status
        return status
    }

    private static func canRun(_ name: String) -> Bool {
        if name.isEmpty { return false }
        if Builtins.lookup(name: name) != nil { return true }
        if appBuiltins.contains(name) || environmentBuiltins.contains(name) || ShellScript.names.contains(name) {
            return true
        }
        if OCMGitIsCommand(name) || OCMPythonIsCommand(name) || pipNames.contains(name) { return true }
        return OCMShellHasCommand(name) == .available
    }

    // MARK: shims

    private func runShim(_ route: ShimRoute, command: ShellCommand, context: ShellContext,
                         job: ShellJob, output: JobOutput) -> Int32 {
        let text = command.textWithoutAssignments
        let cwd = context.cwd.path
        job.setExecutorActive(true)
        let result: String
        let status: Int32
        if route == .python {
            result = OCMPythonRun(text, cwd)
            status = Int32(OCMPythonLastExit())
        } else {
            result = OCMGitRun(text, cwd)
            status = Int32(OCMGitLastExit())
        }
        job.setExecutorActive(false)
        // The shim returns everything at once; the caller's stream still gets it as one chunk.
        output.print(OutputPolicy.normalize(result))
        return status
    }

    // MARK: external commands

    private func runExternal(_ command: ShellCommand, context: ShellContext, job: ShellJob,
                             output: JobOutput) -> Int32 {
        let name = command.name
        switch OCMShellHasCommand(name) {
        case .missing:
            output.print("shell: \(name): command not found\n")
            return ExitStatus.notFound
        case .unavailable:
            output.print("shell: \(name): is not available on this device\n")
            return ExitStatus.notFound
        case .available:
            break
        @unknown default:
            output.print("shell: \(name): command not found\n")
            return ExitStatus.notFound
        }
        // `NAME=value` words are exported for this command only (ios_system gives it its own table).
        let assignments: [[String]] = command.assignments.map { assignment in
            [assignment.name, WordSplitter.argv(assignment.value, environment: context.environment).first ?? ""]
        }
        let stream = ChunkStream(output: output)
        job.setExecutorActive(true)
        let result = OCMRunCommand(command.textWithoutAssignments, context.cwd.path, assignments,
                                   command.stdin.map { Data($0.utf8) },
                                   { job.wantsKill() },
                                   { data, _ in stream.feed(data) })
        job.setExecutorActive(false)
        if result.abandoned { job.noteAbandoned() }
        if result.killed { return ExitStatus.killed }
        if let failure = result.failure {
            output.print(failure)
            return result.exitCode
        }
        // The caller already saw these bytes live through the stream; keep them for the result only.
        output.record(ShellRunner.text(from: result))
        return result.exitCode
    }

    /// Decodes what the command kept, cutting between the head and the tail on character boundaries.
    static func text(from result: OCMShellResult) -> String {
        let bytes = [UInt8](result.bytes)
        let headLength = min(Int(result.headLength), bytes.count)
        let head = OutputPolicy.trimToScalarBoundary(Array(bytes[..<headLength]), limit: headLength)
        if OutputPolicy.isBinary(head) {
            return OutputPolicy.binaryNotice(count: Int(result.totalBytes)) + "\n"
        }
        var text = OutputPolicy.decode(head)
        guard result.truncated else { return text }
        var tail = Array(bytes[headLength...])
        // The tail begins wherever the bytes ran out: drop the rest of a cut character.
        while let first = tail.first, first & 0xC0 == 0x80 {
            tail.removeFirst()
        }
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        text += OutputPolicy.truncationMarker + "\n" + OutputPolicy.decode(tail)
        return text
    }
}

// MARK: - Output

/// Collects what a script printed. Text can also be forwarded as it arrives, for a live view.
final class JobOutput: @unchecked Sendable {
    private static let head = 64_000
    private static let tail = 256_000

    private let lock = NSLock()
    private let onOutput: (@Sendable (String) -> Void)?
    private var text = ""
    private var estimatedCount = 0
    private var closed = false

    init(onOutput: (@Sendable (String) -> Void)?) {
        self.onOutput = onOutput
    }

    /// Forwards text that is already accounted for elsewhere (live bytes of an external command).
    func stream(_ chunk: String) {
        guard !chunk.isEmpty, let onOutput else { return }
        lock.lock()
        let open = !closed
        lock.unlock()
        if open { onOutput(chunk) }
    }

    /// Adds a command's output to the script output and forwards it.
    func print(_ piece: String) {
        guard !piece.isEmpty else { return }
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        text += piece
        estimatedCount += piece.count
        if estimatedCount > 2 * (JobOutput.head + JobOutput.tail) {
            text = OutputPolicy.cap(text, head: JobOutput.head, tail: JobOutput.tail)
            estimatedCount = text.count
        }
        lock.unlock()
        onOutput?(piece)
    }

    /// Adds a command's output to the script output without forwarding it: used when the same text
    /// was already streamed to the caller byte by byte, so nothing is delivered twice.
    func record(_ piece: String) {
        guard !piece.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        text += piece
        estimatedCount += piece.count
        if estimatedCount > 2 * (JobOutput.head + JobOutput.tail) {
            text = OutputPolicy.cap(text, head: JobOutput.head, tail: JobOutput.tail)
            estimatedCount = text.count
        }
    }

    /// The bounded whole; nothing is accepted afterwards.
    func finish() -> String {
        lock.lock()
        defer { lock.unlock() }
        closed = true
        return OutputPolicy.cap(text, head: JobOutput.head, tail: JobOutput.tail)
    }
}

/// Decodes the live bytes of an external command without cutting a character between two chunks.
final class ChunkStream: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UInt8] = []
    private let output: JobOutput

    init(output: JobOutput) {
        self.output = output
    }

    func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        pending.append(contentsOf: data)
        let complete = ChunkStream.completePrefixCount(pending)
        let text: String
        if complete == pending.count {
            text = OutputPolicy.decode(pending)
            pending.removeAll(keepingCapacity: true)
        } else {
            text = OutputPolicy.decode(Array(pending[..<complete]))
            pending.removeFirst(complete)
        }
        lock.unlock()
        output.stream(text)
    }

    /// How many bytes at the start of `bytes` end on a UTF-8 character boundary.
    static func completePrefixCount(_ bytes: [UInt8]) -> Int {
        let count = bytes.count
        var index = count - 1
        var continuations = 0
        while index >= 0, continuations < 4, bytes[index] & 0xC0 == 0x80 {
            continuations += 1
            index -= 1
        }
        guard index >= 0, continuations < 4 else { return count }
        let lead = bytes[index]
        if lead & 0xC0 == 0x80 || lead & 0x80 == 0 { return count }   // invalid, or ASCII
        let expected: Int
        switch lead {
        case 0xC0...0xDF: expected = 2
        case 0xE0...0xEF: expected = 3
        case 0xF0...0xF7: expected = 4
        default: return count
        }
        return count - index >= expected ? count : index
    }
}

// MARK: - Job

/// One queued or running script, with everything its caller and its commands need to coordinate.
final class ShellJob: @unchecked Sendable {
    enum Interruption { case cancelled, timeout }

    let id = UUID()
    let command: String
    let timeout: TimeInterval
    /// Cancellation and deadline, shared with the plan. The deadline starts when the job leaves the queue.
    let state = ExecutionState()
    let startDirectory: String
    let onOutput: (@Sendable (String) -> Void)?

    private let lock = NSLock()
    private var killRequested = false
    private var executorActive = false
    private var interrupted: Interruption?
    private var finished = false
    private var abandonedCommand = false
    private var result: ShellResult?
    private var continuations: [CheckedContinuation<ShellResult, Never>] = []
    private var deadlineWork: DispatchWorkItem?
    private let semaphore = DispatchSemaphore(value: 0)

    init(command: String, cwd: String?, timeout: TimeInterval, onOutput: (@Sendable (String) -> Void)?) {
        self.command = command
        self.timeout = max(1, timeout)
        self.onOutput = onOutput
        self.startDirectory = cwd.flatMap { AgentPaths.resolve($0) }?.path ?? AgentPaths.workspace.path
    }

    /// Arms the deadline now that the job has started.
    func begin() {
        let seconds = timeout
        state.deadline = Date(timeIntervalSinceNow: seconds)
        let work = DispatchWorkItem { [weak self] in self?.interrupt(.timeout) }
        lock.lock()
        deadlineWork = work
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Stops whatever this job is running right now; a job between commands is stopped by the plan.
    func interrupt(_ reason: Interruption) {
        lock.lock()
        if interrupted == nil { interrupted = reason }
        let active = executorActive && !finished
        if active { killRequested = true }
        lock.unlock()
        guard active else { return }
        // The shims block their caller; only they can stop a running script or clone.
        OCMPythonCancel()
        OCMGitCancel()
    }

    /// Marks whether a command is executing; a stop is only delivered while one is.
    func setExecutorActive(_ active: Bool) {
        lock.lock()
        executorActive = active
        lock.unlock()
    }

    /// Read on the console thread while an external command runs.
    func wantsKill() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return killRequested
    }

    var interruption: Interruption? {
        lock.lock()
        defer { lock.unlock() }
        return interrupted
    }

    /// A command of this job ignored the stop and was left running on its own.
    func noteAbandoned() {
        lock.lock()
        abandonedCommand = true
        lock.unlock()
    }

    var hadAbandonedCommand: Bool {
        lock.lock()
        defer { lock.unlock() }
        return abandonedCommand
    }

    func complete(_ value: ShellResult) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        result = value
        let pending = continuations
        continuations.removeAll()
        deadlineWork?.cancel()
        lock.unlock()
        semaphore.signal()
        for continuation in pending {
            continuation.resume(returning: value)
        }
    }

    func value() async -> ShellResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<ShellResult, Never>) in
            lock.lock()
            if let value = result {
                lock.unlock()
                continuation.resume(returning: value)
            } else {
                continuations.append(continuation)
                lock.unlock()
            }
        }
    }

    func wait(seconds: TimeInterval) -> ShellResult? {
        guard semaphore.wait(timeout: .now() + seconds) == .success else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return result
    }
}
