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
    // MARK: - options and output formats

    /// `git -c user.name=... -c user.email=... commit`: the author of the new commit. `-c`
    /// wins over the configuration, which wins over the fallback identity, and `-c` is good
    /// for the one command it was given with.
    func testCommitAuthorComesFromDashCOptions() async throws {
        try await makeRepo()
        // Nothing is configured: the first commit carries the fallback identity.
        let first = try await runGit("git log -n 1", cwd: sandbox.url)
        XCTAssertEqual(first.code, ShellExitCode.ok, first.text)
        XCTAssertTrue(first.text.contains("Author: OpenCode <opencode@ios.local>\n"), first.text)

        // The configuration wins over the fallback, and a key reads back as it was set.
        for command in ["git config user.name \"Config Name\"", "git config user.email config@example.com"] {
            let set = try await runGit(command, cwd: sandbox.url)
            XCTAssertEqual(set.code, ShellExitCode.ok, set.text)
        }
        let read = try await runGit("git config user.name", cwd: sandbox.url)
        XCTAssertEqual(read.code, ShellExitCode.ok, read.text)
        XCTAssertEqual(read.text, "Config Name\n", read.text)
        try sandbox.write("two\n", named: "b.txt")
        let addB = try await runGit("git add b.txt", cwd: sandbox.url)
        XCTAssertEqual(addB.code, ShellExitCode.ok, addB.text)
        let configured = try await runGit("git commit -m configured", cwd: sandbox.url)
        XCTAssertEqual(configured.code, ShellExitCode.ok, configured.text)
        XCTAssertFalse(configured.text.contains("hint: no user.name"), configured.text)
        let configuredLog = try await runGit("git log -n 1", cwd: sandbox.url)
        XCTAssertEqual(configuredLog.code, ShellExitCode.ok, configuredLog.text)
        XCTAssertTrue(configuredLog.text.contains("Author: Config Name <config@example.com>\n"), configuredLog.text)

        // `-c` wins over the configuration.
        try sandbox.write("three\n", named: "c.txt")
        let addC = try await runGit("git add c.txt", cwd: sandbox.url)
        XCTAssertEqual(addC.code, ShellExitCode.ok, addC.text)
        let named = try await runGit("git -c user.name=A -c user.email=a@b commit -m named", cwd: sandbox.url)
        XCTAssertEqual(named.code, ShellExitCode.ok, named.text)
        XCTAssertFalse(named.text.contains("hint: no user.name"), named.text)
        let namedLog = try await runGit("git log -n 1", cwd: sandbox.url)
        XCTAssertEqual(namedLog.code, ShellExitCode.ok, namedLog.text)
        XCTAssertTrue(namedLog.text.contains("Author: A <a@b>\n"), namedLog.text)

        // `-c` lasted one command: the next commit takes the configured identity again.
        try sandbox.write("four\n", named: "d.txt")
        let addD = try await runGit("git add d.txt", cwd: sandbox.url)
        XCTAssertEqual(addD.code, ShellExitCode.ok, addD.text)
        let again = try await runGit("git commit -m again", cwd: sandbox.url)
        XCTAssertEqual(again.code, ShellExitCode.ok, again.text)
        XCTAssertFalse(again.text.contains("hint: no user.name"), again.text)
        let againLog = try await runGit("git log -n 1", cwd: sandbox.url)
        XCTAssertTrue(againLog.text.contains("Author: Config Name <config@example.com>\n"), againLog.text)
    }

    /// `git -c user.name commit`: a key without `=` is a boolean to git and has no string
    /// value, which is git's "missing value" error. Nothing is committed.
    func testCommitRefusesADashCKeyWithoutAValue() async throws {
        try await makeRepo()
        try sandbox.write("two\n", named: "a.txt")
        let add = try await runGit("git add a.txt", cwd: sandbox.url)
        XCTAssertEqual(add.code, ShellExitCode.ok, add.text)

        let refused = try await runGit("git -c user.name commit -m x", cwd: sandbox.url)
        XCTAssertNotEqual(refused.code, ShellExitCode.ok, refused.text)
        XCTAssertTrue(refused.text.contains("missing value for 'user.name'"), refused.text)
        let log = try await runGit("git log --oneline", cwd: sandbox.url)
        XCTAssertEqual(log.code, ShellExitCode.ok, log.text)
        XCTAssertEqual(log.text.filter { $0 == "\n" }.count, 1, log.text)

        // The key is found whatever its case.
        let upper = try await runGit("git -c USER.name commit -m x", cwd: sandbox.url)
        XCTAssertNotEqual(upper.code, ShellExitCode.ok, upper.text)
        XCTAssertTrue(upper.text.contains("missing value for 'user.name'"), upper.text)

        // Of two pairs for one key the last wins, whatever their case; other keys are kept
        // and change nothing.
        let last = try await runGit("git -c user.name=X -c USER.name=Y -c user.email=a@b -c core.editor=vi commit -m named", cwd: sandbox.url)
        XCTAssertEqual(last.code, ShellExitCode.ok, last.text)
        XCTAssertFalse(last.text.contains("hint: no user.name"), last.text)
        let namedLog = try await runGit("git log -n 1", cwd: sandbox.url)
        XCTAssertTrue(namedLog.text.contains("Author: Y <a@b>\n"), namedLog.text)
    }

    /// `git diff --stat` for the working tree and for the staged changes, and `git log --stat`
    /// per commit: a line per file, then the summary.
    func testStatOfDiffAndLog() async throws {
        try await makeRepo()
        try sandbox.write("one\ntwo\nthree\n", named: "a.txt")
        let unstaged = try await runGit("git diff --stat", cwd: sandbox.url)
        XCTAssertEqual(unstaged.code, ShellExitCode.ok, unstaged.text)
        XCTAssertEqual(unstaged.text, " a.txt | 2 ++\n 1 file changed, 2 insertions(+)\n", unstaged.text)

        // Nothing staged yet: nothing for the diffstat to say.
        let before = try await runGit("git diff --cached --stat", cwd: sandbox.url)
        XCTAssertEqual(before.code, ShellExitCode.ok, before.text)
        XCTAssertEqual(before.text, "", before.text)

        let add = try await runGit("git add a.txt", cwd: sandbox.url)
        XCTAssertEqual(add.code, ShellExitCode.ok, add.text)
        let staged = try await runGit("git diff --cached --stat", cwd: sandbox.url)
        XCTAssertEqual(staged.code, ShellExitCode.ok, staged.text)
        XCTAssertEqual(staged.text, " a.txt | 2 ++\n 1 file changed, 2 insertions(+)\n", staged.text)
        // Staged changes are no longer unstaged ones.
        let clean = try await runGit("git diff --stat", cwd: sandbox.url)
        XCTAssertEqual(clean.code, ShellExitCode.ok, clean.text)
        XCTAssertEqual(clean.text, "", clean.text)

        let commit = try await runGit("git commit -m second", cwd: sandbox.url)
        XCTAssertEqual(commit.code, ShellExitCode.ok, commit.text)
        let log = try await runGit("git log --stat", cwd: sandbox.url)
        XCTAssertEqual(log.code, ShellExitCode.ok, log.text)
        XCTAssertTrue(log.text.contains(" a.txt | 2 ++\n 1 file changed, 2 insertions(+)\n"), log.text)
        XCTAssertTrue(log.text.contains(" a.txt | 1 +\n 1 file changed, 1 insertion(+)\n"), log.text)
        XCTAssertEqual(log.text.components(separatedBy: " file changed").count - 1, 2, log.text)
    }

    /// `git show` is `git log -p -1` of HEAD: the commit header, then its patch. `--stat`
    /// puts the diffstat in front of the patch, and a revision names another commit.
    func testShowPrintsTheCommitAndItsPatch() async throws {
        try await makeRepo()
        let show = try await runGit("git show", cwd: sandbox.url)
        XCTAssertEqual(show.code, ShellExitCode.ok, show.text)
        XCTAssertTrue(show.text.hasPrefix("commit "), show.text)
        XCTAssertTrue(show.text.contains("\nAuthor: OpenCode <opencode@ios.local>\n\n    init\n\n"), show.text)
        XCTAssertTrue(show.text.contains("diff --git a/a.txt b/a.txt\n"), show.text)
        XCTAssertTrue(show.text.hasSuffix("+one\n"), show.text)
        let patch = try await runGit("git log -p -1", cwd: sandbox.url)
        XCTAssertEqual(show.text, patch.text)

        let withStat = try await runGit("git show --stat", cwd: sandbox.url)
        XCTAssertEqual(withStat.code, ShellExitCode.ok, withStat.text)
        XCTAssertTrue(withStat.text.contains(" a.txt | 1 +\n 1 file changed, 1 insertion(+)\n"), withStat.text)
        XCTAssertTrue(withStat.text.contains("diff --git a/a.txt b/a.txt\n"), withStat.text)

        // The revision names the commit to show.
        try sandbox.write("one\ntwo\n", named: "a.txt")
        let add = try await runGit("git add a.txt", cwd: sandbox.url)
        XCTAssertEqual(add.code, ShellExitCode.ok, add.text)
        let committed = try await runGit("git commit -m second", cwd: sandbox.url)
        XCTAssertEqual(committed.code, ShellExitCode.ok, committed.text)
        let first = try await runGit("git show HEAD~1", cwd: sandbox.url)
        XCTAssertEqual(first.code, ShellExitCode.ok, first.text)
        XCTAssertTrue(first.text.contains("\n\n    init\n\n"), first.text)
        XCTAssertFalse(first.text.contains("+two"), first.text)
        // HEAD is the second commit now, with its added line marked as such.
        let head = try await runGit("git show", cwd: sandbox.url)
        XCTAssertEqual(head.code, ShellExitCode.ok, head.text)
        XCTAssertTrue(head.text.contains("\n one\n+two\n"), head.text)

        // Unknown flags are refused like those of every other command.
        let unknown = try await runGit("git show --name-only", cwd: sandbox.url)
        XCTAssertNotEqual(unknown.code, ShellExitCode.ok, unknown.text)
        XCTAssertTrue(unknown.text.contains("unsupported argument: --name-only"), unknown.text)
    }

    /// A patch is a patch: every context, added and deleted line starts with its marker, in
    /// `git diff`, `git diff --cached`, `git log -p` and `git show`.
    func testPatchesCarryTheMarkerOfEveryLine() async throws {
        try await makeRepo()
        try sandbox.write("one\ntwo\n", named: "a.txt")
        // No newline at the end of this one: git notes that on a line of its own.
        try sandbox.write("x", named: "n.txt")
        let add = try await runGit("git add a.txt n.txt", cwd: sandbox.url)
        XCTAssertEqual(add.code, ShellExitCode.ok, add.text)

        let staged = try await runGit("git diff --cached", cwd: sandbox.url)
        XCTAssertEqual(staged.code, ShellExitCode.ok, staged.text)
        XCTAssertTrue(staged.text.contains("@@ -1 +1,2 @@\n one\n+two\n"), staged.text)
        XCTAssertTrue(staged.text.hasSuffix("+x\n\\ No newline at end of file\n"), staged.text)

        let commit = try await runGit("git commit -m second", cwd: sandbox.url)
        XCTAssertEqual(commit.code, ShellExitCode.ok, commit.text)
        let show = try await runGit("git show", cwd: sandbox.url)
        XCTAssertEqual(show.code, ShellExitCode.ok, show.text)
        XCTAssertTrue(show.text.contains("\n one\n+two\n"), show.text)
        XCTAssertTrue(show.text.hasSuffix("+x\n\\ No newline at end of file\n"), show.text)
        let log = try await runGit("git log -p -n 1", cwd: sandbox.url)
        XCTAssertEqual(log.text, show.text)

        // A deleted line keeps its marker too.
        try sandbox.write("ONE\ntwo\n", named: "a.txt")
        let diff = try await runGit("git diff", cwd: sandbox.url)
        XCTAssertEqual(diff.code, ShellExitCode.ok, diff.text)
        XCTAssertTrue(diff.text.contains("@@ -1,2 +1,2 @@\n-one\n+ONE\n two\n"), diff.text)
    }

    /// `git reset <path>` and `git reset -- <path>` bring the paths of the index back to
    /// HEAD: a tracked file stays tracked, a new one becomes untracked, and with a revision
    /// and no mode HEAD moves and the working tree stays.
    func testResetOfAPathRestoresTheIndexEntry() async throws {
        try await makeRepo()
        try sandbox.write("one\ntwo\n", named: "a.txt")
        try sandbox.write("new\n", named: "b.txt")
        let add = try await runGit("git add a.txt b.txt", cwd: sandbox.url)
        XCTAssertEqual(add.code, ShellExitCode.ok, add.text)

        let reset = try await runGit("git reset a.txt", cwd: sandbox.url)
        XCTAssertEqual(reset.code, ShellExitCode.ok, reset.text)
        var status = try await runGit("git status", cwd: sandbox.url)
        XCTAssertEqual(status.code, ShellExitCode.ok, status.text)
        XCTAssertTrue(status.text.contains(" M a.txt\n"), status.text)
        XCTAssertFalse(status.text.contains("?? a.txt"), status.text)
        XCTAssertTrue(status.text.contains("A  b.txt"), status.text)

        let dashed = try await runGit("git reset -- b.txt", cwd: sandbox.url)
        XCTAssertEqual(dashed.code, ShellExitCode.ok, dashed.text)
        status = try await runGit("git status", cwd: sandbox.url)
        XCTAssertTrue(status.text.contains("?? b.txt\n"), status.text)
        XCTAssertFalse(status.text.contains("A  b.txt"), status.text)
        XCTAssertEqual(try sandbox.contents(of: "b.txt"), "new\n")

        // `--soft` moves HEAD and leaves the index and the working tree alone.
        let commit = try await runGit("git commit -am second", cwd: sandbox.url)
        XCTAssertEqual(commit.code, ShellExitCode.ok, commit.text)
        let soft = try await runGit("git reset --soft HEAD~1", cwd: sandbox.url)
        XCTAssertEqual(soft.code, ShellExitCode.ok, soft.text)
        let history = try await runGit("git log --oneline", cwd: sandbox.url)
        XCTAssertEqual(history.text.filter { $0 == "\n" }.count, 1, history.text)
        XCTAssertEqual(try sandbox.contents(of: "a.txt"), "one\ntwo\n")
        let mixed = try await runGit("git reset --hard HEAD", cwd: sandbox.url)
        XCTAssertEqual(mixed.code, ShellExitCode.ok, mixed.text)

        // Nothing to restore to while HEAD is unborn: the entry simply goes.
        let fresh = try sandbox.directory(named: "fresh")
        let initialized = try await runGit("git init", cwd: fresh)
        XCTAssertEqual(initialized.code, ShellExitCode.ok, initialized.text)
        try Data("one\n".utf8).write(to: fresh.appendingPathComponent("a.txt"))
        let staged = try await runGit("git add a.txt", cwd: fresh)
        XCTAssertEqual(staged.code, ShellExitCode.ok, staged.text)
        let unborn = try await runGit("git reset -- a.txt", cwd: fresh)
        XCTAssertEqual(unborn.code, ShellExitCode.ok, unborn.text)
        let untracked = try await runGit("git status", cwd: fresh)
        XCTAssertEqual(untracked.code, ShellExitCode.ok, untracked.text)
        XCTAssertTrue(untracked.text.contains("?? a.txt"), untracked.text)
    }

    // MARK: - repository discovery

    /// From a subfolder of the repository the commands find it without `cd`. A path on the
    /// command line is relative to the current directory, and `git status` prints its paths
    /// that way too (status.relativePaths); the porcelain format does not.
    func testCommandsFromASubfolderFindTheRepository() async throws {
        try await makeRepo()
        let sub = try sandbox.directory(named: "sub")
        try Data("two\n".utf8).write(to: sub.appendingPathComponent("b.txt"))
        try sandbox.write("changed\n", named: "a.txt")
        try sandbox.write("untracked\n", named: "d.txt")

        let status = try await runGit("git status", cwd: sub)
        XCTAssertEqual(status.code, ShellExitCode.ok, status.text)
        XCTAssertTrue(status.text.contains(" M ../a.txt\n"), status.text)
        XCTAssertTrue(status.text.contains("?? b.txt\n"), status.text)
        XCTAssertTrue(status.text.contains("?? ../d.txt\n"), status.text)
        XCTAssertFalse(status.text.contains("sub/"), status.text)

        let porcelain = try await runGit("git status --porcelain", cwd: sub)
        XCTAssertEqual(porcelain.code, ShellExitCode.ok, porcelain.text)
        XCTAssertTrue(porcelain.text.contains(" M a.txt\n"), porcelain.text)
        XCTAssertTrue(porcelain.text.contains("?? sub/b.txt\n"), porcelain.text)

        // Paths typed from the subfolder are staged under their repository-relative names.
        for command in ["git add b.txt", "git add .", "git add ../a.txt"] {
            let add = try await runGit(command, cwd: sub)
            XCTAssertEqual(add.code, ShellExitCode.ok, add.text)
        }
        let staged = try await runGit("git status", cwd: sandbox.url)
        XCTAssertEqual(staged.code, ShellExitCode.ok, staged.text)
        XCTAssertTrue(staged.text.contains("A  sub/b.txt\n"), staged.text)
        XCTAssertTrue(staged.text.contains("M  a.txt\n"), staged.text)
        // `.` stayed inside the subfolder: the file at the root is still untracked.
        XCTAssertTrue(staged.text.contains("?? d.txt\n"), staged.text)
        XCTAssertFalse(staged.text.contains("A  d.txt"), staged.text)

        let log = try await runGit("git log --oneline", cwd: sub)
        XCTAssertEqual(log.code, ShellExitCode.ok, log.text)
        XCTAssertTrue(log.text.hasSuffix(" init\n"), log.text)
        let commit = try await runGit("git commit -m fromSubfolder", cwd: sub)
        XCTAssertEqual(commit.code, ShellExitCode.ok, commit.text)
        let history = try await runGit("git log --oneline", cwd: sandbox.url)
        XCTAssertEqual(history.code, ShellExitCode.ok, history.text)
        XCTAssertEqual(history.text.filter { $0 == "\n" }.count, 2, history.text)
        XCTAssertTrue(history.text.contains(" fromSubfolder\n"), history.text)

        // A diffstat names paths the way git does, relative to the repository whatever the
        // current directory is (diff.relative is off).
        try Data("two\nmore\n".utf8).write(to: sub.appendingPathComponent("b.txt"))
        let stat = try await runGit("git diff --stat", cwd: sub)
        XCTAssertEqual(stat.code, ShellExitCode.ok, stat.text)
        XCTAssertEqual(stat.text, " sub/b.txt | 1 +\n 1 file changed, 1 insertion(+)\n", stat.text)
    }

    /// A path outside the repository is refused before anything is staged: git's message,
    /// and its exit status of a fatal error, 128.
    func testAddOutsideTheRepositoryIsRefused() async throws {
        let repo = try sandbox.directory(named: "repo")
        try Data("one\n".utf8).write(to: repo.appendingPathComponent("a.txt"))
        for command in ["git init", "git add a.txt", "git commit -m init"] {
            let out = try await runGit(command, cwd: repo)
            XCTAssertEqual(out.code, ShellExitCode.ok, out.text)
        }
        let outside = try sandbox.write("outside\n", named: "outside.txt")
        let root = try await runGit("git rev-parse --show-toplevel", cwd: repo)
        XCTAssertEqual(root.code, ShellExitCode.ok, root.text)
        let toplevel = root.text.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertFalse(toplevel.isEmpty)

        let relative = try await runGit("git add ../outside.txt", cwd: repo)
        XCTAssertEqual(relative.code, 128, relative.text)
        XCTAssertEqual(relative.text,
                       "fatal: ../outside.txt: '../outside.txt' is outside repository at '\(toplevel)'\n", relative.text)

        let absolute = try await runGit("git add \(outside.path)", cwd: repo)
        XCTAssertEqual(absolute.code, 128, absolute.text)
        XCTAssertEqual(absolute.text,
                       "fatal: \(outside.path): '\(outside.path)' is outside repository at '\(toplevel)'\n", absolute.text)

        let status = try await runGit("git status", cwd: repo)
        XCTAssertEqual(status.code, ShellExitCode.ok, status.text)
        XCTAssertTrue(status.text.contains("nothing to commit, working tree clean"), status.text)
    }

    /// `git rev-parse --show-toplevel` from a subfolder names the repository's root, not
    /// the current directory.
    func testRevParseFromASubfolderPrintsTheRoot() async throws {
        try await makeRepo()
        let deeper = try sandbox.directory(named: "sub/deeper")
        let toplevel = try await runGit("git rev-parse --show-toplevel", cwd: deeper)
        XCTAssertEqual(toplevel.code, ShellExitCode.ok, toplevel.text)
        XCTAssertEqual(toplevel.text, sandbox.url.path + "\n", toplevel.text)

        let head = try await runGit("git rev-parse HEAD", cwd: deeper)
        XCTAssertEqual(head.code, ShellExitCode.ok, head.text)
        let atRoot = try await runGit("git rev-parse HEAD", cwd: sandbox.url)
        XCTAssertEqual(head.text, atRoot.text)
    }

    /// `git add` of a tracked file that did not change is quiet, as in git; only a file that
    /// is really ignored is refused.
    func testAddOfAnUnchangedTrackedFileIsQuiet() async throws {
        try await makeRepo()
        let again = try await runGit("git add a.txt", cwd: sandbox.url)
        XCTAssertEqual(again.code, ShellExitCode.ok, again.text)
        XCTAssertEqual(again.text, "", again.text)

        try sandbox.write("*.log\n", named: ".gitignore")
        try sandbox.write("noise\n", named: "debug.log")
        let added = try await runGit("git add .gitignore", cwd: sandbox.url)
        XCTAssertEqual(added.code, ShellExitCode.ok, added.text)
        let ignored = try await runGit("git add debug.log", cwd: sandbox.url)
        XCTAssertEqual(ignored.code, ShellExitCode.general, ignored.text)
        XCTAssertTrue(ignored.text.contains("The following paths are ignored by one of your .gitignore files:\ndebug.log\n"), ignored.text)
    }
}
