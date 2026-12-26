import Foundation
import os

/// Structured logging for every subsystem, plus a short in-memory history that the diagnostics
/// report quotes.
///
/// Every line is redacted first (`OCMLogRedact` in AppLogShim.m, shared with the C side), then
/// appended to a ring buffer of the last 200 lines (`recentLines()`) and written to the unified
/// log with `os.Logger` (subsystem `app.opencodemob.ios`, one category per subsystem).
///
/// The Objective-C shims log through `OCMLog`. Until `install()` runs, those lines wait in a
/// C-side buffer; `install()` hands the C side the Swift handler and the buffered lines are
/// replayed. The first install also starts `CrashReporter`, and `CrashReporter.start()` installs
/// in turn, so either call starts both. At launch the constructor in AppLogShim.m triggers
/// `CrashReporter.start()` on the first turn of the main run loop. Swift callers never need
/// `install()`: `AppLog.shell.info("…")` works from the very first line.
enum AppLog {
    enum Level {
        case debug, info, error
    }

    /// One subsystem: `AppLog.shell.info("…")`, `AppLog.git.error("…")`.
    struct Category {
        let name: String

        fileprivate init(_ name: String) {
            self.name = name
        }

        func debug(_ message: String) { AppLog.log(name, .debug, message) }
        func info(_ message: String) { AppLog.log(name, .info, message) }
        func error(_ message: String) { AppLog.log(name, .error, message) }
    }

    static let subsystem = "app.opencodemob.ios"

    /// ios_system and the console thread.
    static let shell = Category("shell")
    /// The embedded interpreter and the `python3` shim.
    static let python = Category("python")
    /// libgit2 and the `git` shim.
    static let git = Category("git")
    /// OpenCode Zen requests (URLSession and the BoringSSL transport).
    static let zen = Category("zen")
    /// Sessions, config and the Keychain.
    static let store = Category("store")
    /// The background keep-alive.
    static let bg = Category("bg")
    /// The self-test and everything the diagnostics screen does.
    static let diag = Category("diag")
    /// Crash capture.
    static let crash = Category("crash")

    private static let capacity = 200
    private static let lock = NSLock()
    private static var lines: [String] = []
    private static var loggers: [String: os.Logger] = [:]
    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    /// The last lines, oldest first: what a report quotes.
    static func recentLines() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    /// Forgets the history; the unified log keeps its own copy.
    static func clear() {
        lock.lock()
        lines.removeAll()
        lock.unlock()
    }

    /// Redacts, stores and logs one line. Safe from any thread.
    static func log(_ category: String, _ level: Level = .info, _ message: String) {
        let safe = OCMLogRedact(message)
        guard !safe.isEmpty else { return }
        lock.lock()
        let line = "\(stampFormatter.string(from: Date())) [\(category)] \(safe)"
        lines.append(line)
        if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
        let logger = loggers[category] ?? Self.makeLogger(category)
        lock.unlock()
        switch level {
        case .debug: logger.debug("\(line, privacy: .public)")
        case .info: logger.info("\(line, privacy: .public)")
        case .error: logger.error("\(line, privacy: .public)")
        }
    }

    /// Called only with the lock held.
    private static func makeLogger(_ category: String) -> os.Logger {
        let logger = os.Logger(subsystem: subsystem, category: category)
        loggers[category] = logger
        return logger
    }

    // MARK: - Bridge to the C side

    private static let installLock = NSLock()
    private static var installed = false

    /// Hands the C side this Swift handler and replays what it buffered before. Idempotent.
    ///
    /// The first install also starts `CrashReporter`, which is why nothing else has to remember
    /// to: whichever of `AppLog.install()` and `CrashReporter.start()` runs first starts both,
    /// and the second call is a no-op. At launch the constructor in AppLogShim.m calls
    /// `CrashReporter.start()` on the first turn of the main run loop.
    static func install() {
        installLock.lock()
        let first = !installed
        installed = true
        installLock.unlock()
        guard first else { return }
        OCMSetLogHandler { category, message in
            AppLog.log(category, .info, message)
        }
        AppLog.diag.info("log bridge installed")
        CrashReporter.start()
    }
}
