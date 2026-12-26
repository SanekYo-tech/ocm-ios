import Foundation
import ShellCore
import XCTest
@testable import OpenCodeMobile

/// The session store on disk: a small index and one file per session, of which only what
/// changed is written; the move from the format-1 file; and what a damaged file costs.
/// Every test has its own state directory in the system temp folder, removed in `tearDown`:
/// this store has nothing to do with the shell sandbox.
final class SessionStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        directory = root.appendingPathComponent("ocm-store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = nil
        try super.tearDownWithError()
    }

    // MARK: - helpers

    /// The `sessions` folder of a state directory, the one of this test by default.
    private func folder(_ state: URL? = nil) -> URL {
        if let state { return state.appendingPathComponent("sessions", isDirectory: true) }
        return directory.appendingPathComponent("sessions", isDirectory: true)
    }

    private func file(_ id: String, in state: URL? = nil) -> URL {
        folder(state).appendingPathComponent(id + ".json")
    }

    private func index(in state: URL? = nil) -> URL {
        folder(state).appendingPathComponent("index.json")
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// The session files of a `sessions` folder: everything ending in `.json` but the index.
    private func sessionFiles(in state: URL? = nil) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder(state).path)
            .filter { $0.hasSuffix(".json") && $0 != "index.json" }
            .sorted()
    }

    /// The names in `dir` that start with `prefix`.
    private func names(in dir: URL, startingWith prefix: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(prefix) }
    }

    private func modificationDate(of url: URL) throws -> Date {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.modificationDate] as? Date, "no modification date for \(url.path)")
    }

    /// The ids of the sessions a store lists, sorted.
    private func sessionIDs(_ store: AgentStore) -> [String] {
        store.allSessions().compactMap { $0["id"] as? String }.sorted()
    }

    /// JSON with sorted keys, so that two values that came into being differently (one built
    /// in Swift, one read from a file) compare equal.
    private func canonicalJSON(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
            return "<not JSON: \(value)>"
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// A message the way the engine stores it.
    private func message(_ id: String, role: String, text: String) -> [String: Any] {
        ["info": ["id": id, "role": role, "time": ["created": 1_700_000_000_000]],
         "parts": [["id": "part_" + id, "type": "text", "text": text]]]
    }

    /// A new session with one message in `store`; returns its id.
    private func makeSession(in store: AgentStore, title: String, text: String) throws -> String {
        let id = try XCTUnwrap(store.createSession(title: title)["id"] as? String)
        store.appendMessage(id, message("msg_" + id, role: "user", text: text))
        return id
    }

    /// A format-1 store as the build before this one wrote it: two sessions, and content
    /// for the first, with a diff record that still has the whole `before` and `after` texts.
    private func writeFormatOneFile(into state: URL) throws -> Data {
        let first: [String: Any] = ["id": "ses_one0001", "title": "Старая сессия",
                                    "time": ["created": 1, "updated": 2], "directory": "/root"]
        let second: [String: Any] = ["id": "ses_two0002", "title": "Пустая",
                                     "time": ["created": 3, "updated": 4], "directory": "/root"]
        let oldMessages: [[String: Any]] = [message("msg_old", role: "user", text: "было")]
        let oldTodos: [[String: Any]] = [["content": "осталось", "status": "pending"]]
        let oldDiffs: [[String: Any]] = [["file": "a.txt", "before": "one\n", "after": "two\n"]]
        let legacy: [String: Any] = [
            "version": 1,
            "sessions": [first, second],
            "messages": ["ses_one0001": oldMessages],
            "todos": ["ses_one0001": oldTodos],
            "diffs": ["ses_one0001": oldDiffs]
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        try data.write(to: state.appendingPathComponent("sessions.json"), options: .atomic)
        return data
    }

    // MARK: - layout

    func testASecondStoreReadsWhatTheFirstOneWrote() throws {
        let store = AgentStore(directory: directory)
        let first = store.createSession(title: "Первая сессия")
        let second = store.createSession(title: "Second \"quoted\" session")
        let sid = try XCTUnwrap(first["id"] as? String)
        let other = try XCTUnwrap(second["id"] as? String)
        store.saveNow()
        XCTAssertTrue(exists(index()), "the list is written as soon as it changes")
        XCTAssertEqual(try sessionFiles(), [], "a session has no file until it has content")

        let samples: [(id: String, role: String, text: String)] = [
            ("msg_1", "user", "Привет, мир! 🌍\nВторая строка\tс табом"),
            ("msg_2", "assistant", "Делаю **жирный** текст, \"кавычки\" и \\ backslash"),
            ("msg_3", "user", "")
        ]
        for sample in samples {
            store.appendMessage(sid, message(sample.id, role: sample.role, text: sample.text))
        }
        store.setTodos(sid, [["id": "t1", "content": "Задача", "status": "completed", "priority": "high"]])
        store.addDiff(sid, file: "src/main.swift",
                      diff: "--- a/src/main.swift\n+++ b/src/main.swift\n@@ -1 +1 @@\n-old\n+new\n",
                      stats: UnifiedDiff.Stats(additions: 1, deletions: 1))
        store.saveNow()
        XCTAssertEqual(try sessionFiles(), [sid + ".json"], "only a session with content has a file")

        let reloaded = AgentStore(directory: directory)
        XCTAssertEqual(sessionIDs(reloaded), [sid, other].sorted())
        XCTAssertEqual(canonicalJSON(reloaded.session(sid) ?? [:]), canonicalJSON(first))
        XCTAssertEqual(canonicalJSON(reloaded.session(other) ?? [:]), canonicalJSON(second))
        XCTAssertEqual(canonicalJSON(reloaded.allMessages(sid)), canonicalJSON(store.allMessages(sid)))
        XCTAssertEqual(canonicalJSON(reloaded.todos(sid)), canonicalJSON(store.todos(sid)))
        XCTAssertEqual(canonicalJSON(reloaded.diffs(sid)), canonicalJSON(store.diffs(sid)))
        XCTAssertEqual(reloaded.allMessages(other).count, 0)
        XCTAssertEqual(reloaded.todos(other).count, 0)
        XCTAssertEqual(reloaded.diffs(other).count, 0)
    }

    func testTheFilesHaveTheVersionTwoShape() throws {
        let store = AgentStore(directory: directory)
        let sid = try makeSession(in: store, title: "A", text: "a")
        store.saveNow()

        let indexText = try String(contentsOf: index(), encoding: .utf8)
        XCTAssertFalse(indexText.contains("\n"), "the files are compact JSON")
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(indexText.utf8)) as? [String: Any])
        XCTAssertEqual(list["version"] as? Int, 2)
        XCTAssertEqual((list["sessions"] as? [[String: Any]])?.count, 1)

        let content = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file(sid))) as? [String: Any])
        XCTAssertEqual(content["version"] as? Int, 2)
        XCTAssertEqual(content["id"] as? String, sid)
        XCTAssertEqual(Set(content.keys), ["version", "id", "messages", "todos", "diffs"])
        XCTAssertEqual((content["messages"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual((content["todos"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual((content["diffs"] as? [[String: Any]])?.count, 0)
    }

    func testOnlyTheChangedFilesAreRewritten() throws {
        let store = AgentStore(directory: directory)
        let a = try makeSession(in: store, title: "A", text: "a")
        let b = try makeSession(in: store, title: "B", text: "b")
        store.saveNow()
        let indexBefore = try modificationDate(of: index())
        let aBefore = try modificationDate(of: file(a))
        let bBefore = try modificationDate(of: file(b))

        // Modification dates are coarse: long enough for the next write to be a later one.
        Thread.sleep(forTimeInterval: 0.05)
        store.updateSession(a, title: "A renamed")
        store.appendMessage(b, message("msg_b2", role: "assistant", text: "b2"))
        store.saveNow()

        XCTAssertGreaterThan(try modificationDate(of: index()), indexBefore, "the list changed")
        XCTAssertGreaterThan(try modificationDate(of: file(b)), bBefore, "the content of this session changed")
        XCTAssertEqual(try modificationDate(of: file(a)), aBefore, "the file of the other session is not rewritten")
        XCTAssertEqual(store.session(a)?["title"] as? String, "A renamed")
    }

    func testDeleteRemovesTheFileAndTheEntry() throws {
        let store = AgentStore(directory: directory)
        let a = try makeSession(in: store, title: "A", text: "a")
        let b = try makeSession(in: store, title: "B", text: "b")
        let fresh = try XCTUnwrap(store.createSession(title: "fresh")["id"] as? String)
        store.saveNow()
        XCTAssertEqual(try sessionFiles(), [a, b].sorted().map { $0 + ".json" })

        store.deleteSession(a)
        store.deleteSession(fresh)
        store.saveNow()

        XCTAssertFalse(exists(file(a)))
        XCTAssertTrue(exists(file(b)))
        XCTAssertEqual(try sessionFiles(), [b + ".json"])
        XCTAssertNil(store.session(a))
        XCTAssertTrue(store.allMessages(a).isEmpty)

        let reloaded = AgentStore(directory: directory)
        XCTAssertEqual(sessionIDs(reloaded), [b])
        XCTAssertEqual(canonicalJSON(reloaded.allMessages(b)), canonicalJSON(store.allMessages(b)))
    }

    // MARK: - damage

    func testASessionFileThatIsNotOursIsMovedAside() throws {
        let damages: [(name: String, bytes: String)] = [
            ("garbage", "\u{0}\u{1} not json"),
            ("empty-object", "{}"),
            ("another-id", "{\"version\": 2, \"id\": \"ses_someoneelse\", \"messages\": []}")
        ]
        for damage in damages {
            let state = directory.appendingPathComponent(damage.name, isDirectory: true)
            try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
            let store = AgentStore(directory: state)
            let a = try makeSession(in: store, title: "A", text: "a")
            let b = try makeSession(in: store, title: "B", text: "b")
            store.saveNow()
            let contentOfB = canonicalJSON(store.allMessages(b))

            try Data(damage.bytes.utf8).write(to: file(a, in: state), options: .atomic)

            let reloaded = AgentStore(directory: state)
            XCTAssertEqual(sessionIDs(reloaded), [a, b].sorted(), damage.name)
            XCTAssertNotNil(reloaded.session(a), "\(damage.name): the session is still listed")
            XCTAssertTrue(reloaded.allMessages(a).isEmpty, "\(damage.name): it starts empty")
            XCTAssertEqual(canonicalJSON(reloaded.allMessages(b)), contentOfB, damage.name)
            XCTAssertFalse(exists(file(a, in: state)), damage.name)
            XCTAssertEqual(try names(in: folder(state), startingWith: a + ".json.corrupt-").count, 1, damage.name)
            XCTAssertEqual(try sessionFiles(in: state), [b + ".json"], damage.name)
        }
    }

    func testADamagedIndexIsReplacedByItsBackup() throws {
        let store = AgentStore(directory: directory)
        let a = try makeSession(in: store, title: "A", text: "a")
        let b = try makeSession(in: store, title: "B", text: "b")
        store.saveNow()
        // The next write of the index keeps the one before it as the backup.
        store.updateSession(b, title: "B renamed")
        store.saveNow()
        XCTAssertTrue(exists(folder().appendingPathComponent("index.json.bak")))

        try Data("not json".utf8).write(to: file(a), options: .atomic)
        try Data("not json".utf8).write(to: index(), options: .atomic)

        let reloaded = AgentStore(directory: directory)
        XCTAssertEqual(sessionIDs(reloaded), [a, b].sorted(), "the list comes from the backup")
        XCTAssertEqual(reloaded.session(b)?["title"] as? String, "B",
                       "the backup is the index as it was before its last write")
        XCTAssertTrue(reloaded.allMessages(a).isEmpty, "the session whose file is damaged starts empty")
        XCTAssertEqual(canonicalJSON(reloaded.allMessages(b)), canonicalJSON(store.allMessages(b)))
        XCTAssertEqual(try names(in: folder(), startingWith: a + ".json.corrupt-").count, 1)
        XCTAssertEqual(try names(in: folder(), startingWith: "index.json.corrupt-").count, 1)
        XCTAssertFalse(exists(index()), "the damaged index is not left in place")

        // The list came from the backup, so the index is written back at the next save.
        reloaded.saveNow()
        XCTAssertTrue(exists(index()))
        XCTAssertEqual(sessionIDs(AgentStore(directory: directory)), [a, b].sorted())
    }

    func testADamagedIndexWithoutABackupCostsTheListAndNothingElse() throws {
        let store = AgentStore(directory: directory)
        let a = try makeSession(in: store, title: "A", text: "a")
        store.saveNow()
        XCTAssertFalse(exists(folder().appendingPathComponent("index.json.bak")), "one write leaves no backup yet")
        let content = try Data(contentsOf: file(a))
        let messages = canonicalJSON(store.allMessages(a))

        try Data("not json".utf8).write(to: index(), options: .atomic)

        let reloaded = AgentStore(directory: directory)
        XCTAssertTrue(reloaded.allSessions().isEmpty, "with nothing to fall back on the list is empty")
        XCTAssertEqual(try names(in: folder(), startingWith: "index.json.corrupt-").count, 1)
        XCTAssertFalse(exists(index()))
        // The session files are not touched: the content stays on disk, and within reach.
        XCTAssertEqual(try Data(contentsOf: file(a)), content)
        XCTAssertEqual(canonicalJSON(reloaded.allMessages(a)), messages)
    }

    // MARK: - format 1

    func testAFormatOneFileIsMigrated() throws {
        let data = try writeFormatOneFile(into: directory)
        let oldMessages = [message("msg_old", role: "user", text: "было")]
        let oldTodos: [[String: Any]] = [["content": "осталось", "status": "pending"]]

        let store = AgentStore(directory: directory)
        XCTAssertEqual(sessionIDs(store), ["ses_one0001", "ses_two0002"])
        XCTAssertEqual(store.session("ses_one0001")?["title"] as? String, "Старая сессия")
        XCTAssertEqual(canonicalJSON(store.allMessages("ses_one0001")), canonicalJSON(oldMessages))
        XCTAssertEqual(canonicalJSON(store.todos("ses_one0001")), canonicalJSON(oldTodos))
        let diffs = store.diffs("ses_one0001")
        let record = try XCTUnwrap(diffs.first)
        let diff = try XCTUnwrap(record["diff"] as? String)
        XCTAssertTrue(diff.contains("--- a/a.txt"), diff)
        XCTAssertTrue(diff.contains("@@"), diff)
        XCTAssertNil(record["before"])
        XCTAssertNil(record["after"])
        XCTAssertEqual(record["additions"] as? Int, 1)
        XCTAssertEqual(record["deletions"] as? Int, 1)

        store.saveNow()
        let migrated = directory.appendingPathComponent("sessions.json.migrated-v1")
        XCTAssertTrue(exists(index()))
        XCTAssertTrue(exists(file("ses_one0001")))
        XCTAssertFalse(exists(file("ses_two0002")), "a session without content has no file")
        XCTAssertTrue(exists(migrated))
        XCTAssertEqual(try Data(contentsOf: migrated), data, "the original file is kept as a safety copy for the user")
        XCTAssertFalse(exists(directory.appendingPathComponent("sessions.json")))

        let reloaded = AgentStore(directory: directory)
        XCTAssertEqual(sessionIDs(reloaded), ["ses_one0001", "ses_two0002"])
        XCTAssertEqual(canonicalJSON(reloaded.allMessages("ses_one0001")), canonicalJSON(oldMessages))
        XCTAssertEqual(canonicalJSON(reloaded.todos("ses_one0001")), canonicalJSON(oldTodos))
        XCTAssertEqual(canonicalJSON(reloaded.diffs("ses_one0001")), canonicalJSON(diffs))
    }

    func testAMigrationThatCannotWriteKeepsTheOldFileAndIsTriedAgain() throws {
        let data = try writeFormatOneFile(into: directory)
        // A file where the `sessions` folder has to go keeps the new layout from being written.
        let blocker = directory.appendingPathComponent("sessions")
        try Data("in the way".utf8).write(to: blocker)
        let legacy = directory.appendingPathComponent("sessions.json")
        let migrated = directory.appendingPathComponent("sessions.json.migrated-v1")

        let store = AgentStore(directory: directory)
        XCTAssertEqual(sessionIDs(store), ["ses_one0001", "ses_two0002"], "what could be read is in memory all the same")
        XCTAssertTrue(exists(legacy), "nothing was written, so the old file stays")
        store.saveNow()
        XCTAssertTrue(exists(legacy), "a failed write leaves the old file in place")
        XCTAssertFalse(exists(index()), "and writes no index, so the next launch converts again")
        XCTAssertFalse(exists(migrated))

        XCTAssertEqual(sessionIDs(AgentStore(directory: directory)), ["ses_one0001", "ses_two0002"])

        try FileManager.default.removeItem(at: blocker)
        store.saveNow()
        XCTAssertFalse(exists(legacy))
        XCTAssertTrue(exists(migrated))
        XCTAssertEqual(try Data(contentsOf: migrated), data)
        XCTAssertTrue(exists(index()))
        XCTAssertTrue(exists(file("ses_one0001")))
        XCTAssertEqual(sessionIDs(AgentStore(directory: directory)), ["ses_one0001", "ses_two0002"])
    }

    func testAFormatOneFileThatIsNotOursIsMovedAside() throws {
        let foreign = [
            "{\"hello\": 1}",
            "[]",
            "{\"version\": 1}",
            "{\"version\": 1, \"sessions\": {}}",
            "{\"version\": 1, \"sessions\": [], \"messages\": \"nope\"}"
        ]
        for (number, text) in foreign.enumerated() {
            let state = directory.appendingPathComponent("foreign-\(number)", isDirectory: true)
            try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: state.appendingPathComponent("sessions.json"))

            let store = AgentStore(directory: state)
            XCTAssertTrue(store.allSessions().isEmpty, text)
            XCTAssertEqual(try names(in: state, startingWith: "sessions.json.corrupt-").count, 1, text)
            XCTAssertFalse(exists(state.appendingPathComponent("sessions.json")), text)
            XCTAssertFalse(exists(state.appendingPathComponent("sessions.json.migrated-v1")), text)
        }
    }
}
