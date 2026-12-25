import XCTest
@testable import ShellCore

final class ExitStatusTests: XCTestCase {
    func testNamedConstants() {
        XCTAssertEqual(ExitStatus.ok, 0)
        XCTAssertEqual(ExitStatus.general, 1)
        XCTAssertEqual(ExitStatus.usage, 2)
        XCTAssertEqual(ExitStatus.timeout, 124)
        XCTAssertEqual(ExitStatus.notExecutable, 126)
        XCTAssertEqual(ExitStatus.notFound, 127)
        XCTAssertEqual(ExitStatus.killed, 130)
    }

    func testIsSuccess() {
        XCTAssertTrue(ExitStatus.isSuccess(ExitStatus.ok))
        XCTAssertTrue(ExitStatus.isSuccess(0))
        XCTAssertFalse(ExitStatus.isSuccess(1))
        XCTAssertFalse(ExitStatus.isSuccess(ExitStatus.notFound))
    }
}
