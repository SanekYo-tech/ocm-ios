import Foundation
import XCTest
@testable import OpenCodeMobile

/// The BashCore shell as the terminal runs it: bash language features end to end through
/// ShellRunner, `bash -c`/script files on the app's own interpreter, and the spawner
/// routing app commands and ios_system commands with real pipes and redirections.
final class BashRunnerTests: XCTestCase {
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

    // MARK: bash language in a job

    func testCompoundCommandsInTheTerminalShell() async throws {
        let script = "x=3\n"
            + "if [ \"$x\" -eq 3 ]; then echo if-ok; fi\n"
            + "for i in 1 2 3; do echo \"f$i\"; done\n"
            + "n=0\n"
            + "while [ $n -lt 2 ]; do n=$((n+1)); done\n"
            + "echo \"n=$n\"\n"
            + "case \"$x\" in\n"
            + "  3) echo case-ok ;;\n"
            + "  *) echo case-bad ;;\n"
            + "esac\n"
            + "greet() { echo \"hi $1\"; }\n"
            + "greet world\n"
            + "a=(1 2 3)\n"
            + "echo \"${a[1]}\"\n"
            + "name=foo.txt\n"
            + "if [[ $name == f* ]]; then echo glob-ok; fi\n"
            + "i=1\n"
            + "(( i++ ))\n"
            + "echo \"i=$i\"\n"
        let result = try await runShell(script, cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output,
                       "if-ok\nf1\nf2\nf3\nn=2\ncase-ok\nhi world\n2\nglob-ok\ni=2\n", result.output)
    }

    func testArithmeticLoopAndArrays() async throws {
        let result = try await runShell(
            "for ((i = 1; i <= 3; i++)); do echo $((i * 10)); done; a=(x y z); echo ${#a[@]} ${a[2]}",
            cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "10\n20\n30\n3 z\n", result.output)
    }

    // MARK: shells run by the app command spawner

    func testBashDashCRunsBashCore() async throws {
        let result = try await runShell("bash -c 'for i in 1 2 3; do echo $((i*i)); done'", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "1\n4\n9\n")

        let status = try await runShell("bash -c 'exit 3'; echo $?", cwd: sandbox.path)
        XCTAssertEqual(status.output, "3\n", status.output)
        let direct = try await runShell("bash -c 'exit 3'", cwd: sandbox.path)
        XCTAssertEqual(direct.code, 3, direct.output)
    }

    func testBashRunsAScriptFileWithALoopAndAFunction() async throws {
        let script = "#!/bin/bash\n"
            + "square() {\n"
            + "  echo $(( $1 * $1 ))\n"
            + "}\n"
            + "total=0\n"
            + "for n in 1 2 3 4; do\n"
            + "  total=$(( total + $(square $n) ))\n"
            + "  echo \"n=$n\"\n"
            + "done\n"
            + "echo \"total=$total\"\n"
        try sandbox.write(script, named: "tools.sh")
        let result = try await runShell("bash tools.sh", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "n=1\nn=2\nn=3\nn=4\ntotal=30\n", result.output)

        try sandbox.write("#!/bin/bash\necho before\nexit 3\necho after\n", named: "exit3.sh")
        let exiting = try await runShell("sh exit3.sh", cwd: sandbox.path)
        XCTAssertEqual(exiting.code, 3, exiting.output)
        XCTAssertEqual(exiting.output, "before\n", exiting.output)
    }

    // MARK: pipes

    func testPipelineMixingBuiltinsAndExternals() async throws {
        let result = try await runShell("printf 'c\\na\\nb\\n' | cat | sort | wc -l", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "3", result.output)

        let upper = try await runShell("echo hello | tr a-z A-Z | cat", cwd: sandbox.path)
        XCTAssertEqual(upper.code, ShellExitCode.ok, upper.output)
        XCTAssertEqual(upper.output, "HELLO\n", upper.output)
    }

    func testPipelineStatusWithPipefailAndPipeStatus() async throws {
        let statuses = try await runShell("false | true | false; echo \"${PIPESTATUS[@]} $?\"", cwd: sandbox.path)
        XCTAssertEqual(statuses.code, ShellExitCode.ok, statuses.output)
        XCTAssertEqual(statuses.output, "1 0 1 1\n", statuses.output)

        let failing = try await runShell("set -o pipefail; echo hi | cat | false; echo $?", cwd: sandbox.path)
        XCTAssertEqual(failing.code, ShellExitCode.ok, failing.output)
        XCTAssertEqual(failing.output, "1\n", failing.output)

        let ok = try await runShell("set -o pipefail; echo hi | cat | wc -l", cwd: sandbox.path)
        XCTAssertEqual(ok.code, ShellExitCode.ok, ok.output)
        XCTAssertEqual(ok.output.trimmingCharacters(in: .whitespacesAndNewlines), "1", ok.output)
    }

    // MARK: redirections and here-documents

    func testRedirectionsAndHereDocWithSubstitution() async throws {
        let result = try await runShell("echo one > f.txt\necho two >> f.txt\ncat < f.txt", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "one\ntwo\n", result.output)
        XCTAssertEqual(try sandbox.contents(of: "f.txt"), "one\ntwo\n")

        let heredoc = try await runShell("cat <<EOF\n$(echo sub)-$((1+2))\nEOF", cwd: sandbox.path)
        XCTAssertEqual(heredoc.code, ShellExitCode.ok, heredoc.output)
        XCTAssertEqual(heredoc.output, "sub-3\n", heredoc.output)

        let merged = try await runShell("cat missing.txt 2>&1 | wc -l", cwd: sandbox.path)
        XCTAssertEqual(merged.code, ShellExitCode.ok, merged.output)
        XCTAssertEqual(merged.output.trimmingCharacters(in: .whitespacesAndNewlines), "1", merged.output)
    }

    // MARK: statuses, traps, jobs

    func testLastStatusAfterBuiltinsAndExternals() async throws {
        let builtin = try await runShell("true; echo $?; false; echo $?", cwd: sandbox.path)
        XCTAssertEqual(builtin.output, "0\n1\n", builtin.output)

        let external = try await runShell("cat missing-file; echo $?", cwd: sandbox.path)
        XCTAssertTrue(external.output.hasSuffix("\n1\n") || external.output == "1\n", external.output)
    }

    func testBackgroundJobAndWait() async throws {
        let result = try await runShell("sleep 0.1 & wait; echo done", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "done\n", result.output)
    }

    func testExitTrapRunsOnExit() async throws {
        let result = try await runShell("trap 'echo bye' EXIT; echo hi", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "hi\nbye\n", result.output)
    }

    // MARK: functions and builtins

    func testCommandSubstitutionOfAFunction() async throws {
        let result = try await runShell("twice() { echo $(( $1 * 2 )); }; echo \"[$(twice 21)]\"", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "[42]\n", result.output)
    }

    func testDeclareIntegerAndLocal() async throws {
        let script = "declare -i n\n"
            + "n=2+3\n"
            + "f() { local x=inside; echo $x; }\n"
            + "f\n"
            + "echo $n\n"
            + "echo \"${x:-unset}\"\n"
        let result = try await runShell(script, cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "inside\n5\nunset\n", result.output)
    }

    func testTestAndBracketBuiltins() async throws {
        try sandbox.write("data\n", named: "notes.txt")
        let script = "test -f notes.txt && echo file\n"
            + "[ -d . ] && echo dir\n"
            + "[ \"a\" = \"a\" ] && echo eq\n"
            + "test 1 -lt 2 && echo lt\n"
            + "[ ! -f missing ] && echo not\n"
        let result = try await runShell(script, cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "file\ndir\neq\nlt\nnot\n", result.output)
    }

    func testProcessSubstitutionReadsACommand() async throws {
        let result = try await runShell("cat <(echo via-pipe)", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "via-pipe\n", result.output)
    }
}
