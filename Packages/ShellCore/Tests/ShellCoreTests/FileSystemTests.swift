import XCTest
@testable import ShellCore

final class FileSystemTests: XCTestCase {
    var sandbox: Sandbox!
    let fs = FileManagerFileSystem()

    override func setUpWithError() throws {
        sandbox = try Sandbox()
    }

    override func tearDownWithError() throws {
        sandbox.cleanup()
    }

    func testSymlinkIsNotADirectory() {
        XCTAssertTrue(fs.isSymbolicLink(sandbox.link))
        XCTAssertFalse(fs.isDirectory(sandbox.link))
        XCTAssertEqual(fs.destinationOfSymbolicLink(sandbox.link), "sub")
        XCTAssertTrue(fs.exists(sandbox.link))
    }

    func testRealDirectory() {
        XCTAssertTrue(fs.isDirectory(sandbox.sub))
        XCTAssertFalse(fs.isSymbolicLink(sandbox.sub))
        XCTAssertTrue(fs.exists(sandbox.sub))
    }

    func testAttributesOfRegularFile() throws {
        let attributes = try fs.attributes(sandbox.file)
        XCTAssertFalse(attributes.isDirectory)
        XCTAssertFalse(attributes.isSymbolicLink)
        XCTAssertEqual(attributes.size, 6)
        XCTAssertEqual(attributes.permissions & 0o400, 0o400)
        XCTAssertNotNil(attributes.modificationDate)
        XCTAssertGreaterThanOrEqual(attributes.linkCount, 1)
    }

    func testAttributesOfSymlinkUseLstatSemantics() throws {
        let attributes = try fs.attributes(sandbox.link)
        XCTAssertTrue(attributes.isSymbolicLink)
        XCTAssertFalse(attributes.isDirectory)
    }

    func testAttributesOfDirectory() throws {
        let attributes = try fs.attributes(sandbox.sub)
        XCTAssertTrue(attributes.isDirectory)
        XCTAssertFalse(attributes.isSymbolicLink)
        XCTAssertEqual(attributes.permissions & 0o100, 0o100)
    }

    func testMissingItems() {
        let missing = sandbox.root.appendingPathComponent("missing")
        XCTAssertFalse(fs.exists(missing))
        XCTAssertFalse(fs.isDirectory(missing))
        XCTAssertFalse(fs.isSymbolicLink(missing))
        XCTAssertNil(fs.destinationOfSymbolicLink(missing))
        XCTAssertThrowsError(try fs.attributes(missing))
    }

    func testDanglingSymlink() {
        XCTAssertTrue(fs.isSymbolicLink(sandbox.dangling))
        XCTAssertFalse(fs.exists(sandbox.dangling))
        XCTAssertFalse(fs.isDirectory(sandbox.dangling))
        XCTAssertEqual(fs.destinationOfSymbolicLink(sandbox.dangling), "nowhere")
    }

    func testChildrenExcludeDotEntries() throws {
        // `children` is unordered, so compare sorted names; `-` (0x2D) sorts before `.` (0x2E).
        let names = try fs.children(sandbox.sub).map { $0.lastPathComponent }.sorted()
        XCTAssertEqual(names, ["a.txt", "deep"])
        let root = try fs.children(sandbox.root).map { $0.lastPathComponent }.sorted()
        XCTAssertEqual(root, ["-x", ".hidden", "dangling", "escape", "f.txt", "link", "src", "sub"])
    }

    func testChildrenOfMissingDirectoryThrows() {
        XCTAssertThrowsError(try fs.children(sandbox.root.appendingPathComponent("missing")))
    }
}
