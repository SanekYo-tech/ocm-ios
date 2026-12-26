import Foundation
import XCTest
@testable import OpenCodeMobile

/// Where a command that does not end gets stuck, told apart in three steps: the C library call
/// every BSD command makes first, and one command from each of the two command libraries.
/// The class name sorts before the others, so it runs on a fresh process.
final class ConsoleProbesTests: XCTestCase {
    private var sandbox: TestSandbox!

    override func setUpWithError() throws {
        try super.setUpWithError()
        sandbox = try TestSandbox()
        prepareShell()
    }

    override func tearDownWithError() throws {
        sandbox?.remove()
        sandbox = nil
        try super.tearDownWithError()
    }

    /// `cat`, `ls`, `grep` and the rest begin with `setlocale(LC_CTYPE, "")`, on their own thread.
    func testLocaleSwitchAnswersOffTheMainThread() async throws {
        let answered = try await withinSync(10, "setlocale(LC_CTYPE, \"\")") { OCMShellLocaleProbe() }
        XCTAssertTrue(answered, "setlocale(LC_CTYPE, \"\") returned NULL")
    }

    /// `ls` comes from files.framework and `cat` from text.framework: both are command
    /// libraries that ios_system loads at run time, like most of the Unix commands.
    /// (`cd` is no probe for that: ios_system runs it through its `dash` shell, which is not
    /// embedded -- the Swift builtins handle `cd` instead.)
    func testFilesCommandEnds() async throws {
        try sandbox.write("hello\n", named: "probe.txt")
        let result = try await runRaw("ls", stopAfter: 5, bound: 20)
        noteIfStuck(result, "ls")
        XCTAssertEqual(result.exitCode, ShellExitCode.ok, describe(result, "ls"))
        XCTAssertTrue(String(decoding: result.bytes, as: UTF8.self).contains("probe.txt"), describe(result, "ls"))
    }

    /// `cat` comes from text.framework, like most of the Unix commands.
    func testTextCommandEnds() async throws {
        try sandbox.write("hello\n", named: "probe.txt")
        let result = try await runRaw("cat probe.txt", stopAfter: 5, bound: 20)
        noteIfStuck(result, "cat probe.txt")
        XCTAssertEqual(result.exitCode, ShellExitCode.ok, describe(result, "cat probe.txt"))
        XCTAssertEqual(result.bytes, Data("hello\n".utf8), describe(result, "cat probe.txt"))
    }

    // MARK: - Helpers

    /// Straight to the console: no builtin intercepts the command, and a stop is asked for
    /// once `stopAfter` seconds have passed.
    private func runRaw(_ command: String, stopAfter: TimeInterval, bound: TimeInterval) async throws -> OCMShellResult {
        let directory = sandbox.path
        let start = Date()
        return try await withinSync(bound, command) {
            OCMRunCommand(command, directory, [], nil, { Date().timeIntervalSince(start) > stopAfter }, nil)
        }
    }

    /// A command that had to be stopped says nothing about the others; until the cause is known,
    /// the rest of the shell tests skip instead of waiting out a bound each.
    private func noteIfStuck(_ result: OCMShellResult, _ command: String) {
        if result.killed || result.abandoned {
            RuntimeHealth.noteShellFailure("\(command) did not end within a few seconds and was stopped")
        }
    }

    private func describe(_ result: OCMShellResult, _ command: String) -> String {
        let output = String(decoding: result.bytes, as: UTF8.self)
        let recent = AppLog.recentLines().suffix(12).joined(separator: "\n")
        return """
        \(command): exit \(result.exitCode), stopped: \(result.killed), given up on: \(result.abandoned)
        output: \(output)
        recent log:
        \(recent)
        """
    }
}
