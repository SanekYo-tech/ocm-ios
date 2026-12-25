import XCTest
@testable import ShellCore

final class PathResolverTests: XCTestCase {
    var sandbox: Sandbox!
    var fs: FileManagerFileSystem!
    /// The root with every symlink resolved (`/tmp` → `/private/tmp` on macOS).
    var physicalRoot: URL!

    override func setUpWithError() throws {
        sandbox = try Sandbox()
        fs = FileManagerFileSystem()
        physicalRoot = PathResolver.resolvingSymlinks(sandbox.root, fs: fs)
    }

    override func tearDownWithError() throws {
        sandbox.cleanup()
    }

    private func relativeToPhysical(_ url: URL?) -> String? {
        url.map { PathResolver.relative($0, root: physicalRoot) }
    }

    func testRootFormsResolveToRoot() {
        for raw in ["", ".", "/", "   "] {
            let result = PathResolver.resolve(raw, root: sandbox.root, fs: fs)
            XCTAssertNotNil(result, raw)
            XCTAssertEqual(relativeToPhysical(result), "", raw)
            XCTAssertTrue(PathResolver.isInside(result!, root: sandbox.root, fs: fs), raw)
        }
    }

    func testTrimsWhitespace() {
        let result = PathResolver.resolve("  f.txt\t", root: sandbox.root, fs: fs)
        XCTAssertEqual(relativeToPhysical(result), "f.txt")
    }

    func testRelativeIsJoinedToRoot() {
        let result = PathResolver.resolve("sub/deep/d.txt", root: sandbox.root, fs: fs)
        XCTAssertEqual(relativeToPhysical(result), "sub/deep/d.txt")
        XCTAssertEqual(result?.lastPathComponent, "d.txt")
    }

    func testDotDotInsideIsCollapsed() {
        let result = PathResolver.resolve("sub/../f.txt", root: sandbox.root, fs: fs)
        XCTAssertEqual(relativeToPhysical(result), "f.txt")
        let fromBase = PathResolver.resolve("../f.txt", root: sandbox.root, base: sandbox.sub, fs: fs)
        XCTAssertEqual(relativeToPhysical(fromBase), "f.txt")
        let toRoot = PathResolver.resolve("..", root: sandbox.root, base: sandbox.sub, fs: fs)
        XCTAssertEqual(relativeToPhysical(toRoot), "")
        let dot = PathResolver.resolve(".", root: sandbox.root, base: sandbox.sub, fs: fs)
        XCTAssertEqual(relativeToPhysical(dot), "sub")
    }

    func testDotDotEscapingIsRejected() {
        XCTAssertNil(PathResolver.resolve("../Library", root: sandbox.root, fs: fs))
        XCTAssertNil(PathResolver.resolve("\(sandbox.root.path)/../Library", root: sandbox.root, fs: fs))
        XCTAssertNil(PathResolver.resolve("\(sandbox.root.path)/sub/../../other", root: sandbox.root, fs: fs))
        XCTAssertNil(PathResolver.resolve("..", root: sandbox.root, base: sandbox.root, fs: fs))
        XCTAssertNil(PathResolver.resolve("../..", root: sandbox.root, base: sandbox.sub, fs: fs))
        XCTAssertNil(PathResolver.resolve("/", root: sandbox.root, base: sandbox.sub, fs: fs))
        XCTAssertNil(PathResolver.resolve("/etc/hosts", root: sandbox.root, fs: fs))
    }

    func testSymlinkEscapeIsRejected() {
        let escaped = sandbox.root.appendingPathComponent("escape", isDirectory: true)
            .appendingPathComponent("other", isDirectory: true)
            .appendingPathComponent("file")
        XCTAssertNil(PathResolver.resolve(escaped.path, root: sandbox.root, fs: fs))
        XCTAssertFalse(PathResolver.isInside(escaped, root: sandbox.root, fs: fs))
        XCTAssertNil(PathResolver.resolve("escape/other/file", root: sandbox.root, fs: fs))
        XCTAssertFalse(PathResolver.isInside(sandbox.escape, root: sandbox.root, fs: fs))
    }

    func testSymlinkInsideResolvesToPhysicalPath() {
        let result = PathResolver.resolve("link", root: sandbox.root, fs: fs)
        XCTAssertEqual(relativeToPhysical(result), "sub")
        let through = PathResolver.resolve("link/a.txt", root: sandbox.root, fs: fs)
        XCTAssertEqual(relativeToPhysical(through), "sub/a.txt")
        XCTAssertTrue(PathResolver.isInside(sandbox.link, root: sandbox.root, fs: fs))
    }

    func testDanglingSymlinkInsideIsResolved() {
        let result = PathResolver.resolve("dangling", root: sandbox.root, fs: fs)
        XCTAssertEqual(relativeToPhysical(result), "nowhere")
    }

    func testPhysicalRootPrefixIsAccepted() {
        // A path spelled with the resolved root (`/private/tmp/...`) is still inside.
        let inside = PathResolver.resolve(PathResolver.normalize(physicalRoot.path) + "/f.txt", root: sandbox.root, fs: fs)
        XCTAssertEqual(relativeToPhysical(inside), "f.txt")
    }

    func testNonExistentLeafIsReturned() {
        let result = PathResolver.resolve("sub/../new file.txt", root: sandbox.root, fs: fs)
        XCTAssertEqual(relativeToPhysical(result), "new file.txt")
        XCTAssertEqual(result?.lastPathComponent, "new file.txt")
        let nested = PathResolver.resolve("newdir/child.txt", root: sandbox.root, fs: fs)
        XCTAssertEqual(relativeToPhysical(nested), "newdir/child.txt")
        let throughMissing = PathResolver.resolve("newdir/../f.txt", root: sandbox.root, fs: fs)
        XCTAssertEqual(relativeToPhysical(throughMissing), "f.txt")
    }

    func testRelativeHelper() {
        XCTAssertEqual(PathResolver.relative(sandbox.root, root: sandbox.root), "")
        XCTAssertEqual(PathResolver.relative(sandbox.file, root: sandbox.root), "f.txt")
        XCTAssertEqual(PathResolver.relative(sandbox.root.appendingPathComponent("sub/deep"), root: sandbox.root), "sub/deep")
        XCTAssertEqual(PathResolver.relative(URL(fileURLWithPath: "/elsewhere/x"), root: sandbox.root), "/elsewhere/x")
        XCTAssertEqual(PathResolver.relative(URL(fileURLWithPath: "/a"), root: URL(fileURLWithPath: "/")), "a")
    }

    func testStandardize() {
        XCTAssertEqual(PathResolver.standardize(path: "/a/b/../c/./d"), "/a/c/d")
        XCTAssertEqual(PathResolver.standardize(path: "/../.."), "/")
        XCTAssertEqual(PathResolver.standardize(path: "a//b/"), "a/b")
        XCTAssertEqual(PathResolver.standardize(path: "../a"), "../a")
        XCTAssertEqual(PathResolver.standardize(path: "a/../../b"), "../b")
        XCTAssertEqual(PathResolver.standardize(path: ""), ".")
        XCTAssertEqual(PathResolver.standardize(path: "/"), "/")
    }

    func testNormalize() {
        XCTAssertEqual(PathResolver.normalize("/a/b/"), "/a/b")
        XCTAssertEqual(PathResolver.normalize("/"), "/")
        XCTAssertEqual(PathResolver.normalize("a//"), "a")
        XCTAssertEqual(PathResolver.normalize(""), "")
    }

    func testLexicalHelpers() {
        let root = URL(fileURLWithPath: "/ws", isDirectory: true)
        XCTAssertTrue(PathResolver.isLexicallyInside(URL(fileURLWithPath: "/ws/a"), root: root))
        XCTAssertTrue(PathResolver.isLexicallyInside(root, root: root))
        XCTAssertFalse(PathResolver.isLexicallyInside(URL(fileURLWithPath: "/wsx/a"), root: root))
        XCTAssertFalse(PathResolver.isLexicallyInside(URL(fileURLWithPath: "/"), root: root))
        // `../x` from `/ws/a` is `/ws/x` (the same logical path a shell keeps for `cd ../x`).
        let logical = PathResolver.logicalURL("../x", root: root, base: URL(fileURLWithPath: "/ws/a", isDirectory: true))
        XCTAssertEqual(PathResolver.normalize(logical.path), "/ws/x")
        XCTAssertEqual(PathResolver.normalize(PathResolver.logicalURL("~", root: root).path), "/ws/~")
    }

    func testResolvingSymlinksKeepsMissingLeaf() {
        // The directory-ness of the input is preserved: a directory URL in,
        // a directory URL out.
        let directory = sandbox.root.appendingPathComponent("missing", isDirectory: true)
            .appendingPathComponent("child", isDirectory: true)
        XCTAssertTrue(directory.hasDirectoryPath)
        let resolvedDirectory = PathResolver.resolvingSymlinks(directory, fs: fs)
        XCTAssertEqual(relativeToPhysical(resolvedDirectory), "missing/child")
        XCTAssertTrue(resolvedDirectory.hasDirectoryPath)
        // A file URL in, a file URL out.
        let file = sandbox.root.appendingPathComponent("missing", isDirectory: true).appendingPathComponent("child")
        XCTAssertFalse(file.hasDirectoryPath)
        let resolvedFile = PathResolver.resolvingSymlinks(file, fs: fs)
        XCTAssertEqual(relativeToPhysical(resolvedFile), "missing/child")
        XCTAssertFalse(resolvedFile.hasDirectoryPath)
    }
}
