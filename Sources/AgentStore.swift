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
            - Python 3.13 beta: python3 script.py и python3 -c "код"; без pip, с ssl/sqlite3.
            - Не запускай node/npm и компиляторы — их нет на iOS.
            - Для команд используй встроенный Unix-shell (ls, cat, grep, sed, awk, find, diff, tar).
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

            Встроенный Unix-shell (ls, cat, grep, sed, awk, find, sort, uniq, wc, diff, cp, mv, rm, mkdir, tar), git через libgit2 (init/status/add/reset/commit/log/diff/branch/checkout/rev-parse/remote/config/clone) и Python 3.13 (без pip). Нет node, npm и компиляторов.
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
private var opencodeIDCounter: UInt64 = 0

private func hexPadded(_ value: UInt64, _ width: Int) -> String {
    let digits = String(value, radix: 16)
    return digits.count >= width ? digits : String(repeating: "0", count: width - digits.count) + digits
}

private func opencodeIdentifier(descending: Bool) -> String {
    opencodeIDLock.lock()
    defer { opencodeIDLock.unlock() }
    // The whole millisecond timestamp (48 bits) leads, so ids never wrap and sort by time.
    let timestamp = UInt64(max(0, Int64(Date().timeIntervalSince1970 * 1000)))
    if timestamp != opencodeIDTimestamp {
        opencodeIDTimestamp = timestamp
        opencodeIDCounter = 0
    }
    opencodeIDCounter &+= 1
    // 12 hex chars of time + 4 hex chars of counter + 10 random chars = the same length as before.
    let value = (descending ? ~timestamp : timestamp) & 0xffff_ffff_ffff
    var counter = opencodeIDCounter & 0xffff
    if descending { counter = ~counter & 0xffff }
    var result = hexPadded(value, 12) + hexPadded(counter, 4)
    let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    for _ in 0..<10 {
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
    static let shared = AgentStore()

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
    private let fileURL: URL

    /// A stored diff is at most this many characters; the note that says so follows the cut.
    private static let diffLimit = 120_000

    /// Cheap: no file IO. `ensureLoaded()` loads on a background queue; the
    /// synchronous accessors load on demand instead.
    private init() {
        fileURL = AgentPaths.stateDir.appendingPathComponent("sessions.json")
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

    /// Caller holds `lock`. An unreadable or foreign file is moved aside for the user
    /// instead of being overwritten with an empty store.
    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        if decode(data) { return }
        let parts = Calendar(identifier: .gregorian).dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: Date()
        )
        let stamp = String(format: "%04d%02d%02d-%02d%02d%02d",
                           parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
                           parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        let aside = AgentPaths.stateDir.appendingPathComponent("sessions.json.corrupt-" + stamp)
        try? FileManager.default.moveItem(at: fileURL, to: aside)
    }

    /// Caller holds `lock`. Returns false when the file is not ours.
    private func decode(_ data: Data) -> Bool {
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

    // MARK: - saving

    private var payload: [String: Any] {
        ["version": 1, "sessions": sessions, "messages": messages, "todos": todos, "diffs": diffs]
    }

    /// Coalesces a burst of mutations into one write half a second later. Caller holds `lock`.
    private func scheduleSave() {
        pendingSave?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.write() }
        pendingSave = item
        saveQueue.asyncAfter(deadline: .now() + 0.5, execute: item)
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

    /// Serialised by `writeLock`; the state lock is only held for the snapshot.
    private func write() {
        writeLock.lock()
        defer { writeLock.unlock() }
        lock.lock()
        let obj = payload
        lock.unlock()
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) else { return }
        let fm = FileManager.default
        // The previous file is kept as sessions.json.bak; the new one replaces it atomically.
        let backup = fileURL.appendingPathExtension("bak")
        try? fm.removeItem(at: backup)
        if fm.fileExists(atPath: fileURL.path) {
            try? fm.copyItem(at: fileURL, to: backup)
        }
        try? data.write(to: fileURL, options: .atomic)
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
        scheduleSave()
    }

    func setStatus(_ id: String, _ status: String) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        guard statuses[id] != status else { return }
        statuses[id] = status
        scheduleSave()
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
        scheduleSave()
    }

    func restoreMessages(_ sid: String) {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        guard let back = reverted[sid] else { return }
        messages[sid] = (messages[sid] ?? []) + back
        reverted[sid] = nil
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
        scheduleSave()
    }
}
