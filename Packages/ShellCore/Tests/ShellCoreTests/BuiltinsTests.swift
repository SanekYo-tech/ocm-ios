import XCTest
@testable import ShellCore

final class BuiltinsTests: XCTestCase {
    var sandbox: Sandbox!
    var context: ShellContext!

    override func setUpWithError() throws {
        sandbox = try Sandbox()
        context = sandbox.context
    }

    override func tearDownWithError() throws {
        sandbox.cleanup()
    }

    /// Runs a builtin against the sandbox with its arguments split and expanded.
    private func run(_ name: String, _ arguments: String = "", expandTilde: Bool = false) -> BuiltinResult {
        let argv = context.arguments("\(name) \(arguments)", expandTilde: expandTilde)
        guard let builtin = Builtins.lookup(name: name) else {
            XCTFail("no builtin named \(name)")
            return BuiltinResult(status: ExitStatus.notFound, output: "builtin not found", stdoutOnly: false)
        }
        return builtin.run(argv, context: &context)
    }

    private var cwdRelative: String { PathResolver.relative(context.cwd, root: sandbox.root) }
    private var previousRelative: String? { context.previousCwd.map { PathResolver.relative($0, root: sandbox.root) } }
    private var workspacePath: String { PathResolver.normalize(sandbox.root.path) }

    // MARK: cd

    func testCdWithoutArgumentGoesToWorkspace() {
        context.cwd = sandbox.sub
        let result = run("cd")
        XCTAssertEqual(result, BuiltinResult(status: 0, output: ""))
        XCTAssertEqual(cwdRelative, "")
        XCTAssertEqual(previousRelative, "sub")
    }

    func testCdTilde() {
        context.cwd = sandbox.sub
        XCTAssertEqual(run("cd", "~", expandTilde: true).status, 0)
        XCTAssertEqual(cwdRelative, "")
        context.cwd = sandbox.sub
        XCTAssertEqual(run("cd", "~/sub", expandTilde: true).status, 0)
        XCTAssertEqual(cwdRelative, "sub")
        context.cwd = sandbox.sub
        // An unexpanded `~` is accepted as well.
        XCTAssertEqual(run("cd", "~").status, 0)
        XCTAssertEqual(cwdRelative, "")
        XCTAssertEqual(run("cd", "~/sub").status, 0)
        XCTAssertEqual(cwdRelative, "sub")
    }

    func testCdIntoSubdirectoryAndBack() {
        XCTAssertEqual(run("cd", "sub").status, 0)
        XCTAssertEqual(cwdRelative, "sub")
        XCTAssertEqual(run("cd", "..").status, 0)
        XCTAssertEqual(cwdRelative, "")
        XCTAssertEqual(run("cd", "sub/deep").status, 0)
        XCTAssertEqual(cwdRelative, "sub/deep")
        XCTAssertEqual(run("cd", "../..").status, 0)
        XCTAssertEqual(cwdRelative, "")
    }

    func testCdAboveRootIsOutsideWorkspace() {
        let result = run("cd", "..")
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.output, "cd: outside workspace\n")
        XCTAssertFalse(result.stdoutOnly)
        XCTAssertEqual(cwdRelative, "")
        XCTAssertNil(context.previousCwd)

        context.cwd = sandbox.sub
        let above = run("cd", "../..")
        XCTAssertEqual(above.output, "cd: outside workspace\n")
        XCTAssertEqual(above.status, 1)
        XCTAssertEqual(cwdRelative, "sub")
        XCTAssertNil(context.previousCwd)
    }

    func testCdOutsideWorkspaceIsNeverRemapped() {
        for target in ["/etc", "../Library", "/"] {
            let result = run("cd", target)
            XCTAssertEqual(result.status, 1, target)
            XCTAssertEqual(result.output, "cd: outside workspace\n", target)
            XCTAssertEqual(cwdRelative, "", target)
        }
    }

    func testCdDashSwapsAndPrints() {
        XCTAssertEqual(run("cd", "sub").status, 0)
        let back = run("cd", "-")
        XCTAssertEqual(back.status, 0)
        XCTAssertEqual(back.output, workspacePath + "\n")
        XCTAssertEqual(cwdRelative, "")
        XCTAssertEqual(previousRelative, "sub")

        let again = run("cd", "-")
        XCTAssertEqual(again.output, normalizedPath(sandbox.sub) + "\n")
        XCTAssertEqual(cwdRelative, "sub")
        XCTAssertEqual(previousRelative, "")
    }

    func testCdDashWithoutPreviousDirectory() {
        let result = run("cd", "-")
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.output, "cd: OLDPWD not set\n")
    }

    func testCdTooManyArguments() {
        let result = run("cd", "a b")
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.output, "cd: too many arguments\n")
        XCTAssertFalse(result.stdoutOnly)
    }

    func testCdMissingDirectory() {
        let result = run("cd", "nope")
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.output, "cd: no such directory\n")
        XCTAssertEqual(cwdRelative, "")
        XCTAssertNil(context.previousCwd)
    }

    func testCdDanglingSymlinkIsMissingDirectory() {
        let result = run("cd", "dangling")
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.output, "cd: no such directory\n")
    }

    func testCdFileIsNotADirectory() {
        let result = run("cd", "f.txt")
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.output, "cd: not a directory\n")
    }

    func testCdThroughSymlinkKeepsLogicalPath() {
        XCTAssertEqual(run("cd", "link").status, 0)
        XCTAssertEqual(cwdRelative, "link")
        XCTAssertEqual(run("pwd").output, normalizedPath(sandbox.link) + "\n")
        let physical = PathResolver.normalize(PathResolver.resolvingSymlinks(sandbox.sub, fs: FileManagerFileSystem()).path)
        XCTAssertEqual(run("pwd", "-P").output, physical + "\n")
    }

    func testCdEmptyArgumentIsNoOp() {
        context.cwd = sandbox.sub
        XCTAssertEqual(run("cd", "\"\"").status, 0)
        XCTAssertEqual(cwdRelative, "sub")
    }

    // MARK: pwd

    func testPwd() {
        XCTAssertEqual(run("pwd").output, workspacePath + "\n")
        XCTAssertEqual(run("pwd", "-L").output, workspacePath + "\n")
        context.cwd = sandbox.sub
        XCTAssertEqual(run("pwd").output, normalizedPath(sandbox.sub) + "\n")
    }

    func testPwdRejectsUnknownFlag() {
        let result = run("pwd", "-x")
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.output, "pwd: invalid option -- 'x'\n")
    }

    // MARK: echo

    func testEchoJoinsWithSingleSpaces() {
        XCTAssertEqual(run("echo", "a  b\tc").output, "a b c\n")
        XCTAssertEqual(run("echo").output, "\n")
        XCTAssertEqual(run("echo").status, 0)
    }

    func testEchoNoNewline() {
        XCTAssertEqual(run("echo", "-n hi").output, "hi")
        XCTAssertEqual(run("echo", "-ne hi").output, "hi")
        XCTAssertEqual(run("echo", "-n").output, "")
    }

    func testEchoInterpretsEscapes() {
        XCTAssertEqual(run("echo", "-e 'a\\tb\\n'").output, "a\tb\n\n")
        XCTAssertEqual(run("echo", "-e '\\x41\\u0410'").output, "AА\n")
        XCTAssertEqual(run("echo", "-e 'q\\\\w'").output, "q\\w\n")
        XCTAssertEqual(run("echo", "-e '\\e\\a\\b\\f\\v\\r'").output, "\u{1B}\u{07}\u{08}\u{0C}\u{0B}\r\n")
        XCTAssertEqual(run("echo", "-e '\\0121\\101'").output, "AA\n")
        XCTAssertEqual(run("echo", "-e 'unknown \\q'").output, "unknown \\q\n")
    }

    func testEchoDefaultDoesNotInterpret() {
        XCTAssertEqual(run("echo", "'a\\nb'").output, "a\\nb\n")
        XCTAssertEqual(run("echo", "-E 'a\\tb'").output, "a\\tb\n")
        XCTAssertEqual(run("echo", "-e -E 'a\\tb'").output, "a\\tb\n")
    }

    func testEchoDoubleDashEndsOptions() {
        XCTAssertEqual(run("echo", "-- -n").output, "-n\n")
        XCTAssertEqual(run("echo", "-- -e x").output, "-e x\n")
    }

    func testEchoUnknownFlagsAreWords() {
        XCTAssertEqual(run("echo", "-x").output, "-x\n")
        XCTAssertEqual(run("echo", "-x -n").output, "-x -n\n")
        XCTAssertEqual(run("echo", "-").output, "-\n")
        XCTAssertEqual(run("echo", "a -n").output, "a -n\n")
    }

    func testEchoExpandsVariables() {
        XCTAssertEqual(run("echo", "$HOME").output, workspacePath + "\n")
        XCTAssertEqual(run("echo", "\"\" a").output, " a\n")
    }

    // MARK: uname

    func testUname() {
        XCTAssertEqual(run("uname").output, "Darwin\n")
        XCTAssertEqual(run("uname", "-s").output, "Darwin\n")
        XCTAssertEqual(run("uname", "-m").output, "arm64\n")
        XCTAssertEqual(run("uname", "-p").output, "arm64\n")
        XCTAssertEqual(run("uname", "-n").output, "iPhone\n")
        XCTAssertEqual(run("uname", "-r").output, "24.6.0\n")
        XCTAssertEqual(run("uname", "-v").output, "Darwin Kernel Version 24.6.0\n")
        XCTAssertEqual(run("uname", "-a").output, "Darwin iPhone 24.6.0 Darwin Kernel Version 24.6.0 arm64 iOS 18.6\n")
        XCTAssertEqual(run("uname", "-sr").output, "Darwin 24.6.0\n")
        XCTAssertEqual(run("uname", "-rs").output, "Darwin 24.6.0\n")
        XCTAssertEqual(run("uname", "-mp").output, "arm64\n")
    }

    func testUnameRejectsUnknownFlag() {
        let result = run("uname", "-z")
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.output, "uname: invalid option -- 'z'\n")
    }

    // MARK: id

    func testId() {
        XCTAssertEqual(run("id").output, "uid=501(mobile) gid=20(staff)\n")
        XCTAssertEqual(run("id", "-u").output, "501\n")
        XCTAssertEqual(run("id", "-g").output, "20\n")
        XCTAssertEqual(run("id", "-un").output, "mobile\n")
        XCTAssertEqual(run("id", "-gn").output, "staff\n")
        XCTAssertEqual(run("id", "-nu").output, "mobile\n")
    }

    func testIdRejectsUnknownFlag() {
        let result = run("id", "-x")
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.output, "id: invalid option -- 'x'\n")
    }

    // MARK: true / false / exit / :

    func testTrueFalseAndColon() {
        XCTAssertEqual(run("true").status, 0)
        XCTAssertEqual(context.environment.lastStatus, 0)
        XCTAssertEqual(run("false").status, 1)
        XCTAssertEqual(context.environment.lastStatus, 1)
        XCTAssertEqual(run(":").status, 0)
        XCTAssertFalse(run("true").shouldExit)
    }

    func testExitWithoutArgumentUsesLastStatus() {
        context.environment.lastStatus = 3
        let result = run("exit")
        XCTAssertEqual(result.status, 3)
        XCTAssertTrue(result.shouldExit)
    }

    func testExitWithArgument() {
        let seven = run("exit", "7")
        XCTAssertEqual(seven.status, 7)
        XCTAssertTrue(seven.shouldExit)
        XCTAssertEqual(run("exit", "300").status, 44)
        XCTAssertEqual(run("exit", "-1").status, 255)
        XCTAssertEqual(run("exit", "256").status, 0)
        XCTAssertEqual(context.environment.lastStatus, 0)
    }

    func testExitWithNonNumericArgument() {
        let result = run("exit", "abc")
        XCTAssertEqual(result.status, ExitStatus.usage)
        XCTAssertEqual(result.output, "exit: abc: numeric argument required\n")
        XCTAssertTrue(result.shouldExit)
    }

    // MARK: dispatcher

    func testLookup() {
        let names = ["cd", "pwd", "echo", "uname", "id", "true", "false", "exit", ":"]
        for name in names {
            let builtin = Builtins.lookup(name: name)
            XCTAssertNotNil(builtin, name)
            XCTAssertEqual(builtin?.name, name)
        }
        XCTAssertEqual(Builtins.all.count, names.count)
        XCTAssertNil(Builtins.lookup(name: "ls"))
        XCTAssertNil(Builtins.lookup(name: "cat"))
        XCTAssertNil(Builtins.lookup(name: ""))
    }

    func testCanHandle() throws {
        func command(_ script: String) throws -> ShellCommand {
            guard case .command(let command) = try ScriptTokenizer.tokenize(script).first else {
                XCTFail("no command in \(script)")
                return ShellCommand(text: script)
            }
            return command
        }
        XCTAssertTrue(Builtins.canHandle(try command("cd sub")))
        XCTAssertTrue(Builtins.canHandle(try command("echo hi")))
        XCTAssertTrue(Builtins.canHandle(try command("FOO=bar echo hi")))
        XCTAssertTrue(Builtins.canHandle(try command("exit")))
        XCTAssertTrue(Builtins.canHandle(try command("FOO=bar")))
        XCTAssertFalse(Builtins.canHandle(try command("FOO=bar cat f")))
        let withPipeOrRedirect = ["echo x > f", "echo x | cmd", "pwd > f", "uname | cat", "id > f", "cd sub > f", "true < f"]
        for script in withPipeOrRedirect {
            XCTAssertFalse(Builtins.canHandle(try command(script)), script)
        }
        XCTAssertFalse(Builtins.canHandle(try command("cat f")))
    }

    func testRunDispatch() {
        let result = Builtins.run(ShellCommand(text: "pwd"), context: &context)
        XCTAssertEqual(result?.output, workspacePath + "\n")
        XCTAssertNil(Builtins.run(ShellCommand(text: "cat f"), context: &context))
    }

    func testRunAppliesAssignmentsToThatCommandOnly() throws {
        let tokens = try ScriptTokenizer.tokenize("FOO=bar echo hi $FOO")
        guard case .command(let command) = tokens[0] else { return XCTFail("expected a command") }
        XCTAssertEqual(command.textWithoutAssignments, "echo hi $FOO")
        let result = Builtins.run(command, context: &context)
        XCTAssertEqual(result?.output, "hi bar\n")
        XCTAssertNil(context.environment.variables["FOO"])

        // An assignment on its own is kept, like a shell does.
        let assignment = ShellCommand(text: "FOO=bar")
        XCTAssertEqual(Builtins.run(assignment, context: &context)?.status, 0)
        XCTAssertEqual(context.environment.variables["FOO"], "bar")
        XCTAssertEqual(context.arguments("echo $FOO"), ["echo", "bar"])

        // Existing variables are restored after the command.
        context.environment.export("BAZ", "old")
        let overlay = ShellCommand(text: "BAZ=new pwd")
        _ = Builtins.run(overlay, context: &context)
        XCTAssertEqual(context.environment.variables["BAZ"], "old")
    }

    func testTextWithoutAssignments() {
        XCTAssertEqual(ShellCommand(text: "ls -l").textWithoutAssignments, "ls -l")
        XCTAssertEqual(ShellCommand(text: "FOO=bar").textWithoutAssignments, "")
        XCTAssertEqual(ShellCommand(text: "A=1 B=\"x y\" cmd --flag").textWithoutAssignments, "cmd --flag")
    }
}
