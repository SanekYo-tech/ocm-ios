import Foundation
import XCTest
@testable import OpenCodeMobile

/// Command substitution and arithmetic (plan.md §2.1), and what git and python may be
/// combined with (§2.2): a pipe, `>` / `>>`, `2>&1`.
final class ShellSubstitutionTests: XCTestCase {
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

    /// A repository with one commit of `a.txt`, made through the shim as `GitTests` does.
    private func makeRepo() async throws {
        let initialized = try await runGit("git init", cwd: sandbox.url)
        XCTAssertEqual(initialized.code, ShellExitCode.ok, initialized.text)
        try sandbox.write("one\n", named: "a.txt")
        let add = try await runGit("git add a.txt", cwd: sandbox.url)
        XCTAssertEqual(add.code, ShellExitCode.ok, add.text)
        let commit = try await runGit("git commit -m init", cwd: sandbox.url)
        XCTAssertEqual(commit.code, ShellExitCode.ok, commit.text)
    }

    // MARK: command substitution

    func testCommandSubstitutionHandsItsOutputOver() async throws {
        let result = try await runShell("echo $(echo hi)", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "hi\n")

        let backquotes = try await runShell("echo `echo x`", cwd: sandbox.path)
        XCTAssertEqual(backquotes.code, ShellExitCode.ok, backquotes.output)
        XCTAssertEqual(backquotes.output, "x\n")
    }

    func testResultIsSplitIntoWordsOutsideQuotes() async throws {
        // `echo` joins its words with single spaces: three became one, so it was given two words.
        let result = try await runShell("echo $(echo \"a   b\")", cwd: sandbox.path)
        XCTAssertEqual(result.output, "a b\n", result.output)
        // BSD wc pads its count; the shell hands its output through unchanged.
        let counted = try await runShell("echo $(echo \"a   b\") | wc -w", cwd: sandbox.path)
        XCTAssertEqual(counted.output.trimmingCharacters(in: .whitespacesAndNewlines), "2", counted.output)
    }

    func testResultInsideDoubleQuotesIsOneArgument() async throws {
        // The newlines survive inside the one argument: `wc -l` sees two lines of output.
        let result = try await runShell("echo \"$(echo a; echo b)\" | wc -l", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "2", result.output)
        // So do the spaces.
        let kept = try await runShell("echo \"$(echo \"a   b\")\"", cwd: sandbox.path)
        XCTAssertEqual(kept.output, "a   b\n", kept.output)
    }

    func testNestedSubstitution() async throws {
        let result = try await runShell("echo $(echo $(echo deep))", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "deep\n")
    }

    func testSubstitutionOfAnExternalCommandAndOfTheCommandName() async throws {
        try sandbox.write("one\ntwo\n", named: "lines.txt")
        // The substitution's unquoted result is split on whitespace: wc's padding is gone.
        let result = try await runShell("echo $(wc -l < lines.txt)", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "2\n", result.output)

        // The command name may come from a substitution too, builtin or not.
        let builtin = try await runShell("$(echo echo) hi", cwd: sandbox.path)
        XCTAssertEqual(builtin.output, "hi\n", builtin.output)
        let external = try await runShell("$(echo wc) -l < lines.txt", cwd: sandbox.path)
        XCTAssertEqual(external.code, ShellExitCode.ok, external.output)
        XCTAssertEqual(external.output.trimmingCharacters(in: .whitespacesAndNewlines), "2", external.output)
    }

    func testSubstitutionRunsInASubshell() async throws {
        _ = try sandbox.directory(named: "sub")
        let result = try await runShell("echo $(cd sub; pwd); pwd", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "\(sandbox.path)/sub\n\(sandbox.path)\n", result.output)
        XCTAssertEqual(result.cwd, sandbox.path)
    }

    func testAssignmentTakesTheWholeOutput() async throws {
        let result = try await runShell("x=$(echo \"a   b\"); echo \"[$x]\"", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "[a   b]\n", result.output)
        // Outside an assignment the same output is two words, joined by `echo` with one space.
        let words = try await runShell("echo [$(echo \"a   b\")]", cwd: sandbox.path)
        XCTAssertEqual(words.output, "[a b]\n", words.output)
    }

    func testErrorsOfTheNestedCommandAreNotCaptured() async throws {
        // The complaint reaches the terminal and is all that is printed: `echo` is given
        // nothing, and an `echo` without words prints no empty line in this shell.
        let result = try await runShell("echo $(cat /nonexistent)", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertTrue(result.output.contains("nonexistent"), result.output)
        XCTAssertTrue(result.output.lowercased().contains("no such file"), result.output)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n").count, 1, result.output)
        // What a builtin complains about is not captured either.
        let directory = try await runShell("echo $(cd nonexistent-dir)", cwd: sandbox.path)
        XCTAssertEqual(directory.code, ShellExitCode.ok, directory.output)
        XCTAssertTrue(directory.output.contains("no such directory"), directory.output)
        XCTAssertEqual(directory.output.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n").count, 1, directory.output)
        // From two substitutions down it travels up the captures the same way: never data.
        let deeper = try await runShell("echo $(echo $(cat /nonexistent))", cwd: sandbox.path)
        XCTAssertEqual(deeper.code, ShellExitCode.ok, deeper.output)
        XCTAssertEqual(deeper.output.components(separatedBy: "nonexistent").count, 2, deeper.output)
        XCTAssertEqual(deeper.output.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n").count, 1, deeper.output)
    }

    func testStatusesAroundASubstitution() async throws {
        // A command left empty ends with the substitution's status; `$?` is read inside it.
        let empty = try await runShell("$(false); echo $?", cwd: sandbox.path)
        XCTAssertEqual(empty.output, "1\n", empty.output)
        let inside = try await runShell("echo $(sh -c 'exit 3'; echo $?)", cwd: sandbox.path)
        XCTAssertEqual(inside.output, "3\n", inside.output)
        // Otherwise `$?` is the command's own status.
        let own = try await runShell("echo $(false); echo $?", cwd: sandbox.path)
        XCTAssertEqual(own.output, "0\n", own.output)
    }

    func testSubstitutionsNestAtMostSixteenDeep() async throws {
        var nested = "x"
        for _ in 0..<6 { nested = "$(echo \(nested))" }
        let shallow = try await runShell("echo \(nested)", cwd: sandbox.path)
        XCTAssertEqual(shallow.code, ShellExitCode.ok, shallow.output)
        XCTAssertEqual(shallow.output, "x\n", shallow.output)

        nested = "x"
        for _ in 0..<20 { nested = "$(echo \(nested))" }
        let deep = try await runShell("echo \(nested)", cwd: sandbox.path)
        // Said once, by the innermost substitution; the `echo`s around it print nothing.
        XCTAssertTrue(deep.output.contains("nested more than 16 levels"), deep.output)
        XCTAssertEqual(deep.output.components(separatedBy: "nested more than").count, 2, deep.output)
        XCTAssertTrue(deep.output.hasSuffix("levels deep\n"), deep.output)
    }

    func testHeredocOnALineWithASubstitution() async throws {
        // The heredoc body was read before the line was expanded; it still reaches `cat`.
        let result = try await runShell("cat <<EOF | wc -$(echo l)\none\ntwo\nEOF", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "2", result.output)
    }

    // MARK: arithmetic

    func testArithmetic() async throws {
        let result = try await runShell("echo $((2+3*4))", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "14\n", result.output)
        let bases = try await runShell("echo $((0x10)) $((010)) $((2#101))", cwd: sandbox.path)
        XCTAssertEqual(bases.output, "16 8 5\n", bases.output)
        let operators = try await runShell("echo $((7 / -2)) $((-7 % 2)) $((1 < 2 && 2 < 1)) $((1 << 40))", cwd: sandbox.path)
        XCTAssertEqual(operators.output, "-3 -1 0 1099511627776\n", operators.output)
        // One word, whatever is inside.
        let adjacent = try await runShell("echo pre$((1 + 2))post", cwd: sandbox.path)
        XCTAssertEqual(adjacent.output, "pre3post\n", adjacent.output)
    }

    func testArithmeticReadsVariablesAndStatus() async throws {
        let result = try await runShell("x=5; echo $((x*2))", cwd: sandbox.path)
        XCTAssertEqual(result.output, "10\n", result.output)
        let both = try await runShell("x=3; y=$x; echo $(($x + $y)) $((${x} * 2))", cwd: sandbox.path)
        XCTAssertEqual(both.output, "6 6\n", both.output)
        let status = try await runShell("false; echo $(($? + 10))", cwd: sandbox.path)
        XCTAssertEqual(status.output, "11\n", status.output)
        // The command's own `NAME=value` words are in effect.
        let prefixed = try await runShell("FOO=7 echo $((FOO + 1))", cwd: sandbox.path)
        XCTAssertEqual(prefixed.output, "8\n", prefixed.output)
        // An unset variable is 0.
        let unset = try await runShell("echo $((UNSET_VARIABLE + 2))", cwd: sandbox.path)
        XCTAssertEqual(unset.output, "2\n", unset.output)
    }

    func testArithmeticErrorsAreReportedAndDoNotStopTheScript() async throws {
        let division = try await runShell("echo $((1/0)); echo $?", cwd: sandbox.path)
        XCTAssertEqual(division.code, ShellExitCode.ok, division.output)
        XCTAssertTrue(division.output.contains("division by 0"), division.output)
        XCTAssertTrue(division.output.hasSuffix("\n1\n"), division.output)

        let syntax = try await runShell("echo $((1 +)); echo $?", cwd: sandbox.path)
        XCTAssertTrue(syntax.output.contains("syntax error"), syntax.output)
        XCTAssertTrue(syntax.output.hasSuffix("\n1\n"), syntax.output)

        let base = try await runShell("echo $((12abc)); echo $?", cwd: sandbox.path)
        XCTAssertTrue(base.output.contains("value too great for base"), base.output)
        XCTAssertTrue(base.output.hasSuffix("\n1\n"), base.output)
    }

    // MARK: git with a pipe

    func testGitOutputFlowsIntoAPipe() async throws {
        try await makeRepo()
        // One commit is one line in the short format; the long one has several.
        let result = try await runShell("git log --oneline | wc -l", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "1", result.output)
        let long = try await runShell("git log | wc -l", cwd: sandbox.path)
        XCTAssertEqual(long.code, ShellExitCode.ok, long.output)
        XCTAssertGreaterThan(Int(long.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0, 0, long.output)

        let head = try await runShell("git log --oneline | head -1", cwd: sandbox.path)
        XCTAssertEqual(head.code, ShellExitCode.ok, head.output)
        XCTAssertTrue(head.output.hasSuffix(" init\n"), head.output)

        // The status of the pipeline is the reader's.
        let missing = try await runShell("git log | grep nothing-matches-this", cwd: sandbox.path)
        XCTAssertEqual(missing.code, ShellExitCode.general, missing.output)
        XCTAssertEqual(missing.output, "", missing.output)
    }

    func testGitErrorOutputJoinsThePipeWithTwoGreaterThanOne() async throws {
        try await makeRepo()
        // `2>&1` is accepted and changes nothing: a shim's text holds both streams already.
        let result = try await runShell("git log --oneline 2>&1 | wc -l", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "1", result.output)
    }

    func testTheReaderOfAPipeMayUseSubstitutions() async throws {
        try await makeRepo()
        let result = try await runShell("git log --oneline | head -$(echo 1) | wc -l", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "1", result.output)
    }

    // MARK: python with a pipe and redirects

    func testPythonOutputFlowsIntoAPipe() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let result = try await runShell("python3 -c \"print(1)\" | head -1", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "1\n", result.output)
        let counted = try await runShell("python3 -c \"print('a'); print('b')\" | wc -l", cwd: sandbox.path)
        XCTAssertEqual(counted.output.trimmingCharacters(in: .whitespacesAndNewlines), "2", counted.output)
        // `pip` is `python3 -m pip` under its own name.
        let pip = try await runShell("pip --version | head -c 3", cwd: sandbox.path)
        XCTAssertEqual(pip.code, ShellExitCode.ok, pip.output)
        XCTAssertEqual(pip.output, "pip", pip.output)
    }

    func testPythonOutputGoesIntoAFile() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let result = try await runShell("python3 -c \"print(1)\" > out.txt; cat out.txt", cwd: sandbox.path)
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(result.output, "1\n", result.output)
        XCTAssertEqual(try sandbox.contents(of: "out.txt"), "1\n")

        // `>>` appends, `>` truncates.
        let appended = try await runShell("python3 -c \"print(2)\" >> out.txt", cwd: sandbox.path)
        XCTAssertEqual(appended.code, ShellExitCode.ok, appended.output)
        XCTAssertEqual(appended.output, "", appended.output)
        XCTAssertEqual(try sandbox.contents(of: "out.txt"), "1\n2\n")
        _ = try await runShell("python3 -c \"print(3)\" > out.txt", cwd: sandbox.path)
        XCTAssertEqual(try sandbox.contents(of: "out.txt"), "3\n")
    }

    func testRedirectKeepsTheStatusAndReportsWhatCannotBeWritten() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let status = try await runShell("python3 -c \"import sys; sys.exit(3)\" > out.txt; echo $?", cwd: sandbox.path)
        XCTAssertEqual(status.output, "3\n", status.output)

        let missing = try await runShell("python3 -c \"print(1)\" > nodir/out.txt; echo $?", cwd: sandbox.path)
        XCTAssertTrue(missing.output.contains("No such file or directory"), missing.output)
        XCTAssertTrue(missing.output.hasSuffix("\n1\n"), missing.output)
        XCTAssertFalse(sandbox.exists("nodir/out.txt"))

        _ = try sandbox.directory(named: "sub")
        let directory = try await runShell("python3 -c \"print(1)\" > sub", cwd: sandbox.path)
        XCTAssertEqual(directory.code, ShellExitCode.general, directory.output)
        XCTAssertTrue(directory.output.contains("Is a directory"), directory.output)

        // Quoted names are fine, and the file is found relative to the job's directory.
        let quoted = try await runShell("python3 -c \"print(7)\" > \"my file.txt\"", cwd: sandbox.path)
        XCTAssertEqual(quoted.code, ShellExitCode.ok, quoted.output)
        XCTAssertEqual(try sandbox.contents(of: "my file.txt"), "7\n")
    }

    // MARK: what the shims still refuse

    func testFormsTheShimsRefuse() async throws {
        let input = try await runShell("git log < f.txt", cwd: sandbox.path)
        XCTAssertEqual(input.code, ShellExitCode.usage, input.output)
        XCTAssertTrue(input.output.contains("not supported for git"), input.output)

        let devNull = try await runShell("python3 -c \"print(1)\" 2>/dev/null", cwd: sandbox.path)
        XCTAssertEqual(devNull.code, ShellExitCode.usage, devNull.output)
        XCTAssertTrue(devNull.output.contains("not supported for python"), devNull.output)

        let standardError = try await runShell("python3 -c \"print(1)\" 2> err.txt", cwd: sandbox.path)
        XCTAssertEqual(standardError.code, ShellExitCode.usage, standardError.output)

        let both = try await runShell("git log |& grep x", cwd: sandbox.path)
        XCTAssertEqual(both.code, ShellExitCode.usage, both.output)

        let duplicated = try await runShell("git log >&2", cwd: sandbox.path)
        XCTAssertEqual(duplicated.code, ShellExitCode.usage, duplicated.output)
    }

    /// A builtin of this shell cannot read a pipe: the external command runs in its place.
    func testPipeIntoTheShellsCutRunsTheExternalCut() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        let out = try await runShell("python3 -c \"print('alpha:beta'); print('gamma:delta')\" | cut -d: -f2",
                                     cwd: sandbox.path)
        XCTAssertEqual(out.code, ShellExitCode.ok, out.output)
        XCTAssertEqual(out.output, "beta\ndelta\n", out.output)
    }

    /// A pipe into python: the script reads what the stages before it printed from stdin,
    /// whether that stage was an external command, a builtin or a shim.
    func testPipeIntoPythonIsItsStandardInput() async throws {
        try await PythonRuntime.warmUp(in: sandbox.url)
        try sandbox.write("two\nlines\n", named: "notes.txt")
        let external = try await runShell(
            "cat notes.txt | python3 -c \"import sys; print(sys.stdin.read().strip().upper())\"",
            cwd: sandbox.path)
        XCTAssertEqual(external.code, ShellExitCode.ok, external.output)
        XCTAssertEqual(external.output, "TWO\nLINES\n", external.output)

        let builtin = try await runShell(
            "echo hi | python3 -c \"import sys; print(sys.stdin.read().strip() * 2)\"",
            cwd: sandbox.path)
        XCTAssertEqual(builtin.code, ShellExitCode.ok, builtin.output)
        XCTAssertEqual(builtin.output, "hihi\n", builtin.output)

        let shim = try await runShell(
            "python3 -c \"print('ab')\" | python3 -c \"import sys; print(len(sys.stdin.read()))\"",
            cwd: sandbox.path)
        XCTAssertEqual(shim.code, ShellExitCode.ok, shim.output)
        XCTAssertEqual(shim.output, "3\n", shim.output)
    }
}
