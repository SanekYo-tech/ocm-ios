import Foundation
import XCTest
@testable import OpenCodeMobile

/// The shell as the agent uses it: `ShellRunner` on top of ios_system, plus the
/// shim directly where the raw result matters.
final class ShellTests: XCTestCase {
    private var sandbox: TestSandbox!

    override func setUpWithError() throws {
        try super.setUpWithError()
        sandbox = try TestSandbox()
        // Nothing from an earlier test may still be queued or running.
        ShellRunner.shared.cancelAll()
    }

    override func tearDownWithError() throws {
        ShellRunner.shared.cancelAll()
        sandbox?.remove()
        sandbox = nil
        try super.tearDownWithError()
    }

    // MARK: basics

    func testEchoPrintsHello() async throws {
        let result = try await runShell("echo hello", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "hello\n")
    }

    func testPwdPrintsTheJobDirectory() async throws {
        let cwd = sandbox.path
        let result = try await runShell("pwd", cwd: cwd)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, cwd + "\n")
        XCTAssertEqual(result.cwd, cwd)
    }

    func testPipeConnectsTwoCommands() async throws {
        try sandbox.write("a\n", named: "one.txt")
        try sandbox.write("b\n", named: "two.txt")
        try sandbox.write("c\n", named: "three.txt")
        let result = try await runShell("ls | wc -l", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        let count = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertNotNil(Int(count), "expected a line count, got \(result.output)")
        XCTAssertEqual(count, "3", result.output)
    }

    func testMissingFileFailsWithAMessage() async throws {
        let result = try await runShell("cat /nonexistent", cwd: sandbox.path)
        XCTAssertNotEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertTrue(result.output.contains("nonexistent"), result.output)
        XCTAssertTrue(result.output.lowercased().contains("no such file"), result.output)
    }

    func testHeredocFeedsStdin() async throws {
        let result = try await runShell("cat <<EOF\nbody\nEOF", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "body\n")
    }

    /// The shim hands `stdinBody` to the command as its standard input.
    func testStdinBodyReachesTheCommand() async throws {
        let cwd = sandbox.path
        let result = try await withinSync(60, "cat with a stdin body") {
            prepareShell()
            return OCMRunCommand("cat", cwd, [], Data("body\n".utf8), nil, nil)
        }
        XCTAssertEqual(result.exitCode, 0, result.failure ?? "")
        XCTAssertNil(result.failure)
        XCTAssertFalse(result.killed)
        XCTAssertEqual(String(decoding: result.bytes, as: UTF8.self), "body\n")
        XCTAssertEqual(result.totalBytes, 5)
    }

    // MARK: output bounds

    /// 2.8 MB through `cat`: the shim keeps a head and a tail and reports the drop.
    func testOutputIsCappedAndMarkedTruncated() async throws {
        let text = String(repeating: "line 0123456789 abcdefghijklmnopqr\n", count: 80_000)
        let size = UInt64(text.utf8.count)
        try sandbox.write(text, named: "big.txt")
        let cwd = sandbox.path

        let raw = try await withinSync(120, "cat big.txt (raw)") {
            prepareShell()
            return OCMRunCommand("cat big.txt", cwd, [], nil, nil, nil)
        }
        XCTAssertEqual(raw.exitCode, 0, raw.failure ?? "")
        XCTAssertNil(raw.failure)
        XCTAssertEqual(raw.totalBytes, size)
        XCTAssertTrue(raw.truncated, "\(size) bytes must overflow the 64 KB head and the 512 KB tail")
        XCTAssertLessThanOrEqual(raw.bytes.count, 64 * 1024 + 512 * 1024)
        XCTAssertEqual(raw.headLength, 64 * 1024)

        let result = try await runShell("cat big.txt", cwd: cwd, bound: 120)
        XCTAssertEqual(result.code, ShellExitCode.ok)
        XCTAssertTrue(result.output.contains(ShellNotice.truncated), "the truncation marker is missing")
        XCTAssertLessThan(result.output.utf8.count, 700_000, "the runner must bound what a command printed")
    }

    func testBinaryOutputIsReplacedByANotice() async throws {
        let payload = Data([0x61, 0x62, 0x00, 0x63, 0x64, 0x0A])
        try payload.write(to: sandbox.url.appendingPathComponent("blob.bin"))
        let result = try await runShell("cat blob.bin", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "[бинарный вывод: \(payload.count) байт]\n")
    }

    // MARK: stopping

    func testKillStopsARunningCommand() async throws {
        try sandbox.write("x\n", named: "follow.txt")
        let cwd = sandbox.path
        // `tail -f` is followed by the shell itself (see `TailFollow`): its first output says
        // that it runs.
        let seen = ChunkBuffer()
        let job = Task.detached {
            await ShellRunner.shared.run("tail -f follow.txt", cwd: cwd, timeout: 60, onOutput: { seen.append($0) })
        }
        try await waitUntil(timeout: 30, "tail -f starts") { !seen.joined.isEmpty }
        try await Task.sleep(for: .milliseconds(500))
        let stopped = Date()
        job.cancel()
        let result = try await within(15, "the killed command returns") { await job.value }
        XCTAssertEqual(result.code, ShellExitCode.killed, result.output)
        XCTAssertTrue(result.killed)
        // Really stopped, and promptly: the job is looked at four times a second. A command
        // that had to be given up on says so instead of pretending it was interrupted.
        XCTAssertFalse(result.abandoned, result.output)
        XCTAssertLessThan(Date().timeIntervalSince(stopped), 3, result.output)
        XCTAssertTrue(result.output.contains(ShellNotice.killed), result.output)
    }

    func testTimeoutStopsARunningCommand() async throws {
        try sandbox.write("x\n", named: "follow.txt")
        let result = try await runShell("tail -f follow.txt", cwd: sandbox.path, timeout: 1, bound: 15)
        XCTAssertEqual(result.code, ShellExitCode.timeout, result.output)
        XCTAssertTrue(result.timedOut)
        XCTAssertFalse(result.abandoned, result.output)
        XCTAssertTrue(result.output.contains(ShellNotice.timeout), result.output)
    }

    /// The last lines first, then whatever is appended while the command runs.
    func testTailFollowShowsTheTailThenWhatIsAppended() async throws {
        try sandbox.write("one\ntwo\n", named: "log.txt")
        let cwd = sandbox.path
        _ = Task.detached {
            try? await Task.sleep(for: .milliseconds(600))
            if let handle = FileHandle(forWritingAtPath: cwd + "/log.txt") {
                defer { try? handle.close() }
                _ = handle.seekToEndOfFile()
                try? handle.write(Data("three\n".utf8))
            }
        }
        let result = try await runShell("tail -n 1 -f log.txt", cwd: cwd, timeout: 2, bound: 10)
        XCTAssertEqual(result.code, ShellExitCode.timeout, result.output)
        XCTAssertFalse(result.abandoned, result.output)
        XCTAssertTrue(result.output.hasPrefix("two\nthree\n"), result.output)
    }

    /// The console runs one job at a time; a waiting job whose caller gives up is
    /// dropped, never run later. The blocker creates a file and then sleeps for
    /// three seconds: the file is the signal that it holds the console.
    func testJobCancelledWhileWaitingIsNeverRun() async throws {
        let cwd = sandbox.path
        let blocker = Task.detached {
            await ShellRunner.shared.run("touch started.txt; sleep 3", cwd: cwd, timeout: 60, onOutput: nil)
        }
        defer { blocker.cancel() }
        try await waitUntil(timeout: 30, "the blocking job starts") { self.sandbox.exists("started.txt") }

        let queued = Task.detached {
            await ShellRunner.shared.run("touch marker", cwd: cwd, timeout: 60, onOutput: nil)
        }
        try await Task.sleep(for: .milliseconds(200))
        queued.cancel()
        let result = try await within(10, "the cancelled job returns") { await queued.value }

        let blocked = try await within(15, "the blocking job ends by itself") { await blocker.value }

        XCTAssertEqual(result.code, ShellExitCode.killed, result.output)
        XCTAssertTrue(result.killed)
        XCTAssertFalse(sandbox.exists("marker"), "a job cancelled while waiting must never run")
        XCTAssertEqual(blocked.code, ShellExitCode.ok, blocked.output)
    }

    // MARK: sleep / which

    func testSleepStopsWhenCancelled() async throws {
        let cwd = sandbox.path
        let job = Task.detached {
            await ShellRunner.shared.run("sleep 30", cwd: cwd, timeout: 60, onOutput: nil)
        }
        try await Task.sleep(for: .milliseconds(500))
        job.cancel()
        let result = try await within(5, "the cancelled sleep returns") { await job.value }
        XCTAssertEqual(result.code, ShellExitCode.killed, result.output)
        XCTAssertTrue(result.killed)
        XCTAssertTrue(result.output.contains(ShellNotice.killed), result.output)
    }

    func testSleepEndsAtTheDeadline() async throws {
        let result = try await runShell("sleep 30", cwd: sandbox.path, timeout: 1, bound: 5)
        XCTAssertEqual(result.code, ShellExitCode.timeout, result.output)
        XCTAssertTrue(result.timedOut)
        XCTAssertTrue(result.output.contains(ShellNotice.timeout), result.output)
    }

    func testSleepLetsTheNextCommandRun() async throws {
        let result = try await runShell("sleep 0.3; echo done", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "done\n")
    }

    func testWhichListsWhatTheShellCanRun() async throws {
        let found = try await runShell("which echo cat", cwd: sandbox.path)
        XCTAssertEqual(found.code, ShellExitCode.ok, found.output)
        XCTAssertEqual(found.output, "echo\ncat\n")

        let missing = try await runShell("which ocm-no-such-command", cwd: sandbox.path)
        XCTAssertEqual(missing.code, ShellExitCode.general, missing.output)
        XCTAssertEqual(missing.output, "")
    }

    // MARK: job state

    func testCdIsPerJob() async throws {
        let sub = try sandbox.directory(named: "sub")
        let first = try await runShell("cd sub", cwd: sandbox.path)
        XCTAssertEqual(first.code, ShellExitCode.ok, first.output)
        XCTAssertEqual(first.cwd, sub.path)

        let second = try await runShell("pwd", cwd: sandbox.path)
        XCTAssertEqual(second.code, ShellExitCode.ok, second.output)
        XCTAssertEqual(second.output, sandbox.path + "\n")
    }

    /// Live bytes go to `onOutput` once, whether a builtin or an external command printed them.
    func testOutputIsDeliveredExactlyOnce() async throws {
        try sandbox.write("once\n", named: "once.txt")

        let fromBuiltin = ChunkBuffer()
        let echo = try await runShell("echo once", cwd: sandbox.path, onOutput: { fromBuiltin.append($0) })
        XCTAssertEqual(echo.output, "once\n")
        XCTAssertEqual(fromBuiltin.joined, "once\n")

        let fromExternal = ChunkBuffer()
        let cat = try await runShell("cat once.txt", cwd: sandbox.path, onOutput: { fromExternal.append($0) })
        XCTAssertEqual(cat.output, "once\n")
        XCTAssertEqual(fromExternal.joined, "once\n", "every byte must reach onOutput exactly once")
    }

    func testSyntaxErrorRunsNothing() async throws {
        let result = try await runShell("touch marker; echo \"unterminated", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.usage, result.output)
        // BashCore reports the error in bash's words.
        XCTAssertTrue(result.output.contains("unexpected EOF while looking for matching"), result.output)
        XCTAssertFalse(sandbox.exists("marker"), "nothing may run when the script does not parse")
    }

    func testUTF8RoundTrips() async throws {
        let result = try await runShell("echo \"Привет 🌍\"", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "Привет 🌍\n")
    }

    // MARK: runner rules

    func testSynchronousRunRefusesTheMainThread() async throws {
        let output = await MainActor.run { ShellRunner.shared.run("echo hi") }
        XCTAssertEqual(output.code, ShellExitCode.usage, output.output)
        XCTAssertTrue(output.output.contains("main thread"), output.output)
    }

    func testSynchronousRunWorksOffTheMainThread() async throws {
        let cwd = sandbox.path
        let (code, output) = try await withinSync(60, "synchronous run") {
            ShellRunner.shared.run("echo sync", cwd: cwd, timeout: 30)
        }
        XCTAssertEqual(code, ShellExitCode.ok, output)
        XCTAssertEqual(output, "sync\n")
    }

    /// python and git are processes of the spawner now: the shell's pipes and redirections
    /// apply around them like around any other external command.
    func testShimsTakePipesAndRedirects() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let piped = try await runShell("python3 -c \"print(1)\" | wc -l", cwd: sandbox.path)
        XCTAssertEqual(piped.code, ShellExitCode.ok, piped.output)
        XCTAssertEqual(piped.output.trimmingCharacters(in: .whitespacesAndNewlines), "1", piped.output)

        let redirected = try await runShell("python3 -c \"print(1)\" 2>/dev/null", cwd: sandbox.path)
        XCTAssertEqual(redirected.code, ShellExitCode.ok, redirected.output)
        XCTAssertEqual(redirected.output, "1\n", redirected.output)
    }

    // MARK: shell scripts

    /// `sh -c "…"`: the script runs on this shell; ios_system's `dash` is not embedded.
    func testShellRunsAnInlineScript() async throws {
        let result = try await runShell("sh -c \"echo hi && echo there\"", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "hi\nthere\n")
    }

    func testShellScriptIsASubshell() async throws {
        _ = try sandbox.directory(named: "sub")
        // The directory the script enters stays behind with it...
        let result = try await runShell("bash -c 'cd sub'; pwd", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertTrue(result.output.contains(sandbox.path), result.output)
        XCTAssertFalse(result.output.contains("sub"), result.output)
        // ...while its exit status is the `$?` of what comes after.
        let status = try await runShell("sh -c 'exit 3'; echo $?", cwd: sandbox.path)
        XCTAssertEqual(status.output, "3\n", status.output)
    }

    func testShellRunsAScriptFile() async throws {
        try sandbox.write("echo from-file\n", named: "s.sh")
        let result = try await runShell("sh s.sh", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "from-file\n")

        // Relative to the job's directory.
        _ = try sandbox.directory(named: "scripts")
        try sandbox.write("echo nested\n", named: "scripts/n.sh")
        let nested = try await runShell("bash scripts/n.sh", cwd: sandbox.path)
        XCTAssertEqual(nested.code, ShellExitCode.ok, nested.output)
        XCTAssertEqual(nested.output, "nested\n", nested.output)

        let missing = try await runShell("bash nope.sh", cwd: sandbox.path)
        XCTAssertEqual(missing.code, ShellExitCode.notFound, missing.output)
        XCTAssertTrue(missing.output.contains("No such file"), missing.output)
    }

    func testShellRefusesWhatItCannotRun() async throws {
        let interactive = try await runShell("sh", cwd: sandbox.path)
        XCTAssertEqual(interactive.code, ShellExitCode.usage, interactive.output)
        XCTAssertTrue(interactive.output.contains("interactive shell is not supported"), interactive.output)

        let empty = try await runShell("bash -c", cwd: sandbox.path)
        XCTAssertEqual(empty.code, ShellExitCode.usage, empty.output)

        // A script on stdin runs on the app's own interpreter now, as bash does; `hi` is not
        // a command.
        let piped = try await runShell("echo hi | sh", cwd: sandbox.path)
        XCTAssertEqual(piped.code, ShellExitCode.notFound, piped.output)
        XCTAssertTrue(piped.output.contains("command not found"), piped.output)
    }

    func testCommandsTheTestsRelyOnAreAvailable() async throws {
        let available = try await withinSync(60, "command list") {
            prepareShell()
            return OCMShellAvailableCommands()
        }
        for name in ["cat", "ls", "wc", "tail", "touch", "head", "grep", "curl", "nc", "dig", "host", "ping"] {
            XCTAssertTrue(available.contains(name),
                          "not available on this device: \(name)\navailable: \(available.joined(separator: " "))")
        }
        XCTAssertEqual(OCMShellHasCommand("ocm-no-such-command"), .missing)
    }

    /// `curl` is a command framework of the same ios_system release; its TLS stack is the
    /// OpenSSL this app embeds, with the roots the bundle carries.
    func testCurlReportsItsVersion() async throws {
        let result = try await runShell("curl --version", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertTrue(result.output.contains("curl 8."), result.output)
        XCTAssertTrue(result.output.contains("OpenSSL"), result.output)
    }

    func testCurlFetchesHTTPS() async throws {
        try NetworkGate.require()
        let result = try await runShell("curl -sS -o /dev/null -w '%{http_code}' https://opencode.ai/", cwd: sandbox.path, timeout: 40, bound: 60)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertTrue(result.output.hasPrefix("200") || result.output.hasPrefix("3"), result.output)
    }

    func testLastStatusReflectsEveryCommandKind() async throws {
        let missing = try await runShell("cat /nonexistent; echo $?", cwd: sandbox.path)
        XCTAssertTrue(missing.output.hasSuffix("\n1\n") || missing.output == "1\n", missing.output)

        let falseCmd = try await runShell("false; echo $?", cwd: sandbox.path)
        XCTAssertEqual(falseCmd.output, "1\n", falseCmd.output)

        let curlFail = try await runShell("curl -sS http://127.0.0.1:9/; echo $?", cwd: sandbox.path)
        XCTAssertTrue(curlFail.output.hasSuffix("\n7\n") || curlFail.output == "7\n", curlFail.output)

        let ncClosed = try await runShell("nc -z -G 2 127.0.0.1 9; echo $?", cwd: sandbox.path)
        XCTAssertTrue(ncClosed.output.hasSuffix("\n1\n") || ncClosed.output == "1\n", ncClosed.output)

        let ncIdleFlag = try await runShell("nc -z -w 1 127.0.0.1 9; echo $?", cwd: sandbox.path)
        XCTAssertTrue(ncIdleFlag.output.hasSuffix("\n1\n") || ncIdleFlag.output == "1\n", ncIdleFlag.output)

        try await PythonRuntime.warmUp(in: sandbox.url)
        let pyExit = try await runShell("python3 -c \"import sys; sys.exit(3)\"; echo $?", cwd: sandbox.path)
        XCTAssertEqual(pyExit.output, "3\n", pyExit.output)
    }

    /// `pip` is `python3 -m pip` under its own name.
    func testPipCommandRunsThePipModule() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let result = try await runShell("pip --version", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertTrue(result.output.contains("pip 26."), result.output)
    }

    func testBundledWasiUtilitiesAreAvailableAndRun() async throws {
        let which = try await runShell("which sha256sum cut xz", cwd: sandbox.path)
        XCTAssertEqual(which.code, ShellExitCode.ok, which.output)

        try sandbox.write("alpha:beta:gamma\n", named: "cols.txt")
        let cut = try await runShell("cut -d: -f2 cols.txt", cwd: sandbox.path)
        XCTAssertEqual(cut.code, ShellExitCode.ok, cut.output)
        XCTAssertEqual(cut.output, "beta\n", cut.output)

        let sha = try await runShell("sha256sum cols.txt", cwd: sandbox.path)
        XCTAssertEqual(sha.code, ShellExitCode.ok, sha.output)
        XCTAssertTrue(sha.output.contains("cols.txt"), sha.output)
    }
}
