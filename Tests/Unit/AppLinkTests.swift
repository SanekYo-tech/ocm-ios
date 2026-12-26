import Foundation
import XCTest
@testable import OpenCodeMobile

/// Links in the app's own scheme and files handed over by other apps.
final class AppLinkTests: XCTestCase {
    /// A folder outside the workspace, for the files that have to be copied.
    private var source: URL!
    /// Everything a test put under `Inbox/`.
    private var created: [URL] = []

    private var inbox: URL {
        AgentPaths.workspace.appendingPathComponent("Inbox", isDirectory: true)
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        source = FileManager.default.temporaryDirectory
            .appendingPathComponent("ocm-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        let fm = FileManager.default
        for url in created { try? fm.removeItem(at: url) }
        created = []
        try? fm.removeItem(at: source)
        source = nil
        // The folder itself is made by the code under test; an empty one is of no use.
        if inboxNames().isEmpty { try? fm.removeItem(at: inbox) }
        try super.tearDownWithError()
    }

    // MARK: - links

    func testParseHostsWithAndWithoutParameters() throws {
        let cases: [(link: String, expected: AppLink?)] = [
            ("ocm://run?text=hi", .run("hi")),
            ("opencodemobile://run?text=hi", .run("hi")),
            ("ocm://run", .newSession),
            ("ocm://prompt?text=hi", .draft("hi")),
            ("opencodemobile://prompt?text=hi", .draft("hi")),
            ("ocm://prompt", nil),
            ("ocm://new", .newSession),
            ("opencodemobile://new", .newSession),
            ("ocm://new?text=hi", .newSession),
            ("ocm://session?id=ses_1", .session("ses_1")),
            ("opencodemobile://session?id=ses_1", .session("ses_1")),
            ("ocm://session", nil)
        ]
        try assertParse(cases)
    }

    func testParseMatchesHostAndParametersCaseInsensitively() throws {
        let cases: [(link: String, expected: AppLink?)] = [
            ("OCM://RUN?TEXT=hi", .run("hi")),
            ("OpenCodeMobile://Prompt?Text=hi", .draft("hi")),
            ("ocm://SESSION?ID=ses_1", .session("ses_1")),
            ("ocm://NEW", .newSession)
        ]
        try assertParse(cases)
    }

    func testParseDecodesTheText() throws {
        let cases: [(link: String, expected: AppLink?)] = [
            ("ocm://run?text=%D0%BF%D1%80%D0%B8%D0%B2%D0%B5%D1%82", .run("привет")),
            ("ocm://prompt?text=%D0%BF%D1%80%D0%B8%D0%B2%D0%B5%D1%82%20%D0%BC%D0%B8%D1%80", .draft("привет мир")),
            ("ocm://run?text=%3F%26%3D", .run("?&=")),
            ("ocm://run?text=%0A%20%20hi%20%0A", .run("hi")),
            // `URLComponents` does not read `+` as a space: the text stays `a+b`.
            ("ocm://run?text=a+b", .run("a+b"))
        ]
        try assertParse(cases)
    }

    func testParseReadsTextFromTheFragmentQuery() throws {
        let cases: [(link: String, expected: AppLink?)] = [
            ("ocm://run#text=hi", .run("hi")),
            ("ocm://prompt#text=%D0%BF%D1%80%D0%B8%D0%B2%D0%B5%D1%82", .draft("привет")),
            // The query wins when both carry a text.
            ("ocm://run?text=here#text=there", .run("here")),
            // A query without a text gives way to the fragment.
            ("ocm://run?other=1#text=hi", .run("hi"))
        ]
        try assertParse(cases)
    }

    func testParseTextWithoutAHostIsADraft() throws {
        let cases: [(link: String, expected: AppLink?)] = [
            ("ocm://?text=hi", .draft("hi")),
            ("opencodemobile://?text=hi", .draft("hi")),
            ("ocm://?text=", nil),
            ("ocm://", nil)
        ]
        try assertParse(cases)
    }

    func testParseEmptyTextAndID() throws {
        let cases: [(link: String, expected: AppLink?)] = [
            ("ocm://run?text=", .newSession),
            ("ocm://run?text", .newSession),
            ("ocm://run?text=%20%0A", .newSession),
            ("ocm://run?other=hi", .newSession),
            ("ocm://prompt?text=", nil),
            ("ocm://prompt?text=%20%0A", nil),
            ("ocm://session?id=", nil),
            ("ocm://session?id=%20", nil),
            ("ocm://session?text=hi", nil)
        ]
        try assertParse(cases)
    }

    func testParseIgnoresWhatIsNotItsOwn() throws {
        let cases: [(link: String, expected: AppLink?)] = [
            ("https://opencode.ai/", nil),
            ("opencodemobile.example://run?text=hi", nil),
            ("ocm.example://run?text=hi", nil),
            ("ocm://unknown?text=hi", nil),
            ("ocm://sessions?id=ses_1", nil),
            ("file:///tmp/report.pdf", nil)
        ]
        try assertParse(cases)
    }

    func testParseCutsLongText() throws {
        // Characters, not bytes: `я` takes two of them.
        let cut = String(repeating: "я", count: AppLink.maxText)
        let long = cut + String(repeating: "я", count: 500)
        let cases: [(link: String, expected: AppLink?)] = [
            ("ocm://run?text=\(long)", .run(cut)),
            ("ocm://prompt?text=\(long)", .draft(cut))
        ]
        try assertParse(cases)
    }

    // MARK: - files

    func testIsFileTellsFilesFromLinks() throws {
        XCTAssertTrue(AppLink.isFile(URL(fileURLWithPath: "/tmp/report.pdf")))
        let link = try XCTUnwrap(URL(string: "ocm://run?text=hi"))
        XCTAssertFalse(AppLink.isFile(link))
        let web = try XCTUnwrap(URL(string: "https://opencode.ai/"))
        XCTAssertFalse(AppLink.isFile(web))
    }

    func testImportedFileIsCopiedIntoInbox() throws {
        let name = "ocm-test-\(UUID().uuidString).txt"
        let file = try write("первая версия", named: name)
        let first = inbox.appendingPathComponent(name)
        created.append(first)

        XCTAssertEqual(AppLink.importedFilePrompt(file), "Файл: Inbox/\(name)\n\n")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "первая версия")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "первая версия", "the original stays")

        // The same name again: the first file keeps its place and its contents.
        try write("вторая версия", named: name)
        let secondPrompt = try XCTUnwrap(AppLink.importedFilePrompt(file))
        XCTAssertTrue(secondPrompt.hasPrefix("Файл: Inbox/"), secondPrompt)
        XCTAssertTrue(secondPrompt.hasSuffix("-\(name)\n\n"), "a timestamp goes in front of the name")
        let second = copyFile(fromPrompt: secondPrompt)
        created.append(second)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "первая версия", "not overwritten")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "вторая версия")
        let copies = inboxNames().filter { $0 == name || $0.hasSuffix("-\(name)") }
        XCTAssertEqual(copies.count, 2, copies.joined(separator: ", "))
    }

    func testImportedFileInsideTheWorkspaceIsNotCopied() throws {
        let sandbox = try TestSandbox()
        defer { sandbox.remove() }
        let file = try sandbox.write("уже в рабочей папке", named: "note.txt")
        let before = inboxNames()

        XCTAssertEqual(AppLink.importedFilePrompt(file),
                       "Файл: \(sandbox.url.lastPathComponent)/note.txt\n\n")
        XCTAssertEqual(inboxNames(), before, "a file that is already in the workspace stays where it is")
        XCTAssertNil(AppLink.importedFilePrompt(sandbox.url), "a folder is not a file")
    }

    func testImportedNonFileIsIgnored() throws {
        let folder = source.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = try XCTUnwrap(URL(string: "ocm://run?text=hi"))
        let before = inboxNames()

        XCTAssertNil(AppLink.importedFilePrompt(folder))
        XCTAssertNil(AppLink.importedFilePrompt(source.appendingPathComponent("missing.txt")))
        XCTAssertNil(AppLink.importedFilePrompt(link))
        XCTAssertEqual(inboxNames(), before)
    }

    // MARK: - helpers

    /// Every `link` of the table must parse to `expected`.
    private func assertParse(_ cases: [(link: String, expected: AppLink?)],
                             file: StaticString = #filePath, line: UInt = #line) throws {
        for row in cases {
            let url = try XCTUnwrap(URL(string: row.link), row.link, file: file, line: line)
            XCTAssertEqual(AppLink.parse(url), row.expected, row.link, file: file, line: line)
        }
    }

    /// Names in `Inbox/`; an empty list while the folder does not exist.
    private func inboxNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: inbox.path)) ?? []
    }

    @discardableResult
    private func write(_ text: String, named name: String) throws -> URL {
        let file = source.appendingPathComponent(name)
        try Data(text.utf8).write(to: file, options: .atomic)
        return file
    }

    /// The copy a prompt points at (`Файл: <path inside the workspace>`).
    private func copyFile(fromPrompt prompt: String) -> URL {
        XCTAssertTrue(prompt.hasPrefix("Файл: ") && prompt.hasSuffix("\n\n"), prompt)
        let relative = prompt.dropFirst("Файл: ".count).dropLast(2)
        return AgentPaths.workspace.appendingPathComponent(String(relative))
    }
}
