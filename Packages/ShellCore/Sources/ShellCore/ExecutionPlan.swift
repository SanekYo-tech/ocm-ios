import Foundation

/// Shared, thread-safe cancellation and deadline state for one script run.
public final class ExecutionState: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var storedDeadline: Date?

    public init(deadline: Date? = nil) {
        storedDeadline = deadline
    }

    /// When set, `ExecutionPlan.run` stops with `ExitStatus.timeout` once the deadline passes.
    public var deadline: Date? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedDeadline
        }
        set {
            lock.lock()
            storedDeadline = newValue
            lock.unlock()
        }
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// `true` when a deadline is set and has passed.
    public var isTimedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let deadline = storedDeadline else { return false }
        return Date() >= deadline
    }

    /// Asks the plan to stop before the next command.
    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

/// Thrown by a runner's `execute` closure when a builtin asked to stop the
/// script (`exit`, reported as `BuiltinResult.shouldExit`). The plan simply
/// propagates it, and the runner reads the status from the error.
public struct ShellExit: Error, Sendable {
    public let status: Int32

    public init(status: Int32) {
        self.status = status
    }
}

/// Runs a tokenized script, honouring `&&`, `||` and `;`.
public enum ExecutionPlan {
    /// Executes the commands of `tokens` through `execute` and returns the
    /// status of the last command actually run (0 for an empty plan).
    ///
    /// Before each command that is due to run: if `state` is cancelled the
    /// plan stops with `ExitStatus.killed`; if its deadline has passed, with
    /// `ExitStatus.timeout`. Errors thrown by `execute` propagate.
    public static func run(_ tokens: [ShellToken],
                           state: ExecutionState,
                           execute: (ShellCommand) throws -> Int32) throws -> Int32 {
        var lastStatus: Int32 = ExitStatus.ok
        var runNext = true
        for token in tokens {
            switch token {
            case .and:
                runNext = lastStatus == ExitStatus.ok
            case .or:
                runNext = lastStatus != ExitStatus.ok
            case .seq:
                runNext = true
            case .command(let command):
                guard runNext else { continue }
                if state.isCancelled {
                    return ExitStatus.killed
                }
                if state.isTimedOut {
                    return ExitStatus.timeout
                }
                lastStatus = try execute(command)
                runNext = true
            }
        }
        return lastStatus
    }
}
