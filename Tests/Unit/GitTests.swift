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

    // MARK: - remotes without a network

    /// A bare repository, as a server holds it: the `.git` directory of a fresh repository,
    /// moved to the top level and marked bare in its configuration. The shim has no
    /// `git init --bare`, and a server never has a checked-out branch to protect.
    private func makeBareRemote() async throws -> URL {
        let seed = try await makeSourceRepository()
        let bare = sandbox.url.appendingPathComponent("remote.git", isDirectory: true)
        try FileManager.default.copyItem(at: seed.appendingPathComponent(".git"), to: bare)
        let config = bare.appendingPathComponent("config")
        let text = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(text.contains("bare = false"), "libgit2 wrote an unexpected configuration:\n\(text)")
        try text.replacingOccurrences(of: "bare = false", with: "bare = true")
            .write(to: config, atomically: true, encoding: .utf8)
        return bare
    }

    /// Two clones of one bare "server": two people working on the same project.
    private func makeTwoClones() async throws -> (remote: URL, first: URL, second: URL) {
        let remote = try await makeBareRemote()
        let first = sandbox.url.appendingPathComponent("first", isDirectory: true)
        let second = sandbox.url.appendingPathComponent("second", isDirectory: true)
        for target in [first, second] {
            let clone = try await runGit("git clone \(remote.path) \(target.path)", cwd: sandbox.url)
            XCTAssertEqual(clone.code, ShellExitCode.ok, clone.text)
        }
        return (remote, first, second)
    }

    private func commit(_ file: String, _ text: String, message: String, in repository: URL) async throws {
        try Data(text.utf8).write(to: repository.appendingPathComponent(file))
        for command in ["git add \(file)", "git commit -m \(message)"] {
            let out = try await runGit(command, cwd: repository)
            XCTAssertEqual(out.code, ShellExitCode.ok, out.text)
        }
    }

    private func contents(_ file: String, in repository: URL) throws -> String {
        try String(contentsOf: repository.appendingPathComponent(file), encoding: .utf8)
    }

    /// What the repositories look like when an assertion is about to fail: branch, tips,
    /// history and the files in `.git` that tell of an operation in progress. Written to the
    /// process log with NSLog, line by line: xcodebuild cuts long assertion messages short.
    private func diagnose(_ repos: [URL]) async -> String {
        for repo in repos {
            var parts: [String] = ["== \(repo.lastPathComponent)"]
            for command in ["git status", "git rev-parse HEAD", "git rev-parse origin/master", "git log --oneline"] {
                if let out = try? await runGit(command, cwd: repo) {
                    let text = out.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " | ")
                    parts.append("\(command): \(text)")
                }
            }
            let dotGit = repo.appendingPathComponent(".git")
            if let names = try? FileManager.default.contentsOfDirectory(atPath: dotGit.path) {
                parts.append(".git: " + names.sorted().joined(separator: ","))
            } else {
                parts.append(".git: (not a directory)")
            }
            for name in ["MERGE_HEAD", "FETCH_HEAD", "ORIG_HEAD"] {
                let file = dotGit.appendingPathComponent(name)
                if let data = FileManager.default.contents(atPath: file.path), let text = String(data: data, encoding: .utf8) {
                    parts.append("\(name): \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
                }
            }
            for part in parts { NSLog("[git test] %@", part) }
        }
        return "\n(the repositories are listed in the process log as [git test])"
    }

    func testPushCarriesACommitToTheServer() async throws {
        let (remote, first, second) = try await makeTwoClones()
        try await commit("b.txt", "two\n", message: "second", in: first)
        let push = try await runGit("git push", cwd: first)
        let context = push.code == ShellExitCode.ok ? "" : await diagnose([first, remote])
        XCTAssertEqual(push.code, ShellExitCode.ok, push.text + context)
        XCTAssertTrue(push.text.contains("master -> master"), push.text)

        // The server has the commit: a clone made now starts from it.
        let third = sandbox.url.appendingPathComponent("third", isDirectory: true)
        let clone = try await runGit("git clone \(remote.path) \(third.path)", cwd: sandbox.url)
        XCTAssertEqual(clone.code, ShellExitCode.ok, clone.text)
        XCTAssertEqual(try contents("b.txt", in: third), "two\n")

        // With the tips equal there is nothing to send, and that is no error.
        let idle = try await runGit("git push", cwd: first)
        XCTAssertEqual(idle.code, ShellExitCode.ok, idle.text)
        XCTAssertTrue(idle.text.contains("up-to-date"), idle.text)
    }

    /// A clone that has not seen the server's new commits is refused, in git's words; once it
    /// has fetched them it is merely behind, and is refused again. Nothing reaches the server.
    func testPushFromAStaleCloneIsRefused() async throws {
        let (remote, first, second) = try await makeTwoClones()
        try await commit("b.txt", "two\n", message: "second", in: first)
        let push = try await runGit("git push", cwd: first)
        XCTAssertEqual(push.code, ShellExitCode.ok, push.text)

        let blind = try await runGit("git push", cwd: second)
        XCTAssertNotEqual(blind.code, ShellExitCode.ok, blind.text)
        XCTAssertTrue(blind.text.contains("fetch first"), blind.text)

        let fetch = try await runGit("git fetch", cwd: second)
        XCTAssertEqual(fetch.code, ShellExitCode.ok, fetch.text)
        let behind = try await runGit("git push", cwd: second)
        XCTAssertNotEqual(behind.code, ShellExitCode.ok, behind.text)
        XCTAssertTrue(behind.text.contains("non-fast-forward"), behind.text)
        XCTAssertTrue(behind.text.contains("behind its remote counterpart"), behind.text)

        // The server kept the commit it was given.
        let third = sandbox.url.appendingPathComponent("third", isDirectory: true)
        let clone = try await runGit("git clone \(remote.path) \(third.path)", cwd: sandbox.url)
        XCTAssertEqual(clone.code, ShellExitCode.ok, clone.text)
        XCTAssertEqual(try contents("b.txt", in: third), "two\n")
        XCTAssertEqual(try contents("a.txt", in: third), "one\n")
    }

    func testFetchMovesTheTrackingBranchAndPullFastForwards() async throws {
        let (_, first, second) = try await makeTwoClones()
        try await commit("b.txt", "two\n", message: "second", in: first)
        let push = try await runGit("git push", cwd: first)
        XCTAssertEqual(push.code, ShellExitCode.ok, push.text)

        // A fetch only moves the tracking branch; the working copy waits.
        let fetch = try await runGit("git fetch", cwd: second)
        XCTAssertEqual(fetch.code, ShellExitCode.ok, fetch.text)
        XCTAssertTrue(fetch.text.contains("-> origin/master"), fetch.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.appendingPathComponent("b.txt").path))

        let pull = try await runGit("git pull", cwd: second)
        let context = pull.code == ShellExitCode.ok ? "" : await diagnose([second, first])
        XCTAssertEqual(pull.code, ShellExitCode.ok, pull.text + context)
        XCTAssertTrue(pull.text.contains("Fast-forward"), pull.text)
        XCTAssertEqual(try contents("b.txt", in: second), "two\n")

        let again = try await runGit("git pull", cwd: second)
        XCTAssertEqual(again.code, ShellExitCode.ok, again.text)
        XCTAssertTrue(again.text.contains("Already up to date"), again.text)
    }

    func testPushIsRefusedOnceTheServerMovedOn() async throws {
        let (_, first, second) = try await makeTwoClones()
        try await commit("c.txt", "three\n", message: "three", in: second)
        try await commit("d.txt", "four\n", message: "four", in: first)
        let ahead = try await runGit("git push", cwd: first)
        XCTAssertEqual(ahead.code, ShellExitCode.ok, ahead.text)

        // The other clone sees the server before pushing again, as anyone does after a
        // refusal: now it pushes a history the server knows nothing about, and is refused.
        let fetched = try await runGit("git fetch", cwd: second)
        XCTAssertEqual(fetched.code, ShellExitCode.ok, fetched.text)
        let behind = try await runGit("git push", cwd: second)
        XCTAssertNotEqual(behind.code, ShellExitCode.ok, behind.text)
        XCTAssertTrue(behind.text.contains("non-fast-forward"), behind.text)

        // Both sides moved: the histories have diverged, which the shim does not reconcile.
        let pull = try await runGit("git pull", cwd: second)
        XCTAssertNotEqual(pull.code, ShellExitCode.ok, pull.text)
        XCTAssertTrue(pull.text.contains("diverged"), pull.text)
        // The local commit and its file are still there.
        XCTAssertEqual(try contents("c.txt", in: second), "three\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.appendingPathComponent("d.txt").path))
    }

    func testPullRefusesToOverwriteUncommittedChanges() async throws {
        let (_, first, second) = try await makeTwoClones()
        // The same file changes on both sides; here it is not even committed.
        try await commit("a.txt", "server\n", message: "server", in: first)
        let push = try await runGit("git push", cwd: first)
        XCTAssertEqual(push.code, ShellExitCode.ok, push.text)
        try Data("local\n".utf8).write(to: second.appendingPathComponent("a.txt"))

        let pull = try await runGit("git pull", cwd: second)
        XCTAssertNotEqual(pull.code, ShellExitCode.ok, pull.text)
        XCTAssertTrue(pull.text.contains("would be overwritten by merge"), pull.text)
        XCTAssertTrue(pull.text.contains("a.txt"), pull.text)
        XCTAssertEqual(try contents("a.txt", in: second), "local\n", "nothing of the local edit may be lost")
    }
}
