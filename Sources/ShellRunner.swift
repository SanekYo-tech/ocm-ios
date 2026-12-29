import Combine
import Foundation
import ShellCore
import BashCore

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

/// Runs `body` on a thread with the stack of the main thread (8 MB). The shell recurses for
/// every nested `$(…)`, subshell and function call -- about 36 KB of stack per level -- and a
/// libdispatch worker thread has only 512 KB, which sixteen levels overrun; bash itself runs
/// on the main thread's 8 MB. Every thread that runs the interpreter starts here.
func startThreadWithLargeStack(_ body: @escaping @Sendable () -> Void) {
    let thread = Thread(block: body)
    thread.stackSize = 8 << 20
    thread.start()
}

/// Runs shell scripts on BashCore. Each job is one `BashInterpreter` over the app workspace:
/// app commands (python, git, sh/bash, tail -f, nc, sleep, which) and the ios_system ones
/// run through `BashAppProcessSpawner`, the file system is `BashAppFileSystem` and the
/// environment comes from ios_system's table.
///
/// Jobs are queued because ios_system keeps one session-like root per process: only one
/// job runs at a time. Each job owns its working directory and its variables, so nothing
/// carries over from one call to the next except what was `export`ed. A job whose caller
/// gives up while it is still waiting is skipped, never run later.
final class ShellRunner: @unchecked Sendable {
    static let shared = ShellRunner()

    /// The terminal observes this to show that the agent is using the shell.
    let activity = ShellActivity()

    private let lock = NSLock()
    private var waiting: [ShellJob] = []
    private var running: ShellJob?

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
        job.cancelBeforeStart()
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
        startThreadWithLargeStack { [self] in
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
        if job.isCancelledBeforeStart {
            return ShellRunner.skipped(startDirectory: job.startDirectory)
        }
        ShellRunner.ensureInitialized()
        let spawner = BashAppProcessSpawner.shared
        spawner.beginJob()
        let output = JobOutput(onOutput: job.onOutput)
        let firstPipe = AppPOSIX.makePipe()
        let secondPipe = AppPOSIX.makePipe()
        guard let outputPipe = firstPipe, let errorPipe = secondPipe else {
            if let firstPipe = firstPipe {
                AppPOSIX.close(firstPipe.read)
                AppPOSIX.close(firstPipe.write)
            }
            let message = "shell: cannot create the output stream\n"
            return ShellResult(code: ExitStatus.general, output: message, cwd: job.startDirectory,
                               timedOut: false, killed: false)
        }

        let facts = BashAppHostFacts.current(startDirectory: job.startDirectory)
        var state = BashState()
        state.directory = job.startDirectory
        state.scriptName = "bash"
        state.shellName = "/bin/bash"
        state.positionals = []
        let interpreter = BashInterpreter(state: state, spawner: spawner,
                                          filesystem: BashAppFileSystem(), facts: facts)
        interpreter.enableNamedPipeProcessSubstitution()
        interpreter.descriptors[1]?.close()
        interpreter.descriptors[1] = BashDescriptor(fd: outputPipe.write)
        interpreter.descriptors[2]?.close()
        interpreter.descriptors[2] = BashDescriptor(fd: errorPipe.write)

        let readers = DispatchGroup()
        let outReader = JobPipeReader(descriptor: outputPipe.read, output: output, isError: false)
        let errReader = JobPipeReader(descriptor: errorPipe.read, output: output, isError: true)
        readers.enter()
        outReader.start { readers.leave() }
        readers.enter()
        errReader.start { readers.leave() }

        job.attach(interpreter)
        let code = interpreter.run(text: job.command)
        job.detach()
        interpreter.closeAllDescriptors()
        outReader.mainClosed()
        errReader.mainClosed()
        _ = readers.wait(timeout: .now() + .seconds(3))
        interpreter.cleanUpTemporaryFiles()
        // The commands ran with the process directory in the job's folder (ios_system keeps
        // one directory for all of them): back to the workspace root, so a folder that goes
        // away after the job is not left as the current directory.
        FileManager.default.changeCurrentDirectoryPath(AgentPaths.workspace.path)

        var text = output.finish()
        let abandoned = spawner.hadAbandoned
        var status = code
        var timedOut = false
        var killed = false
        switch job.interruption {
        case .cancelled:
            killed = true
            status = ExitStatus.killed
        case .timeout:
            timedOut = true
            status = ExitStatus.timeout
        case nil:
            break
        }
        if abandoned {
            // The stop was asked for and never happened: this notice replaces the ones that
            // would claim it did.
            text = ShellRunner.append(OutputPolicy.abandonedNotice(), to: text)
        } else {
            if timedOut { text = ShellRunner.append(OutputPolicy.timeoutNotice(), to: text) }
            if killed { text = ShellRunner.append(OutputPolicy.killedNotice(), to: text) }
        }
        return ShellResult(code: status, output: text, cwd: interpreter.state.directory,
                           timedOut: timedOut, killed: killed, abandoned: abandoned)
    }

    private static func append(_ notice: String, to text: String) -> String {
        guard !text.isEmpty else { return notice + "\n" }
        return text + (text.hasSuffix("\n") ? "" : "\n") + notice + "\n"
    }
}

// MARK: - Output

/// Collects what a script printed. Bytes are captured as they arrive from the job's stdout
/// and stderr pipes (bounded to a head and a tail) and text is forwarded live for `onOutput`.
///
/// The final text is assembled once, at the end: binary output (a NUL in the first 8 KB)
/// becomes a notice, and output longer than the head and the tail keeps both with a
/// truncation marker between them, the same shape the terminal always showed.
final class JobOutput: @unchecked Sendable {
    private static let headBytes = 64_000
    private static let tailBytes = 256_000

    private let lock = NSLock()
    private let onOutput: (@Sendable (String) -> Void)?
    private var head: [UInt8] = []
    private var tail: [UInt8] = []
    private var total = 0
    private var closed = false

    init(onOutput: (@Sendable (String) -> Void)?) {
        self.onOutput = onOutput
    }

    /// Live text of the script, forwarded as it arrives.
    func stream(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        let open = !closed
        lock.unlock()
        if open { onOutput?(chunk) }
    }

    /// Live bytes of standard error: merged with standard output, as the terminal shows them.
    func streamError(_ chunk: String) {
        stream(chunk)
    }

    /// Adds raw output bytes to the bounded capture.
    func capture(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        total += bytes.count
        if head.count < JobOutput.headBytes {
            let room = JobOutput.headBytes - head.count
            head.append(contentsOf: bytes.prefix(room))
        }
        tail.append(contentsOf: bytes)
        if tail.count > JobOutput.tailBytes {
            tail.removeFirst(tail.count - JobOutput.tailBytes)
        }
        lock.unlock()
    }

    /// The bounded whole; nothing is accepted afterwards.
    func finish() -> String {
        lock.lock()
        defer { lock.unlock() }
        closed = true
        guard total > 0 else { return "" }
        if OutputPolicy.isBinary(head) {
            return OutputPolicy.binaryNotice(count: total) + "\n"
        }
        let tailOffset = max(0, total - tail.count)
        let gap = tailOffset - head.count
        if gap <= 0 {
            let afterHead = min(tail.count, total - head.count)
            var combined = head
            if afterHead > 0 {
                combined.append(contentsOf: tail[(tail.count - afterHead)...])
            }
            return OutputPolicy.decode(combined)
        }
        let trimmedHead = OutputPolicy.trimToScalarBoundary(head, limit: head.count)
        var keptTail = tail
        while let first = keptTail.first, first & 0xC0 == 0x80 {
            keptTail.removeFirst()
        }
        var result = OutputPolicy.decode(trimmedHead)
        if !result.isEmpty, !result.hasSuffix("\n") { result += "\n" }
        result += OutputPolicy.truncationMarker + "\n" + OutputPolicy.decode(keptTail)
        return result
    }
}

/// Drains one of the job's output pipes: forwards decoded text live and captures the raw
/// bytes. Stops at EOF, or a short grace after the script ended (a background job may still
/// hold the write end).
final class JobPipeReader: @unchecked Sendable {
    private let descriptor: Int32
    private let output: JobOutput
    private let isError: Bool
    private let lock = NSLock()
    private var pending: [UInt8] = []
    private var mainClosedAt: Date?

    init(descriptor: Int32, output: JobOutput, isError: Bool) {
        self.descriptor = descriptor
        self.output = output
        self.isError = isError
    }

    func mainClosed() {
        lock.lock()
        if mainClosedAt == nil { mainClosedAt = Date() }
        lock.unlock()
    }

    func start(completion: @escaping @Sendable () -> Void) {
        Thread.detachNewThread { [self] in
            defer {
                AppPOSIX.close(descriptor)
                completion()
            }
            var buffer = [UInt8](repeating: 0, count: 16_384)
            var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            while true {
                lock.lock()
                let closedAt = mainClosedAt
                lock.unlock()
                if let closedAt = closedAt, Date().timeIntervalSince(closedAt) > 0.5 {
                    break
                }
                pollDescriptor.revents = 0
                let ready: Int32
                #if canImport(Darwin)
                ready = Darwin.poll(&pollDescriptor, 1, 50)
                #elseif canImport(Glibc)
                ready = Glibc.poll(&pollDescriptor, 1, 50)
                #endif
                if ready < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if ready == 0 { continue }
                if pollDescriptor.revents & Int16(POLLIN | POLLHUP | POLLERR) == 0 {
                    continue
                }
                let count = AppPOSIX.readSome(descriptor, &buffer, buffer.count)
                if count > 0 {
                    let bytes = Array(buffer[0..<count])
                    output.capture(bytes)
                    emitLive(bytes)
                } else if count == 0 {
                    break
                } else if errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK {
                    break
                }
                // Any data arriving keeps a background writer's pipe alive a little longer.
                lock.lock()
                if mainClosedAt != nil { mainClosedAt = Date() }
                lock.unlock()
            }
            lock.lock()
            let leftover = pending
            pending.removeAll()
            lock.unlock()
            if !leftover.isEmpty {
                let text = OutputPolicy.decode(leftover)
                if isError { output.streamError(text) } else { output.stream(text) }
            }
        }
    }

    /// Decodes bytes without cutting a UTF-8 character between two reads.
    private func emitLive(_ bytes: [UInt8]) {
        lock.lock()
        pending.append(contentsOf: bytes)
        let complete = JobPipeReader.completePrefixCount(pending)
        let text: String
        if complete == pending.count {
            text = OutputPolicy.decode(pending)
            pending.removeAll(keepingCapacity: true)
        } else {
            text = OutputPolicy.decode(Array(pending[..<complete]))
            pending.removeFirst(complete)
        }
        lock.unlock()
        if text.isEmpty { return }
        if isError {
            output.streamError(text)
        } else {
            output.stream(text)
        }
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
        if lead & 0xC0 == 0x80 || lead & 0x80 == 0 { return count }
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
    let startDirectory: String
    let onOutput: (@Sendable (String) -> Void)?

    private let lock = NSLock()
    private var cancelledBeforeStart = false
    private var interrupted: Interruption?
    private var finished = false
    private weak var interpreter: BashInterpreter?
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
        let work = DispatchWorkItem { [weak self] in self?.interrupt(.timeout) }
        lock.lock()
        deadlineWork = work
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func cancelBeforeStart() {
        lock.lock()
        cancelledBeforeStart = true
        lock.unlock()
    }

    var isCancelledBeforeStart: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledBeforeStart
    }

    /// Stops whatever this job is running right now: the interpreter gets SIGINT and every
    /// external command of the job is asked to stop.
    func interrupt(_ reason: Interruption) {
        lock.lock()
        if interrupted == nil { interrupted = reason }
        let active = interpreter
        lock.unlock()
        if let active { active.interrupt() }
        BashAppProcessSpawner.shared.terminateAll()
    }

    func attach(_ interpreter: BashInterpreter) {
        lock.lock()
        self.interpreter = interpreter
        let pending = interrupted
        lock.unlock()
        if pending != nil {
            interpreter.interrupt()
            BashAppProcessSpawner.shared.terminateAll()
        }
    }

    func detach() {
        lock.lock()
        interpreter = nil
        lock.unlock()
    }

    var interruption: Interruption? {
        lock.lock()
        defer { lock.unlock() }
        return interrupted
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
