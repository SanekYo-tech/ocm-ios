import Foundation
import SwiftUI
import UIKit
import UserNotifications

struct NativeSession: Identifiable, Hashable {
    let id: String
    var title: String
    var updated: Int64
}

struct NativePart: Identifiable, Equatable {
    enum Kind: String { case text, reasoning, tool, other }

    let id: String
    var kind: Kind
    var text: String = ""
    var toolName: String = ""
    var inputSummary: String = ""
    var output: String = ""
    var status: String = ""
    var diff: String = ""
    var error: String = ""
    /// The engine is still streaming into this part.
    var isStreaming = false
}

struct NativeMessage: Identifiable, Equatable {
    let id: String
    var role: String
    var parts: [NativePart] = []
    var error: String = ""
    var model: String = ""
    var tokens: Int = 0
    var duration: Double = 0
}

/// An agent as listed by `GET /agent`: the built-in ones plus those from config.json.
struct NativeAgent: Identifiable, Hashable {
    let name: String
    let mode: String
    let description: String
    var id: String { name }
}

/// A tool call that asked for the user's decision, and how it ended.
struct NativePermission: Identifiable, Equatable {
    let id: String
    var sessionID = ""
    var action = ""
    var resource = ""
    /// "pending" until the reply, then "allowed" or "denied".
    var status = "pending"
    var message = ""
    /// What «Всегда» would remember; shown under the buttons.
    var always: [String] = []
    var messageID: String?
    var partID: String?
}

extension Notification.Name {
    /// Posted when the Zen credentials or config.json change and the cached
    /// model / agent lists are stale.
    static let ocmAuthOrConfigChanged = Notification.Name("ocm.authOrConfigChanged")
}

@MainActor
final class NativeChatStore: ObservableObject {
    @Published var sessions: [NativeSession] = []
    @Published var messages: [NativeMessage] = []
    @Published var currentSessionID: String?
    @Published var busy = false
    @Published var errorMessage: String?
    @Published var scrollTick = 0
    @Published var todos: [[String: Any]] = []
    /// Agents that can be picked in the menus (`GET /agent`, config.json included).
    @Published var agents: [NativeAgent] = []
    @Published var selectedAgent: String
    @Published var models: [ZenModel] = []
    @Published var loaded = false
    @Published var showingSessions = false
    @Published var showingModels = false
    /// Agent → model id picked in the model sheet; agents without an entry use config.json.
    @Published private(set) var modelOverrides: [String: String] = [:]
    /// Top-level `model` and `agents.<name>.model` from config.json (provider prefix stripped).
    @Published private(set) var configModel: String = ""
    @Published private(set) var configAgentModels: [String: String] = [:]
    @Published private(set) var defaultAgent: String = "build"
    /// Permission requests of the open session, in arrival order: pending ones and the
    /// one-line result of the answered ones.
    @Published private(set) var permissions: [NativePermission] = []

    private let engine = AgentEngine.shared
    private let zen = ZenClient.shared
    private var refreshing = false
    private var authObserver: NSObjectProtocol?
    /// The agent the user picked explicitly; nil means "seed from config.json".
    private let savedAgent: String?

    private struct PendingDelta {
        let partID: String
        let messageID: String
        var kind: NativePart.Kind
        var text: String
    }
    /// Deltas are buffered here and applied to `messages` in one update every ~50 ms.
    private var pendingDeltas: [PendingDelta] = []
    private var flushTask: Task<Void, Never>?
    private var erroredSessions: Set<String> = []

    private static let agentKey = "ocm.native.agent"
    private static let overridesKey = "ocm.native.model.byAgent"
    private static let legacyModelKey = "ocm.native.model"
    private static let fallbackAgents = [
        NativeAgent(name: "build", mode: "primary", description: "Пишет код и меняет файлы"),
        NativeAgent(name: "plan", mode: "primary", description: "Только читает и планирует")
    ]

    init() {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: Self.agentKey)
        savedAgent = saved
        selectedAgent = saved ?? "build"
        if let data = defaults.data(forKey: Self.overridesKey),
           let stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] {
            modelOverrides = stored
        } else if let legacy = defaults.string(forKey: Self.legacyModelKey), !legacy.isEmpty {
            // Older builds kept one global choice; keep it as the pick for that agent.
            modelOverrides = [selectedAgent: legacy]
            defaults.removeObject(forKey: Self.legacyModelKey)
        }
        models = ZenClient.shared.selectableModels
        engine.eventHandler = { [weak self] payload in
            Task { @MainActor [weak self] in self?.handle(payload) }
        }
        authObserver = NotificationCenter.default.addObserver(
            forName: .ocmAuthOrConfigChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.authChanged() }
        }
    }

    func bootstrap() async {
        guard !loaded else { return }
        loaded = true
        await AgentStore.shared.ensureLoaded()
        engine.start()
        models = zen.selectableModels
        loadSessions()
        loadAgents()
        validateModels()
        // Always start with a fresh composer. Old sessions remain in the drawer;
        // this avoids showing a saved quota error of a previous attempt as if
        // it were a new model request.
        currentSessionID = nil
        messages = []
        todos = []
        Task { await refreshCatalog() }
    }

    // MARK: - model / agent selection

    /// Model picked for the current agent; empty when config.json decides.
    var selectedModel: String { modelOverrides[selectedAgent] ?? "" }

    /// The model that will answer: the pick, else the agent's config model, else the top-level one.
    var effectiveModelID: String {
        if !selectedModel.isEmpty { return selectedModel }
        return configAgentModels[selectedAgent] ?? configModel
    }

    var modelName: String {
        let id = effectiveModelID
        return id.isEmpty ? "Модель" : (models.first(where: { $0.id == id })?.name ?? id)
    }

    /// Shown in the menus; build/plan until the engine has answered.
    var agentMenu: [NativeAgent] { agents.isEmpty ? Self.fallbackAgents : agents }

    func setModel(_ id: String) {
        modelOverrides[selectedAgent] = id
        persistOverrides()
    }

    /// Drops the explicit choice so config.json decides for this agent.
    func clearModelOverride() {
        modelOverrides[selectedAgent] = nil
        persistOverrides()
    }

    private func persistOverrides() {
        if let data = try? JSONSerialization.data(withJSONObject: modelOverrides) {
            UserDefaults.standard.set(data, forKey: Self.overridesKey)
        }
    }

    /// A pick that is no longer selectable (a paid model after logout) falls back to config.json.
    private func validateModels() {
        let ids = Set(models.map(\.id))
        let kept = modelOverrides.filter { ids.contains($0.value) }
        if kept.count != modelOverrides.count {
            modelOverrides = kept
            persistOverrides()
        }
    }

    /// Credentials or config.json changed: the selectable models and the agents may differ.
    func authChanged() {
        models = zen.selectableModels
        loadAgents()
        validateModels()
        Task { await refreshCatalog() }
    }

    func refreshCatalog() async {
        await ZenClient.shared.refreshCatalog()
        models = zen.selectableModels
        validateModels()
    }

    /// Agents come from `GET /agent`; the default agent and the models configured for
    /// them come from `GET /config`.
    func loadAgents() {
        let (status, list) = engine.handle(method: "GET", path: "/agent", body: "")
        if status == 200, let rows = list as? [[String: Any]] {
            agents = rows.compactMap { row in
                guard let name = row["name"] as? String, !name.isEmpty else { return nil }
                // Subagents are helpers of the primary ones, not something to chat with.
                guard (row["mode"] as? String) != "subagent" else { return nil }
                return NativeAgent(name: name,
                                   mode: row["mode"] as? String ?? "primary",
                                   description: row["description"] as? String ?? "")
            }
        }
        let (configStatus, config) = engine.handle(method: "GET", path: "/config", body: "")
        if configStatus == 200, let dict = config as? [String: Any] {
            if let d = dict["default_agent"] as? String, !d.isEmpty { defaultAgent = d }
            configModel = Self.modelID(dict["model"]) ?? ""
            var perAgent: [String: String] = [:]
            for key in ["agents", "agent"] {
                if let map = dict[key] as? [String: Any] {
                    for (name, value) in map {
                        if let m = Self.modelID((value as? [String: Any])?["model"]) { perAgent[name] = m }
                    }
                }
            }
            configAgentModels = perAgent
        }
        // Seed the agent from config.json as long as the user has not picked one.
        if savedAgent == nil { selectedAgent = defaultAgent }
        if !agentMenu.contains(where: { $0.name == selectedAgent }) { selectedAgent = defaultAgent }
    }

    private static func modelID(_ value: Any?) -> String? {
        if let s = value as? String {
            guard !s.isEmpty else { return nil }
            return s.contains("/") ? String(s.split(separator: "/").last ?? "") : s
        }
        if let obj = value as? [String: Any] {
            if let m = obj["modelID"] as? String { return m }
            if let m = obj["model"] as? String { return m }
        }
        return nil
    }

    // MARK: - sessions

    func loadSessions() {
        let (status, obj) = engine.handle(method: "GET", path: "/session", body: "")
        guard status == 200, let list = obj as? [[String: Any]] else { return }
        let mapped = list.compactMap { info -> NativeSession? in
            guard let id = info["id"] as? String else { return nil }
            let title = info["title"] as? String ?? "Новая сессия"
            let time = info["time"] as? [String: Any] ?? [:]
            let updated = (time["updated"] as? NSNumber)?.int64Value ?? 0
            return NativeSession(id: id, title: title, updated: updated)
        }
        sessions = mapped.sorted { $0.updated > $1.updated }
    }

    func openSession(_ id: String?) {
        currentSessionID = id
        messages = []
        todos = []
        permissions = []
        errorMessage = nil
        discardPendingDeltas()
        guard let id else { return }
        let (status, obj) = engine.handle(method: "GET", path: "/session/\(id)/message", body: "")
        if status == 200, let list = obj as? [[String: Any]] {
            messages = list.compactMap { item in
                guard let info = item["info"] as? [String: Any],
                      let parts = item["parts"] as? [[String: Any]] else { return nil }
                return message(from: info, parts: parts)
            }
        }
        // A call parked on a permission keeps asking after the session is reopened.
        let (pendingStatus, pending) = engine.handle(method: "GET", path: "/permission", body: "")
        if pendingStatus == 200, let rows = pending as? [[String: Any]] {
            permissions = rows.compactMap(Self.permission(from:)).filter { $0.sessionID == id }
        }
        let (todoStatus, todoObj) = engine.handle(method: "GET", path: "/session/\(id)/todo", body: "")
        if todoStatus == 200, let list = todoObj as? [[String: Any]] {
            todos = list
        }
        let statusObj = engine.handle(method: "GET", path: "/session/status", body: "").1 as? [String: Any]
        if let s = statusObj?[id] as? [String: Any], let type = s["type"] as? String {
            busy = type != "idle"
        } else {
            busy = false
        }
        bumpScroll()
    }

    /// Shows an empty composer; the session itself is created by the first `send`.
    func newSession() {
        openSession(nil)
    }

    func deleteSession(_ id: String) {
        _ = engine.handle(method: "DELETE", path: "/session/\(id)", body: "")
        var copy = sessions
        copy.removeAll { $0.id == id }
        sessions = copy
        if currentSessionID == id {
            openSession(sessions.first?.id)
        }
    }

    func renameSession(_ id: String, title: String) {
        let body = jsonText(["title": title])
        _ = engine.handle(method: "PATCH", path: "/session/\(id)", body: body)
        if let i = sessions.firstIndex(where: { $0.id == id }) {
            var copy = sessions
            copy[i].title = title
            sessions = copy
        }
    }

    // MARK: - prompt

    /// The engine adds this note when a run stops at the step limit.
    static let stepLimitNote = "Достигнут лимит шагов"

    /// The last answer stopped at the step limit and nothing is running: one tap continues it.
    var canContinue: Bool {
        guard !isRunning, let last = messages.last, last.role == "assistant" else { return false }
        return last.parts.contains { $0.kind == .text && $0.text.contains(Self.stepLimitNote) }
    }

    /// A tool call of the open session is parked until the user decides.
    var awaitingPermission: Bool {
        permissions.contains { $0.status == "pending" }
    }

    /// The run is going, or it is waiting for a permission: the composer offers Stop, not Send.
    var isRunning: Bool { busy || awaitingPermission }

    /// A permission whose tool call is not (yet) in the transcript asks at the end of it.
    var orphanPermissions: [NativePermission] {
        permissions.filter { item in
            guard let mid = item.messageID else { return true }
            return !messages.contains { $0.id == mid }
        }
    }

    func continueTask() {
        send("продолжай")
    }

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        if currentSessionID == nil {
            // Lazy creation: «Новая сессия» alone must not litter the list with empty sessions.
            let (status, obj) = engine.handle(method: "POST", path: "/session", body: "{}")
            guard status < 400, let info = obj as? [String: Any], let id = info["id"] as? String else {
                errorMessage = "Не удалось создать сессию"
                return
            }
            upsertSession(info)
            currentSessionID = id
        }
        guard let sid = currentSessionID else { return }
        var body: [String: Any] = ["parts": [["type": "text", "text": text]]]
        let model = selectedModel
        if !model.isEmpty {
            // Explicit per-agent choice wins over config.json.
            body["agent"] = selectedAgent
            body["model"] = ["providerID": "opencode", "modelID": model]
        } else if selectedAgent != defaultAgent {
            body["agent"] = selectedAgent
        }
        // Otherwise config.json decides both the agent and the model.
        let (status, _) = engine.handle(method: "POST", path: "/session/\(sid)/prompt_async",
                                        body: jsonText(body))
        if status >= 400 {
            errorMessage = "Не удалось отправить сообщение (HTTP \(status))"
            return
        }
        busy = true
        errorMessage = nil
        BackgroundKeeper.shared.start()
    }

    func abort() {
        guard let sid = currentSessionID else { return }
        _ = engine.handle(method: "POST", path: "/session/\(sid)/abort", body: "{}")
        busy = false
        // Stop refuses a pending permission too; the engine's event confirms it.
        settlePermissions()
    }

    /// The user's decision for a pending permission: `once`, `always` or `reject`.
    func replyPermission(_ id: String, _ response: String) {
        let (status, _) = engine.handle(method: "POST", path: "/permission/\(id)/reply",
                                        body: jsonText(["response": response]))
        if status >= 400 {
            errorMessage = "Не удалось отправить ответ (HTTP \(status))"
        }
    }

    func setAgent(_ name: String) {
        selectedAgent = name
        UserDefaults.standard.set(name, forKey: Self.agentKey)
    }

    /// Text the composer of a new, empty session shows. `open(_:)` starts the session and
    /// sets it in the same breath; the chat view takes it and clears it.
    @Published var draft: String = ""

    /// A link (`ocm://…`) or a file another app handed over; both arrive through `onOpenURL`.
    func open(_ url: URL) {
        if AppLink.isFile(url) {
            if let prompt = AppLink.importedFilePrompt(url) {
                freshSession()
                draft = prompt
            }
            return
        }
        Task { await follow(AppLink.parse(url)) }
    }

    /// `bootstrap()` ends with an empty composer. A link that launched the app can arrive
    /// while the session store is still being loaded for it, and would be undone by that:
    /// the link waits for the load, which `bootstrap()` finishes first.
    private func follow(_ link: AppLink?) async {
        guard let link else { return }
        await bootstrap()
        await AgentStore.shared.ensureLoaded()
        // `bootstrap()` was resumed before this task; one yield lets it run to the end.
        await Task.yield()
        switch link {
        case .run(let text):
            freshSession()
            send(text)
        case .draft(let text):
            freshSession()
            draft = text
        case .session(let id):
            if sessions.contains(where: { $0.id == id }) {
                openSession(id)
            } else {
                errorMessage = "Сессия не найдена"
            }
        case .newSession:
            freshSession()
        }
    }

    /// The empty composer, also while a run of another session is going on: `openSession(nil)`
    /// leaves `busy` as it was, and the composer would offer Stop instead of Send.
    private func freshSession() {
        newSession()
        busy = false
    }

    // MARK: - events

    private func handle(_ event: [String: Any]) {
        guard let type = event["type"] as? String else { return }
        let props = event["properties"] as? [String: Any] ?? [:]
        let sid = props["sessionID"] as? String

        switch type {
        case "session.created", "session.updated":
            if let info = props["info"] as? [String: Any] {
                upsertSession(info)
            }
        case "session.deleted":
            if let info = props["info"] as? [String: Any], let id = info["id"] as? String {
                var copy = sessions
                copy.removeAll { $0.id == id }
                sessions = copy
                if currentSessionID == id { openSession(sessions.first?.id) }
            }
        case "session.status":
            let status = props["status"] as? [String: Any] ?? [:]
            let kind = status["type"] as? String ?? "idle"
            if kind != "idle" {
                BackgroundKeeper.shared.start()
            }
            if let sid, sid == currentSessionID {
                busy = kind != "idle"
                bumpScroll()
            }
        case "session.idle":
            if sid == nil || sid == currentSessionID {
                busy = false
                finishStreaming()
                // A run that ended cannot still be waiting: what is left was refused by Stop.
                settlePermissions()
                bumpScroll()
                refreshSoon()
            }
            stopKeeperIfIdle()
            // A failed task reports itself; do not also announce it as finished.
            if let sid, erroredSessions.remove(sid) == nil {
                postNotification(title: "Задача завершена", sessionID: sid, body: nil)
            }
        case "session.error":
            if let sid { erroredSessions.insert(sid) }
            if sid == nil || sid == currentSessionID {
                let err = props["error"] as? [String: Any] ?? [:]
                errorMessage = (err["data"] as? [String: Any])?["message"] as? String
                    ?? (err["name"] as? String)
                    ?? "Ошибка агента"
                busy = false
                finishStreaming()
                settlePermissions()
                bumpScroll()
            }
            postNotification(title: "Требуется внимание", sessionID: sid, body: errorMessage)
        case "permission.updated":
            guard let item = Self.permission(from: props) else { return }
            if item.sessionID == currentSessionID {
                upsertPermission(item)
                if item.status == "pending" {
                    UIAccessibility.post(notification: .announcement, argument: item.message)
                }
                bumpScroll()
            }
            // The decision is waited for in the background too.
            if item.status == "pending" {
                postNotification(title: "Нужно подтверждение", sessionID: item.sessionID, body: item.message)
            }
        case "message.updated":
            guard let info = props["info"] as? [String: Any],
                  let infoSession = info["sessionID"] as? String,
                  infoSession == currentSessionID,
                  let id = info["id"] as? String else { return }
            updateMessageInfo(id: id, info: info)
            bumpScroll()
        case "message.part.updated":
            guard let part = props["part"] as? [String: Any],
                  let psid = part["sessionID"] as? String, psid == currentSessionID,
                  let mid = part["messageID"] as? String else { return }
            upsertPart(part, messageID: mid)
            bumpScroll()
        case "message.part.delta":
            guard let psid = props["sessionID"] as? String, psid == currentSessionID,
                  let mid = props["messageID"] as? String,
                  let pid = props["partID"] as? String,
                  let delta = props["delta"] as? String else { return }
            bufferDelta(delta, partID: pid, messageID: mid, props: props)
        case "todo.updated":
            if sid == currentSessionID {
                todos = props["todos"] as? [[String: Any]] ?? []
            }
        default:
            break
        }
    }

    private func upsertSession(_ info: [String: Any]) {
        guard let id = info["id"] as? String else { return }
        let title = info["title"] as? String ?? "Новая сессия"
        let time = info["time"] as? [String: Any] ?? [:]
        let updated = (time["updated"] as? NSNumber)?.int64Value ?? 0
        var copy = sessions
        if let i = copy.firstIndex(where: { $0.id == id }) {
            copy[i].title = title
            copy[i].updated = updated
        } else {
            copy.append(NativeSession(id: id, title: title, updated: updated))
        }
        copy.sort { $0.updated > $1.updated }
        sessions = copy
    }

    private func updateMessageInfo(id: String, info: [String: Any]) {
        let role = info["role"] as? String ?? "assistant"
        let parsed = message(from: info, parts: [])
        var copy = messages
        if let i = copy.firstIndex(where: { $0.id == id }) {
            copy[i].role = role
            copy[i].error = parsed.error
            copy[i].model = parsed.model
            copy[i].tokens = parsed.tokens
            copy[i].duration = parsed.duration
        } else {
            var msg = parsed
            msg.parts = []
            copy.append(msg)
        }
        messages = copy
    }

    private func upsertPart(_ dict: [String: Any], messageID: String) {
        guard let id = dict["id"] as? String else { return }
        // The full text supersedes whatever is still buffered for this part.
        pendingDeltas.removeAll { $0.partID == id }
        let part = parsePart(dict)
        var copy = messages
        if let mi = copy.firstIndex(where: { $0.id == messageID }) {
            if let pi = copy[mi].parts.firstIndex(where: { $0.id == id }) {
                var merged = part
                // Never replace streamed text with a shorter or empty copy of the same part.
                if merged.text.count < copy[mi].parts[pi].text.count {
                    merged.text = copy[mi].parts[pi].text
                }
                merged.isStreaming = merged.text.isEmpty && (merged.kind == .text || merged.kind == .reasoning)
                copy[mi].parts[pi] = merged
            } else {
                copy[mi].parts.append(part)
            }
        } else {
            var msg = NativeMessage(id: messageID, role: "assistant")
            msg.parts = [part]
            copy.append(msg)
        }
        messages = copy
    }

    // MARK: - permissions

    private static func permission(from props: [String: Any]) -> NativePermission? {
        guard let id = props["id"] as? String else { return nil }
        var item = NativePermission(id: id)
        item.sessionID = props["sessionID"] as? String ?? ""
        item.action = props["action"] as? String ?? ""
        item.resource = props["resource"] as? String ?? ""
        item.status = props["status"] as? String ?? "pending"
        item.message = props["message"] as? String ?? ""
        item.always = props["always"] as? [String] ?? []
        item.messageID = props["messageID"] as? String
        item.partID = props["partID"] as? String
        return item
    }

    private func upsertPermission(_ item: NativePermission) {
        var copy = permissions
        if let i = copy.firstIndex(where: { $0.id == item.id }) {
            // A decision is final: a late "pending" for the same id is stale.
            guard copy[i].status == "pending" else { return }
            copy[i] = item
        } else {
            copy.append(item)
        }
        permissions = copy
    }

    /// Whatever is still pending belongs to a run that is over: show it as refused.
    private func settlePermissions() {
        guard awaitingPermission else { return }
        var copy = permissions
        for i in copy.indices where copy[i].status == "pending" {
            copy[i].status = "denied"
        }
        permissions = copy
    }

    // MARK: - streaming buffer

    /// Deltas are accumulated per part and pushed to `messages` at most every 50 ms,
    /// so a fast stream costs one update instead of one per token.
    private func bufferDelta(_ delta: String, partID: String, messageID: String, props: [String: Any]) {
        if let i = pendingDeltas.firstIndex(where: { $0.partID == partID }) {
            pendingDeltas[i].text += delta
        } else {
            let existing = messages.first(where: { $0.id == messageID })?
                .parts.first(where: { $0.id == partID })?.kind
            pendingDeltas.append(PendingDelta(partID: partID, messageID: messageID,
                                              kind: Self.deltaKind(props, existing: existing), text: delta))
        }
        if flushTask == nil {
            flushTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 50_000_000)
                self?.flushDeltas()
            }
        }
    }

    /// Reasoning deltas are marked by `field` or by the part type; honour both.
    private static func deltaKind(_ props: [String: Any], existing: NativePart.Kind?) -> NativePart.Kind {
        if let existing { return existing }
        let field = (props["field"] as? String ?? "").lowercased()
        let type = (props["type"] as? String ?? "").lowercased()
        let nested = ((props["part"] as? [String: Any])?["type"] as? String ?? "").lowercased()
        if field == "reasoning" || field == "reasoning_content" || type == "reasoning" || nested == "reasoning" {
            return .reasoning
        }
        return .text
    }

    private func flushDeltas() {
        flushTask?.cancel()
        flushTask = nil
        guard !pendingDeltas.isEmpty else { return }
        let pending = pendingDeltas
        pendingDeltas.removeAll()
        var copy = messages
        for delta in pending {
            if let mi = copy.firstIndex(where: { $0.id == delta.messageID }) {
                if let pi = copy[mi].parts.firstIndex(where: { $0.id == delta.partID }) {
                    copy[mi].parts[pi].text += delta.text
                    copy[mi].parts[pi].isStreaming = true
                } else {
                    copy[mi].parts.append(NativePart(id: delta.partID, kind: delta.kind, text: delta.text, isStreaming: true))
                }
            } else {
                var msg = NativeMessage(id: delta.messageID, role: "assistant")
                msg.parts = [NativePart(id: delta.partID, kind: delta.kind, text: delta.text, isStreaming: true)]
                copy.append(msg)
            }
        }
        messages = copy
        bumpScroll()
    }

    private func discardPendingDeltas() {
        flushTask?.cancel()
        flushTask = nil
        pendingDeltas.removeAll()
    }

    /// Applies the buffered deltas in one update and clears the streaming indicators.
    private func finishStreaming() {
        flushDeltas()
        var copy = messages
        var changed = false
        for mi in copy.indices {
            for pi in copy[mi].parts.indices where copy[mi].parts[pi].isStreaming {
                copy[mi].parts[pi].isStreaming = false
                changed = true
            }
        }
        if changed { messages = copy }
    }

    private func bumpScroll() {
        scrollTick &+= 1
    }

    private func stopKeeperIfIdle() {
        let snapshot = engine.handle(method: "GET", path: "/session/status", body: "").1 as? [String: Any] ?? [:]
        let stillBusy = snapshot.values.contains { value in
            guard let entry = value as? [String: Any] else { return false }
            return (entry["type"] as? String) != "idle"
        }
        if !stillBusy { BackgroundKeeper.shared.stop() }
    }

    /// Local notification about a finished or failed task while the app is in the background.
    private func postNotification(title: String, sessionID: String?, body: String?) {
        guard UserDefaults.standard.bool(forKey: "ocm.notifications"),
              UIApplication.shared.applicationState == .background else { return }
        let detail = body ?? sessions.first(where: { $0.id == sessionID })?.title
        // Everything the task needs is created inside it: only Sendable values are captured.
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            if let detail, !detail.isEmpty { content.body = detail }
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    private func refreshSoon() {
        guard !refreshing, let sid = currentSessionID else { return }
        refreshing = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            await MainActor.run {
                guard let self else { return }
                self.refreshing = false
                guard self.currentSessionID == sid else { return }
                self.reloadMessages(sid)
            }
        }
    }

    private func reloadMessages(_ sid: String) {
        flushDeltas()
        let (status, obj) = engine.handle(method: "GET", path: "/session/\(sid)/message", body: "")
        guard status == 200, let list = obj as? [[String: Any]] else { return }
        let previous = messages
        var fresh = list.compactMap { item -> NativeMessage? in
            guard let info = item["info"] as? [String: Any],
                  let parts = item["parts"] as? [[String: Any]] else { return nil }
            return message(from: info, parts: parts)
        }
        guard !fresh.isEmpty || previous.isEmpty else { return }
        // After «Стоп» the engine may hold a shorter text than what was streamed:
        // the longer text wins for every part.
        for mi in fresh.indices {
            guard let oi = previous.firstIndex(where: { $0.id == fresh[mi].id }) else { continue }
            for pi in fresh[mi].parts.indices {
                if let old = previous[oi].parts.first(where: { $0.id == fresh[mi].parts[pi].id }),
                   old.text.count > fresh[mi].parts[pi].text.count {
                    fresh[mi].parts[pi].text = old.text
                }
            }
        }
        messages = fresh
        bumpScroll()
    }

    // MARK: - parsing

    private func message(from info: [String: Any], parts: [[String: Any]]) -> NativeMessage {
        let id = info["id"] as? String ?? UUID().uuidString
        let role = info["role"] as? String ?? "assistant"
        var msg = NativeMessage(id: id, role: role)
        msg.parts = parts.map(parsePart)
        if let error = info["error"] as? [String: Any] {
            msg.error = (error["data"] as? [String: Any])?["message"] as? String
                ?? error["name"] as? String ?? "Ошибка"
        }
        if let provider = info["providerID"] as? String, let model = info["modelID"] as? String {
            msg.model = "\(provider)/\(model)"
        }
        if let tokens = info["tokens"] as? [String: Any] {
            msg.tokens = (tokens["input"] as? Int ?? 0) + (tokens["output"] as? Int ?? 0)
                + (tokens["reasoning"] as? Int ?? 0)
        }
        let time = info["time"] as? [String: Any] ?? [:]
        let created = (time["created"] as? NSNumber)?.doubleValue ?? 0
        let completed = (time["completed"] as? NSNumber)?.doubleValue ?? 0
        if created > 0 && completed > created {
            msg.duration = (completed - created) / 1000.0
        }
        return msg
    }

    private func parsePart(_ p: [String: Any]) -> NativePart {
        let id = p["id"] as? String ?? UUID().uuidString
        let type = p["type"] as? String ?? "other"
        if type == "text" {
            return NativePart(id: id, kind: .text, text: p["text"] as? String ?? "")
        }
        if type == "reasoning" {
            return NativePart(id: id, kind: .reasoning, text: p["text"] as? String ?? "")
        }
        if type == "tool" {
            let state = p["state"] as? [String: Any] ?? [:]
            let input = state["input"] as? [String: Any] ?? [:]
            var part = NativePart(id: id, kind: .tool)
            part.toolName = p["tool"] as? String ?? "tool"
            part.status = state["status"] as? String ?? ""
            part.output = state["output"] as? String ?? ""
            part.inputSummary = summary(tool: part.toolName, input: input)
            if let meta = state["metadata"] as? [String: Any], let diff = meta["diff"] as? String {
                part.diff = diff
            }
            if let error = state["error"] as? String { part.error = error }
            return part
        }
        if type == "file" {
            return NativePart(id: id, kind: .other, text: p["filename"] as? String ?? "файл")
        }
        if type == "patch" {
            let files = (p["files"] as? [[String: Any]])?.count ?? 0
            return NativePart(id: id, kind: .other, text: "Изменено файлов: \(files)")
        }
        return NativePart(id: id, kind: .other, text: type)
    }

    private func summary(tool: String, input: [String: Any]) -> String {
        switch tool {
        case "bash": return input["command"] as? String ?? ""
        case "read", "write", "edit", "delete": return input["filePath"] as? String ?? ""
        case "list", "mkdir": return input["path"] as? String ?? "."
        case "move": return "\(input["from"] as? String ?? "") → \(input["to"] as? String ?? "")"
        case "grep": return input["pattern"] as? String ?? ""
        case "glob": return input["pattern"] as? String ?? ""
        case "webfetch": return input["url"] as? String ?? ""
        case "todowrite": return "задачи"
        default: return ""
        }
    }
}
