import XCTest
@testable import ShellCore

final class CutTests: XCTestCase {
    var sandbox: Sandbox!
    var context: ShellContext!

    override func setUpWithError() throws {
        sandbox = try Sandbox()
        context = sandbox.context
        try "a,b,c\nd,e\nplain\n".write(to: file("data.csv"), atomically: true, encoding: .utf8)
        try "abcdef\n123456\n".write(to: file("rows.txt"), atomically: true, encoding: .utf8)
    }

    override func tearDown() {
        sandbox.cleanup()
    }

    private func file(_ name: String) -> URL {
        sandbox.root.appendingPathComponent(name)
    }

    private func run(_ arguments: [String]) -> BuiltinResult {
        Builtins.runCut(["cut"] + arguments, &context)
    }

    // MARK: lists

    func testListParsing() {
        XCTAssertEqual(Builtins.cutRanges("5"), [.init(low: 5, high: 5)])
        XCTAssertEqual(Builtins.cutRanges("3-"), [.init(low: 3, high: nil)])
        XCTAssertEqual(Builtins.cutRanges("-7"), [.init(low: 1, high: 7)])
        XCTAssertEqual(Builtins.cutRanges("2-4"), [.init(low: 2, high: 4)])
        XCTAssertEqual(Builtins.cutRanges("1,3-5,9-"),
                       [.init(low: 1, high: 1), .init(low: 3, high: 5), .init(low: 9, high: nil)])
        // A reversed range selects nothing beyond its upper bound, as in BSD cut.
        XCTAssertEqual(Builtins.cutRanges("5-3"), [.init(low: 5, high: 5)])
        XCTAssertEqual(Builtins.cutRanges("-"), [.init(low: 1, high: nil)])
    }

    func testMalformedListsAreRejected() {
        for list in ["", "0", "a", "1-2-3", "1,,2", "-0", "1-0", "2.5", " 1"] {
            XCTAssertNil(Builtins.cutRanges(list), list)
        }
    }

    // MARK: characters and bytes

    func testCharacters() {
        let result = run(["-c", "1-3", "rows.txt"])
        XCTAssertEqual(result.status, ExitStatus.ok)
        XCTAssertEqual(result.output, "abc\n123\n")
    }

    func testCharactersAttachedAndOpenEnded() {
        XCTAssertEqual(run(["-c3-", "rows.txt"]).output, "cdef\n3456\n")
        XCTAssertEqual(run(["-c-2", "rows.txt"]).output, "ab\n12\n")
        XCTAssertEqual(run(["-c", "1,6", "rows.txt"]).output, "af\n16\n")
    }

    func testCharactersCountScalarsNotBytes() {
        try? "привет\n".write(to: file("ru.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(run(["-c", "1-2", "ru.txt"]).output, "пр\n")
        // Two bytes make up one character; the byte cut yields that character only.
        XCTAssertEqual(run(["-b", "1-2", "ru.txt"]).output, "п\n")
    }

    // MARK: fields

    func testFieldsWithDelimiter() {
        XCTAssertEqual(run(["-d", ",", "-f", "2", "data.csv"]).output, "b\ne\nplain\n")
        XCTAssertEqual(run(["-d,", "-f", "1,3", "data.csv"]).output, "a,c\nd\nplain\n")
        XCTAssertEqual(run(["-d", ",", "-f", "2-", "data.csv"]).output, "b,c\ne\nplain\n")
    }

    func testOnlyDelimitedSkipsLinesWithoutIt() {
        XCTAssertEqual(run(["-d", ",", "-f", "1", "-s", "data.csv"]).output, "a\nd\n")
    }

    func testEmptyFieldsAreKept() {
        try? "a,,c\n".write(to: file("gaps.csv"), atomically: true, encoding: .utf8)
        XCTAssertEqual(run(["-d", ",", "-f", "2", "gaps.csv"]).output, "\n")
    }

    // MARK: options and operands

    func testSeveralFilesAreCutInOrder() {
        XCTAssertEqual(run(["-c", "1", "rows.txt", "data.csv"]).output, "a\n1\na\nd\np\n")
    }

    func testMissingFileFailsButCutsTheOthers() {
        let result = run(["-c", "1", "nope.txt", "rows.txt"])
        XCTAssertEqual(result.status, ExitStatus.general)
        XCTAssertEqual(result.output, "cut: nope.txt: No such file or directory\na\n1\n")
    }

    func testOptionErrors() {
        for arguments in [["-c"], ["-f"], ["-d"], ["-x", "1"], ["--long", "1"], ["rows.txt"]] {
            XCTAssertEqual(run(arguments).status, ExitStatus.usage, "\(arguments)")
        }
        XCTAssertEqual(run(["-c", "x", "rows.txt"]).status, ExitStatus.usage)
    }

    func testDashEndsTheOptions() {
        try? "xyz\n".write(to: file("-odd"), atomically: true, encoding: .utf8)
        XCTAssertEqual(run(["-c", "2", "--", "-odd"]).output, "y\n")
    }

    func testIsABuiltinWithoutPipesOrRedirects() {
        XCTAssertEqual(Builtins.lookup(name: "cut")?.name, "cut")
        XCTAssertTrue(Builtins.canHandle(ShellCommand(text: "cut -c1 rows.txt")))
    }

    func testSandboxIsEnforced() {
        let result = run(["-c", "1", "../../etc/hosts"])
        XCTAssertEqual(result.status, ExitStatus.general)
        XCTAssertTrue(result.output.hasPrefix("cut: ../../etc/hosts: No such file or directory\n"))
    }
}
