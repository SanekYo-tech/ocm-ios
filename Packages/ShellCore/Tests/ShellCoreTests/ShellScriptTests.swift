import XCTest
@testable import ShellCore

final class ShellScriptTests: XCTestCase {
    private func parse(_ words: String...) -> ShellScript {
        ShellScript.parse(words)
    }

    // MARK: -c

    func testInlineScript() {
        XCTAssertEqual(parse("sh", "-c", "echo hi"), .inline("echo hi"))
        // Everything after the script is `$0` and the positional parameters: left alone.
        XCTAssertEqual(parse("bash", "-c", "echo $0", "name", "one"), .inline("echo $0"))
        // `c` among bundled flags, in any position.
        XCTAssertEqual(parse("sh", "-ec", "false"), .inline("false"))
        XCTAssertEqual(parse("sh", "-xc", "true"), .inline("true"))
        XCTAssertEqual(parse("bash", "-eu", "-c", "x"), .inline("x"))
        XCTAssertEqual(parse("zsh", "-l", "-c", "y"), .inline("y"))
    }

    func testInlineWithoutAScript() {
        XCTAssertEqual(parse("sh", "-c"), .missingScript)
        XCTAssertEqual(parse("bash", "-e", "-c"), .missingScript)
    }

    // MARK: files and options

    func testScriptFile() {
        XCTAssertEqual(parse("sh", "s.sh"), .file("s.sh"))
        XCTAssertEqual(parse("bash", "-x", "build.sh", "arg"), .file("build.sh"))
        XCTAssertEqual(parse("sh", "--", "-weird.sh"), .file("-weird.sh"))
    }

    func testOptionsThatTakeAnArgumentAreSkipped() {
        XCTAssertEqual(parse("bash", "-o", "pipefail", "s.sh"), .file("s.sh"))
        XCTAssertEqual(parse("bash", "--rcfile", ".mine", "s.sh"), .file("s.sh"))
        XCTAssertEqual(parse("bash", "--login", "s.sh"), .file("s.sh"))
    }

    func testInteractiveShell() {
        XCTAssertEqual(parse("sh"), .interactive)
        XCTAssertEqual(parse("bash", "-l"), .interactive)
        XCTAssertEqual(parse("sh", "--"), .interactive)
    }

    func testOptionsWithoutADashEndTheOptions() {
        // A bare `-` names standard input, which this shell cannot read as a script.
        XCTAssertEqual(parse("sh", "-"), .file("-"))
        XCTAssertEqual(parse("sh", "-x", "-"), .file("-"))
    }
}
