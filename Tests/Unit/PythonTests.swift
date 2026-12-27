import Foundation
import XCTest
@testable import OpenCodeMobile

/// The embedded CPython on its interpreter thread. Pure Python only: the binary
/// extension modules ship as device arm64 slices, so they cannot load here.
final class PythonTests: XCTestCase {
    private var sandbox: TestSandbox!

    override func setUpWithError() throws {
        try super.setUpWithError()
        sandbox = try TestSandbox()
    }

    override func tearDownWithError() throws {
        sandbox?.remove()
        sandbox = nil
        try super.tearDownWithError()
    }

    func testPrintComputes() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let out = try await runPython("python3 -c \"print(6*7)\"", cwd: sandbox.url)
        XCTAssertEqual(out.code, ShellExitCode.ok, out.text)
        XCTAssertEqual(out.text, "42\n")
    }

    func testSystemExitSetsTheStatus() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let three = try await runPython("python3 -c \"import sys; sys.exit(3)\"", cwd: sandbox.url)
        XCTAssertEqual(three.code, 3, three.text)
        XCTAssertEqual(three.text, "")

        let zero = try await runPython("python3 -c \"import sys; sys.exit()\"", cwd: sandbox.url)
        XCTAssertEqual(zero.code, ShellExitCode.ok, zero.text)
        XCTAssertEqual(zero.text, "")

        let message = try await runPython("python3 -c \"import sys; sys.exit('bye')\"", cwd: sandbox.url)
        XCTAssertEqual(message.code, ShellExitCode.general, message.text)
        XCTAssertEqual(message.text, "bye\n")
    }

    func testVersionIsPrinted() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let out = try await runPython("python3 -V", cwd: sandbox.url)
        XCTAssertEqual(out.code, ShellExitCode.ok, out.text)
        XCTAssertTrue(out.text.hasPrefix("Python 3.13"), out.text)
    }

    /// The shim prints the traceback itself; the interpreter must not print it a second time.
    func testTracebackIsPrintedOnce() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let out = try await runPython("python3 -c \"1/0\"", cwd: sandbox.url)
        XCTAssertEqual(out.code, ShellExitCode.general, out.text)
        XCTAssertTrue(out.text.contains("Traceback (most recent call last)"), out.text)
        XCTAssertEqual(out.text.components(separatedBy: "ZeroDivisionError").count - 1, 1, out.text)
        XCTAssertTrue(out.text.contains("division by zero"), out.text)
    }

    /// Every run gets a fresh `__main__` and the `sys.path` it started with.
    func testRunsDoNotShareState() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let first = try await runPython(
            "python3 -c \"ocm_probe = 42; import sys; sys.path.append('/ocm-probe')\"", cwd: sandbox.url)
        XCTAssertEqual(first.code, ShellExitCode.ok, first.text)

        let second = try await runPython(
            "python3 -c \"import sys; print('ocm_probe' in dir(), '/ocm-probe' in sys.path)\"", cwd: sandbox.url)
        XCTAssertEqual(second.code, ShellExitCode.ok, second.text)
        XCTAssertEqual(second.text, "False False\n")
    }

    /// A script finds the files and the modules that sit next to it, from the job's directory.
    func testScriptRunsFromTheJobDirectory() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let dir = try sandbox.directory(named: "pydir")
        try Data("VALUE = 7\n".utf8).write(to: dir.appendingPathComponent("helper.py"))
        try Data("hello\n".utf8).write(to: dir.appendingPathComponent("hello.txt"))
        let script = "import helper\nwith open('hello.txt') as f:\n    print(f.read().strip(), helper.VALUE)\n"
        try Data(script.utf8).write(to: dir.appendingPathComponent("script.py"))

        let out = try await runPython("python3 script.py", cwd: dir)
        XCTAssertEqual(out.code, ShellExitCode.ok, out.text)
        XCTAssertEqual(out.text, "hello 7\n")
    }

    func testCancelStopsAnEndlessLoop() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let cwd = sandbox.path
        let started = Date()
        do {
            let out = try await withinSync(15, "python3 cancel") {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.5) { OCMPythonCancel() }
                let text = OCMPythonRun("python3 -c \"while True: pass\"", cwd)
                return CommandOutput(text: text, code: OCMPythonLastExit())
            }
            XCTAssertLessThan(Date().timeIntervalSince(started), 10, "a cancelled script must stop promptly")
            XCTAssertEqual(out.code, ShellExitCode.killed, out.text)
        } catch {
            RuntimeHealth.recordPythonError(error)
            throw error
        }
    }

    /// `ssl` is a binary module that only exists as a device slice: the import must
    /// fail as an ImportError does, and the interpreter must survive it.
    func testMissingBinaryModuleFailsCleanly() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let out = try await runPython("python3 -c \"import ssl\"", cwd: sandbox.url)
        if out.code == ShellExitCode.ok {
            // The simulator slice ships the binary modules after all: the import is the
            // success to assert, and there is nothing else to check.
            return
        }
        XCTAssertTrue(out.text.contains("ssl"), out.text)
        XCTAssertTrue(out.text.contains("ModuleNotFoundError") || out.text.contains("ImportError"),
                      "an unimportable module must raise ImportError, not crash: \(out.text)")

        let alive = try await runPython("python3 -c \"print('alive')\"", cwd: sandbox.url)
        XCTAssertEqual(alive.code, ShellExitCode.ok, alive.text)
        XCTAssertEqual(alive.text, "alive\n")
    }

    /// pip ships inside the bundle. It needs no network to say what it is, but it imports
    /// the select module, and the binary modules do not load in every test host.
    func testPipReportsItsVersion() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let probe = try await runPython("python3 -c \"import select\"", cwd: sandbox.url)
        try XCTSkipIf(probe.code != ShellExitCode.ok, "the binary modules do not load here, and pip needs select: \(probe.text)")
        let out = try await runPython("python3 -m pip --version", cwd: sandbox.url)
        XCTAssertEqual(out.code, ShellExitCode.ok, out.text)
        XCTAssertTrue(out.text.contains("pip 26."), out.text)
    }

    /// A pure-Python package installs into the user site and is importable at once. pip
    /// needs the ssl module for the network; where the binary modules do not load (the
    /// simulator test host), there is nothing to test here.
    func testPipInstallsAPurePythonPackage() async throws {
        try NetworkGate.require()
        try await PythonRuntime.warmUp(in: sandbox.url)
        let tls = try await runPython("python3 -c \"import ssl\"", cwd: sandbox.url)
        try XCTSkipIf(tls.code != ShellExitCode.ok, "the ssl module does not load here: \(tls.text)")
        let install = try await runPython("python3 -m pip install --quiet six", cwd: sandbox.url, bound: 180)
        XCTAssertEqual(install.code, ShellExitCode.ok, install.text)
        let used = try await runPython("python3 -c \"import six; print(six.__version__)\"", cwd: sandbox.url)
        XCTAssertEqual(used.code, ShellExitCode.ok, used.text)
        XCTAssertFalse(used.text.isEmpty, used.text)
    }

    func testCommandDetection() async throws {
        XCTAssertTrue(OCMPythonIsCommand("python3 -c 'x'"))
        XCTAssertTrue(OCMPythonIsCommand("python script.py"))
        XCTAssertFalse(OCMPythonIsCommand("git status"))
        XCTAssertFalse(OCMPythonIsCommand("pythonic"))

        let available = try await probePython("OCMPythonAvailable") { OCMPythonAvailable() }
        XCTAssertTrue(available)
    }
}
