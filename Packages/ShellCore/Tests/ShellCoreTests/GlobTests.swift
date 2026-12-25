import XCTest
@testable import ShellCore

final class GlobTests: XCTestCase {
    var sandbox: Sandbox!
    let fs = FileManagerFileSystem()

    override func setUpWithError() throws {
        sandbox = try Sandbox()
    }

    override func tearDownWithError() throws {
        sandbox.cleanup()
    }

    private func expand(_ pattern: String, cwd: URL? = nil) -> [String] {
        Glob.expand(pattern, cwd: cwd ?? sandbox.root, fs: fs).map { PathResolver.relative($0, root: cwd ?? sandbox.root) }
    }

    // MARK: matching

    func testStar() {
        XCTAssertTrue(Glob.matches("f.txt", pattern: "*.txt"))
        XCTAssertFalse(Glob.matches(".txt", pattern: "*.txt"))
        XCTAssertTrue(Glob.matches("f.txt", pattern: "f*"))
        XCTAssertTrue(Glob.matches("f", pattern: "f*"))
        XCTAssertTrue(Glob.matches("", pattern: "*"))
        XCTAssertTrue(Glob.matches("abc", pattern: "a*c"))
        XCTAssertFalse(Glob.matches("abc", pattern: "b*"))
        XCTAssertFalse(Glob.matches("abc", pattern: "a*d"))
        // Both stars may match the empty string.
        XCTAssertTrue(Glob.matches("ab", pattern: "a*b*"))
        XCTAssertFalse(Glob.matches("ac", pattern: "a*b*"))
        XCTAssertFalse(Glob.matches("ba", pattern: "a*b*"))
    }

    func testQuestionMark() {
        XCTAssertTrue(Glob.matches("a.txt", pattern: "?.txt"))
        XCTAssertFalse(Glob.matches("ab.txt", pattern: "?.txt"))
        XCTAssertFalse(Glob.matches(".txt", pattern: "?.txt"))
        XCTAssertFalse(Glob.matches("", pattern: "?"))
        XCTAssertTrue(Glob.matches("ab", pattern: "??"))
    }

    func testBrackets() {
        XCTAssertTrue(Glob.matches("fa", pattern: "[af]*"))
        XCTAssertTrue(Glob.matches("apple", pattern: "[af]*"))
        XCTAssertFalse(Glob.matches("banana", pattern: "[af]*"))
        XCTAssertTrue(Glob.matches("apple", pattern: "[!f]*"))
        XCTAssertFalse(Glob.matches("fig", pattern: "[!f]*"))
        XCTAssertTrue(Glob.matches("m", pattern: "[a-z]"))
        XCTAssertFalse(Glob.matches("M", pattern: "[a-z]"))
        XCTAssertTrue(Glob.matches("5", pattern: "[0-9]"))
        XCTAssertFalse(Glob.matches("e", pattern: "[0-9]"))
        XCTAssertTrue(Glob.matches("]", pattern: "[]a]"))
        XCTAssertFalse(Glob.matches("a", pattern: "[^a]"))
    }

    func testUnterminatedBracketIsLiteral() {
        XCTAssertTrue(Glob.matches("[", pattern: "["))
        XCTAssertTrue(Glob.matches("[a", pattern: "[a"))
        XCTAssertFalse(Glob.matches("b", pattern: "[a"))
    }

    func testLeadingDotNeedsExplicitDot() {
        XCTAssertFalse(Glob.matches(".hidden", pattern: "*"))
        XCTAssertFalse(Glob.matches(".hidden", pattern: "?hidden"))
        XCTAssertFalse(Glob.matches(".hidden", pattern: "[.a-z]hidden"))
        XCTAssertTrue(Glob.matches(".hidden", pattern: ".*"))
        XCTAssertTrue(Glob.matches(".hidden", pattern: ".h*"))
        XCTAssertTrue(Glob.matches(".hidden", pattern: ".hidden"))
    }

    // MARK: expansion

    func testExpandInDirectory() {
        XCTAssertEqual(expand("*.txt"), ["f.txt"])
        XCTAssertEqual(expand("?.txt"), ["f.txt"])
        XCTAssertEqual(expand("*.nope"), [])
        XCTAssertEqual(expand("*"), ["-x", "dangling", "escape", "f.txt", "link", "src", "sub"])
        XCTAssertEqual(expand("[af]*"), ["f.txt"])
        XCTAssertEqual(expand("[!f]*"), ["-x", "dangling", "escape", "link", "src", "sub"])
        XCTAssertEqual(expand(".*"), [".hidden"])
    }

    func testExpandFromSubdirectory() {
        XCTAssertEqual(expand("*.txt", cwd: sandbox.sub), ["a.txt"])
    }

    func testDoubleStarCrossesDirectories() {
        XCTAssertEqual(expand("src/**/*.ts"), ["src/a.ts", "src/x/y/z.ts"])
        XCTAssertEqual(expand("**/*.ts"), ["src/a.ts", "src/x/y/z.ts"])
        XCTAssertEqual(expand("src/**"), ["src/a.ts", "src/x", "src/x/y", "src/x/y/z.ts"])
    }

    func testSingleStarDoesNotCrossSlashes() {
        XCTAssertEqual(expand("src/*.ts"), ["src/a.ts"])
        XCTAssertEqual(expand("*/*.txt"), ["sub/a.txt"])
        XCTAssertEqual(expand("src/*/z.ts"), [])
        XCTAssertEqual(expand("**/z.ts"), ["src/x/y/z.ts"])
    }

    func testExpandSortsByPath() {
        XCTAssertEqual(expand("s*/*"), ["src/a.ts", "src/x", "sub/a.txt", "sub/deep"])
    }

    func testExpandTrailingSlashMatchesDirectoriesOnly() {
        XCTAssertEqual(expand("s*/"), ["src", "sub"])
    }
}
