import XCTest
@testable import ShellCore

final class LsBuiltinTests: XCTestCase {
    var sandbox: Sandbox!
    var context: ShellContext!

    override func setUpWithError() throws {
        sandbox = try Sandbox()
        context = sandbox.context
    }

    override func tearDownWithError() throws {
        sandbox.cleanup()
    }

    // MARK: helpers

    /// `ls <arguments>` against the real sandbox (`~` expanded like the runner would).
    private func ls(_ arguments: String) -> BuiltinResult {
        let argv = context.arguments("ls \(arguments)", expandTilde: true)
        return LsBuiltin.run(argv, context: &context)
    }

    private func lines(_ result: BuiltinResult) -> [String] {
        result.output.split(separator: "\n").map(String.init)
    }

    /// A deterministic in-memory `/ws`:
    ///
    ///     big.txt  3 000 000 bytes  perm 600  links 2  date 3000
    ///     dir                    perm 755  links 3  date 4000
    ///     link -> dir            perm 755  links 1  date 2000
    ///     new.txt      2 000 bytes perm 644  links 1  date 5000
    ///     old.txt         10 bytes perm 644  links 1  date 1000
    private func fakeLs(_ arguments: String, now: Date = Date(timeIntervalSince1970: 6_000)) -> BuiltinResult {
        let nodes: [String: FileAttributes] = [
            "/ws": makeAttributes(isDirectory: true, size: 0, permissions: 0o755, date: Date(timeIntervalSince1970: 10), links: 5),
            "/ws/old.txt": makeAttributes(size: 10, permissions: 0o644, date: Date(timeIntervalSince1970: 1_000)),
            "/ws/new.txt": makeAttributes(size: 2_000, permissions: 0o644, date: Date(timeIntervalSince1970: 5_000)),
            "/ws/big.txt": makeAttributes(size: 3_000_000, permissions: 0o600, date: Date(timeIntervalSince1970: 3_000), links: 2),
            "/ws/dir": makeAttributes(isDirectory: true, size: 4_096, permissions: 0o755, date: Date(timeIntervalSince1970: 4_000), links: 3),
            "/ws/link": makeAttributes(isSymbolicLink: true, size: 1, permissions: 0o755, date: Date(timeIntervalSince1970: 2_000)),
        ]
        let links = ["/ws/link": "dir"]
        let root = URL(fileURLWithPath: "/ws", isDirectory: true)
        var fake = ShellContext(cwd: root, workspace: root, system: TestSystem.iPhone,
                                fs: FakeFileSystem(nodes: nodes, links: links))
        let argv = fake.arguments("ls \(arguments)")
        return LsBuiltin.run(argv, context: &fake, now: now)
    }

    /// The same date rendering `ls -l` uses, computed independently.
    private func formattedDate(_ date: Date, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let sixMonths: TimeInterval = 182 * 24 * 60 * 60
        let recent = date > now.addingTimeInterval(-sixMonths) && date < now.addingTimeInterval(1)
        formatter.dateFormat = recent ? "MMM dd HH:mm" : "MMM dd  yyyy"
        return formatter.string(from: date)
    }

    private func longLine(_ mode: String, _ links: String, _ size: String, _ date: TimeInterval, _ name: String, now: Date) -> String {
        let stamp = formattedDate(Date(timeIntervalSince1970: date), now: now)
        return "\(mode) \(links) mobile staff \(size) \(stamp) \(name)"
    }

    // MARK: real sandbox

    func testMissingPath() {
        let result = ls("nope")
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.output, "ls: nope: No such file or directory\n")
        XCTAssertFalse(result.stdoutOnly)
    }

    func testMissingPathNextToDirectory() {
        let result = ls("nope sub")
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.output.hasPrefix("ls: nope: No such file or directory\n"), result.output)
        XCTAssertTrue(result.output.contains("sub:"), result.output)
    }

    func testDotfilesAreHiddenByDefault() {
        // Unicode scalar order: `-` (0x2D) sorts before the letters; `.hidden`
        // is a dotfile and is hidden.
        XCTAssertEqual(ls("").output, "-x\ndangling\nescape\nf.txt\nlink\nsrc\nsub\n")
        XCTAssertEqual(ls("").status, 0)
        XCTAssertTrue(ls("").stdoutOnly)
    }

    func testDirectoriesOnly() {
        XCTAssertEqual(ls("-d sub").output, "sub\n")
        XCTAssertEqual(ls("-d sub f.txt").output, "f.txt\nsub\n")
        XCTAssertEqual(ls("-d").output, ".\n")
    }

    func testLongListsContentsOfDirectoryOperand() {
        let result = ls("-l sub")
        XCTAssertFalse(result.output.hasPrefix("sub:"))
        XCTAssertTrue(result.output.hasPrefix("-"), result.output)
        XCTAssertTrue(result.output.contains(" a.txt\n"), result.output)
        // The directory entry is the second line and starts with `d`.
        XCTAssertTrue(result.output.contains("\nd"), result.output)
        XCTAssertTrue(result.output.hasSuffix(" deep\n"), result.output)
    }

    func testLongPrintsFileOperand() {
        let result = ls("-l f.txt")
        XCTAssertTrue(result.output.hasPrefix("-"), result.output)
        XCTAssertTrue(result.output.contains(" mobile staff 6 "), result.output)
        XCTAssertTrue(result.output.hasSuffix(" f.txt\n"), result.output)
    }

    func testRecursive() {
        XCTAssertEqual(ls("-R").output,
                       "-x\ndangling\nescape\nf.txt\nlink\nsrc\nsub\n"
                       + "\nsrc:\na.ts\nx\n"
                       + "\nsrc/x:\ny\n"
                       + "\nsrc/x/y:\nz.ts\n"
                       + "\nsub:\na.txt\ndeep\n"
                       + "\nsub/deep:\nd.txt\n")
        XCTAssertEqual(ls("-R sub").output, "a.txt\ndeep\n\nsub/deep:\nd.txt\n")
    }

    func testReverse() {
        XCTAssertEqual(ls("-r").output, "sub\nsrc\nlink\nf.txt\nescape\ndangling\n-x\n")
    }

    func testLongHumanSizes() {
        let output = ls("-lh f.txt").output
        XCTAssertTrue(output.contains(" staff 6B "), output)
        XCTAssertTrue(output.hasSuffix(" f.txt\n"), output)
    }

    func testDoubleDashEndsOptions() {
        XCTAssertEqual(ls("-- -x").output, "-x\n")
        XCTAssertEqual(ls("-d -- -x").output, "-x\n")
    }

    func testGlobOperands() {
        XCTAssertEqual(ls("*.txt").output, "f.txt\n")
        XCTAssertEqual(ls("sub/*.txt").output, "sub/a.txt\n")
        XCTAssertEqual(ls("-d s*").output, "src\nsub\n")
        let missing = ls("*.nope")
        XCTAssertEqual(missing.output, "ls: *.nope: No such file or directory\n")
        XCTAssertEqual(missing.status, 1)
    }

    func testExplicitDotfilesAreListed() {
        XCTAssertEqual(ls(".hidden").output, ".hidden\n")
        XCTAssertEqual(ls("-d .hidden").output, ".hidden\n")
        XCTAssertEqual(ls(".hidden").status, 0)
        XCTAssertEqual(ls("-a .hidden").output, ".hidden\n")
    }

    func testAllIncludesDotEntries() {
        // Unicode scalar order: `-` (0x2D) sorts before `.` (0x2E).
        let all = lines(ls("-a"))
        XCTAssertEqual(all, ["-x", ".", "..", ".hidden", "dangling", "escape", "f.txt", "link", "src", "sub"])
    }

    func testAlmostAllExcludesDotEntries() {
        let almost = lines(ls("-A"))
        XCTAssertEqual(almost, ["-x", ".hidden", "dangling", "escape", "f.txt", "link", "src", "sub"])
        XCTAssertFalse(almost.contains("."))
        XCTAssertFalse(almost.contains(".."))
    }

    func testLongShowsSymlinkTarget() {
        let output = ls("-l").output
        XCTAssertTrue(output.contains(" link -> sub\n"), output)
        let linkLine = output.split(separator: "\n").first { $0.hasSuffix(" link -> sub") }
        XCTAssertNotNil(linkLine, output)
        XCTAssertTrue(linkLine?.hasPrefix("l") ?? false, output)
    }

    func testSymlinkOperands() {
        // Without -l a symlink to a directory given as operand is followed.
        XCTAssertEqual(ls("link").output, "a.txt\ndeep\n")
        // With -l the link itself is shown.
        XCTAssertTrue(ls("-l link").output.hasSuffix(" link -> sub\n"))
        XCTAssertEqual(lines(ls("-l link")).count, 1)
    }

    func testClassifyAndDirectoryIndicator() {
        XCTAssertEqual(ls("-F").output, "-x\ndangling@\nescape@\nf.txt\nlink@\nsrc/\nsub/\n")
        XCTAssertEqual(ls("-p").output, "-x\ndangling\nescape\nf.txt\nlink\nsrc/\nsub/\n")
    }

    func testTwoDirectoryOperandsGetHeaders() {
        XCTAssertEqual(ls("sub src").output, "src:\na.ts\nx\n\nsub:\na.txt\ndeep\n")
        XCTAssertEqual(ls("f.txt sub").output, "f.txt\n\nsub:\na.txt\ndeep\n")
    }

    func testOutsideWorkspace() {
        let parent = ls("../nope")
        XCTAssertEqual(parent.output, "ls: ../nope: outside workspace\n")
        XCTAssertEqual(parent.status, 1)
        XCTAssertEqual(ls("/etc").output, "ls: /etc: outside workspace\n")
        XCTAssertEqual(ls("escape").output, "ls: escape: outside workspace\n")
        XCTAssertEqual(ls("escape/").output, "ls: escape/: outside workspace\n")
    }

    func testOperandsFromSubdirectory() {
        context.cwd = sandbox.sub
        XCTAssertEqual(ls("").output, "a.txt\ndeep\n")
        XCTAssertEqual(ls("..").output, "-x\ndangling\nescape\nf.txt\nlink\nsrc\nsub\n")
        XCTAssertEqual(ls("../f.txt").output, "../f.txt\n")
    }

    func testStatusIsRecordedInTheEnvironment() {
        XCTAssertEqual(ls("nope").status, 1)
        XCTAssertEqual(context.environment.lastStatus, 1)
        _ = ls("")
        XCTAssertEqual(context.environment.lastStatus, 0)
    }

    func testIsSupported() {
        // Only -a -A -l -1 -d -R -t -r -S -h -F -p and `--` are implemented;
        // anything else makes the caller fall back to the real ls.
        let unsupported = [["ls", "-i"], ["ls", "-G"], ["ls", "-o"], ["ls", "-X"], ["ls", "-w"],
                           ["ls", "-x"], ["ls", "--help"], ["ls", "-laX"], ["ls", "--colour"]]
        for argv in unsupported {
            XCTAssertFalse(LsBuiltin.isSupported(argv), argv.joined(separator: " "))
        }
        let supported = [["ls"], ["ls", "-laRh"], ["ls", "-1"], ["ls", "-d"], ["ls", "-FpSttraAh"],
                         ["ls", "--", "-x"], ["ls", "sub"], ["ls", "-"]]
        for argv in supported {
            XCTAssertTrue(LsBuiltin.isSupported(argv), argv.joined(separator: " "))
        }
    }

    func testRunRejectsUnsupportedFlag() {
        let result = LsBuiltin.run(["ls", "-i"], context: &context)
        XCTAssertEqual(result.status, ExitStatus.usage)
        XCTAssertEqual(result.output, "ls: invalid option -- 'i'\n")
    }

    // MARK: in-memory file system

    func testDefaultListingAndIndicators() {
        XCTAssertEqual(fakeLs("").output, "big.txt\ndir\nlink\nnew.txt\nold.txt\n")
        XCTAssertEqual(fakeLs("-F").output, "big.txt\ndir/\nlink@\nnew.txt\nold.txt\n")
        XCTAssertEqual(fakeLs("-p").output, "big.txt\ndir/\nlink\nnew.txt\nold.txt\n")
        XCTAssertEqual(fakeLs("-a").output, ".\n..\nbig.txt\ndir\nlink\nnew.txt\nold.txt\n")
        XCTAssertEqual(fakeLs("-A").output, "big.txt\ndir\nlink\nnew.txt\nold.txt\n")
        XCTAssertEqual(fakeLs("-R").output, "big.txt\ndir\nlink\nnew.txt\nold.txt\n\ndir:\n")
        XCTAssertEqual(fakeLs("-d dir").output, "dir\n")
        XCTAssertEqual(fakeLs("-d *.txt").output, "big.txt\nnew.txt\nold.txt\n")
    }

    func testSortByTime() {
        XCTAssertEqual(fakeLs("-t").output, "new.txt\ndir\nbig.txt\nlink\nold.txt\n")
        XCTAssertEqual(fakeLs("-tr").output, "old.txt\nlink\nbig.txt\ndir\nnew.txt\n")
        XCTAssertEqual(fakeLs("-rt").output, "old.txt\nlink\nbig.txt\ndir\nnew.txt\n")
    }

    func testSortBySize() {
        XCTAssertEqual(fakeLs("-S").output, "big.txt\ndir\nnew.txt\nold.txt\nlink\n")
        XCTAssertEqual(fakeLs("-Sr").output, "link\nold.txt\nnew.txt\ndir\nbig.txt\n")
    }

    func testLongFormatColumns() {
        let now = Date(timeIntervalSince1970: 6_000)
        let expected = [
            longLine("-rw-------", "2", "3000000", 3_000, "big.txt", now: now),
            longLine("drwxr-xr-x", "3", "   4096", 4_000, "dir", now: now),
            longLine("lrwxr-xr-x", "1", "      1", 2_000, "link -> dir", now: now),
            longLine("-rw-r--r--", "1", "   2000", 5_000, "new.txt", now: now),
            longLine("-rw-r--r--", "1", "     10", 1_000, "old.txt", now: now),
        ].joined(separator: "\n") + "\n"
        XCTAssertEqual(fakeLs("-l", now: now).output, expected)
    }

    func testLongHumanSizeSuffixes() {
        // The size column is as wide as the widest human size (`2.9M`), so the
        // shorter ones are right-aligned to four characters.
        let now = Date(timeIntervalSince1970: 6_000)
        let expected = [
            longLine("-rw-------", "2", "2.9M", 3_000, "big.txt", now: now),
            longLine("drwxr-xr-x", "3", "4.0K", 4_000, "dir", now: now),
            longLine("lrwxr-xr-x", "1", "  1B", 2_000, "link -> dir", now: now),
            longLine("-rw-r--r--", "1", "2.0K", 5_000, "new.txt", now: now),
            longLine("-rw-r--r--", "1", " 10B", 1_000, "old.txt", now: now),
        ].joined(separator: "\n") + "\n"
        XCTAssertEqual(fakeLs("-lh", now: now).output, expected)
    }

    func testOldDatesPrintTheYear() {
        let now = Date(timeIntervalSince1970: 1_000 + 200 * 86_400)
        let stamp = formattedDate(Date(timeIntervalSince1970: 1_000), now: now)
        XCTAssertEqual(stamp.count, 12)
        XCTAssertTrue(stamp.hasSuffix("1970") || stamp.hasSuffix("1969"), stamp)
        XCTAssertEqual(fakeLs("-l old.txt", now: now).output, "-rw-r--r-- 1 mobile staff 10 \(stamp) old.txt\n")
    }

    func testSymlinkOperandWithFake() {
        XCTAssertEqual(fakeLs("link").output, "")
        XCTAssertEqual(fakeLs("link").status, 0)
        let now = Date(timeIntervalSince1970: 6_000)
        XCTAssertEqual(fakeLs("-l link", now: now).output,
                       longLine("lrwxr-xr-x", "1", "1", 2_000, "link -> dir", now: now) + "\n")
        XCTAssertEqual(fakeLs("-d link").output, "link\n")
    }
}
