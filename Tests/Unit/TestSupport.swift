import Foundation
import XCTest
@testable import OpenCodeMobile

// MARK: - Sandbox

/// A unique directory inside the app's workspace, removed in `tearDown`.
///
/// It has to live in the workspace: the shell is rooted there (`OCMShellInit`
/// confines ios_system to it, and `AgentPaths.resolve` maps every other absolute
/// path back into it), so a sandbox in the system temp directory would be
/// unreachable for the commands under test.
struct TestSandbox {
    let url: URL

    init() throws {
        AgentPaths.prepare()
        let root = AgentPaths.workspace.appendingPathComponent("ocm-tests-\(UUID().uuidString)",
                                                               isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        url = root
    }

    var path: String { url.path }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    @discardableResult
    func write(_ text: String, named name: String) throws -> URL {
        let file = url.appendingPathComponent(name)
        try Data(text.utf8).write(to: file, options: .atomic)
        return file
    }

    @discardableResult
    func directory(named name: String) throws -> URL {
        let dir = url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func contents(of name: String) throws -> String {
        try String(contentsOf: url.appendingPathComponent(name), encoding: .utf8)
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path)
    }
}

// MARK: - Deadlines

enum TestDeadline: Error {
    case exceeded(String)
}

/// A continuation that is resumed at most once: by the work or by its deadline.
final class ResumeOnce<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var work: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = continuation
    }

    func track(_ task: Task<Void, Never>) {
        lock.lock()
        work = task
        lock.unlock()
    }

    func finish(_ result: Result<Value, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }

    /// The deadline passed: fail the wait and cancel the work, if it can be.
    func expire(after seconds: TimeInterval, doing what: String) {
        lock.lock()
        let pending = continuation
        let task = work
        continuation = nil
        lock.unlock()
        guard let pending else { return }
        task?.cancel()
        pending.resume(throwing: TestDeadline.exceeded("\(what) did not finish within \(seconds) s"))
    }
}

/// Runs `work` and waits at most `seconds` for it. A test that would hang fails
/// with a timeout instead: nothing in this suite waits forever.
func within<T>(_ seconds: TimeInterval, _ what: String = "",
               _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
        let once = ResumeOnce<T>(continuation)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
            once.expire(after: seconds, doing: what)
        }
        let task = Task<Void, Never>.detached(priority: .userInitiated) {
            do {
                once.finish(.success(try await work()))
            } catch {
                once.finish(.failure(error))
            }
        }
        once.track(task)
    }
}

/// The synchronous form, for the blocking C shims: the work runs on a GCD thread,
/// so the cooperative pool is not blocked while the test waits.
func withinSync<T>(_ seconds: TimeInterval, _ what: String = "",
                   _ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
        let once = ResumeOnce<T>(continuation)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
            once.expire(after: seconds, doing: what)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            once.finish(Result { try work() })
        }
    }
}

/// Polls `condition` every 20 ms until it holds; throws when it never does.
func waitUntil(timeout: TimeInterval = 5, _ what: String, _ condition: @escaping () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    throw TestDeadline.exceeded("\(what) did not happen within \(timeout) s")
}

// MARK: - Constants

/// Exit statuses the shell reports (the values of `ShellCore.ExitStatus`,
/// spelled out so the tests do not depend on the package's internals).
enum ShellExitCode {
    static let ok: Int32 = 0
    static let general: Int32 = 1
    static let usage: Int32 = 2
    static let timeout: Int32 = 124
    static let killed: Int32 = 130
}

/// Notices the runner appends to the output, as the user sees them.
enum ShellNotice {
    static let timeout = "[команда остановлена по таймауту]"
    static let killed = "[команда прервана]"
    static let truncated = "…[вывод обрезан: показаны начало и конец]"
}

// MARK: - Shell

/// Prepares ios_system exactly as `ShellRunner` does before its first job; idempotent.
func prepareShell() {
    AgentPaths.prepare()
    OCMShellInit(AgentPaths.workspace.path)
}

/// Runs one script through the runner with a hard bound.
func runShell(_ command: String, cwd: String, timeout: TimeInterval = 30, bound: TimeInterval = 60,
              onOutput: (@Sendable (String) -> Void)? = nil) async throws -> ShellResult {
    try await within(bound, command) {
        await ShellRunner.shared.run(command, cwd: cwd, timeout: timeout, onOutput: onOutput)
    }
}

/// Lock-protected text buffer for `onOutput`, which is called from reader threads.
final class ChunkBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [String] = []

    func append(_ chunk: String) {
        lock.lock()
        chunks.append(chunk)
        lock.unlock()
    }

    var joined: String {
        lock.lock()
        defer { lock.unlock() }
        return chunks.joined()
    }
}

// MARK: - Shims

struct CommandOutput {
    let text: String
    let code: Int32
}

/// Runs `python3 ...` through the shim, off the main thread and with a bound.
func runPython(_ command: String, cwd: URL, bound: TimeInterval = 120) async throws -> CommandOutput {
    try await withinSync(bound, command) {
        let text = OCMPythonRun(command, cwd.path)
        return CommandOutput(text: text, code: OCMPythonLastExit())
    }
}

/// Runs a `git ...` command through the shim, off the main thread and with a bound.
func runGit(_ command: String, cwd: URL) async throws -> CommandOutput {
    try await withinSync(60, command) {
        let text = OCMGitRun(command, cwd.path)
        return CommandOutput(text: text, code: OCMGitLastExit())
    }
}

// MARK: - Gates

/// Network tests run only when explicitly enabled: `OCM_NETWORK_TESTS=1` or
/// `RUNNER-TESTS-NETWORK=1` in the test process environment.
enum NetworkGate {
    static var isOpen: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["OCM_NETWORK_TESTS"] == "1" || environment["RUNNER-TESTS-NETWORK"] == "1"
    }

    static func require() throws {
        guard isOpen else {
            throw XCTSkip("network tests are off (set OCM_NETWORK_TESTS=1 to run them)")
        }
    }
}

/// The embedded interpreter is shared by the whole process, and the first run pays
/// for its start-up. It is probed once per process; when the probe fails, the
/// failure is remembered so the other tests skip at once instead of each waiting
/// out a timeout of their own.
enum PythonRuntime {
    private static let lock = NSLock()
    private static var ready = false
    private static var failure: String?

    static func warmUp(in directory: URL) async throws {
        lock.lock()
        let known = ready
        let failureText = failure
        lock.unlock()
        if let failureText {
            throw XCTSkip("the embedded interpreter did not start earlier in this run: \(failureText)")
        }
        if known { return }
        do {
            // Only the status matters here; the tests below assert the exact output.
            let probe = try await runPython("python3 -c \"print(1)\"", cwd: directory, bound: 240)
            guard probe.code == ShellExitCode.ok else {
                throw TestDeadline.exceeded(
                    "python3 -c \"print(1)\" answered with status \(probe.code): \(probe.text)")
            }
        } catch {
            lock.lock()
            failure = "\(error)"
            lock.unlock()
            throw error
        }
        lock.lock()
        ready = true
        lock.unlock()
    }
}
