import Foundation
import UIKit
import Darwin

/// A tiny on-device implementation of the opencode v1 HTTP surface, backed by
/// OpenCode Zen and ios_system. The native SwiftUI layer drives it through
/// `handle(method:path:body:)` and observes `eventHandler`.
final class AgentEngine {
    static let shared = AgentEngine()

    /// Native SwiftUI observers receive opencode-shaped events.
    var eventHandler: (([String: Any]) -> Void)?
    private let store = AgentStore.shared
    private let zen = ZenClient.shared
    private let shell = ShellRunner.shared
    /// One registered agent run: the task plus the id `finish` checks, so an
    /// aborted or replaced run can never finish its successor.
    private struct AgentRun {
        let id: UUID
        let task: Task<Void, Never>
    }
    /// Guarded by `lock`; every mutation goes through it.
    private var running: [String: AgentRun] = [:]
    private let lock = NSRecursiveLock()
    private var initialized = false
    private var agentPrompts: [String: String] = [:]
    private var agentModels: [String: String] = [:]
    private var agentDescriptions: [String: String] = [:]
    private var agentModes: [String: String] = [:]
    private var instructionText = ""
    private var disabledTools: Set<String> = []
    private var defaultAgent = "build"
    /// Model→tool rounds one prompt may take; `max_steps` in config.json overrides it.
    private var maxSteps = 40

    private init() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            self.store.statusesSnapshot().forEach { sid, _ in self.store.setStatus(sid, "idle") }
            Task { await self.zen.refreshCatalog() }
        }
    }

    func start() {
        guard !initialized else { return }
        initialized = true
        AgentPaths.prepare()
        reloadConfig()
        _ = zen.defaultModel()
    }

    func reloadConfig() {
        let cfg = loadConfig()
        var prompts: [String: String] = [:]
        var models: [String: String] = [:]
        var descriptions: [String: String] = [:]
        var modes: [String: String] = [:]

        func ingest(_ dict: [String: Any]) {
            for (name, value) in dict {
                guard let a = value as? [String: Any] else { continue }
                if let p = (a["prompt"] as? String) ?? (a["system"] as? String), !p.isEmpty { prompts[name] = p }
                if let m = modelID(a["model"]) { models[name] = m }
                if let d = a["description"] as? String { descriptions[name] = d }
                if let m = a["mode"] as? String { modes[name] = m }
            }
        }
        if let a = cfg["agents"] as? [String: Any] { ingest(a) }
        if let a = cfg["agent"] as? [String: Any] { ingest(a) }
        agentPrompts = prompts
        agentModels = models
        agentDescriptions = descriptions
        agentModes = modes
        if let d = cfg["default_agent"] as? String, !d.isEmpty { defaultAgent = d }

        if let m = modelID(cfg["model"]) {
            ServerConfig.shared.zenModel = m
        }
        // Rule for the Zen key: the Keychain is the source of truth. `apiKey` in
        // config.json is imported once, when the Keychain has no key yet. Removing it
        // from config.json does not clear the Keychain value: Settings shows the key
        // that is actually used, and its key field is the way to replace it.
        if ServerConfig.shared.zenKey.isEmpty, let key = configAPIKey(cfg) {
            ServerConfig.shared.zenKey = key
        }

        var disabled: Set<String> = []
        if let rules = cfg["permissions"] as? [[String: Any]] {
            for r in rules {
                if (r["effect"] as? String) == "deny", let action = r["action"] as? String {
                    disabled.insert(normalizePermission(action))
                }
            }
        }
        if let old = cfg["permission"] as? [String: Any] {
            for (k, v) in old {
                if let s = v as? String, s == "deny" { disabled.insert(normalizePermission(k)) }
                if let d = v as? [String: Any], (d["*"] as? String) == "deny" { disabled.insert(normalizePermission(k)) }
            }
        }
        if let tools = cfg["tools"] as? [String: Any] {
            for (k, v) in tools where (v as? Bool) == false { disabled.insert(normalizePermission(k)) }
        }
        disabledTools = disabled

        // Real tasks (explore, edit, run, fix) routinely need more than a dozen rounds.
        var steps = 40
        if let configured = cfg["max_steps"] as? NSNumber {
            steps = max(1, min(200, configured.intValue))
        }
        maxSteps = steps

        var chunks: [String] = []
        if let list = cfg["instructions"] as? [String] {
            for item in list {
                chunks.append(contentsOf: readInstruction(item))
            }
        }
        let agentsFile = AgentPaths.workspace.appendingPathComponent("AGENTS.md")
        if FileManager.default.fileExists(atPath: agentsFile.path),
           let txt = try? String(contentsOf: agentsFile, encoding: .utf8) {
            chunks.append(txt)
        }
        var seen = Set<String>()
        instructionText = chunks.filter { seen.insert($0).inserted }.joined(separator: "\n\n")
    }

    private func normalizePermission(_ key: String) -> String {
        switch key {
        case "write", "edit", "delete", "move", "mkdir": return "edit"
        case "read", "list", "grep", "glob": return "read"
        default: return key
        }
    }

    /// The OpenCode provider key from config.json (`providers` or legacy `provider`).
    /// `{env:…}` references and masked values are not keys.
    private func configAPIKey(_ cfg: [String: Any]) -> String? {
        for field in ["providers", "provider"] {
            if let opts = ((cfg[field] as? [String: Any])?["opencode"] as? [String: Any])?["options"] as? [String: Any],
               let value = opts["apiKey"] as? String, !value.isEmpty, !value.hasPrefix("{env:"),
               !value.hasPrefix(Self.keyMask) {
                return value
            }
        }
        return nil
    }

    private static let keyMask = "••••"

    /// `"••••1234"`: enough to recognise the key, not enough to use it.
    private static func maskAPIKey(_ key: String) -> String {
        key.count <= 4 ? keyMask : keyMask + key.suffix(4)
    }

    private func maskAPIKeys(_ cfg: [String: Any]) -> [String: Any] {
        var out = cfg
        for field in ["providers", "provider"] {
            guard var providers = out[field] as? [String: Any],
                  var open = providers["opencode"] as? [String: Any],
                  var opts = open["options"] as? [String: Any],
                  let key = opts["apiKey"] as? String, !key.isEmpty else { continue }
            // Show the key that is actually used: the Keychain value wins.
            let effective = ServerConfig.shared.zenKey.isEmpty ? key : ServerConfig.shared.zenKey
            opts["apiKey"] = Self.maskAPIKey(effective)
            open["options"] = opts
            providers["opencode"] = open
            out[field] = providers
        }
        return out
    }

    /// The editor saves what GET /config gave it, mask included: put the real key back.
    private func restoreMaskedAPIKeys(_ cfg: inout [String: Any]) {
        for field in ["providers", "provider"] {
            guard var providers = cfg[field] as? [String: Any],
                  var open = providers["opencode"] as? [String: Any],
                  var opts = open["options"] as? [String: Any],
                  let key = opts["apiKey"] as? String, key.hasPrefix(Self.keyMask) else { continue }
            let real = ServerConfig.shared.zenKey
            if real.isEmpty { opts.removeValue(forKey: "apiKey") } else { opts["apiKey"] = real }
            open["options"] = opts
            providers["opencode"] = open
            cfg[field] = providers
        }
    }

    private func modelID(_ value: Any?) -> String? {
        if let s = value as? String, s.contains("/") { return String(s.split(separator: "/").last ?? "") }
        if let obj = value as? [String: Any] {
            if let m = obj["model"] as? String { return m }
            if let m = obj["modelID"] as? String { return m }
        }
        return nil
    }

    private func readInstruction(_ item: String) -> [String] {
        if item.hasPrefix("http://") || item.hasPrefix("https://") { return [] }
        var path = item
        if path.hasPrefix("./") { path.removeFirst(2) }
        if path.hasSuffix("/**") { path.removeLast(3) }
        guard let url = AgentPaths.resolve(path) else { return [] }
        var urls: [URL] = []
        if path.contains("*") {
            let dir = url.deletingLastPathComponent()
            if let list = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                urls = list.filter { $0.pathExtension == "md" }
            }
        } else {
            urls = [url]
        }
        return urls.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.map { String($0.prefix(30_000)) }
    }

    // MARK: - SSE helpers

    func startEvents() {
        emit("server.connected", [:])
    }

    private func emit(_ type: String, _ properties: [String: Any]) {
        let payload: [String: Any] = ["type": type, "properties": properties]
        eventHandler?(payload)
    }

    private func emitMessage(_ sid: String, _ info: [String: Any]) {
        emit("message.updated", ["info": info])
        store.updateSession(sid)
    }

    private func emitPart(_ sid: String, _ mid: String, _ part: [String: Any]) {
        var p = part
        p["sessionID"] = sid
        p["messageID"] = mid
        emit("message.part.updated", ["part": p])
    }

    private func emitDelta(_ sid: String, _ mid: String, _ pid: String, _ field: String, _ delta: String) {
        emit("message.part.delta", [
            "sessionID": sid, "messageID": mid, "partID": pid,
            "field": field, "delta": delta
        ])
    }

    // MARK: - HTTP surface

    func handle(method: String, path: String, body: String) -> (Int, Any?) {
        start()
        let (route, query) = splitPath(path)
        let parts = route.split(separator: "/").map(String.init)
        let payload = parseJSON(body)

        if route == "/global/health" { return (200, ["healthy": true, "version": "1.0.0-ios"]) }
        if route == "/global/event" || route == "/event" { return (200, ["ok": true]) }
        if route == "/doc" || route == "/openapi.json" { return (404, ["error": "not found"]) }

        if route == "/config/providers" { return (200, providersPayload()) }
        if route == "/config" {
            // The editor gets the API key masked; the Keychain value never leaves the app this way.
            if method == "GET" { return (200, maskAPIKeys(loadConfig())) }
            if method == "PATCH" || method == "PUT" { return (200, saveConfig(payload)) }
        }
        if route == "/provider" {
            let models = zen.selectableModels
            return (200, [
                "all": [["id": "opencode", "name": "OpenCode Zen"]],
                "connected": zen.anonymous ? [] : ["opencode"],
                "default": ["opencode": zen.defaultModel()],
                "models": models.count
            ])
        }
        if route == "/provider/auth" {
            return (200, ["opencode": [["type": "api", "label": "API-ключ OpenCode Console"]]])
        }
        if route == "/experimental/console/orgs" {
            if let email = zen.accountEmail {
                return (200, ["orgs": [["accountEmail": email, "orgName": "OpenCode", "active": true]]])
            }
            return (200, ["orgs": []])
        }
        if route == "/agent" {
            return (200, agentsPayload())
        }
        if route == "/command" { return (200, []) }
        if route == "/project" || route == "/project/current" {
            let p: [String: Any] = ["id": "local", "worktree": AgentPaths.workspace.path, "name": "OpenCode"]
            return (200, route == "/project" ? [p] : p)
        }
        if route == "/vcs" { return (200, ["branch": ""]) }
        if route == "/path" { return (200, ["cwd": AgentPaths.workspace.path, "root": AgentPaths.workspace.path]) }
        if route == "/mcp" { return (200, [:]) }
        if route == "/lsp" { return (200, []) }
        if route == "/formatter" { return (200, []) }
        if route == "/permission" || route == "/question" { return (200, []) }
        if route == "/file" {
            return (200, listFiles(query["path"] ?? "."))
        }
        if route == "/file/content" {
            return (200, readFileContent(query["path"] ?? ""))
        }
        if route == "/file/status" {
            let all = store.allSessions().flatMap { store.diffs($0["id"] as? String ?? "") }
            return (200, all.map { ["path": $0["file"] as? String ?? "", "status": "modified",
                                   "added": $0["additions"] as? Int ?? 0, "removed": $0["deletions"] as? Int ?? 0] })
        }
        if route == "/find/file" {
            return (200, findFiles(query["query"] ?? "", limit: Int(query["limit"] ?? "") ?? 30))
        }
        if route == "/find" {
            return (200, (try? grep(query["pattern"] ?? "", path: query["path"] ?? ".")) ?? [])
        }

        // sessions
        if route == "/session" {
            if method == "GET" { return (200, store.allSessions()) }
            if method == "POST" {
                let title = payload["title"] as? String
                let s = store.createSession(title: title ?? "Новая сессия", parentID: payload["parentID"] as? String)
                emit("session.created", ["info": s])
                return (200, s)
            }
        }
        if route == "/session/status" {
            var out: [String: Any] = [:]
            store.statusesSnapshot().forEach { out[$0.key] = ["type": $0.value] }
            return (200, out)
        }
        if parts.count >= 2 && parts[0] == "session" {
            let sid = parts[1]
            if parts.count == 2 {
                guard let s = store.session(sid) else { return (404, ["error": "session not found"]) }
                if method == "GET" { return (200, s) }
                if method == "PATCH" {
                    store.updateSession(sid, title: payload["title"] as? String)
                    if let updated = store.session(sid) {
                        emit("session.updated", ["info": updated])
                        return (200, updated)
                    }
                }
                if method == "DELETE" {
                    // Detach the run before the session disappears; the cancelled task
                    // then finds another registration (none) and stays silent.
                    lock.lock()
                    let current = running[sid]
                    running[sid] = nil
                    lock.unlock()
                    current?.task.cancel()
                    shell.cancelAll()
                    store.deleteSession(sid)
                    emit("session.deleted", ["info": s])
                    return (200, true)
                }
            }
            guard let s = store.session(sid) else { return (404, ["error": "session not found"]) }
            if parts.count >= 3 {
                switch parts[2] {
                case "message":
                    if method == "GET" { return (200, store.allMessages(sid)) }
                    if method == "POST" { startPrompt(sessionID: sid, body: payload); return (204, nil) }
                case "prompt_async":
                    startPrompt(sessionID: sid, body: payload)
                    return (204, nil)
                case "abort":
                    lock.lock()
                    let current = running[sid]
                    running[sid] = nil
                    lock.unlock()
                    current?.task.cancel()
                    // The shell command may outlive the task that started it.
                    shell.cancelAll()
                    store.setStatus(sid, "idle")
                    emit("session.status", ["sessionID": sid, "status": ["type": "idle"]])
                    emit("session.idle", ["sessionID": sid])
                    return (200, true)
                case "todo":
                    return (200, store.todos(sid))
                case "diff":
                    return (200, store.diffs(sid))
                case "revert":
                    if let mid = payload["messageID"] as? String {
                        store.deleteMessages(sid, from: mid)
                        emit("session.updated", ["info": s])
                    }
                    return (200, true)
                case "unrevert":
                    store.restoreMessages(sid)
                    emit("session.updated", ["info": s])
                    return (200, true)
                case "fork":
                    let new = store.createSession(title: (s["title"] as? String ?? "Сессия") + " (fork)")
                    let copied = store.truncateForFork(sid, before: payload["messageID"] as? String)
                    store.setMessages(new["id"] as? String ?? "", copied)
                    emit("session.created", ["info": new])
                    return (200, new)
                case "share":
                    if method == "DELETE" { return (200, true) }
                    return (200, ["share": ["url": ""]])
                case "summarize", "init", "command", "shell":
                    return (200, false)
                case "children":
                    return (200, store.allSessions().filter { ($0["parentID"] as? String) == sid })
                default:
                    break
                }
            }
        }

        if parts.count >= 2 && parts[0] == "auth" && parts[1] == "opencode" {
            if method == "DELETE" {
                zen.logout()
                return (200, true)
            }
            if method == "PUT" {
                if let key = payload["key"] as? String, !key.isEmpty {
                    zen.cancelLogin()
                    ServerConfig.shared.zenAccess = ""
                    ServerConfig.shared.zenRefresh = ""
                    ServerConfig.shared.zenEmail = ""
                    ServerConfig.shared.zenKey = key
                    return (200, true)
                }
                return (400, ["error": "key required"])
            }
        }

        if parts.count >= 3 && parts[0] == "permission" && parts[2] == "reply" { return (200, true) }
        if parts.count >= 3 && parts[0] == "question" && parts[2] == "reply" { return (200, true) }
        if parts.count >= 3 && parts[0] == "question" && parts[2] == "reject" { return (200, true) }

        if parts.count >= 3 && parts[0] == "pty" {
            if parts[2] == "connect" { return (200, ["ok": true]) }
        }
        if route == "/pty" {
            if method == "GET" { return (200, [["id": "pty_local", "title": "shell", "cwd": AgentPaths.workspace.path, "status": "running"]]) }
            if method == "POST" { return (200, ["id": "pty_local", "title": "shell", "cwd": AgentPaths.workspace.path, "status": "running"]) }
        }
        if parts.count >= 2 && parts[0] == "pty" {
            return (200, true)
        }

        if route == "/instance/dispose" || route == "/log" || route.hasPrefix("/tui/") { return (200, true) }
        if route == "/model" || route == "/skill" || route == "/reference" { return (200, []) }

        return (404, ["error": "not found", "path": route])
    }

    private func splitPath(_ raw: String) -> (String, [String: String]) {
        guard let q = raw.firstIndex(of: "?") else { return (raw, [:]) }
        let route = String(raw[..<q])
        let queryText = String(raw[raw.index(after: q)...])
        var query: [String: String] = [:]
        for pair in queryText.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 {
                let k = kv[0].removingPercentEncoding ?? kv[0]
                let v = kv[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? kv[1]
                query[k] = v
            }
        }
        return (route, query)
    }

    private func parseJSON(_ text: String) -> [String: Any] {
        guard let data = text.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return obj
    }

    // MARK: - config

    private func loadConfig() -> [String: Any] {
        var cfg: [String: Any] = [:]
        let user = AgentPaths.userConfigFile
        let internalCfg = AgentPaths.configFile
        if let text = try? String(contentsOf: user, encoding: .utf8),
           let data = stripJSONC(text).data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            cfg = obj
        } else if let text = try? String(contentsOf: internalCfg, encoding: .utf8),
                  let data = stripJSONC(text).data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            cfg = obj
        }
        let hasModel = (cfg["model"] as? String)?.isEmpty == false || cfg["model"] is [String: Any]
        if !hasModel {
            cfg["model"] = "opencode/\(zen.defaultModel())"
        }
        if cfg["plugins"] == nil { cfg["plugins"] = [] }
        if cfg["plugin"] == nil { cfg["plugin"] = [] }
        if cfg["mcp"] == nil { cfg["mcp"] = [:] }
        return cfg
    }

    private func saveConfig(_ patch: [String: Any]) -> [String: Any] {
        var cfg = loadConfig()
        patch.forEach { cfg[$0.key] = $0.value }
        restoreMaskedAPIKeys(&cfg)
        if let data = try? JSONSerialization.data(withJSONObject: cfg, options: [.prettyPrinted]) {
            try? data.write(to: AgentPaths.userConfigFile, options: .atomic)
        }
        reloadConfig()
        return cfg
    }

    private func agentsPayload() -> [[String: Any]] {
        var list: [[String: Any]] = [
            ["name": "build", "mode": "primary", "description": agentDescriptions["build"] ?? "Пишет код и меняет файлы"],
            ["name": "plan", "mode": "primary", "description": agentDescriptions["plan"] ?? "Только читает и планирует"],
            ["name": "general", "mode": "subagent", "description": "Исследует проект"]
        ]
        for (name, mode) in agentModes where !["build", "plan", "general"].contains(name) {
            list.append(["name": name, "mode": mode, "description": agentDescriptions[name] ?? ""])
        }
        for name in agentPrompts.keys where !["build", "plan", "general"].contains(name) && agentModes[name] == nil {
            list.append(["name": name, "mode": "primary", "description": agentDescriptions[name] ?? ""])
        }
        list.sort { a, b in
            let an = a["name"] as? String ?? ""
            let bn = b["name"] as? String ?? ""
            if an == defaultAgent { return true }
            if bn == defaultAgent { return false }
            let am = a["mode"] as? String == "subagent" ? 1 : 0
            let bm = b["mode"] as? String == "subagent" ? 1 : 0
            return am < bm
        }
        return list
    }

    private func providersPayload() -> [String: Any] {
        reloadConfig()
        var map: [String: Any] = [:]
        for m in zen.selectableModels { map[m.id] = m.ui }
        return [
            "providers": [[
                "id": "opencode",
                "name": "OpenCode Zen",
                "models": map
            ]],
            "default": ["opencode": zen.defaultModel()]
        ]
    }

    // MARK: - files

    private func listFiles(_ raw: String) -> [[String: Any]] {
        guard let dir = AgentPaths.resolve(raw) else { return [] }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return [] }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])) ?? []
        return items.compactMap { url in
            let rel = AgentPaths.relative(url)
            if rel.hasPrefix(".opencode") || rel.hasPrefix(".git") { return nil }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDirectory = values?.isDirectory ?? false
            return [
                "name": url.lastPathComponent,
                "path": rel,
                "absolute": url.path,
                "type": isDirectory ? "directory" : "file",
                "ignored": false,
                "size": values?.fileSize ?? 0
            ]
        }.sorted {
            let a = ($0["type"] as? String) == "directory" ? 0 : 1
            let b = ($1["type"] as? String) == "directory" ? 0 : 1
            if a != b { return a < b }
            return ($0["name"] as? String ?? "").localizedCaseInsensitiveCompare($1["name"] as? String ?? "") == .orderedAscending
        }
    }

    private func readFileContent(_ raw: String) -> [String: Any] {
        guard let url = AgentPaths.resolve(raw), FileManager.default.fileExists(atPath: url.path) else {
            return ["type": "text", "content": "", "error": "not found"]
        }
        let ext = url.pathExtension.lowercased()
        let image = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "ico"].contains(ext)
        if image, let data = try? Data(contentsOf: url) {
            return ["type": "file", "encoding": "base64", "mimeType": "image/\(ext == "jpg" ? "jpeg" : ext)",
                    "content": data.base64EncodedString()]
        }
        guard let data = try? Data(contentsOf: url), data.count < 4_000_000,
              let text = String(data: data, encoding: .utf8) else {
            return ["type": "text", "content": "Бинарный файл — не отображается"]
        }
        return ["type": "text", "content": text]
    }

    private func findFiles(_ query: String, limit: Int) -> [String] {
        let q = query.lowercased()
        guard !q.isEmpty else { return [] }
        var out: [String] = []
        let root = AgentPaths.workspace
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                    options: [.skipsHiddenFiles]) else { return [] }
        for case let url as URL in e {
            if out.count >= max(1, min(limit, 200)) { break }
            let name = url.lastPathComponent.lowercased()
            if name.contains(q) {
                var rel = AgentPaths.relative(url)
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { rel += "/" }
                out.append(rel)
            }
        }
        return out
    }

    /// Regex search over text files below `path`. The pattern is compiled with
    /// `NSRegularExpression` (case-sensitive, as documented), so a broken regex is
    /// reported to the model instead of turning into «Совпадений нет».
    private func grep(_ pattern: String, path: String, include: String = "") throws -> [[String: Any]] {
        guard let base = AgentPaths.resolve(path) else { return [] }
        let regex = try NSRegularExpression(pattern: pattern)
        var hits: [[String: Any]] = []
        let files = walkFiles(base)
        for file in files {
            if Task.isCancelled { break }
            if hits.count >= 100 { break }
            if !include.isEmpty, !globMatches(include, file.lastPathComponent) { continue }
            guard let data = try? Data(contentsOf: file), data.count < 1_000_000,
                  let text = String(data: data, encoding: .utf8) else { continue }
            for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if regex.firstMatch(in: String(line), range: NSRange(location: 0, length: line.utf16.count)) != nil {
                    // A minified source line can be a whole file: the model gets its start only.
                    let shown = line.count > 400 ? "\(line.prefix(400))…[строка обрезана: \(line.count) символов]" : String(line)
                    hits.append(["path": AgentPaths.relative(file), "line_number": i + 1, "lines": shown])
                    if hits.count >= 100 { break }
                }
            }
        }
        return hits
    }

    private func walkFiles(_ root: URL) -> [URL] {
        var out: [URL] = []
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                    options: [.skipsHiddenFiles]) else { return out }
        for case let url as URL in e {
            let rel = AgentPaths.relative(url)
            if rel.hasPrefix(".opencode") || rel.hasPrefix(".git") || rel.contains("node_modules/") || rel.contains(".git/") { continue }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
            out.append(url)
            if out.count > 3000 { break }
        }
        return out
    }

    // MARK: - prompt / agent loop

    private func startPrompt(sessionID: String, body: [String: Any]) {
        reloadConfig()
        guard let session = store.session(sessionID) else { return }
        let mid = body["messageID"] as? String ?? newID("msg_")
        let agent = body["agent"] as? String ?? defaultAgent
        let modelObj = body["model"] as? [String: Any] ?? [:]
        let modelID = modelObj["modelID"] as? String ?? agentModels[agent] ?? modelFromConfig()
        let providerID = modelObj["providerID"] as? String ?? "opencode"
        var parts = body["parts"] as? [[String: Any]] ?? []
        if parts.isEmpty, let text = body["text"] as? String {
            parts = [["type": "text", "text": text]]
        }

        let text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if (session["title"] as? String ?? "Новая сессия") == "Новая сессия" && !text.isEmpty {
            store.updateSession(sessionID, title: String(text.prefix(70)).replacingOccurrences(of: "\n", with: " "))
        }
        if let updated = store.session(sessionID) { emit("session.updated", ["info": updated]) }

        var normalizedParts: [[String: Any]] = []
        for (i, var p) in parts.enumerated() {
            p["id"] = p["id"] as? String ?? newID("prt_")
            p["sessionID"] = sessionID
            p["messageID"] = mid
            p["_order"] = i
            normalizedParts.append(p)
        }
        let info: [String: Any] = [
            "id": mid, "sessionID": sessionID, "role": "user",
            "time": ["created": nowMs()],
            "agent": agent,
            "model": ["providerID": providerID, "modelID": modelID]
        ]
        store.appendMessage(sessionID, ["info": info, "parts": normalizedParts])
        emitMessage(sessionID, info)
        for p in normalizedParts { emitPart(sessionID, mid, p) }

        store.setStatus(sessionID, "busy")
        emit("session.status", ["sessionID": sessionID, "status": ["type": "busy"]])
        store.updateSession(sessionID)

        let runID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runAgent(sessionID: sessionID, modelID: modelID, agent: agent, runID: runID)
        }
        lock.lock()
        running[sessionID]?.task.cancel()
        running[sessionID] = AgentRun(id: runID, task: task)
        lock.unlock()
    }

    private func modelFromConfig() -> String {
        let cfg = loadConfig()
        if let m = cfg["model"] as? String, m.contains("/") {
            return String(m.split(separator: "/").last ?? "")
        }
        return zen.defaultModel()
    }

    /// Ends the run registered under `runID`. A run that was aborted or replaced
    /// is no longer registered and stays silent; a deleted session has nobody to notify.
    private func finish(sessionID: String, runID: UUID) {
        lock.lock()
        guard running[sessionID]?.id == runID else {
            lock.unlock()
            return
        }
        running[sessionID] = nil
        lock.unlock()
        guard store.session(sessionID) != nil else { return }
        store.setStatus(sessionID, "idle")
        store.updateSession(sessionID)
        store.save()
        emit("session.status", ["sessionID": sessionID, "status": ["type": "idle"]])
        emit("session.idle", ["sessionID": sessionID])
    }

    private func runAgent(sessionID: String, modelID: String, agent: String, runID: UUID) async {
        // Snapshot of config-derived state: reloadConfig() rewrites it on another thread.
        let disabled = disabledTools
        let prompts = agentPrompts
        let instructions = instructionText
        let plan = agent == "plan"
        let stepLimit = maxSteps
        var iterations = 0
        var totalInput = 0
        var totalOutput = 0
        var totalReasoning = 0
        var totalCost = 0.0

        while iterations < stepLimit {
            if Task.isCancelled || store.session(sessionID) == nil { finish(sessionID: sessionID, runID: runID); return }
            iterations += 1
            let assistantID = newID("msg_")
            var info: [String: Any] = [
                "id": assistantID, "sessionID": sessionID, "role": "assistant",
                "providerID": "opencode", "modelID": modelID,
                "time": ["created": nowMs()]
            ]
            store.appendMessage(sessionID, ["info": info, "parts": []])
            emitMessage(sessionID, info)

            var text = ""
            var reasoning = ""
            var textPart: [String: Any]? = nil
            var reasoningPart: [String: Any]? = nil
            var toolParts: [[String: Any]] = []

            // Stores what was streamed so far. Used when the turn completes and when the
            // run is stopped, so Stop keeps the partial answer instead of erasing it.
            func persistParts() {
                if textPart == nil, !text.isEmpty {
                    textPart = ["id": newID("prt_"), "type": "text", "text": ""]
                }
                if var p = textPart {
                    p["text"] = text
                    p["sessionID"] = sessionID; p["messageID"] = assistantID
                    self.store.updateMessage(sessionID, assistantID, part: p)
                    self.emitPart(sessionID, assistantID, p)
                }
                if reasoningPart == nil, !reasoning.isEmpty {
                    reasoningPart = ["id": newID("prt_"), "type": "reasoning", "text": "", "time": ["start": nowMs()]]
                }
                if var p = reasoningPart {
                    p["text"] = reasoning
                    let started = ((p["time"] as? [String: Any])?["start"] as? NSNumber)?.int64Value ?? nowMs()
                    p["time"] = ["start": started, "end": nowMs()]
                    p["sessionID"] = sessionID; p["messageID"] = assistantID
                    self.store.updateMessage(sessionID, assistantID, part: p)
                    self.emitPart(sessionID, assistantID, p)
                }
            }

            // Appends a note the user must see to the answer text.
            func appendVisibleNote(_ note: String) {
                if textPart == nil {
                    textPart = ["id": newID("prt_"), "type": "text", "text": ""]
                }
                text += note
                if let pid = textPart?["id"] as? String {
                    self.emitDelta(sessionID, assistantID, pid, "text", note)
                }
                persistParts()
            }

            do {
                let free = (zen.model(modelID)?.free ?? false) && FreeAgentProfile.shared.available
                let system = free ? FreeAgentProfile.shared.system(model: modelID)
                    : systemPrompt(agent: agent, prompts: prompts, instructions: instructions)
                let messages = buildProviderMessages(sessionID: sessionID, system: system, modelID: modelID)
                let tools = free ? FreeAgentProfile.shared.tools(readOnly: plan) : toolSchemas(readOnly: plan, disabled: disabled)
                let result = try await zen.stream(model: modelID, sessionID: sessionID, messages: messages, tools: tools) { field, delta in
                    if field == "text" {
                        text += delta
                        if textPart == nil {
                            textPart = ["id": newID("prt_"), "type": "text", "text": ""]
                            if var p = textPart {
                                p["sessionID"] = sessionID; p["messageID"] = assistantID
                                textPart = p
                                self.store.updateMessage(sessionID, assistantID, part: p)
                                self.emitPart(sessionID, assistantID, p)
                            }
                        }
                        if let p = textPart, let pid = p["id"] as? String {
                            self.emitDelta(sessionID, assistantID, pid, "text", delta)
                        }
                    } else {
                        reasoning += delta
                        if reasoningPart == nil {
                            reasoningPart = ["id": newID("prt_"), "type": "reasoning", "text": "", "time": ["start": nowMs()]]
                            if var p = reasoningPart {
                                p["sessionID"] = sessionID; p["messageID"] = assistantID
                                reasoningPart = p
                                self.store.updateMessage(sessionID, assistantID, part: p)
                                self.emitPart(sessionID, assistantID, p)
                            }
                        }
                        // The store keys reasoning on the field name, not on the part type.
                        if let p = reasoningPart, let pid = p["id"] as? String {
                            self.emitDelta(sessionID, assistantID, pid, "reasoning", delta)
                        }
                    }
                }

                // Stop pressed mid-stream: keep the partial answer, no error.
                if Task.isCancelled { persistParts(); finish(sessionID: sessionID, runID: runID); return }
                persistParts()

                let usage = result.usage
                totalInput += usage["input"] as? Int ?? 0
                totalOutput += usage["output"] as? Int ?? 0
                totalReasoning += usage["reasoning"] as? Int ?? 0
                totalCost += result.cost

                for call in result.toolCalls {
                    if Task.isCancelled { break }
                    // Arguments that are not a JSON object go back to the model as a tool
                    // error instead of quietly becoming an empty input.
                    let rawArguments = call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                    let parsed: [String: Any]?
                    if rawArguments.isEmpty {
                        parsed = [:]
                    } else {
                        parsed = (try? JSONSerialization.jsonObject(with: Data(rawArguments.utf8))) as? [String: Any]
                    }
                    let input = parsed ?? [:]
                    var part: [String: Any] = [
                        "id": newID("prt_"), "sessionID": sessionID, "messageID": assistantID,
                        "type": "tool", "callID": call.id, "tool": call.name,
                        "state": ["status": "running", "input": input, "title": call.name, "time": ["start": nowMs()]]
                    ]
                    store.updateMessage(sessionID, assistantID, part: part)
                    emitPart(sessionID, assistantID, part)

                    let outcome: ToolOutcome
                    if let parsed {
                        outcome = await executeTool(name: call.name, input: parsed, sessionID: sessionID,
                                                    readOnly: plan, disabled: disabled)
                    } else {
                        outcome = ToolOutcome(output: "", metadata: nil,
                                              error: "аргументы не являются корректным JSON: \(String(call.arguments.prefix(200)))")
                    }
                    var state: [String: Any] = [
                        "status": outcome.error == nil ? "completed" : "error",
                        "input": input,
                        "title": call.name,
                        "time": ["start": ((part["state"] as? [String: Any])?["time"] as? [String: Any])?["start"] as? Int64 ?? nowMs(), "end": nowMs()],
                        "output": outcome.output
                    ]
                    if let err = outcome.error { state["error"] = err }
                    if let meta = outcome.metadata { state["metadata"] = meta }
                    part["state"] = state
                    store.updateMessage(sessionID, assistantID, part: part)
                    emitPart(sessionID, assistantID, part)
                    toolParts.append(part)
                }

                var completed = info
                completed["time"] = ["created": ((info["time"] as? [String: Any])?["created"] as? NSNumber)?.int64Value ?? nowMs(), "completed": nowMs()]
                completed["tokens"] = [
                    "input": totalInput, "output": totalOutput,
                    "reasoning": totalReasoning,
                    "cache": ["read": 0, "write": 0]
                ]
                completed["cost"] = totalCost
                store.updateMessage(sessionID, assistantID, info: completed)
                emitMessage(sessionID, completed)
                info = completed

                if Task.isCancelled { persistParts(); finish(sessionID: sessionID, runID: runID); return }
                if result.toolCalls.isEmpty {
                    finish(sessionID: sessionID, runID: runID)
                    return
                }
                // Plan mode keeps going with read-only tools until a turn has no tool calls.
                if iterations >= stepLimit {
                    // The cap is hit while the model still asked for tools.
                    appendVisibleNote("\n\nДостигнут лимит шагов — отправьте „продолжай“, чтобы агент продолжил")
                    finish(sessionID: sessionID, runID: runID)
                    return
                }
                // Continue the loop so the model can see tool results and answer.
            } catch {
                // Stop pressed: not a provider failure — keep the partial answer, no alert.
                if Task.isCancelled || (error as? ZenError)?.cancelled == true || BoringTransport.isCancellation(error) {
                    persistParts()
                    finish(sessionID: sessionID, runID: runID)
                    return
                }
                let message: String
                if let ze = error as? ZenError {
                    if ze.status == 401 {
                        message = "Нужен вход в аккаунт OpenCode или API-ключ. Откройте Настройки → Аккаунт opencode."
                    } else if ze.status == 403 && ze.message.lowercased().contains("free") {
                        message = "Это бесплатная модель. Console разрешает их только официальному OpenCode. Выберите платную модель или ключ Go."
                    } else if ze.isQuota {
                        message = "Лимит этой модели/аккаунта. С API-ключом выбирайте платную модель: бесплатные работают только в официальном OpenCode. Для ключа Go приложение само пробует /inference/go; при нулевом балансе пополните Console."
                    } else {
                        message = ze.message
                    }
                } else {
                    message = shortError(error)
                }
                var failed = info
                failed["time"] = ["created": ((info["time"] as? [String: Any])?["created"] as? NSNumber)?.int64Value ?? nowMs(), "completed": nowMs()]
                failed["error"] = ["name": "ProviderError", "data": ["message": message]]
                store.updateMessage(sessionID, assistantID, info: failed)
                emitMessage(sessionID, failed)
                emit("session.error", ["sessionID": sessionID, "error": ["name": "ProviderError", "data": ["message": message]]])
                finish(sessionID: sessionID, runID: runID)
                return
            }
        }
        finish(sessionID: sessionID, runID: runID)
    }

    // MARK: - provider history

    private func systemPrompt(agent: String, prompts: [String: String], instructions: String) -> String {
        let mode = agent == "plan"
            ? "Режим plan: только анализируй, ищи и планируй. Не меняй файлы и не выполняй изменяющие команды."
            : "Режим build: можешь читать и менять файлы, выполнять команды."
        let base = prompts[agent] ?? "Ты OpenCode — AI-агент для программирования."
        let rules = """
        Ты работаешь полностью на iPhone, в песочнице приложения.
        Рабочая папка: \(AgentPaths.workspace.path)
        \(mode)

        У тебя есть настоящий Unix-shell (ios_system) и файловые инструменты.
        Доступны команды: ls, cat, head, tail, grep, egrep, sed, awk, sort, uniq, wc, cut, tr, diff, find, xargs, cp, mv, rm, mkdir, rmdir, touch, chmod, stat, du, df, cksum, md5, ln, readlink, tar, gzip, gunzip, date, echo, env, pwd, sleep, which, tee, uname, whoami.
        Это BSD-окружение, а не GNU: у sed -i нужен аргумент суффикса (sed -i '' file), некоторых GNU-флагов нет. Конвейеры и перенаправления работают.
        Git работает через встроенный libgit2: init, status, add, reset, commit -m (и -am, --amend), log, diff, branch, checkout, switch, rev-parse, remote, config, clone. fetch/pull/push не поддерживаются; неподдерживаемые флаги возвращают ошибку.
        Python 3.13 доступен как beta: python3 script.py и python3 -c "код". Нет pip и компиляторов; ssl/sqlite3 включены.
        Недоступны: node, npm, компиляторы, установка пакетов. Не пытайся их запускать.
        Для правок используй инструменты edit/write; для осмотра — read/list/grep/bash.
        Все пути — внутри рабочей папки. Не выходи за её пределы.
        Сначала изучи файлы, потом меняй. Делай минимальные аккуратные изменения.
        Для многошаговых задач используй todowrite.
        Отвечай на языке пользователя, кратко и по делу. Код — в блоках ```.
        """
        if instructions.isEmpty { return base + "\n\n" + rules }
        return base + "\n\n" + rules + "\n\nПравила проекта:\n" + String(instructions.prefix(60_000))
    }

    /// Rough token estimate: about four characters per token.
    private static func tokens(_ text: String) -> Int {
        text.isEmpty ? 0 : (text.count + 3) / 4
    }

    /// One user question together with everything the agent answered to it.
    private struct ProviderTurn {
        var messages: [[String: Any]] = []
        /// Positions in `messages` of tool results, oldest first.
        var toolIndexes: [Int] = []
        /// Approximate token cost.
        var cost = 0
    }

    /// Provider history within a token budget. The system prompt (with the project
    /// rules), user text, assistant text and every tool output all count. When the
    /// budget runs out, the oldest tool results are evicted first, then whole turns.
    private func buildProviderMessages(sessionID: String, system: String, modelID: String) -> [[String: Any]] {
        let context = zen.model(modelID)?.context ?? 200_000
        var budget = min(context / 2, 128_000) - Self.tokens(system)
        let all = store.allMessages(sessionID)

        // Oldest → newest, grouped into turns.
        var turns: [ProviderTurn] = []
        var turn = ProviderTurn()
        for message in all.suffix(40) {
            guard let info = message["info"] as? [String: Any],
                  let parts = message["parts"] as? [[String: Any]] else { continue }
            let role = info["role"] as? String ?? ""
            if role == "user" {
                let content = String(userContent(parts).prefix(60_000))
                if content.isEmpty { continue }
                turns.append(turn)
                turn = ProviderTurn()
                turn.messages.append(["role": "user", "content": content])
                turn.cost += Self.tokens(content)
            } else if role == "assistant" {
                let text = String(parts.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }
                    .joined(separator: "\n").prefix(30_000))
                let calls = parts.filter { ($0["type"] as? String) == "tool" }
                if text.isEmpty && calls.isEmpty { continue }
                var msg: [String: Any] = ["role": "assistant"]
                msg["content"] = text.isEmpty ? NSNull() : text
                var cost = Self.tokens(text)
                if !calls.isEmpty {
                    var toolCalls: [[String: Any]] = []
                    for p in calls {
                        guard let cid = p["callID"] as? String, let name = p["tool"] as? String else { continue }
                        let input = (p["state"] as? [String: Any])?["input"] as? [String: Any] ?? [:]
                        let args = jsonText(input)
                        toolCalls.append(["id": cid, "type": "function", "function": ["name": name, "arguments": args]])
                        cost += Self.tokens(args)
                    }
                    if !toolCalls.isEmpty { msg["tool_calls"] = toolCalls }
                }
                turn.messages.append(msg)
                for p in calls {
                    guard let cid = p["callID"] as? String else { continue }
                    let state = p["state"] as? [String: Any] ?? [:]
                    let output = state["output"] as? String ?? state["error"] as? String ?? ""
                    // Producers cap themselves with a specific note; this is the last line of defence.
                    let content = ToolOutput.capped(output, hint: "уточните запрос")
                    turn.toolIndexes.append(turn.messages.count)
                    turn.messages.append(["role": "tool", "tool_call_id": cid, "content": content])
                    cost += Self.tokens(content)
                }
                turn.cost += cost
            }
        }
        turns.append(turn)

        // Newest → oldest: keep what fits. The latest turn is always kept.
        let placeholder = "[старый результат инструмента удалён из контекста]"
        var kept: [ProviderTurn] = []
        for stored in turns.reversed() {
            var item = stored
            while item.cost > budget, !item.toolIndexes.isEmpty {
                let index = item.toolIndexes.removeFirst()
                item.cost += Self.tokens(item.messages[index]["content"] as? String ?? "") - Self.tokens(placeholder)
                item.messages[index]["content"] = placeholder
            }
            if item.cost > budget, !kept.isEmpty { break }
            kept.append(item)
            budget -= item.cost
            if budget <= 0 { break }
        }
        var out: [[String: Any]] = [["role": "system", "content": system]]
        out.append(contentsOf: kept.reversed().flatMap { $0.messages })
        return out
    }

    private func userContent(_ parts: [[String: Any]]) -> String {
        var chunks: [String] = []
        for p in parts {
            let type = p["type"] as? String ?? ""
            if type == "text", let t = p["text"] as? String, !t.isEmpty { chunks.append(t) }
            if type == "file" {
                let name = p["filename"] as? String ?? "файл"
                let mime = p["mime"] as? String ?? ""
                if mime.hasPrefix("text/"), let url = p["url"] as? String, let data = decodeDataURL(url),
                   let text = String(data: data, encoding: .utf8) {
                    chunks.append("\n\n--- \(name) ---\n\(ToolOutput.capped(text, hint: "приложите меньший файл"))")
                } else if let source = p["source"] as? [String: Any],
                          let path = (source["path"] as? String) ?? ((source["text"] as? [String: Any])?["value"] as? String),
                          let file = AgentPaths.resolve(path), let text = try? String(contentsOf: file, encoding: .utf8) {
                    chunks.append("\n\n--- \(AgentPaths.relative(file)) ---\n\(ToolOutput.capped(text, hint: "файл слишком велик, прочитайте его инструментом read"))")
                } else {
                    chunks.append("[прикреплён файл: \(name)]")
                }
            }
        }
        return chunks.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func decodeDataURL(_ url: String) -> Data? {
        guard let comma = url.firstIndex(of: ",") else { return nil }
        let meta = String(url[..<comma])
        guard meta.contains(";base64") else { return String(url[url.index(after: comma)...]).data(using: .utf8) }
        let b64 = String(url[url.index(after: comma)...])
        return Data(base64Encoded: b64)
    }

    // MARK: - tools

    private struct ToolOutcome {
        var output: String
        var metadata: [String: Any]?
        var error: String?
    }

    /// One bound for everything a tool hands back to the model. The UI may keep more; what the
    /// model sees never exceeds it, and never loses text without a note saying so.
    private enum ToolOutput {
        static let maxChars = 24_000
        /// A result that a producer already capped ends with its own short note just above the bound.
        private static let noteAllowance = 200

        /// Trims `text` to `maxChars` and appends `hint` on how to get the rest. Text that a
        /// producer already capped is returned unchanged, so its more specific note survives.
        static func capped(_ text: String, hint: String) -> String {
            guard text.count > maxChars + noteAllowance else { return text }
            let shown = String(text.prefix(maxChars))
            return shown + "\n…[вывод обрезан: показаны первые \(maxChars) символов из \(text.count); \(hint)]"
        }
    }

    private func toolSchemas(readOnly: Bool, disabled: Set<String>) -> [[String: Any]] {
        func fn(_ name: String, _ desc: String, _ props: [String: Any], _ required: [String]) -> [String: Any] {
            ["type": "function", "function": [
                "name": name, "description": desc,
                "parameters": ["type": "object", "properties": props, "required": required]
            ]]
        }
        let str: [String: Any] = ["type": "string"]
        let int: [String: Any] = ["type": "integer"]
        let bool: [String: Any] = ["type": "boolean"]
        let todoItem: [String: Any] = ["type": "object"]
        let todoSchema: [String: Any] = ["type": "array", "items": todoItem]
        var tools: [[String: Any]] = [
            fn("read", "Прочитать текстовый файл. offset/limit — номера строк.", ["filePath": str, "offset": int, "limit": int], ["filePath"]),
            fn("list", "Показать содержимое папки.", ["path": str], []),
            fn("grep", "Найти regex в текстовых файлах.", ["pattern": str, "path": str], ["pattern"]),
            fn("glob", "Найти файлы по glob-шаблону (например **/*.swift).", ["pattern": str], ["pattern"]),
            fn("webfetch", "Загрузить текст по URL.", ["url": str], ["url"]),
            fn("todowrite", "Обновить список задач сессии.", ["todos": todoSchema], ["todos"])
        ]
        if !readOnly {
            tools.insert(fn("bash", "Выполнить Unix-команду в рабочей папке. Доступны ls, cat, grep, sed, awk, find, sort, uniq, wc, diff, cp, mv, rm, mkdir, tar, git (init/status/add/reset/commit/log/diff/branch/checkout/switch/rev-parse/remote/config/clone) и python3 (без pip). Нет node, npm и компиляторов. timeout — лимит выполнения в миллисекундах (от 5 секунд до 10 минут).", ["command": str, "workdir": str, "timeout": int], ["command"]), at: 0)
            tools.append(fn("write", "Создать или полностью перезаписать файл.", ["filePath": str, "content": str], ["filePath", "content"]))
            tools.append(fn("edit", "Заменить точную строку oldString на newString в файле.", ["filePath": str, "oldString": str, "newString": str, "replaceAll": bool], ["filePath", "oldString", "newString"]))
            tools.append(fn("delete", "Удалить файл или папку внутри workspace.", ["filePath": str], ["filePath"]))
            tools.append(fn("move", "Переместить/переименовать файл.", ["from": str, "to": str], ["from", "to"]))
            tools.append(fn("mkdir", "Создать папку.", ["path": str], ["path"]))
        }
        return tools.filter { item in
            guard let fn = item["function"] as? [String: Any],
                  let name = fn["name"] as? String else { return true }
            return !disabled.contains(normalizePermission(name))
        }
    }

    /// Files that define the agent's own permissions: no write-class tool may touch them.
    private func isProtectedConfig(_ url: URL) -> Bool {
        let rel = AgentPaths.relative(url)
        return rel == "config.json" || rel == ".opencode" || rel.hasPrefix(".opencode/")
    }

    private func protectedConfigError(_ url: URL) -> ToolOutcome {
        ToolOutcome(output: "", metadata: nil,
                    error: "Агент не может менять собственные разрешения: \(AgentPaths.relative(url)) защищён. " +
                           "Правки config.json и .opencode/ выполняет пользователь.")
    }

    /// `readOnly` (plan mode) is enforced here, whatever tools the model was offered.
    private func executeTool(name: String, input: [String: Any], sessionID: String,
                             readOnly: Bool, disabled: Set<String>) async -> ToolOutcome {
        if disabled.contains(normalizePermission(name)) {
            return ToolOutcome(output: "", metadata: nil, error: "Инструмент \(name) запрещён в config.json")
        }
        if readOnly && ["bash", "write", "edit", "delete", "move", "mkdir"].contains(name) {
            return ToolOutcome(output: "", metadata: nil,
                               error: "В режиме plan инструмент \(name) недоступен: он меняет файлы или запускает команды. Опишите изменение текстом.")
        }
        switch name {
        case "bash":
            let cmd = input["command"] as? String ?? ""
            let workdir = (input["workdir"] as? String).flatMap { AgentPaths.resolve($0)?.path } ?? AgentPaths.workspace.path
            // `timeout` is documented in milliseconds; anything outside 5 s…10 min is clamped.
            let milliseconds = (input["timeout"] as? NSNumber)?.doubleValue ?? 90_000
            let seconds = min(600, max(5, milliseconds / 1000))
            // The typed result selects the async overload; the synchronous one would block this thread.
            let result: ShellResult = await shell.run(cmd, cwd: workdir, timeout: seconds)
            let (code, output) = (result.code, result.output)
            // What the model and the session see stays bounded even for a chatty command.
            var text = ToolOutput.capped(output, hint: "уточните команду или уменьшите вывод")
            if code != 0 {
                text = "[exit code: \(code)]" + (text.isEmpty ? "" : "\n" + text)
            }
            return ToolOutcome(output: text.isEmpty ? "(команда завершилась с кодом \(code), без вывода)" : text,
                               metadata: ["exit": Int(code)], error: nil)
        case "read":
            return readTool(input)
        case "write":
            return writeTool(input, sessionID: sessionID)
        case "edit":
            return editTool(input, sessionID: sessionID)
        case "list":
            let path = input["path"] as? String ?? "."
            let items = listFiles(path)
            let text = items.map { item -> String in
                let dir = (item["type"] as? String) == "directory"
                let name = item["name"] as? String ?? ""
                return dir ? "\(name)/" : "\(name)  \(item["size"] as? Int ?? 0) B"
            }.joined(separator: "\n")
            return ToolOutcome(output: text.isEmpty ? "(пусто)" : text, metadata: ["count": items.count], error: nil)
        case "grep":
            let pattern = input["pattern"] as? String ?? ""
            let path = input["path"] as? String ?? "."
            let include = input["include"] as? String ?? ""
            let hits: [[String: Any]]
            do {
                hits = try grep(pattern, path: path, include: include)
            } catch {
                // A broken regex is the model's mistake: tell it, instead of "no matches".
                return ToolOutcome(output: "", metadata: nil, error: "Некорректный regex: \(error.localizedDescription)")
            }
            var text = ToolOutput.capped(
                hits.prefix(100).map { "\($0["path"] as? String ?? ""):\($0["line_number"] as? Int ?? 0): \($0["lines"] as? String ?? "")" }.joined(separator: "\n"),
                hint: "уточните шаблон или папку")
            if hits.count >= 100 {
                text += "\n[показаны первые 100 совпадений — уточните шаблон или папку]"
            }
            return ToolOutcome(output: text.isEmpty ? "Совпадений нет" : text,
                               metadata: ["count": hits.count, "truncated": hits.count >= 100], error: nil)
        case "glob":
            return globTool(input)
        case "webfetch":
            return await webFetchTool(input)
        case "todowrite":
            let list = input["todos"] as? [[String: Any]] ?? []
            store.setTodos(sessionID, list)
            emit("todo.updated", ["sessionID": sessionID, "todos": list])
            return ToolOutcome(output: "Задачи обновлены (\(list.count))", metadata: nil, error: nil)
        case "delete":
            guard let raw = input["filePath"] as? String, let url = AgentPaths.resolve(raw) else {
                return ToolOutcome(output: "", metadata: nil, error: "Путь вне workspace")
            }
            guard url.path != AgentPaths.workspace.path else {
                return ToolOutcome(output: "", metadata: nil, error: "Нельзя удалить корень workspace")
            }
            if isProtectedConfig(url) { return protectedConfigError(url) }
            let before = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            do {
                try FileManager.default.removeItem(at: url)
                store.addDiff(sessionID, file: AgentPaths.relative(url), before: before, after: "")
                emit("session.diff", ["sessionID": sessionID, "diff": store.diffs(sessionID)])
                return ToolOutcome(output: "Удалено: \(AgentPaths.relative(url))", metadata: nil, error: nil)
            } catch { return ToolOutcome(output: "", metadata: nil, error: shortError(error)) }
        case "move":
            guard let from = input["from"] as? String, let to = input["to"] as? String,
                  let src = AgentPaths.resolve(from), let dst = AgentPaths.resolve(to) else {
                return ToolOutcome(output: "", metadata: nil, error: "Некорректные пути")
            }
            if isProtectedConfig(src) { return protectedConfigError(src) }
            if isProtectedConfig(dst) { return protectedConfigError(dst) }
            do {
                try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: src, to: dst)
                return ToolOutcome(output: "Перемещено: \(AgentPaths.relative(src)) → \(AgentPaths.relative(dst))", metadata: nil, error: nil)
            } catch { return ToolOutcome(output: "", metadata: nil, error: shortError(error)) }
        case "mkdir":
            guard let raw = input["path"] as? String, let url = AgentPaths.resolve(raw) else {
                return ToolOutcome(output: "", metadata: nil, error: "Некорректный путь")
            }
            if isProtectedConfig(url) { return protectedConfigError(url) }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                return ToolOutcome(output: "Создана папка \(AgentPaths.relative(url))", metadata: nil, error: nil)
            } catch { return ToolOutcome(output: "", metadata: nil, error: shortError(error)) }
        default:
            return ToolOutcome(output: "", metadata: nil, error: "Неизвестный инструмент: \(name)")
        }
    }

    private func readTool(_ input: [String: Any]) -> ToolOutcome {
        guard let raw = input["filePath"] as? String, let url = AgentPaths.resolve(raw) else {
            return ToolOutcome(output: "", metadata: nil, error: "Некорректный путь")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return ToolOutcome(output: "", metadata: nil, error: "Файл не найден: \(AgentPaths.relative(url))")
        }
        if isDirectory.boolValue {
            // A directory operand lists the directory instead of failing.
            let items = listFiles(AgentPaths.relative(url))
            let text = items.map { item -> String in
                (item["type"] as? String) == "directory" ? "\(item["name"] as? String ?? "")/" : (item["name"] as? String ?? "")
            }.joined(separator: "\n")
            return ToolOutcome(output: text.isEmpty ? "(пусто)" : text, metadata: ["count": items.count], error: nil)
        }
        // Byte budget: a huge file is cut, never read whole into memory.
        let byteBudget = 256 * 1024
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return ToolOutcome(output: "", metadata: nil, error: "Не удалось открыть файл")
        }
        let data = (try? handle.read(upToCount: byteBudget)) ?? Data()
        try? handle.close()
        guard let text = String(data: data, encoding: .utf8) else {
            return ToolOutcome(output: "", metadata: nil, error: "Бинарный файл — не отображается")
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? data.count
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let offset = max(1, input["offset"] as? Int ?? 1)
        let limit = max(1, min(input["limit"] as? Int ?? 2000, 5000))
        let slice = lines.dropFirst(offset - 1).prefix(limit)
        // The schema promises 2000 characters per line.
        var out = slice.enumerated().map { pair -> String in
            let line = pair.element
            let content = line.count > 2000 ? "\(line.prefix(2000))…[строка обрезана: \(line.count) символов]" : String(line)
            return "\(offset + pair.offset)|\(content)"
        }.joined(separator: "\n")
        var notes: [String] = []
        if offset > 1 || offset - 1 + slice.count < lines.count {
            notes.append("показаны строки \(offset)–\(offset + slice.count) из \(lines.count)")
        }
        if size > data.count {
            notes.append("файл обрезан: показаны первые \(data.count) байт из \(size)")
        }
        // The model gets a bounded part of the listing, then the notes that say how to continue.
        var result = ToolOutput.capped(out, hint: "задайте offset и limit, чтобы прочитать остальное")
        if !notes.isEmpty { result += "\n[\(notes.joined(separator: "; "))]" }
        return ToolOutcome(output: result, metadata: ["lines": slice.count, "total": lines.count], error: nil)
    }

    private func writeTool(_ input: [String: Any], sessionID: String) -> ToolOutcome {
        guard let raw = input["filePath"] as? String, let content = input["content"] as? String,
              let url = AgentPaths.resolve(raw) else {
            return ToolOutcome(output: "", metadata: nil, error: "Некорректный путь или содержимое")
        }
        if isProtectedConfig(url) { return protectedConfigError(url) }
        let before = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
            store.addDiff(sessionID, file: AgentPaths.relative(url), before: before, after: content)
            emit("session.diff", ["sessionID": sessionID, "diff": store.diffs(sessionID)])
            return ToolOutcome(output: "Записано \(content.utf8.count) байт в \(AgentPaths.relative(url))",
                               metadata: ["diff": unifiedDiff(before, content, path: AgentPaths.relative(url))], error: nil)
        } catch { return ToolOutcome(output: "", metadata: nil, error: shortError(error)) }
    }

    private func editTool(_ input: [String: Any], sessionID: String) -> ToolOutcome {
        guard let raw = input["filePath"] as? String, let old = input["oldString"] as? String,
              let new = input["newString"] as? String, let url = AgentPaths.resolve(raw) else {
            return ToolOutcome(output: "", metadata: nil, error: "Некорректные параметры")
        }
        if isProtectedConfig(url) { return protectedConfigError(url) }
        guard !old.isEmpty else {
            return ToolOutcome(output: "", metadata: nil, error: "oldString не может быть пустым")
        }
        guard var text = try? String(contentsOf: url, encoding: .utf8) else {
            return ToolOutcome(output: "", metadata: nil, error: "Файл не найден")
        }
        let before = text
        if input["replaceAll"] as? Bool == true {
            guard text.contains(old) else {
                return ToolOutcome(output: "", metadata: nil, error: "oldString не найден в файле")
            }
            text = text.replacingOccurrences(of: old, with: new)
        } else {
            // The schema promises the call FAILS when oldString is ambiguous.
            let occurrences = text.components(separatedBy: old).count - 1
            if occurrences == 0 {
                return ToolOutcome(output: "", metadata: nil, error: "oldString не найден в файле")
            }
            if occurrences > 1 {
                return ToolOutcome(output: "", metadata: nil,
                                   error: "oldString встречается несколько раз (\(occurrences)). Добавьте окружающие строки, чтобы совпадение было единственным, или используйте replaceAll")
            }
            if let range = text.range(of: old) {
                text.replaceSubrange(range, with: new)
            }
        }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            store.addDiff(sessionID, file: AgentPaths.relative(url), before: before, after: text)
            emit("session.diff", ["sessionID": sessionID, "diff": store.diffs(sessionID)])
            return ToolOutcome(output: "Изменено: \(AgentPaths.relative(url))",
                               metadata: ["diff": unifiedDiff(before, text, path: AgentPaths.relative(url))], error: nil)
        } catch { return ToolOutcome(output: "", metadata: nil, error: shortError(error)) }
    }

    /// Shell glob → regular expression for a slash-separated path. `**/` spans
    /// zero or more directories, `*` and `?` stay inside one path component.
    private func globRegex(_ pattern: String) -> NSRegularExpression? {
        var expression = "^"
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "*" {
                if i + 1 < chars.count, chars[i + 1] == "*" {
                    if i + 2 < chars.count, chars[i + 2] == "/" {
                        expression += "(?:.*/)?"
                        i += 3
                    } else {
                        expression += ".*"
                        i += 2
                    }
                } else {
                    expression += "[^/]*"
                    i += 1
                }
                continue
            }
            if c == "?" {
                expression += "[^/]"
                i += 1
                continue
            }
            if c == "{", i + 1 < chars.count, let close = chars[(i + 1)...].firstIndex(of: "}") {
                let options = String(chars[(i + 1)..<close]).split(separator: ",", omittingEmptySubsequences: false)
                    .map { NSRegularExpression.escapedPattern(for: String($0)) }
                expression += "(?:" + options.joined(separator: "|") + ")"
                i = close + 1
                continue
            }
            expression += NSRegularExpression.escapedPattern(for: String(c))
            i += 1
        }
        return try? NSRegularExpression(pattern: expression + "$")
    }

    private func globMatches(_ pattern: String, _ value: String) -> Bool {
        guard let regex = globRegex(pattern) else { return false }
        return regex.firstMatch(in: value, range: NSRange(location: 0, length: value.utf16.count)) != nil
    }

    private func globTool(_ input: [String: Any]) -> ToolOutcome {
        let pattern = input["pattern"] as? String ?? "*"
        // `path` is the directory to search in; without it the workspace root is used.
        var root = AgentPaths.workspace
        if let raw = input["path"] as? String, !raw.isEmpty {
            guard let dir = AgentPaths.resolve(raw) else {
                return ToolOutcome(output: "", metadata: nil, error: "Папка вне workspace")
            }
            root = dir
        }
        guard let regex = globRegex(pattern) else {
            return ToolOutcome(output: "", metadata: nil, error: "Некорректный glob-шаблон")
        }
        let prefix = AgentPaths.relative(root)
        var results: [String] = []
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                    options: [.skipsHiddenFiles]) else {
            return ToolOutcome(output: "", metadata: nil, error: "Не удалось прочитать workspace")
        }
        for case let url as URL in e {
            if Task.isCancelled { break }
            if results.count >= 500 { break }
            let rel = AgentPaths.relative(url)
            if rel.hasPrefix(".opencode") { continue }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { continue }
            // Patterns are relative to the search directory; files only.
            var candidate = rel
            if !prefix.isEmpty, rel.hasPrefix(prefix + "/") { candidate = String(rel.dropFirst(prefix.count + 1)) }
            if regex.firstMatch(in: candidate, range: NSRange(location: 0, length: candidate.utf16.count)) != nil {
                results.append(rel)
            }
        }
        return ToolOutcome(output: results.isEmpty ? "Файлы не найдены" : results.joined(separator: "\n"),
                           metadata: ["count": results.count], error: nil)
    }

    /// Follows redirects only while every hop stays on a public host.
    private final class WebFetchDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard let host = request.url?.host, WebGuard.isPublicHost(host) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    /// SSRF guard for webfetch: loopback, private and link-local targets are
    /// refused, for literal addresses and for every address a name resolves to.
    private enum WebGuard {
        static func isPublicAddress(_ address: String) -> Bool {
            var v4 = in_addr()
            if inet_pton(AF_INET, address, &v4) == 1 {
                let b = withUnsafeBytes(of: &v4) { Array($0) }
                if [0, 10, 127].contains(b[0]) { return false }
                if b[0] == 172 && (16...31).contains(b[1]) { return false }
                if b[0] == 192 && b[1] == 168 { return false }
                if b[0] == 169 && b[1] == 254 { return false }
                if b[0] == 100 && (64...127).contains(b[1]) { return false }
                return b[0] < 224
            }
            var v6 = in6_addr()
            if inet_pton(AF_INET6, address, &v6) == 1 {
                let b = withUnsafeBytes(of: &v6) { Array($0) }
                let zeros = b[0..<10].allSatisfy { $0 == 0 }
                if zeros && b[10] == 0xff && b[11] == 0xff {
                    return isPublicAddress("\(b[12]).\(b[13]).\(b[14]).\(b[15])")
                }
                if b.allSatisfy({ $0 == 0 }) { return false }
                if zeros && b[10...14].allSatisfy({ $0 == 0 }) && b[15] == 1 { return false }
                if (b[0] & 0xfe) == 0xfc { return false }
                if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return false }
                return true
            }
            return false
        }

        /// Synchronous: every address the name resolves to must be public.
        static func isPublicHost(_ host: String) -> Bool {
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            var info: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &info) == 0, let first = info else { return false }
            defer { freeaddrinfo(first) }
            var cursor: UnsafeMutablePointer<addrinfo>? = first
            while let current = cursor {
                var allowed = false
                if let sa = current.pointee.ai_addr {
                    var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(sa, current.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                        allowed = buffer.withUnsafeBufferPointer { isPublicAddress(String(cString: $0.baseAddress!)) }
                    }
                }
                if !allowed { return false }
                cursor = current.pointee.ai_next
            }
            return true
        }

        /// Resolution may block, so it runs off the cooperative pool.
        static func allows(_ url: URL) async -> Bool {
            guard let host = url.host, !host.isEmpty else { return false }
            return await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: isPublicHost(host))
                }
            }
        }
    }

    private static func charset(fromContentType value: String) -> String? {
        guard let range = value.range(of: "charset=", options: .caseInsensitive) else { return nil }
        let rest = value[range.upperBound...]
        return String(rest.prefix { $0 != ";" && $0 != " " && $0 != "\"" && $0 != "'" })
    }

    private static func charset(fromMeta data: Data) -> String? {
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        guard let regex = try? NSRegularExpression(pattern: "charset\\s*=\\s*[\"']?\\s*([A-Za-z0-9._-]+)"),
              let match = regex.firstMatch(in: head, range: NSRange(location: 0, length: head.utf16.count)),
              match.numberOfRanges > 1 else { return nil }
        return NSString(string: head).substring(with: match.range(at: 1))
    }

    /// Decodes with the declared charset; Russian sites are often windows-1251.
    private static func decode(_ data: Data, charset: String) -> String {
        let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        // CFStringEncodingInvalidID (0xFFFFFFFF): the IANA name was not recognised.
        if encoding != CFStringEncoding(UInt32.max),
           let text = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))) {
            return text
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func stripHTML(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "<script[^>]*>[\\s\\S]*?</script>", with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: "<style[^>]*>[\\s\\S]*?</style>", with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        out = out.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        return out.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
    }

    private func webFetchTool(_ input: [String: Any]) async -> ToolOutcome {
        guard let raw = input["url"] as? String, let url = URL(string: raw),
              url.scheme == "http" || url.scheme == "https" else {
            return ToolOutcome(output: "", metadata: nil, error: "Некорректный URL")
        }
        guard await WebGuard.allows(url) else {
            return ToolOutcome(output: "", metadata: nil, error: "Адрес недоступен: локальные и приватные сети запрещены")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = min(120, max(5, (input["timeout"] as? NSNumber)?.doubleValue ?? 45))
        req.setValue("OpenCode-Mobile-iOS", forHTTPHeaderField: "User-Agent")
        // A session of its own so the redirect delegate can vet every hop.
        let session = URLSession(configuration: .ephemeral, delegate: WebFetchDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (bytes, response) = try await session.bytes(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let note = (300..<400).contains(status) ? " (перенаправление на недопустимый адрес отменено)" : ""
                return ToolOutcome(output: "", metadata: nil, error: "HTTP \(status)\(note)")
            }
            // Streamed and bounded: stop after about 2 MB.
            var data = Data()
            for try await b in bytes {
                if Task.isCancelled { break }
                data.append(b)
                if data.count >= 2_000_000 { break }
            }
            let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
            let isHTML = contentType.lowercased().contains("html")
            if (input["format"] as? String) == "html" {
                return ToolOutcome(output: ToolOutput.capped(String(decoding: data.prefix(200_000), as: UTF8.self),
                                                             hint: "запросите текстовый формат"),
                                   metadata: ["bytes": data.count], error: nil)
            }
            let charset = Self.charset(fromContentType: contentType) ?? Self.charset(fromMeta: data) ?? "utf-8"
            var text = Self.decode(data, charset: charset)
            if isHTML { text = Self.stripHTML(text) }
            return ToolOutcome(output: ToolOutput.capped(text, hint: "страница слишком велика, запросите её часть"),
                               metadata: ["bytes": data.count], error: nil)
        } catch {
            return ToolOutcome(output: "", metadata: nil, error: shortError(error))
        }
    }

    private func unifiedDiff(_ before: String, _ after: String, path: String) -> String {
        if before == after { return "" }
        let a = before.split(separator: "\n", omittingEmptySubsequences: false)
        let b = after.split(separator: "\n", omittingEmptySubsequences: false)
        var out = "--- a/\(path)\n+++ b/\(path)\n@@ -1,\(a.count) +1,\(b.count) @@\n"
        out += a.map { "-\($0)" }.joined(separator: "\n")
        if !a.isEmpty { out += "\n" }
        out += b.map { "+\($0)" }.joined(separator: "\n")
        return String(out.prefix(120_000))
    }
}