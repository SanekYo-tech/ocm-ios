import XCTest
@testable import ShellCore

private struct Boom: Error {}

final class ExecutionPlanTests: XCTestCase {
    private func plan(_ script: String,
                      state: ExecutionState = ExecutionState(),
                      execute: (ShellCommand) throws -> Int32) throws -> Int32 {
        try ExecutionPlan.run(ScriptTokenizer.tokenize(script), state: state, execute: execute)
    }

    /// Names of the commands the plan actually handed to `execute`.
    private func ran(_ script: String, statuses: [String: Int32] = [:]) throws -> [String] {
        var names: [String] = []
        _ = try plan(script) { command in
            names.append(command.name)
            return statuses[command.name] ?? ExitStatus.ok
        }
        return names
    }

    // MARK: operators

    func testAndRunsOnlyAfterSuccess() throws {
        XCTAssertEqual(try ran("true && echo a", statuses: ["true": 0]), ["true", "echo"])
        XCTAssertEqual(try ran("false && echo a", statuses: ["false": 1]), ["false"])
    }

    func testOrRunsOnlyAfterFailure() throws {
        XCTAssertEqual(try ran("false || echo a", statuses: ["false": 1]), ["false", "echo"])
        XCTAssertEqual(try ran("true || echo a", statuses: ["true": 0]), ["true"])
    }

    func testShortCircuitChains() throws {
        XCTAssertEqual(try ran("false && echo a || echo b", statuses: ["false": 1]), ["false", "echo"])
        XCTAssertEqual(try ran("true || echo a && echo b", statuses: ["true": 0]), ["true", "echo"])
    }

    func testSemicolonAlwaysRuns() throws {
        XCTAssertEqual(try ran("false; echo a", statuses: ["false": 1]), ["false", "echo"])
        XCTAssertEqual(try plan("false; true", execute: { _ in 0 }), 0)
    }

    func testReturnsLastStatus() throws {
        XCTAssertEqual(try plan("true; false", execute: { $0.name == "false" ? 1 : 0 }), 1)
        XCTAssertEqual(try plan("false; true", execute: { $0.name == "false" ? 1 : 0 }), 0)
        XCTAssertEqual(try plan("true && false", execute: { $0.name == "false" ? 3 : 0 }), 3)
    }

    func testEmptyPlan() throws {
        XCTAssertEqual(try plan("", execute: { _ in 5 }), 0)
        XCTAssertEqual(try plan("&&", execute: { _ in 5 }), 0)
        XCTAssertEqual(try plan("# comment", execute: { _ in 5 }), 0)
    }

    func testErrorPropagates() {
        XCTAssertThrowsError(try plan("ls", execute: { _ in throw Boom() }))
    }

    // MARK: real commands

    func testFailedCommandSkipsTheRestOfAnAndList() throws {
        let sandbox = try Sandbox()
        defer { sandbox.cleanup() }
        var context = sandbox.context
        var executed: [String] = []
        let status = try plan("cd nope && rm -rf x") { command in
            executed.append(command.name)
            guard let builtin = Builtins.lookup(name: command.name) else {
                return ExitStatus.notFound
            }
            let argv = context.arguments(command.text)
            return builtin.run(argv, context: &context).status
        }
        XCTAssertEqual(status, 1)
        XCTAssertEqual(executed, ["cd"])
        XCTAssertEqual(PathResolver.relative(context.cwd, root: sandbox.root), "")

        var again = sandbox.context
        executed = []
        let lsStatus = try plan("ls nope && echo ok") { command in
            executed.append(command.name)
            guard command.name == "ls" else {
                return 0
            }
            let argv = again.arguments(command.text)
            return LsBuiltin.run(argv, context: &again).status
        }
        XCTAssertEqual(lsStatus, 1)
        XCTAssertEqual(executed, ["ls"])
    }

    func testExitRequestPropagatesForTheRunner() throws {
        // `ExecutionPlan` has no notion of `exit`; a runner stops the script by
        // throwing `ShellExit` from the closure and reading the status from it.
        var context = ShellContext(workspace: URL(fileURLWithPath: "/ws", isDirectory: true), system: SystemInfo.iPhone)
        var executed: [String] = []
        do {
            _ = try plan("exit 7; echo later") { command in
                executed.append(command.name)
                let result = Builtins.run(command, context: &context) ?? BuiltinResult(status: ExitStatus.notFound)
                if result.shouldExit {
                    throw ShellExit(status: result.status)
                }
                return result.status
            }
            XCTFail("expected ShellExit")
        } catch let exit as ShellExit {
            XCTAssertEqual(exit.status, 7)
        }
        XCTAssertEqual(executed, ["exit"])
    }

    // MARK: cancellation and deadline

    func testCancelAfterFirstCommandStopsThePlan() throws {
        let state = ExecutionState()
        var executed: [String] = []
        let status = try plan("first; second; third", state: state) { command in
            executed.append(command.name)
            state.cancel()
            return 0
        }
        XCTAssertEqual(status, ExitStatus.killed)
        XCTAssertEqual(executed, ["first"])
    }

    func testPreCancelledStateRunsNothing() throws {
        let state = ExecutionState()
        state.cancel()
        var executed = 0
        let status = try plan("ls", state: state) { _ in
            executed += 1
            return 0
        }
        XCTAssertEqual(status, 130)
        XCTAssertEqual(executed, 0)
    }

    func testCancellationIsIgnoredForSkippedCommands() throws {
        let state = ExecutionState()
        let status = try plan("true || cancel", state: state) { command in
            if command.name == "true" {
                state.cancel()
            }
            return 0
        }
        XCTAssertEqual(status, 0)
    }

    func testExpiredDeadlineTimesOut() throws {
        let state = ExecutionState(deadline: Date(timeIntervalSinceNow: -1))
        XCTAssertTrue(state.isTimedOut)
        var executed = 0
        let status = try plan("ls; pwd", state: state) { _ in
            executed += 1
            return 0
        }
        XCTAssertEqual(status, ExitStatus.timeout)
        XCTAssertEqual(executed, 0)
    }

    func testDeadlineThatPassesMidScriptTimesOut() throws {
        let state = ExecutionState()
        var executed = 0
        let status = try plan("a; b", state: state) { _ in
            executed += 1
            state.deadline = Date(timeIntervalSinceNow: -1)
            return 0
        }
        XCTAssertEqual(status, ExitStatus.timeout)
        XCTAssertEqual(executed, 1)
    }

    func testFutureDeadlineDoesNotTrigger() throws {
        let state = ExecutionState(deadline: Date(timeIntervalSinceNow: 60))
        XCTAssertFalse(state.isTimedOut)
        XCTAssertEqual(try plan("a; b", state: state, execute: { _ in 0 }), 0)
    }

    func testStateProperties() {
        let state = ExecutionState()
        XCTAssertFalse(state.isCancelled)
        XCTAssertNil(state.deadline)
        XCTAssertFalse(state.isTimedOut)
        let deadline = Date(timeIntervalSinceNow: 10)
        state.deadline = deadline
        XCTAssertEqual(state.deadline, deadline)
        state.cancel()
        XCTAssertTrue(state.isCancelled)
    }
}
