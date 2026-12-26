import Foundation
import Security
import XCTest
@testable import OpenCodeMobile

/// Files, workspace containment and the Keychain.
final class StorageTests: XCTestCase {
    private var sandbox: TestSandbox!

    override func setUpWithError() throws {
        try super.setUpWithError()
        sandbox = try TestSandbox()
    }

    override func tearDownWithError() throws {
        sandbox?.remove()
        sandbox = nil
        try super.tearDownWithError()
    }

    // MARK: EditorFileIO

    func testEditorFileIORoundTrip() async throws {
        let file = sandbox.url.appendingPathComponent("note.md")
        let text = "Заметка\nвторая строка 🌍\n"
        try EditorFileIO.write(text, to: file)

        let contents = try await EditorFileIO.read(file)
        XCTAssertEqual(contents.text, text)
        XCTAssertTrue(contents.isText)
        XCTAssertNotNil(contents.modified)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
    }

    func testEditorFileIOFlagsWhatItCannotEdit() async throws {
        let binary = sandbox.url.appendingPathComponent("blob.bin")
        try Data([0xFF, 0xFE, 0xFD, 0xFC]).write(to: binary)
        let blob = try await EditorFileIO.read(binary)
        XCTAssertFalse(blob.isText, "invalid UTF-8 is not text")
        XCTAssertEqual(blob.text, "")

        let large = sandbox.url.appendingPathComponent("large.log")
        try Data(repeating: 0x61, count: 2_000_001).write(to: large)
        let big = try await EditorFileIO.read(large)
        XCTAssertFalse(big.isText, "files above the size limit are not edited")
        XCTAssertEqual(big.text, "")

        do {
            _ = try await EditorFileIO.read(sandbox.url.appendingPathComponent("missing.txt"))
            XCTFail("reading a missing file must throw")
        } catch {
            // expected
        }
    }

    // MARK: AgentPaths

    func testResolveKeepsPathsInsideTheWorkspace() {
        let workspace = AgentPaths.workspace

        XCTAssertNil(AgentPaths.resolve(workspace.path + "/../Library"), "a `..` escape must be refused")
        XCTAssertNil(AgentPaths.resolve("../../etc"))
        XCTAssertEqual(AgentPaths.resolve("sub/../file.txt")?.path,
                       workspace.appendingPathComponent("file.txt").path)

        XCTAssertEqual(AgentPaths.resolve(""), workspace)
        XCTAssertEqual(AgentPaths.resolve("/"), workspace)
        XCTAssertEqual(AgentPaths.resolve("/etc/passwd"), workspace.appendingPathComponent("etc/passwd"),
                       "other absolute paths are taken relative to the workspace")

        XCTAssertEqual(AgentPaths.relative(workspace.appendingPathComponent("sub/file.txt")), "sub/file.txt")
        XCTAssertEqual(AgentPaths.relative(workspace), "")
    }

    // MARK: Keychain

    func testKeychainRoundTrip() throws {
        let key = "ocm.tests.probe.\(UUID().uuidString)"
        let value = "probe-\(UUID().uuidString)"
        defer { Keychain.set(key, "") }

        let status = Keychain.set(key, value)
        if status == errSecMissingEntitlement || status == errSecNotAvailable {
            throw XCTSkip("the Keychain is not available to this process (OSStatus \(status))")
        }
        XCTAssertEqual(status, errSecSuccess, Keychain.lastError ?? "the Keychain write failed")
        XCTAssertEqual(Keychain.get(key), value)

        XCTAssertEqual(Keychain.set(key, ""), errSecSuccess, Keychain.lastError ?? "the Keychain delete failed")
        XCTAssertNil(Keychain.get(key))
    }
}
