import XCTest
@testable import ShellCore

final class EnvironmentTests: XCTestCase {
    func testSubscriptAndHomeFallback() {
        var environment = ShellEnvironment(home: "/ws")
        XCTAssertEqual(environment.expand("HOME"), "/ws")
        XCTAssertNil(environment["MISSING"])
        XCTAssertEqual(environment.expand("MISSING"), "")
        environment["HOME"] = "/other"
        XCTAssertEqual(environment.expand("HOME"), "/other")
        environment["X"] = "1"
        XCTAssertEqual(environment.variables["X"], "1")
        environment["X"] = nil
        XCTAssertNil(environment.variables["X"])
    }

    func testPositionalParametersAreBounded() {
        var environment = ShellEnvironment(positional: ["a"])
        XCTAssertEqual(environment.expand("0"), "a")
        XCTAssertEqual(environment.expand("1"), "")
        XCTAssertEqual(environment.expand("5"), "")
        XCTAssertEqual(ShellEnvironment().expand("0"), "")
    }

    func testEquality() {
        XCTAssertEqual(ShellEnvironment(home: "/ws"), ShellEnvironment(home: "/ws"))
        XCTAssertNotEqual(ShellEnvironment(pid: 1), ShellEnvironment(pid: 2))
    }

    func testSystemInfoIsInjected() {
        XCTAssertEqual(SystemInfo.iPhone.machine, "arm64")
        XCTAssertEqual(SystemInfo.iPhone.uid, 501)
        XCTAssertEqual(SystemInfo.iPhone.userName, "mobile")
    }

    func testContextDefaults() {
        let workspace = URL(fileURLWithPath: "/ws", isDirectory: true)
        let context = ShellContext(workspace: workspace, system: SystemInfo.iPhone)
        XCTAssertEqual(PathResolver.normalize(context.cwd.path), "/ws")
        XCTAssertEqual(context.environment.home, "/ws")
        XCTAssertNil(context.previousCwd)
        XCTAssertEqual(context.system.machine, "arm64")
    }

    func testExpansionEnvironmentTracksDirectories() {
        var context = ShellContext(workspace: URL(fileURLWithPath: "/ws", isDirectory: true), system: SystemInfo.iPhone)
        XCTAssertEqual(context.arguments("echo $PWD"), ["echo", "/ws"])
        context.cwd = URL(fileURLWithPath: "/ws/sub", isDirectory: true)
        XCTAssertEqual(context.arguments("echo $PWD"), ["echo", "/ws/sub"])
        XCTAssertEqual(context.arguments("echo $OLDPWD"), ["echo"])
        context.previousCwd = URL(fileURLWithPath: "/ws", isDirectory: true)
        XCTAssertEqual(context.arguments("echo $OLDPWD"), ["echo", "/ws"])
        // The tracked directories do not leak into the stored environment.
        XCTAssertNil(context.environment.variables["PWD"])
    }

    func testArgumentsExpandTildeOnRequest() {
        var context = ShellContext(workspace: URL(fileURLWithPath: "/ws", isDirectory: true), system: SystemInfo.iPhone)
        XCTAssertEqual(context.arguments("cd ~/x"), ["cd", "~/x"])
        XCTAssertEqual(context.arguments("cd ~/x", expandTilde: true), ["cd", "/ws/x"])
    }
}
