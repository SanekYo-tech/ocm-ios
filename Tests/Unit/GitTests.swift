import Foundation
import XCTest
@testable import OpenCodeMobile

/// libgit2 behind the git shim. Everything stays inside the sandbox; nothing here
/// needs the network.
final class GitTests: XCTestCase {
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

    /// `git init` followed by a first commit of `a.txt` containing "one".
    private func makeRepo(message: String = "init") async throws {
        let initialized = try await runGit("git init", cwd: sandbox.url)
        XCTAssertEqual(initialized.code, ShellExitCode.ok, initialized.text)
        try sandbox.write("one\n", named: "a.txt")
        let add = try await runGit("git add a.txt", cwd: sandbox.url)
        XCTAssertEqual(add.code, ShellExitCode.ok, add.text)
        let commit = try await runGit("git commit -m \(message)", cwd: sandbox.url)
        XCTAssertEqual(commit.code, ShellExitCode.ok, commit.text)
    }

    /// A repository with one commit, to clone from.
    private func makeSourceRepository() async throws -> URL {
        let source = try sandbox.directory(named: "source")
        try Data("one\n".utf8).write(to: source.appendingPathComponent("a.txt"))
        for command in ["git init", "git add a.txt", "git commit -m init"] {
            let out = try await runGit(command, cwd: source)
            XCTAssertEqual(out.code, ShellExitCode.ok, out.text)
        }
        return source
    }

    func testInitAddCommitAndLog() async throws {
        let initialized = try await runGit("git init", cwd: sandbox.url)
        XCTAssertEqual(initialized.code, ShellExitCode.ok, initialized.text)
        XCTAssertTrue(initialized.text.contains("Initialized empty Git repository"), initialized.text)
        var isDirectory: ObjCBool = false
        let gitDirectory = sandbox.url.appendingPathComponent(".git").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: gitDirectory, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue, ".git must be a directory")

        let unborn = try await runGit("git log --oneline", cwd: sandbox.url)
        XCTAssertNotEqual(unborn.code, ShellExitCode.ok, unborn.text)
        XCTAssertTrue(unborn.text.contains("does not have any commits yet"), unborn.text)

        try sandbox.write("one\n", named: "a.txt")
        let add = try await runGit("git add a.txt", cwd: sandbox.url)
        XCTAssertEqual(add.code, ShellExitCode.ok, add.text)
        XCTAssertTrue(add.text.contains("added 1 path"), add.text)

        let commit = try await runGit("git commit -m init", cwd: sandbox.url)
        XCTAssertEqual(commit.code, ShellExitCode.ok, commit.text)
        XCTAssertTrue(commit.text.contains(" init"), commit.text)

        let log = try await runGit("git log --oneline", cwd: sandbox.url)
        XCTAssertEqual(log.code, ShellExitCode.ok, log.text)
        XCTAssertEqual(log.text.filter { $0 == "\n" }.count, 1, log.text)
        XCTAssertTrue(log.text.hasSuffix(" init\n"), log.text)
    }

    func testCommitAllLeavesACleanTree() async throws {
        try await makeRepo()
        try sandbox.write("two\n", named: "a.txt")
        let dirty = try await runGit("git status", cwd: sandbox.url)
        XCTAssertEqual(dirty.code, ShellExitCode.ok, dirty.text)
        XCTAssertTrue(dirty.text.contains("M a.txt"), dirty.text)

        let commit = try await runGit("git commit -am second", cwd: sandbox.url)
        XCTAssertEqual(commit.code, ShellExitCode.ok, commit.text)
        XCTAssertTrue(commit.text.contains("second"), commit.text)

        let clean = try await runGit("git status", cwd: sandbox.url)
        XCTAssertEqual(clean.code, ShellExitCode.ok, clean.text)
        XCTAssertTrue(clean.text.contains("nothing to commit, working tree clean"), clean.text)
    }

    func testCheckoutNewBranchOnAnUnbornHead() async throws {
        _ = try await runGit("git init", cwd: sandbox.url)
        let checkout = try await runGit("git checkout -b feat", cwd: sandbox.url)
        XCTAssertEqual(checkout.code, ShellExitCode.ok, checkout.text)
        XCTAssertTrue(checkout.text.contains("Switched to a new branch 'feat'"), checkout.text)

        let head = try await runGit("git rev-parse --abbrev-ref HEAD", cwd: sandbox.url)
        XCTAssertEqual(head.code, ShellExitCode.ok, head.text)
        XCTAssertEqual(head.text, "feat\n")

        try sandbox.write("one\n", named: "a.txt")
        _ = try await runGit("git add a.txt", cwd: sandbox.url)
        let commit = try await runGit("git commit -m first", cwd: sandbox.url)
        XCTAssertEqual(commit.code, ShellExitCode.ok, commit.text)
        XCTAssertTrue(commit.text.contains("[feat "), commit.text)
    }

    func testResetUnstagesAStagedFile() async throws {
        try await makeRepo()
        try sandbox.write("two\n", named: "b.txt")
        let add = try await runGit("git add b.txt", cwd: sandbox.url)
        XCTAssertEqual(add.code, ShellExitCode.ok, add.text)
        let staged = try await runGit("git status", cwd: sandbox.url)
        XCTAssertTrue(staged.text.contains("A  b.txt"), staged.text)

        let reset = try await runGit("git reset", cwd: sandbox.url)
        XCTAssertEqual(reset.code, ShellExitCode.ok, reset.text)
        let unstaged = try await runGit("git status", cwd: sandbox.url)
        XCTAssertTrue(unstaged.text.contains("?? b.txt"), unstaged.text)
        XCTAssertFalse(unstaged.text.contains("A  b.txt"), unstaged.text)
    }

    func testResetHardRestoresTheFile() async throws {
        try await makeRepo()
        try sandbox.write("changed\n", named: "a.txt")
        let reset = try await runGit("git reset --hard", cwd: sandbox.url)
        XCTAssertEqual(reset.code, ShellExitCode.ok, reset.text)
        XCTAssertTrue(reset.text.contains("HEAD is now at"), reset.text)
        XCTAssertEqual(try sandbox.contents(of: "a.txt"), "one\n")
    }

    func testBranchCreatesAndLists() async throws {
        try await makeRepo()
        let create = try await runGit("git branch feature", cwd: sandbox.url)
        XCTAssertEqual(create.code, ShellExitCode.ok, create.text)

        let list = try await runGit("git branch", cwd: sandbox.url)
        XCTAssertEqual(list.code, ShellExitCode.ok, list.text)
        XCTAssertTrue(list.text.contains("feature"), list.text)
        XCTAssertEqual(list.text.filter { $0 == "\n" }.count, 2, list.text)
    }

    func testCommitWithoutAMessageFails() async throws {
        try await makeRepo()
        try sandbox.write("two\n", named: "a.txt")
        let short = try await runGit("git commit -am", cwd: sandbox.url)
        XCTAssertEqual(short.code, ShellExitCode.general, short.text)
        XCTAssertTrue(short.text.contains("requires a value"), short.text)

        let bare = try await runGit("git commit -a", cwd: sandbox.url)
        XCTAssertEqual(bare.code, ShellExitCode.general, bare.text)
        XCTAssertTrue(bare.text.contains("interactive commit is not supported"), bare.text)
    }

    func testShallowCloneIsRefusedWithoutAnyNetwork() async throws {
        let out = try await runGit("git clone --depth 1 https://example.invalid/repo.git", cwd: sandbox.url)
        XCTAssertEqual(out.code, ShellExitCode.general, out.text)
        XCTAssertTrue(out.text.contains("shallow clone (--depth) is not supported"), out.text)
        XCTAssertFalse(sandbox.exists("repo"), "nothing may be cloned")
    }

    func testCloneOfALocalPathWorksWithoutNetwork() async throws {
        let source = try await makeSourceRepository()
        let destination = sandbox.url.appendingPathComponent("clone", isDirectory: true)
        let clone = try await runGit("git clone \(source.path) \(destination.path)", cwd: sandbox.url)
        XCTAssertEqual(clone.code, ShellExitCode.ok, clone.text)
        XCTAssertTrue(clone.text.contains("Cloned"), clone.text)

        let copied = try String(contentsOf: destination.appendingPathComponent("a.txt"), encoding: .utf8)
        XCTAssertEqual(copied, "one\n")
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent(".git").path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue, "the clone must carry its repository")

        let log = try await runGit("git log --oneline", cwd: destination)
        XCTAssertEqual(log.code, ShellExitCode.ok, log.text)
        XCTAssertTrue(log.text.hasSuffix(" init\n"), log.text)
    }

    func testCloneOfAFileURLWorksWithoutNetwork() async throws {
        let source = try await makeSourceRepository()
        let clone = try await runGit("git clone file://\(source.path) clone2", cwd: sandbox.url)
        XCTAssertEqual(clone.code, ShellExitCode.ok, clone.text)
        XCTAssertEqual(try sandbox.contents(of: "clone2/a.txt"), "one\n")
    }

    func testCommandDetection() {
        XCTAssertTrue(OCMGitIsCommand("git status"))
        XCTAssertTrue(OCMGitIsCommand("  git -C /tmp log"))
        XCTAssertFalse(OCMGitIsCommand("status"))
        XCTAssertFalse(OCMGitIsCommand("gitk log"))
    }
}
