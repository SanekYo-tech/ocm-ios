import XCTest
@testable import ShellCore

final class TailFollowTests: XCTestCase {
    private func parse(_ words: String...) -> TailFollow? {
        TailFollow.parse(words)
    }

    func testFollowASingleFile() {
        XCTAssertEqual(parse("tail", "-f", "log.txt"), TailFollow(file: "log.txt", lines: 10))
        XCTAssertEqual(parse("tail", "-F", "log.txt"), TailFollow(file: "log.txt", lines: 10))
        XCTAssertEqual(parse("tail", "--follow", "log.txt"), TailFollow(file: "log.txt", lines: 10))
        XCTAssertEqual(parse("tail", "-f", "dir", "/", "log.txt"), nil, "paths are not glued together")
    }

    func testLineCounts() {
        XCTAssertEqual(parse("tail", "-n", "5", "-f", "log.txt"), TailFollow(file: "log.txt", lines: 5))
        XCTAssertEqual(parse("tail", "-f", "-n", "5", "log.txt"), TailFollow(file: "log.txt", lines: 5))
        XCTAssertEqual(parse("tail", "-n5", "-f", "log.txt"), TailFollow(file: "log.txt", lines: 5))
        XCTAssertEqual(parse("tail", "-n", "-5", "-f", "log.txt"), TailFollow(file: "log.txt", lines: 5))
        XCTAssertEqual(parse("tail", "--lines=0", "-f", "log.txt"), TailFollow(file: "log.txt", lines: 0))
        XCTAssertEqual(parse("tail", "-f", "log.txt", "-n", "20"), TailFollow(file: "log.txt", lines: 20))
        // Everything from the fifth line on is the real tail's business.
        XCTAssertEqual(parse("tail", "-n", "+5", "-f", "log.txt"), nil)
        XCTAssertEqual(parse("tail", "-n", "x", "-f", "log.txt"), nil)
        XCTAssertEqual(parse("tail", "-n", "-f", "log.txt"), nil)
    }

    func testBundledFlags() {
        XCTAssertEqual(parse("tail", "-fq", "log.txt"), TailFollow(file: "log.txt", lines: 10))
        XCTAssertEqual(parse("tail", "-Fq", "log.txt"), TailFollow(file: "log.txt", lines: 10))
        XCTAssertEqual(parse("tail", "-qf", "--", "-odd.txt"), TailFollow(file: "-odd.txt", lines: 10))
    }

    func testWhatIsLeftToTheRealTail() {
        XCTAssertEqual(parse("tail", "log.txt"), nil, "no following")
        XCTAssertEqual(parse("tail", "-n", "5", "log.txt"), nil)
        XCTAssertEqual(parse("tail", "-f", "a.txt", "b.txt"), nil, "several files")
        XCTAssertEqual(parse("tail", "-f"), nil)
        XCTAssertEqual(parse("tail", "-c", "5", "-f", "log.txt"), nil, "bytes")
        XCTAssertEqual(parse("tail", "-v", "-f", "log.txt"), nil)
        XCTAssertEqual(parse("tail", "-r", "-f", "log.txt"), nil)
        XCTAssertEqual(parse("tail", "-nf", "log.txt"), nil, "a count that is not a number")
        XCTAssertEqual(parse("tail", "-f", ""), nil)
        XCTAssertEqual(parse("less", "-f", "log.txt"), nil)
    }
}
