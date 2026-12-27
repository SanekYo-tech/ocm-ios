import Foundation
import XCTest
@testable import OpenCodeMobile

/// The embedded all-static CPython on its interpreter thread. Binary stdlib
/// modules are compiled directly into Python.framework.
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

    /// All-static CPython compiles the standard library's binary modules into
    /// Python.framework, so they import directly on both device and simulator.
    func testBinaryModulesLoad() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let probe = try await runPython(
            "python3 -c \"import sys, ssl, sqlite3, zlib, hashlib, ctypes, decimal, lzma, bz2; assert '_ssl' in sys.builtin_module_names; print(len(sys.builtin_module_names))\"",
            cwd: sandbox.url
        )
        XCTAssertEqual(probe.code, ShellExitCode.ok, probe.text)
        let count = Int(probe.text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        XCTAssertGreaterThan(count, 60, "expected static builtin_module_names, got \(probe.text)")
    }

    /// pip ships inside the bundle. It needs no network to say what it is.
    func testPipReportsItsVersion() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let out = try await runPython("python3 -m pip --version", cwd: sandbox.url)
        XCTAssertEqual(out.code, ShellExitCode.ok, out.text)
        XCTAssertTrue(out.text.contains("pip 26."), out.text)
    }

    /// A pure-Python package installs into the user site and is importable at once.
    func testPipInstallsAPurePythonPackage() async throws {
        try NetworkGate.require()
        try await PythonRuntime.warmUp(in: sandbox.url)
        let install = try await runPython("python3 -m pip install --quiet six", cwd: sandbox.url, bound: 180)
        XCTAssertEqual(install.code, ShellExitCode.ok, install.text)
        let used = try await runPython("python3 -c \"import six; print(six.__version__)\"", cwd: sandbox.url)
        XCTAssertEqual(used.code, ShellExitCode.ok, used.text)
        XCTAssertFalse(used.text.isEmpty, used.text)
    }

    /// pip 26's command-line install leaves an import guard behind for the rest of the process:
    /// in build 152 the next `pip --version` died with "Blocked import of 'pip.__main__'", and so
    /// did the first import of the next script. The interpreter outlives the task, so the shim
    /// disarms the guard after every run. Needs no network: the package is a wheel made on the spot.
    func testPipInstallLeavesTheInterpreterUsable() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let dir = try sandbox.directory(named: "wheels")
        try sandbox.write(
            "import zipfile\n"
            + "with zipfile.ZipFile('demo_pkg-1.0-py3-none-any.whl', 'w') as z:\n"
            + "    z.writestr('demo_pkg/__init__.py', 'VALUE = 7\\n')\n"
            + "    z.writestr('demo_pkg-1.0.dist-info/METADATA',\n"
            + "               'Metadata-Version: 2.1\\nName: demo-pkg\\nVersion: 1.0\\n')\n"
            + "    z.writestr('demo_pkg-1.0.dist-info/WHEEL',\n"
            + "               'Wheel-Version: 1.0\\nGenerator: ocm-test\\nRoot-Is-Purelib: true\\nTag: py3-none-any\\n')\n"
            + "    z.writestr('demo_pkg-1.0.dist-info/RECORD', '')\n",
            named: "wheels/make_wheel.py")
        let made = try await runPython("python3 make_wheel.py", cwd: dir)
        XCTAssertEqual(made.code, ShellExitCode.ok, made.text)

        let install = try await runPython("python3 -m pip install --no-index --no-deps --find-links . demo-pkg",
                                          cwd: dir, bound: 120)
        XCTAssertEqual(install.code, ShellExitCode.ok, install.text)

        let used = try await runPython("python3 -c \"import demo_pkg; print(demo_pkg.VALUE)\"", cwd: sandbox.url)
        XCTAssertEqual(used.code, ShellExitCode.ok, used.text)
        XCTAssertEqual(used.text, "7\n")

        let again = try await runPython("python3 -m pip --version", cwd: sandbox.url)
        XCTAssertEqual(again.code, ShellExitCode.ok, again.text)
        XCTAssertTrue(again.text.contains("pip 26."), again.text)

        let later = try await runPython("python3 -c \"import json, hashlib, sqlite3; print('imports ok')\"",
                                        cwd: sandbox.url)
        XCTAssertEqual(later.code, ShellExitCode.ok, later.text)
        XCTAssertEqual(later.text, "imports ok\n")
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
