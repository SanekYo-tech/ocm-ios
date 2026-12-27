import Foundation
import ShellCore

enum AgentPaths {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Everything the agent can touch lives here. The app's Documents directory is
    /// exposed in the Files app as the "OpenCode" folder, so the path is simply
    /// On My iPhone → OpenCode → config.json / your project.
    static var workspace: URL {
        documents
    }

    static var configDir: URL {
        workspace.appendingPathComponent(".opencode", isDirectory: true)
    }

    static var configFile: URL {
        configDir.appendingPathComponent("opencode.json")
    }

    /// User-editable OpenCode config, visible in the Files app at the workspace root.
    static var userConfigFile: URL {
        workspace.appendingPathComponent("config.json")
    }

    static var stateDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("OpenCodeAgent", isDirectory: true)
    }

    static func prepare() {
        let fm = FileManager.default
        try? fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        try? fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: stateDir, withIntermediateDirectories: true)

        let config = workspace.appendingPathComponent("config.json")
        if !fm.fileExists(atPath: config.path),
           let template = Bundle.main.url(forResource: "default-config", withExtension: "json"),
           let data = try? Data(contentsOf: template) {
            try? data.write(to: config, options: .atomic)
        }

        let agents = workspace.appendingPathComponent("AGENTS.md")
        if !fm.fileExists(atPath: agents.path) {
            let rules = """
            # Правила для агента

            - Работай только внутри папки OpenCode.
            - Сначала прочитай нужные файлы, потом меняй.
            - Git есть (libgit2): init/status/add/commit/log/diff/branch/checkout.
            - Python 3.13: python3 script.py, python3 -c "код", pip install <пакет> (только чистые Python-пакеты); ssl/sqlite3 есть.
            - Не запускай node/npm и компиляторы — их нет на iOS.
            - Для команд используй встроенный Unix-shell (ls, cat, grep, sed, awk, find, diff, tar) и сеть: curl, nc, dig, host, ping.
            - Отвечай на языке пользователя.
            """
            try? rules.write(to: agents, atomically: true, encoding: .utf8)
        }

        let readme = workspace.appendingPathComponent("README.md")
        if !fm.fileExists(atPath: readme.path) {
            let text = """
            # OpenCode на iPhone

            Это рабочая папка агента. Она видна в приложении «Файлы» → «На iPhone» → «OpenCode».

            - Кладите сюда проекты и файлы.
            - Агент читает и редактирует их прямо на устройстве.
            - Папка `.opencode` хранит конфигурацию.

            Встроенный Unix-shell (ls, cat, grep, sed, awk, find, sort, uniq, wc, diff, cp, mv, rm, mkdir, tar), git через libgit2 (init/status/add/reset/commit/log/diff/branch/checkout/rev-parse/remote/config/clone) и Python 3.13 с pip (pip install <пакет> — чистые Python-пакеты). Нет node, npm и компиляторов.
            """
            try? text.write(to: readme, atomically: true, encoding: .utf8)
        }
    }

    /// Root used for every containment check: `.`/`..` removed and symlinks resolved,
    /// so `/var/…` and `/private/var/…` compare equal on iOS.
    private static let resolvedRoot: String = canonicalPath(workspace)

    /// Both spellings of the real workspace folder (`/var` is a symlink to `/private/var`).
    private static let workspaceSpellings: [String] = {
        let ws = workspace.standardizedFileURL.path
        return [ws, ws.hasPrefix("/private/") ? String(ws.dropFirst("/private".count)) : "/private" + ws]
    }()

    /// Maps paths coming from the UI (`/root/...`, absolute workspace paths,
    /// relative paths) into the workspace and rejects escapes.
    /// Every spelling goes through the same gate: the resolved candidate must be
    /// inside the resolved root, otherwise `nil` is returned.
    static func resolve(_ raw: String) -> URL? {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.isEmpty || p == "." || p == "/" || p == "/root" { return workspace }

        // Aliases the model uses for the workspace root.
        if p.hasPrefix("/root/.config/opencode") {
            p = ".opencode" + String(p.dropFirst("/root/.config/opencode".count))
        } else if p.hasPrefix("/root/") {
            p = String(p.dropFirst("/root".count))
        }

        var candidate: URL
        if p.hasPrefix("/") {
            candidate = URL(fileURLWithPath: p).standardizedFileURL
            let real = workspaceSpellings.contains { p == $0 || p.hasPrefix($0 + "/") }
            if !real {
                // Any other absolute path is taken relative to the workspace root,
                // the way the terminal is rooted in it.
                let inner = String(candidate.path.dropFirst())
                guard !inner.isEmpty else { return workspace }
                candidate = workspace.appendingPathComponent(inner)
            }
        } else {
            candidate = workspace.appendingPathComponent(p)
        }

        // The only gate: a resolved candidate that ends up outside the root is rejected,
        // whether it got there through `..` or through a symlink.
        let canonical = canonicalPath(candidate)
        guard canonical == resolvedRoot || canonical.hasPrefix(resolvedRoot + "/") else { return nil }
        guard canonical != resolvedRoot else { return workspace }
        let relative = String(canonical.dropFirst(resolvedRoot.count + 1))
        return workspace.appendingPathComponent(relative)
    }

    static func relative(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        if path.hasPrefix("/private/") { path = String(path.dropFirst("/private".count)) }
        if path == resolvedRoot { return "" }
        if path.hasPrefix(resolvedRoot + "/") { return String(path.dropFirst(resolvedRoot.count + 1)) }
        return path
    }

    /// Standardised, symlink-resolved path in a single spelling. A leaf that does not
    /// exist yet still resolves through its parent, so `write` of a new file works;
    /// a symlink leaf is always followed, so a link pointing outside is still caught.
    private static func canonicalPath(_ url: URL) -> String {
        let std = url.standardizedFileURL
        var path = std.resolvingSymlinksInPath().path
        let isSymlink = (try? FileManager.default.destinationOfSymbolicLink(atPath: std.path)) != nil
        if !isSymlink, !FileManager.default.fileExists(atPath: std.path) {
            path = std.deletingLastPathComponent().resolvingSymlinksInPath().path + "/" + std.lastPathComponent
        }
        // Foundation keeps `/private` when the leaf is missing; drop it for comparisons.
        if path.hasPrefix("/private/") { path = String(path.dropFirst("/private".count)) }
        return path
    }
}

func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

private let opencodeIDLock = NSLock()
private var opencodeIDTimestamp: UInt64 = 0
// The millisecond the current id is stamped with: it runs ahead of the real time once a
// millisecond mints more ids than the 12-bit counter holds.
private var opencodeIDTime: UInt64 = 0
private var opencodeIDCounter: UInt64 = 0

/// `Identifier.create` of the official client: six bytes of the millisecond stamp with a
/// 12-bit counter (bitwise inverted when descending, so ids sort newest first), then 14
/// random characters of the base-62 alphabet.
private func opencodeIdentifier(descending: Bool) -> String {
    opencodeIDLock.lock()
    defer { opencodeIDLock.unlock() }
    let timestamp = UInt64(max(0, Int64(Date().timeIntervalSince1970 * 1000)))
    if timestamp < opencodeIDTimestamp || timestamp > opencodeIDTime {
        opencodeIDTime = timestamp
        opencodeIDCounter = 0
    }
    opencodeIDTimestamp = timestamp
    if opencodeIDCounter == 0xfff {
        opencodeIDTime += 1
        opencodeIDCounter = 0
    }
    opencodeIDCounter &+= 1
    let current = (opencodeIDTime << 12) | opencodeIDCounter
    let value = descending ? ~current : current
    var result = ""
    for shift in stride(from: 40, through: 0, by: -8) {
        result += String(format: "%02x", (value >> UInt64(shift)) & 0xff)
    }
    let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    for _ in 0..<14 {
        result.append(alphabet[Int.random(in: 0..<alphabet.count)])
    }
    return result
}

func newID(_ prefix: String) -> String {
    prefix + opencodeIdentifier(descending: false)
}

func newSessionID() -> String {
    "ses_" + opencodeIdentifier(descending: true)
}

func jsonText(_ value: Any) -> String {
    guard JSONSerialization.isValidJSONObject(value),
          let data = try? JSONSerialization.data(withJSONObject: value),
          let s = String(data: data, encoding: .utf8) else { return "{}" }
    return s
}

/// OpenCode configs are JSONC. Strip comments and trailing commas before
/// handing the text to JSONSerialization, while keeping the original file intact.
func stripJSONC(_ text: String) -> String {
    let chars = Array(text)
    var out: [Character] = []
    out.reserveCapacity(chars.count)
    var i = 0
    var inString = false
    var escaped = false
    // Position of a comma still waiting for its next value; dropped before `}` / `]`.
    var pendingComma: Int?
    while i < chars.count {
        let c = chars[i]
        if inString {
            out.append(c)
            if escaped { escaped = false }
            else if c == "\\" { escaped = true }
            else if c == "\"" { inString = false }
            i += 1
            continue
        }
        if c == "\"" {
            inString = true
            pendingComma = nil
            out.append(c)
            i += 1
            continue
        }
        if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
            i += 2
            while i < chars.count && chars[i] != "\n" { i += 1 }
            continue
        }
        if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
            i += 2
            while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
            i = min(i + 2, chars.count)
            continue
        }
        if c == "}" || c == "]" {
            // Trailing comma before a closing bracket is not valid JSON.
            if let comma = pendingComma { out.removeSubrange(comma..<out.count) }
            pendingComma = nil
            out.append(c)
            i += 1
            continue
        }
        if c == "," {
            pendingComma = out.count
        } else if !c.isWhitespace {
            pendingComma = nil
        }
        out.append(c)
        i += 1
    }
    return String(out)
}

func shortError(_ error: Error) -> String {
    let ns = error as NSError
    if ns.domain == NSURLErrorDomain {
        switch ns.code {
        case NSURLErrorNotConnectedToInternet: return "Нет подключения к интернету"
        case NSURLErrorTimedOut: return "Сервер не ответил вовремя"
        case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost: return "Не удалось подключиться к серверу"
        default: break
        }
    }
    return error.localizedDescription
}

/// Thread-safe JSON-backed session store. Every mutation schedules a coalesced
/// autosave; `saveNow()` flushes immediately (used when the app goes to background).
// Every accessor takes `lock`, so the store is safe to use from any thread; the
// conformance states that instead of relying on per-capture annotations.
final class AgentStore: @unchecked Sendable {
    static let shared = AgentStore(directory: AgentPaths.stateDir)

    /// The on-disk layout version, written into every file. Format 1 kept the whole
    /// store in one `sessions.json`.
    private static let formatVersion = 2

    /// The characters a session id may consist of (see `isSafeFileName`).
    private static let fileNameCharacters = CharacterSet(
        charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_-"
    )

    private let lock = NSRecursiveLock()
    private let writeLock = NSLock()
    private let saveQueue = DispatchQueue(label: "app.opencodemob.store.save", qos: .utility)
    private let loadQueue = DispatchQueue(label: "app.opencodemob.store.load", qos: .userInitiated)
    private var pendingSave: DispatchWorkItem?
    private var isLoaded = false
    private var sessions: [[String: Any]] = []
    private var messages: [String: [[String: Any]]] = [:]
    private var todos: [String: [[String: Any]]] = [:]
    private var diffs: [String: [[String: Any]]] = [:]
    private var statuses: [String: String] = [:]
    private var reverted: [String: [[String: Any]]] = [:]

    /// Format 2: `sessions/index.json` lists the sessions, and every session that has
    /// content keeps it in `sessions/<sessionID>.json`, both below the state directory.
    private let sessionsDirectory: URL
    private let indexURL: URL
    private let indexBackupURL: URL
    private let legacyFileURL: URL
    private let migratedFileURL: URL

    /// What the next save has to write (guarded by `lock`): the index once the list
    /// changed, the file of each session marked dirty, and the files of deleted sessions.
    private var indexDirty = false
    private var dirtySessions: Set<String> = []
    private var removedSessions: Set<String> = []
    /// A format-1 file was read, but could not be renamed yet.
    private var legacyPending = false

    /// A stored diff is at most this many characters; the note that says so follows the cut.
    private static let diffLimit = 120_000

    /// What one session file holds.
    private struct Content {
        var messages: [[String: Any]] = []
        var todos: [[String: Any]] = []
        var diffs: [[String: Any]] = []

        var isEmpty: Bool { messages.isEmpty && todos.isEmpty && diffs.isEmpty }

        /// The file as it is written: compact JSON in the layout of version 2.
        func body(id: String) -> [String: Any] {
            ["version": AgentStore.formatVersion, "id": id,
             "messages": messages, "todos": todos, "diffs": diffs]
        }
    }

    /// Cheap: no file IO. `ensureLoaded()` loads on a background queue; the
    /// synchronous accessors load on demand instead. `directory` is the state directory
    /// that holds `sessions/`; it is created when the store first loads.
    init(directory: URL) {
        let folder = directory.appendingPathComponent("sessions", isDirectory: true)
        sessionsDirectory = folder
        indexURL = folder.appendingPathComponent("index.json")
        indexBackupURL = folder.appendingPathComponent("index.json.bak")
        legacyFileURL = directory.appendingPathComponent("sessions.json")
        migratedFileURL = directory.appendingPathComponent("sessions.json.migrated-v1")
    }

    // MARK: - loading

    /// Synchronous, so the lock is never held across an `await`.
    private var isLoadedNow: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isLoaded
    }

    /// Loads the store once on a background queue; concurrent callers wait for that load.
    public func ensureLoaded() async {
        if isLoadedNow { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            loadQueue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.lock.lock()
                self.loadIfNeeded()
                self.lock.unlock()
                continuation.resume()
            }
        }
    }

    /// Caller holds `lock`.
    private func loadIfNeeded() {
        guard !isLoaded else { return }
        AgentPaths.prepare()
        load()
        isLoaded = true
    }

    /// Caller holds `lock`. A format-1 store is converted first; its content is then in
    /// memory and nothing more is read.
    private func load() {
        try? FileManager.default.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
        if migrateFromLegacyFile() { return }
        loadIndex()
        loadSessionFiles()
    }

    /// Caller holds `lock`. The index lists the sessions. One that is not ours is moved
    /// aside for the user, and the backup is tried before the list is given up: a bad
    /// write costs at most the list as it was before it. An index that is missing or was
    /// not ours is written again at the next save.
    private func loadIndex() {
        if let data = try? Data(contentsOf: indexURL), let list = Self.decodeIndex(data) {
            sessions = list
            return
        }
        if FileManager.default.fileExists(atPath: indexURL.path) {
            Self.moveAside(indexURL)
        }
        indexDirty = true
        if let backup = try? Data(contentsOf: indexBackupURL), let list = Self.decodeIndex(backup) {
            sessions = list
        }
    }

    /// Caller holds `lock`. Every session file in the folder is read, whether the index
    /// lists the session or not, so that nothing on disk is out of reach. A file that is
    /// not ours is moved aside and its session starts empty; the other files still load.
    private func loadSessionFiles() {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: sessionsDirectory.path)) ?? []
        for name in names {
            guard name.hasSuffix(".json"), name != "index.json" else { continue }
            let id = String(name.dropLast(".json".count))
            // Only an id that is a safe file name is ours to touch; anything else is left alone.
            guard Self.isSafeFileName(id) else { continue }
            let url = sessionsDirectory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url) else { continue }
            guard let content = Self.decodeSession(data, id: id) else {
                Self.moveAside(url)
                continue
            }
            messages[id] = content.messages
            todos[id] = content.todos
            diffs[id] = content.diffs
        }
    }

    /// Caller holds `lock`. A format-1 store, one `sessions.json` with everything in it,
    /// is converted the first time the new layout is missing. Returns true when the decoded
    /// content is now in memory. The old file is renamed only after every new file is on
    /// disk; until then it stays where it is, and the next launch tries again.
    private func migrateFromLegacyFile() -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: indexURL.path), fm.fileExists(atPath: legacyFileURL.path),
              let data = try? Data(contentsOf: legacyFileURL) else { return false }
        guard decodeLegacy(data) else {
            // Not our file: it is kept for the user, the way a damaged index is.
            Self.moveAside(legacyFileURL)
            return false
        }
        legacyPending = true
        // Written right away, by the rule of every save: the content files first and the
        // index last, so that a failed write leaves no index behind. No write can be in
        // flight for this store before it is loaded, so `writeLock` is not needed here.
        try? fm.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
        let ids = contentIDs
        var complete = true
        for id in ids {
            // An id that is not a safe file name is skipped: such a session lives in memory only.
            guard Self.isSafeFileName(id) else { continue }
            let content = contentOf(id)
            if !Self.writeFile(content.body(id: id), to: sessionFileURL(id)) { complete = false }
        }
        if complete { complete = writeIndex(sessions) }
        if complete, Self.move(legacyFileURL, to: migratedFileURL) {
            legacyPending = false
        } else {
            // Tried again by the next save, and by the next launch while there is no index.
            indexDirty = true
            dirtySessions = Set(ids)
        }
        return true
    }

    /// Caller holds `lock`. Returns false when the file is not ours.
    private func decodeLegacy(_ data: Data) -> Bool {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = obj["sessions"] as? [[String: Any]] else { return false }
        // Files written before the `version` field existed are accepted.
        let msgs = obj["messages"] as? [String: [[String: Any]]]
        let tds = obj["todos"] as? [String: [[String: Any]]]
        let dfs = obj["diffs"] as? [String: [[String: Any]]]
        if obj["messages"] != nil && msgs == nil { return false }
        if obj["todos"] != nil && tds == nil { return false }
        if obj["diffs"] != nil && dfs == nil { return false }
        sessions = list
        messages = msgs ?? [:]
        todos = tds ?? [:]
        // Diffs written by older builds kept both whole texts; they take today's shape here, once.
        diffs = (dfs ?? [:]).mapValues { $0.map(Self.currentDiff) }
        return true
    }

    /// The sessions of an index, or nil when the file is not ours.
    private static func decodeIndex(_ data: Data) -> [[String: Any]]? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return obj["sessions"] as? [[String: Any]]
    }

    /// The content of the session file for `id`, or nil when the file is not ours: unreadable,
    /// without the session's own id, or with a key that is not a list of objects.
    private static func decodeSession(_ data: Data, id: String) -> Content? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (obj["id"] as? String) == id else { return nil }
        let msgs = obj["messages"] as? [[String: Any]]
        let tds = obj["todos"] as? [[String: Any]]
        let dfs = obj["diffs"] as? [[String: Any]]
        if obj["messages"] != nil && msgs == nil { return nil }
        if obj["todos"] != nil && tds == nil { return nil }
        if obj["diffs"] != nil && dfs == nil { return nil }
        // A record that already has today's shape is left as it is by the conversion.
        return Content(messages: msgs ?? [], todos: tds ?? [], diffs: (dfs ?? []).map(Self.currentDiff))
    }

    /// Session ids come from `newSessionID()`: hex and base62 characters, safe as file
    /// names. An id with anything else in it is never used for a file. `index` is the
    /// index's own name.
    private static func isSafeFileName(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && id != "index"
            && id.rangeOfCharacter(from: fileNameCharacters.inverted) == nil
    }

    private func sessionFileURL(_ id: String) -> URL {
        sessionsDirectory.appendingPathComponent(id + ".json")
    }

    /// Caller holds `lock`. Every session that has content, listed or not.
    private var contentIDs: [String] {
        var ids = Set<String>()
        for (id, list) in messages where !list.isEmpty { ids.insert(id) }
        for (id, list) in todos where !list.isEmpty { ids.insert(id) }
        for (id, list) in diffs where !list.isEmpty { ids.insert(id) }
        return ids.sorted()
    }

    /// Caller holds `lock`.
    private func contentOf(_ id: String) -> Content {
        Content(messages: messages[id] ?? [], todos: todos[id] ?? [], diffs: diffs[id] ?? [])
    }

    // MARK: - saving

    /// Coalesces a burst of mutations into one write half a second later. Caller holds `lock`.
    private func scheduleSave() {
        pendingSave?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.write() }
        pendingSave = item
        saveQueue.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    /// Caller holds `lock`. The content of `id` changed: its file goes out with the next save.
    private func markDirty(_ id: String) {
        _ = removedSessions.remove(id)
        dirtySessions.insert(id)
    }

    /// Writes synchronously, cancelling any pending autosave.
    public func saveNow() {
        lock.lock()
        pendingSave?.cancel()
        pendingSave = nil
        let ready = isLoaded
        lock.unlock()
        // Nothing could have changed before the first load.
        guard ready else { return }
        write()
    }

    public func save() {
        saveNow()
    }

    /// Serialised by `writeLock`; the state lock is only held for the snapshot. Only the
    /// index and the session files that changed are written, the files before the index,
    /// so that the list never names a session whose content is not on disk. Whatever could
    /// not be written stays marked and is tried again at the next save.
    private func write() {
        writeLock.lock()
        defer { writeLock.unlock() }
        lock.lock()
        let index: [[String: Any]]? = indexDirty ? sessions : nil
        indexDirty = false
        let ids = dirtySessions.sorted()
        dirtySessions.removeAll()
        let removed = removedSessions.sorted()
        removedSessions.removeAll()
        let renameLegacy = legacyPending
        var files: [(id: String, body: [String: Any])] = []
        var empty: [String] = []
        for id in ids {
            // An id that is not a safe file name is skipped: such a session lives in memory only.
            guard Self.isSafeFileName(id) else { continue }
            let content = contentOf(id)
            // A session left without content has no file.
            if content.isEmpty {
                empty.append(id)
            } else {
                files.append((id, content.body(id: id)))
            }
        }
        lock.unlock()

        let fm = FileManager.default
        try? fm.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)

        // Deleted sessions lose their file first; a listed session never loses its own.
        var stillThere: [String] = []
        for id in removed where Self.isSafeFileName(id) {
            if !Self.removeFile(at: sessionFileURL(id)) { stillThere.append(id) }
        }
        var failed: [String] = []
        for id in empty where !Self.removeFile(at: sessionFileURL(id)) {
            failed.append(id)
        }
        for file in files where !Self.writeFile(file.body, to: sessionFileURL(file.id)) {
            failed.append(file.id)
        }
        let contentOnDisk = failed.isEmpty && stillThere.isEmpty
        var indexOnDisk = true
        if let index {
            indexOnDisk = contentOnDisk && writeIndex(index)
        }

        lock.lock()
        dirtySessions.formUnion(failed)
        removedSessions.formUnion(stillThere)
        if !indexOnDisk { indexDirty = true }
        // The format-1 file goes once the new layout is complete, not before.
        if renameLegacy, contentOnDisk, indexOnDisk, Self.move(legacyFileURL, to: migratedFileURL) {
            legacyPending = false
        }
        lock.unlock()
    }

    /// Replaces the index atomically and keeps the previous one as `index.json.bak`, only
    /// when that one is a readable index, so that a damaged file never replaces the backup.
    /// False when the index on disk was not replaced.
    private func writeIndex(_ list: [[String: Any]]) -> Bool {
        let body: [String: Any] = ["version": Self.formatVersion, "sessions": list]
        let fm = FileManager.default
        if let previous = try? Data(contentsOf: indexURL), Self.decodeIndex(previous) != nil {
            try? fm.removeItem(at: indexBackupURL)
            try? fm.copyItem(at: indexURL, to: indexBackupURL)
        }
        return Self.writeFile(body, to: indexURL)
    }

    // MARK: - files

    /// Compact JSON, written to a temporary sibling that replaces the target atomically.
    /// False when the target was not replaced.
    private static func writeFile(_ body: [String: Any], to url: URL) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Removes the file if there is one; false only when it is still there afterwards.
    private static func removeFile(at url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return true }
        try? fm.removeItem(at: url)
        return !fm.fileExists(atPath: url.path)
    }

    /// Renames a file; false when it is still where it was.
    private static func move(_ from: URL, to: URL) -> Bool {
        do {
            try FileManager.default.moveItem(at: from, to: to)
            return true
        } catch {
            return false
        }
    }

    /// Moves a file that is not ours next to itself, as `<name>.corrupt-<stamp>`, where the
    /// user can still look at it, instead of overwriting it with an empty store.
    private static func moveAside(_ url: URL) {
        let parts = Calendar(identifier: .gregorian).dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: Date()
        )
        let stamp = String(format: "%04d%02d%02d-%02d%02d%02d",
                           parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
                           parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        let aside = url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + ".corrupt-" + stamp)
        try? FileManager.default.moveItem(at: url, to: aside)
    }

    func allSessions() -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return sessions.sorted {
            let a = (($0["time"] as? [String: Any])?["updated"] as? NSNumber)?.int64Value ?? 0
            let b = (($1["time"] as? [String: Any])?["updated"] as? NSNumber)?.int64Value ?? 0
            return a > b
        }
    }

    @discardableResult
    func createSession(title: String = "Новая сессия", parentID: String? = nil) -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        let t = nowMs()
        var s: [String: Any] = [
            "id": newSessionID(),
            "title": title,
            "time": ["created": t, "updated": t],
            "directory": AgentPaths.workspace.path
        ]
        if let parentID { s["parentID"] = parentID }
        sessions.append(s)
        messages[s["id"] as! String] = []
        statuses[s["id"] as! String] = "idle"
        indexDirty = true
        scheduleSave()
        return s
    }

    func session(_ id: String) -> [String: Any]? {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return sessions.first { ($0["id"] as? String) == id }
    }

    func updateSession(_ id: String, title: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        guard let i = sessions.firstIndex(where: { ($0["id"] as? String) == id }) else { return }
        if let title, !title.isEmpty { sessions[i]["title"] = title }
        var time = sessions[i]["time"] as? [String: Any] ?? [:]
        time["updated"] = nowMs()
        sessions[i]["time"] = time
        indexDirty = true
        scheduleSave()
    }

    func deleteSession(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        sessions.removeAll { ($0["id"] as? String) == id }
        messages[id] = nil
        todos[id] = nil
        diffs[id] = nil
        statuses[id] = nil
        reverted[id] = nil
        indexDirty = true
        // Whatever was pending for that session is off: only its file goes.
        _ = dirtySessions.remove(id)
        removedSessions.insert(id)
        scheduleSave()
    }

    func setStatus(_ id: String, _ status: String) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        guard statuses[id] != status else { return }
        // Statuses are not stored, so there is nothing to save.
        statuses[id] = status
    }

    func status(_ id: String) -> String {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return statuses[id] ?? "idle"
    }

    func statusesSnapshot() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return statuses
    }

    func allMessages(_ sid: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return messages[sid] ?? []
    }

    func appendMessage(_ sid: String, _ message: [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        var list = messages[sid] ?? []
        if let id = (message["info"] as? [String: Any])?["id"] as? String {
            list.removeAll { (($0["info"] as? [String: Any])?["id"] as? String) == id }
        }
        list.append(message)
        messages[sid] = list
        markDirty(sid)
        scheduleSave()
    }

    func updateMessage(_ sid: String, _ mid: String, info: [String: Any]? = nil, part: [String: Any]? = nil, removePart: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        var list = messages[sid] ?? []
        guard let i = list.firstIndex(where: { (($0["info"] as? [String: Any])?["id"] as? String) == mid }) else { return }
        if let info { list[i]["info"] = info }
        if var parts = list[i]["parts"] as? [[String: Any]] {
            if let part {
                if let pi = parts.firstIndex(where: { ($0["id"] as? String) == (part["id"] as? String) }) {
                    parts[pi] = part
                } else {
                    parts.append(part)
                }
            }
            if let removePart { parts.removeAll { ($0["id"] as? String) == removePart } }
            list[i]["parts"] = parts
        } else if let part {
            list[i]["parts"] = [part]
        }
        messages[sid] = list
        markDirty(sid)
        scheduleSave()
    }

    func deleteMessages(_ sid: String, from messageID: String) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        var list = messages[sid] ?? []
        let idx = list.firstIndex { (($0["info"] as? [String: Any])?["id"] as? String) == messageID } ?? list.count
        reverted[sid] = Array(list[idx...])
        list.removeSubrange(idx...)
        messages[sid] = list
        markDirty(sid)
        scheduleSave()
    }

    func restoreMessages(_ sid: String) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        guard let back = reverted[sid] else { return }
        messages[sid] = (messages[sid] ?? []) + back
        reverted[sid] = nil
        markDirty(sid)
        scheduleSave()
    }

    func truncateForFork(_ sid: String, before messageID: String?) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        let list = messages[sid] ?? []
        guard let messageID else { return list }
        let idx = list.firstIndex { (($0["info"] as? [String: Any])?["id"] as? String) == messageID } ?? list.count
        return Array(list[..<idx])
    }

    func setMessages(_ sid: String, _ list: [[String: Any]]) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        messages[sid] = list
        markDirty(sid)
        scheduleSave()
    }

    func todos(_ sid: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return todos[sid] ?? []
    }

    func setTodos(_ sid: String, _ list: [[String: Any]]) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        todos[sid] = list
        markDirty(sid)
        scheduleSave()
    }

    func diffs(_ sid: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return diffs[sid] ?? []
    }

    /// The one shape a diff record has on disk: the file, its unified diff and the real counts.
    private static func diffRecord(file: String, diff: String, additions: Int, deletions: Int) -> [String: Any] {
        [
            "file": file,
            "diff": UnifiedDiff.capped(diff, limit: diffLimit),
            "additions": max(0, additions),
            "deletions": max(0, deletions)
        ]
    }

    /// A record in today's shape. Builds before this one stored the whole `before` and `after`
    /// texts instead of a diff; such a record is converted once, as it is loaded, and the texts
    /// are dropped, so an old session file shrinks at its next save.
    private static func currentDiff(_ record: [String: Any]) -> [String: Any] {
        let file = record["file"] as? String ?? ""
        if let diff = record["diff"] as? String {
            return diffRecord(file: file, diff: diff,
                              additions: record["additions"] as? Int ?? 0,
                              deletions: record["deletions"] as? Int ?? 0)
        }
        let before = record["before"] as? String ?? ""
        let after = record["after"] as? String ?? ""
        let stats = UnifiedDiff.stats(old: before, new: after)
        return diffRecord(file: file, diff: UnifiedDiff.make(old: before, new: after, path: file) ?? "",
                          additions: stats.additions, deletions: stats.deletions)
    }

    func addDiff(_ sid: String, file: String, diff: String, stats: UnifiedDiff.Stats) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        var list = diffs[sid] ?? []
        list.removeAll { ($0["file"] as? String) == file }
        list.append(Self.diffRecord(file: file, diff: diff, additions: stats.additions, deletions: stats.deletions))
        diffs[sid] = list
        markDirty(sid)
        scheduleSave()
    }
}
