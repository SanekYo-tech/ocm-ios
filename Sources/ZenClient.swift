import Foundation

struct ZenModel {
    let id: String
    let name: String
    let context: Int
    let maxOutput: Int
    let free: Bool
    let tools: Bool
    let reasoning: Bool

    var ui: [String: Any] {
        [
            "id": id,
            "name": name,
            "limit": ["context": context, "output": maxOutput],
            "cost": ["input": free ? 0 : 1, "output": free ? 0 : 1],
            "capabilities": ["toolcall": tools, "reasoning": reasoning],
            "attachment": false
        ]
    }
}

struct ZenToolCall {
    let id: String
    let name: String
    let arguments: String
}

struct ZenResult {
    var text = ""
    var reasoning = ""
    var toolCalls: [ZenToolCall] = []
    var usage: [String: Any] = [:]
    var cost: Double = 0
    /// The model stopped at `max_tokens`; a note about it was appended to `text`.
    var truncated = false
}

struct ZenError: Error {
    let status: Int
    let message: String
    /// The request was stopped by the user (Stop button), not by the provider.
    var cancelled = false
    /// Quota and limit errors are recognised by status and explicit phrases only:
    /// the bare word "limit" also appears in unrelated messages.
    var isQuota: Bool {
        if status == 429 { return true }
        let lower = message.lowercased()
        return ["rate limit", "quota", "free usage", "insufficient", "context"].contains { lower.contains($0) }
    }
}

/// Incremental parser for the OpenAI-style SSE stream used by both the paid
/// (URLSession) and the free (BoringSSL) path. Feed it raw bytes as they
/// arrive; it reports every text/reasoning fragment through `onDelta` and
/// `finish()` returns the assembled result.
private final class ZenSSEParser {
    private let status: Int
    private let onDelta: (String, String) -> Void
    private var pending: [UInt8] = []
    private var scanned = 0
    private var result = ZenResult()
    private var calls: [Int: (id: String, name: String, args: String)] = [:]
    private var usage: [String: Any] = [:]
    private var finishReason: String?
    private var failure: Error?

    /// Set once the stream carried an error object; later chunks are ignored.
    var failed: Bool { failure != nil }

    init(status: Int, onDelta: @escaping (String, String) -> Void) {
        self.status = status
        self.onDelta = onDelta
    }

    /// Feeds raw bytes. Lines are split on the byte level, so a multi-byte
    /// UTF-8 sequence cut across chunks is only decoded once its line is complete.
    /// An error object in the stream is remembered and thrown by `finish()`.
    func feed(_ data: Data) {
        guard failure == nil else { return }
        pending.append(contentsOf: data)
        var lineStart = 0
        var index = scanned
        while index < pending.count {
            if pending[index] == 0x0A {
                do {
                    try consume(Array(pending[lineStart..<index]))
                } catch {
                    failure = error
                    pending.removeAll()
                    scanned = 0
                    return
                }
                lineStart = index + 1
            }
            index += 1
        }
        if lineStart > 0 { pending.removeFirst(lineStart) }
        scanned = pending.count
    }

    /// Finishes the stream: parses the last unterminated line, flags a response
    /// cut off by `max_tokens` and builds the tool calls.
    func finish() throws -> ZenResult {
        if failure == nil, !pending.isEmpty {
            let rest = pending
            pending.removeAll()
            scanned = 0
            do {
                try consume(rest)
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
        if finishReason == "length" {
            let note = "\n\n— Ответ обрезан: достигнут лимит длины ответа. Отправьте «продолжай», чтобы продолжить."
            result.text += note
            result.truncated = true
            onDelta("text", note)
        }
        if !usage.isEmpty {
            var tokens: [String: Any] = [
                "input": usage["prompt_tokens"] as? Int ?? 0,
                "output": usage["completion_tokens"] as? Int ?? 0,
                "reasoning": 0,
                "cache": ["read": 0, "write": 0]
            ]
            if let opencode = usage["opencode"] as? [String: Any],
               let t = opencode["tokens"] as? [String: Any] {
                tokens["reasoning"] = t["reasoning"] as? Int ?? 0
                tokens["cache"] = [
                    "read": t["cache_read"] as? Int ?? 0,
                    "write": t["cache_write_5m"] as? Int ?? 0
                ]
            }
            result.usage = tokens
        }
        result.toolCalls = calls.keys.sorted().compactMap { idx in
            guard let c = calls[idx], !c.name.isEmpty else { return nil }
            return ZenToolCall(id: c.id.isEmpty ? newID("call_") : c.id, name: c.name, arguments: c.args)
        }
        return result
    }

    private func consume(_ lineBytes: [UInt8]) throws {
        var line = String(decoding: lineBytes, as: UTF8.self)
        if line.hasSuffix("\r") { line.removeLast() }
        guard line.hasPrefix("data:") else { return }
        let raw = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        if raw.isEmpty || raw == "[DONE]" { return }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { return }

        if let err = obj["error"] as? [String: Any] {
            let msg = err["message"] as? String ?? err["type"] as? String ?? "Ошибка модели"
            throw ZenError(status: status, message: msg)
        }
        if let u = obj["usage"] as? [String: Any] {
            usage = u
            if let c = u["cost"] as? Double { result.cost = c }
            else if let c = u["cost"] as? Int { result.cost = Double(c) }
        }
        guard let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first else { return }
        let delta = first["delta"] as? [String: Any] ?? [:]
        if let text = delta["content"] as? String, !text.isEmpty {
            result.text += text
            onDelta("text", text)
        }
        if let r = delta["reasoning_content"] as? String, !r.isEmpty {
            result.reasoning += r
            onDelta("reasoning", r)
        } else if let r = delta["reasoning"] as? String, !r.isEmpty {
            result.reasoning += r
            onDelta("reasoning", r)
        }
        if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
            for tc in toolCalls {
                let idx = tc["index"] as? Int ?? 0
                var cur = calls[idx] ?? ("", "", "")
                if let id = tc["id"] as? String, !id.isEmpty { cur.id = id }
                if let fn = tc["function"] as? [String: Any] {
                    if let n = fn["name"] as? String, !n.isEmpty { cur.name += n }
                    if let a = fn["arguments"] as? String { cur.args += a }
                }
                calls[idx] = cur
            }
        }
        if let reason = first["finish_reason"] as? String { finishReason = reason }
    }
}

final class ZenClient {
    static let shared = ZenClient()

    private let payBase = "https://opencode.ai/inference/openai/v1"
    private let goBase = "https://opencode.ai/inference/go/openai/v1"
    private let userAgent = "opencode/1.19.5 ai-sdk/provider-utils/4.0.23 runtime/bun/1.4.4"
    private let console = "https://opencode.ai/console"
    private let config = ServerConfig.shared
    private let lock = NSRecursiveLock()
    private var deviceTask: Task<Void, Never>?
    private var pollInterval: UInt64 = 5
    private var catalog: [ZenModel] = ZenClient.fallbackModels
    /// Single-flight token refresh: every concurrent caller awaits the same task.
    /// When the catalog was last requested: launch asks for it from several places at once.
    private var catalogRequestedAt: Date?
    private let catalogLock = NSLock()

    private let refreshLock = NSLock()
    private var refreshTask: Task<String?, Never>?

    // A `let`: agent tasks touch the session concurrently.
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120   // idle timeout; SSE keep-alives reset it
        c.timeoutIntervalForResource = 3600
        return URLSession(configuration: c)
    }()

    var onAuthEvent: (([String: Any]) -> Void)?
    private let counterLock = NSLock()
    private var requestCounter = 0
    private var lastRequest = "—"

    var modelRequestCount: Int {
        counterLock.lock(); defer { counterLock.unlock() }
        return requestCounter
    }

    var lastRequestInfo: String {
        counterLock.lock(); defer { counterLock.unlock() }
        return lastRequest
    }

    private func record(status: Int, model: String, note: String = "") {
        counterLock.lock()
        requestCounter += 1
        lastRequest = "\(model) · HTTP \(status)" + (note.isEmpty ? "" : " · \(note)")
        counterLock.unlock()
    }

    static let fallbackModels: [ZenModel] = [
        ZenModel(id: "big-pickle", name: "Big Pickle", context: 200_000, maxOutput: 32_000, free: true, tools: true, reasoning: true),
        ZenModel(id: "beam-free", name: "Beam Free", context: 1_048_576, maxOutput: 131_072, free: true, tools: true, reasoning: true),
        ZenModel(id: "flint-40b-free", name: "Flint 40B Free", context: 262_144, maxOutput: 65_536, free: true, tools: true, reasoning: true),
        ZenModel(id: "deepseek-v4.1-flash-free", name: "DeepSeek V4.1 Flash Free", context: 262_144, maxOutput: 65_536, free: true, tools: true, reasoning: true),
        ZenModel(id: "glm-5.3-flash-free", name: "GLM-5.3 Flash Free", context: 262_144, maxOutput: 65_536, free: true, tools: true, reasoning: true),
        ZenModel(id: "mimo-v2.6-flash-free", name: "MiMo V2.6 Flash Free", context: 262_144, maxOutput: 65_536, free: true, tools: true, reasoning: true),
        ZenModel(id: "nemotron-3.5-lightning-free", name: "Nemotron 3.5 Lightning Free", context: 262_144, maxOutput: 65_536, free: true, tools: true, reasoning: true),
        ZenModel(id: "nemotron-3.5-super-vl-free", name: "Nemotron 3.5 Super VL Free", context: 262_144, maxOutput: 65_536, free: true, tools: true, reasoning: true),
        // Paid fallbacks are available as soon as an API key or Console login exists.
        ZenModel(id: "gpt-5.6-luna", name: "GPT-5.6 Luna", context: 1_000_000, maxOutput: 128_000, free: false, tools: true, reasoning: true),
        ZenModel(id: "deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash", context: 1_000_000, maxOutput: 384_000, free: false, tools: true, reasoning: true),
        ZenModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", context: 200_000, maxOutput: 64_000, free: false, tools: true, reasoning: true),
        ZenModel(id: "claude-sonnet-4-5", name: "Claude Sonnet 4.5", context: 200_000, maxOutput: 64_000, free: false, tools: true, reasoning: true),
        ZenModel(id: "gpt-5.6-sol", name: "GPT-5.6 Sol", context: 1_000_000, maxOutput: 128_000, free: false, tools: true, reasoning: true),
        ZenModel(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", context: 1_048_576, maxOutput: 65_536, free: false, tools: true, reasoning: true),
        ZenModel(id: "glm-5.3", name: "GLM-5.3", context: 1_000_000, maxOutput: 131_072, free: false, tools: true, reasoning: true),
        ZenModel(id: "kimi-k2.7-code", name: "Kimi K2.7 Code", context: 262_144, maxOutput: 262_144, free: false, tools: true, reasoning: true)
    ]

    private init() {}

    var models: [ZenModel] {
        lock.lock(); defer { lock.unlock() }
        return catalog
    }

    var isLoggedIn: Bool {
        !config.zenAccess.isEmpty || !config.zenRefresh.isEmpty
    }

    var hasKey: Bool { !config.zenKey.isEmpty }

    var accountEmail: String? {
        if isLoggedIn { return config.zenEmail.isEmpty ? "аккаунт OpenCode" : config.zenEmail }
        if hasKey { return "API-ключ OpenCode" }
        return nil
    }

    var anonymous: Bool { !isLoggedIn && !hasKey }

    func model(_ id: String) -> ZenModel? {
        models.first { $0.id == id }
    }

    /// `max_tokens` never exceeds what the model declares, nor the app's 32k default.
    private func maxOutputTokens(_ id: String) -> Int {
        let declared = model(id)?.maxOutput ?? 0
        return declared > 0 ? min(32_000, declared) : 32_000
    }

    /// Models the app can actually call right now: only models that support
    /// tool calls, and free models only for the anonymous tier.
    var selectableModels: [ZenModel] {
        var list = models.filter { $0.tools }
        if anonymous { list = list.filter { $0.free } }
        // Never leave the user with an empty picker because of a thin catalog.
        if list.isEmpty { return ZenClient.fallbackModels.filter { $0.tools } }
        return list
    }

    func defaultModel() -> String {
        let list = selectableModels
        if let m = model(config.zenModel), list.contains(where: { $0.id == m.id }) {
            return m.id
        }
        if !anonymous {
            for id in ["gpt-5.6-luna", "deepseek-v4.1-flash", "claude-haiku-5-5", "claude-sonnet-4-5", "gpt-5.6-sol"] {
                if let m = list.first(where: { $0.id == id }) { return m.id }
            }
            if let paid = list.first { return paid.id }
        }
        if let p = list.first(where: { $0.id == "big-pickle" }) { return p.id }
        return list.first?.id ?? ""
    }

    private var baseCandidates: [String] {
        guard hasKey else { return [payBase] }
        var list = [payBase, goBase]
        let saved = config.zenBase
        if !saved.isEmpty, list.contains(saved) {
            list.removeAll { $0 == saved }
            list.insert(saved, at: 0)
        }
        return list
    }

    private func applyAuth(_ req: inout URLRequest, token: String) {
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // x-org-id belongs to the OAuth Console credential; a personal API key
        // already selects its workspace and must not inherit another org scope.
        if !hasKey, !config.zenOrgID.isEmpty {
            req.setValue(config.zenOrgID, forHTTPHeaderField: "x-org-id")
        }
    }

    // MARK: - catalog

    /// Synchronous, so no lock is held across an `await`. Claims the refresh for this caller
    /// when the last request is older than a minute.
    private func claimCatalogRefresh() -> Bool {
        catalogLock.lock()
        defer { catalogLock.unlock() }
        if let requested = catalogRequestedAt, Date().timeIntervalSince(requested) < 60 { return false }
        catalogRequestedAt = Date()
        return true
    }

    private func releaseCatalogRefresh() {
        catalogLock.lock()
        catalogRequestedAt = nil
        catalogLock.unlock()
    }

    /// Re-reads the model catalog. Launch asks for it from several places at once: they share one
    /// request, and a failed fetch can be retried right away.
    func refreshCatalog() async {
        guard claimCatalogRefresh() else { return }
        if !(await fetchCatalog()) { releaseCatalogRefresh() }
    }

    /// `false` when the catalog could not be read; the previous list stays in use then.
    private func fetchCatalog() async -> Bool {
        guard let url = URL(string: "https://opencode.ai/inference/v1/models") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let rows = obj["data"] as? [[String: Any]] else { return false }
            var parsed: [ZenModel] = []
            for row in rows {
                guard let id = row["id"] as? String,
                      (row["type"] as? String ?? "chat") == "chat" else { continue }
                let name = row["name"] as? String ?? id
                let limit = row["limit"] as? [String: Any] ?? [:]
                let context = limit["context"] as? Int ?? 128_000
                let output = limit["output"] as? Int ?? 32_000
                let cost = row["cost"] as? [String: Any] ?? [:]
                let textCost = cost["text"] as? [String: Any] ?? [:]
                let input = textCost["input"] as? [String: Any] ?? [:]
                let outCost = textCost["output"] as? [String: Any] ?? [:]
                let priceIn = input["price"] as? Double ?? Double(input["price"] as? Int ?? 1)
                let priceOut = outCost["price"] as? Double ?? Double(outCost["price"] as? Int ?? 1)
                let caps = row["capabilities"] as? [String: Any] ?? [:]
                let tools = (caps["tools"] as? [String: Any])?["supported"] as? Bool ?? false
                let reasoning = (caps["reasoning"] as? [String: Any])?["supported"] as? Bool ?? false
                parsed.append(ZenModel(id: id, name: name, context: context, maxOutput: output,
                                       free: priceIn == 0 && priceOut == 0, tools: tools, reasoning: reasoning))
            }
            guard !parsed.isEmpty else { return false }
            mergeCatalog(parsed)
            return true
        } catch {
            // offline: fallback list stays
            return false
        }
    }

    /// Merges by id instead of replacing the list: the built-in models stay
    /// selectable even when the catalog is partial or lacks them. Synchronous,
    /// so the lock is never held across an `await`.
    private func mergeCatalog(_ parsed: [ZenModel]) {
        lock.lock()
        defer { lock.unlock() }
        var merged = catalog
        for m in parsed {
            if let i = merged.firstIndex(where: { $0.id == m.id }) { merged[i] = m } else { merged.append(m) }
        }
        catalog = merged
    }

    // MARK: - auth / token

    private func basicJSON(_ body: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    private func parseError(_ data: Data, status: Int) -> ZenError {
        var message = "HTTP \(status)"
        if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let err = obj["error"] as? [String: Any] {
                message = err["message"] as? String ?? err["type"] as? String ?? message
            } else if let msg = obj["message"] as? String {
                message = msg
            }
        }
        return ZenError(status: status, message: message)
    }

    /// Maps a stop by the user (Task.cancel) to a cancelled ZenError instead of
    /// a transport error that would surface as a provider failure.
    private func streamFailure(_ error: Error) -> Error {
        if Task.isCancelled { return ZenError(status: 0, message: "Запрос отменён", cancelled: true) }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return ZenError(status: 0, message: "Запрос отменён", cancelled: true)
        }
        return error
    }

    func currentToken() async -> String {
        // A pasted API key is an explicit choice and always wins over a stale
        // or free Console OAuth session.
        if hasKey { return config.zenKey }
        if isLoggedIn {
            let expiry = config.zenExpiry
            if expiry == 0 || expiry > Date().timeIntervalSince1970 + 60 {
                if !config.zenAccess.isEmpty { return config.zenAccess }
            }
            if let refreshed = await refreshToken() { return refreshed }
            // The refresh failed for a network reason: keep the last access token
            // rather than downgrading a paid request to the anonymous bearer.
            if !config.zenAccess.isEmpty { return config.zenAccess }
        }
        return "public"
    }

    /// Single-flight refresh: concurrent callers await the one in-flight request.
    /// Returns the refresh task to await: the one already running, or a new one
    /// registered by this call. Synchronous, so no lock is held across an `await`.
    private func claimRefresh() -> Task<String?, Never> {
        refreshLock.lock()
        defer { refreshLock.unlock() }
        if let inFlight = refreshTask { return inFlight }
        let task = Task<String?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.performTokenRefresh()
        }
        refreshTask = task
        return task
    }

    private func releaseRefresh() {
        refreshLock.lock()
        refreshTask = nil
        refreshLock.unlock()
    }

    private func refreshToken() async -> String? {
        let token = await claimRefresh().value
        releaseRefresh()
        return token
    }

    /// The Console rejected the refresh token itself (OAuth `invalid_grant`), as
    /// opposed to a transport, rate-limit or server failure.
    private func isInvalidGrant(status: Int, data: Data) -> Bool {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        let code = ((obj["error"] as? String) ?? (obj["error"] as? [String: Any])?["type"] as? String ?? "").lowercased()
        let detail = (obj["error_description"] as? String ?? obj["message"] as? String ?? "").lowercased()
        return (status == 400 || status == 401)
            && (code.contains("invalid_grant") || detail.contains("invalid_grant") || code.contains("invalid"))
    }

    private func performTokenRefresh() async -> String? {
        let refresh = config.zenRefresh
        guard !refresh.isEmpty else { return nil }
        guard let url = URL(string: console + "/auth/device/token") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = basicJSON([
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": "opencode-cli"
        ])
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            // Offline or interrupted: keep the tokens, the login is not dead.
            return nil
        }
        guard let http = response as? HTTPURLResponse else { return nil }
        if (200..<300).contains(http.statusCode) {
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let access = obj["access_token"] as? String else { return nil }
            config.zenAccess = access
            if let newRefresh = obj["refresh_token"] as? String { config.zenRefresh = newRefresh }
            if let org = obj["org_id"] as? String { config.zenOrgID = org }
            if let expires = obj["expires_in"] as? Double {
                config.zenExpiry = Date().timeIntervalSince1970 + expires
            }
            return access
        }
        if isInvalidGrant(status: http.statusCode, data: data) {
            // Dead login: clear it so Settings does not show an account that cannot work.
            clearLogin()
        }
        return nil
    }

    /// Ends the Console login; the pasted API key is not touched.
    private func clearLogin() {
        config.zenAccess = ""
        config.zenRefresh = ""
        config.zenExpiry = 0
        config.zenEmail = ""
        config.zenOrgID = ""
        config.zenBase = ""
    }

    func startDeviceLogin() {
        cancelLogin()
        deviceTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard let url = URL(string: self.console + "/auth/device/code") else { return }
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = self.basicJSON(["client_id": "opencode-cli", "supports_org_scope": true])
                let (data, response) = try await URLSession.shared.data(for: req)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let deviceCode = obj["device_code"] as? String,
                      let userCode = obj["user_code"] as? String else {
                    self.emitAuth(["stage": "error", "error": "Не удалось получить код входа"])
                    return
                }
                let interval = obj["interval"] as? UInt64 ?? 5
                self.pollInterval = max(3, interval)
                let relative = obj["verification_uri_complete"] as? String ?? "/console/device?user_code=\(userCode)"
                let full = relative.hasPrefix("http") ? relative : "https://opencode.ai" + relative
                self.emitAuth(["stage": "url", "url": full, "code": userCode])

                var waited: UInt64 = 0
                let expires = UInt64((obj["expires_in"] as? Int ?? 600))
                while !Task.isCancelled && waited < expires {
                    try await Task.sleep(nanoseconds: self.pollInterval * 1_000_000_000)
                    waited += self.pollInterval
                    if Task.isCancelled { return }
                    var poll = URLRequest(url: URL(string: self.console + "/auth/device/token")!)
                    poll.httpMethod = "POST"
                    poll.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    poll.httpBody = self.basicJSON([
                        "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                        "device_code": deviceCode,
                        "client_id": "opencode-cli"
                    ])
                    let (pdata, presp) = try await URLSession.shared.data(for: poll)
                    guard let phttp = presp as? HTTPURLResponse else { continue }
                    let pobj = (try? JSONSerialization.jsonObject(with: pdata)) as? [String: Any] ?? [:]
                    if let access = pobj["access_token"] as? String {
                        self.config.zenAccess = access
                        self.config.zenBase = ""
                        if let refresh = pobj["refresh_token"] as? String { self.config.zenRefresh = refresh }
                        if let org = pobj["org_id"] as? String { self.config.zenOrgID = org }
                        if let exp = pobj["expires_in"] as? Double {
                            self.config.zenExpiry = Date().timeIntervalSince1970 + exp
                        } else if let exp = pobj["expires_in"] as? Int {
                            self.config.zenExpiry = Date().timeIntervalSince1970 + Double(exp)
                        }
                        let email = await self.fetchEmail(access: access)
                        self.config.zenEmail = email
                        self.emitAuth(["stage": "done", "email": email, "synced": true])
                        return
                    }
                    let code = pobj["error"] as? String ?? ""
                    if code == "slow_down" {
                        self.pollInterval += 5
                    } else if code == "access_denied" {
                        self.emitAuth(["stage": "error", "error": "Вход отклонён"])
                        return
                    } else if code == "expired_token" {
                        self.emitAuth(["stage": "error", "error": "Код входа истёк. Попробуйте ещё раз"])
                        return
                    } else if phttp.statusCode >= 400 && code.isEmpty {
                        self.emitAuth(["stage": "error", "error": "Ошибка входа (HTTP \(phttp.statusCode))"])
                        return
                    }
                }
                if !Task.isCancelled {
                    self.emitAuth(["stage": "error", "error": "Время ожидания входа истекло"])
                }
            } catch {
                if !Task.isCancelled {
                    self.emitAuth(["stage": "error", "error": shortError(error)])
                }
            }
        }
    }

    func cancelLogin() {
        deviceTask?.cancel()
        deviceTask = nil
    }

    /// Ends the Console login. A pasted API key is the user's own credential and
    /// stays; it has its own field in Settings.
    func logout() {
        cancelLogin()
        clearLogin()
    }

    private func fetchEmail(access: String) async -> String {
        guard let url = URL(string: console + "/api/user") else { return "аккаунт OpenCode" }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        if let (data, response) = try? await URLSession.shared.data(for: req),
           let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let email = obj["email"] as? String, !email.isEmpty {
            return email
        }
        return "аккаунт OpenCode"
    }

    private func emitAuth(_ payload: [String: Any]) {
        DispatchQueue.main.async { [weak self] in self?.onAuthEvent?(payload) }
    }

    /// A user-triggered minimal request that tries both Console gateways. A free model is
    /// asked over the transport the chat uses for it: the free gateway judges the TLS
    /// handshake and turns URLSession away, so probing it through URLSession proves nothing
    /// about the chat.
    func probeFreeAccess() async -> String {
        let model = defaultModel().isEmpty ? "big-pickle" : defaultModel()
        let free = self.model(model)?.free ?? false
        let token = free ? "public" : await currentToken()
        var reports: [String] = []
        for base in baseCandidates {
            let go = base.contains("/go/")
            let label = go ? "OpenCode Go" : "Pay-as-you-go"
            let body: [String: Any] = [
                "model": model,
                "messages": [["role": "user", "content": "ping"]],
                "max_tokens": 1,
                "stream": false
            ]
            let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
            let sid = newSessionID()
            do {
                let status: Int
                let text: String
                if free {
                    let path = go ? "/inference/go/openai/v1/chat/completions" : "/inference/openai/v1/chat/completions"
                    let response = try await BoringTransport.post(host: "opencode.ai", path: path, headers: freeHeaders(sid: sid), body: data)
                    status = response.status
                    text = String(decoding: response.body, as: UTF8.self)
                } else {
                    guard let url = URL(string: base + "/chat/completions") else {
                        reports.append("\(label): Некорректный URL")
                        continue
                    }
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.timeoutInterval = 30
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    applyAuth(&req, token: token)
                    req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                    req.setValue(sid, forHTTPHeaderField: "x-opencode-session-id")
                    req.setValue(sid, forHTTPHeaderField: "x-opencode-session")
                    req.setValue("cli", forHTTPHeaderField: "x-opencode-client")
                    req.setValue("global", forHTTPHeaderField: "x-opencode-project")
                    req.setValue(newID("msg_"), forHTTPHeaderField: "x-opencode-request")
                    req.httpBody = data
                    let (payload, response) = try await URLSession.shared.data(for: req)
                    status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    text = String(decoding: payload, as: UTF8.self)
                }
                record(status: status, model: model, note: "probe")
                AppLog.zen.info("probe \(label), model \(model): HTTP \(status)")
                reports.append("\(label): HTTP \(status)\n\(String(text.prefix(900)))")
                if (200..<300).contains(status) {
                    config.zenBase = base
                    return reports.joined(separator: "\n\n")
                }
            } catch {
                record(status: 0, model: model, note: "probe error")
                AppLog.zen.error("probe \(label), model \(model): \(shortError(error))")
                reports.append("\(label): \(shortError(error))")
            }
        }
        return reports.joined(separator: "\n\n")
    }

    /// What the free gateways see of an official client, on top of the TLS handshake.
    private func freeHeaders(sid: String, bearer: String = "public") -> [String: String] {
        [
            "Authorization": "Bearer \(bearer)",
            "Content-Type": "application/json",
            "User-Agent": userAgent,
            "x-opencode-client": "cli",
            "x-opencode-project": "global",
            "x-opencode-request": newID("msg_"),
            "x-opencode-session": sid,
            "x-opencode-session-id": sid,
            "Accept": "*/*"
        ]
    }

    // MARK: - retries

    /// Seconds to wait before retrying a transient status. `Retry-After` wins
    /// when present; it is clamped to 1…30 s so the agent is not parked for minutes.
    private func retryDelay(retryAfter: String?, attempt: Int) -> TimeInterval {
        let fallback: TimeInterval = attempt == 1 ? 1 : 3
        guard let header = retryAfter?.trimmingCharacters(in: .whitespaces), !header.isEmpty else { return fallback }
        if let seconds = TimeInterval(header) { return min(max(seconds, 1), 30) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: header) { return min(max(date.timeIntervalSinceNow, 1), 30) }
        return fallback
    }

    private func sleepBeforeRetry(seconds: TimeInterval) async throws {
        do {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        } catch {
            throw streamFailure(error)
        }
    }

    // MARK: - free transport

    /// Free Console models reject URLSession/WKWebView. The official client's
    /// Bun TLS ClientHello is reproduced by BoringTransport; this path sends
    /// the official free-agent body through it.
    private func streamFree(model: String,
                            sessionID: String?,
                            messages: [[String: Any]],
                            tools: [[String: Any]],
                            onDelta: @escaping (_ field: String, _ delta: String) -> Void) async throws -> ZenResult {
        var body: [String: Any] = [
            "model": model,
            "messages": messages,
            "max_tokens": maxOutputTokens(model),
            "stream": true,
            "stream_options": ["include_usage": true]
        ]
        if !tools.isEmpty {
            body["tools"] = tools
            body["tool_choice"] = "auto"
        }
        guard let data = try? JSONSerialization.data(withJSONObject: body) else {
            throw ZenError(status: 0, message: "Не удалось собрать запрос")
        }
        let sid = sessionID ?? newSessionID()
        // A logged-in Console user sends the personal token: the UI promises a personal
        // free quota. Without a login the official client's anonymous bearer is used.
        var bearer = "public"
        if isLoggedIn { bearer = await currentToken() }
        var attempt = 0
        while true {
            attempt += 1
            // Every request and every answer are written to the log: when a free model falls
            // silent, the diagnostics report then says what the gateway answered.
            let whose = bearer == "public" ? "public" : "personal"
            AppLog.zen.info("free request \(model): \(data.count) bytes, tools \(tools.count), bearer \(whose), attempt \(attempt)")
            let headers = freeHeaders(sid: sid, bearer: bearer)
            // Token-by-token: the transport hands over body bytes while the response
            // is still arriving. `parser` is only touched here and in that callback,
            // which finishes before `post` returns.
            let parser = ZenSSEParser(status: 200, onDelta: onDelta)
            let response: BoringHTTPResult
            do {
                response = try await BoringTransport.post(host: "opencode.ai",
                                                          path: "/inference/openai/v1/chat/completions",
                                                          headers: headers,
                                                          body: data) { chunk in parser.feed(chunk) }
            } catch {
                record(status: 0, model: model, note: "boring-free")
                AppLog.zen.error("free request \(model) failed: \(error.localizedDescription)")
                if Task.isCancelled || BoringTransport.isCancellation(error) {
                    throw ZenError(status: 0, message: "Запрос отменён", cancelled: true)
                }
                throw error
            }
            record(status: response.status, model: model, note: "boring-free")
            if (200..<300).contains(response.status) {
                AppLog.zen.info("free request \(model): HTTP \(response.status), \(response.body.count) body bytes")
                return try parser.finish()
            }
            let failure = parseError(response.body, status: response.status)
            let answer = String(decoding: response.body.prefix(600), as: UTF8.self)
                .split(separator: "\n").first.map(String.init) ?? ""
            AppLog.zen.error("free request \(model): HTTP \(response.status), bearer \(whose) — \(answer)")
            // The user's token was not accepted for a free model: fall back once to the public bearer.
            if [401, 403].contains(response.status), bearer != "public" {
                bearer = "public"
                continue
            }
            // Only responses that arrived before any stream chunk are retried.
            if [429, 502, 503, 504].contains(response.status), attempt <= 2 {
                try await sleepBeforeRetry(seconds: retryDelay(retryAfter: response.headers["retry-after"], attempt: attempt))
                continue
            }
            throw failure
        }
    }

    // MARK: - streaming chat

    func stream(model: String,
                sessionID: String? = nil,
                messages: [[String: Any]],
                tools: [[String: Any]],
                onDelta: @escaping (_ field: String, _ delta: String) -> Void) async throws -> ZenResult {
        let effectiveModel = model
        let isFreeModel = self.model(effectiveModel)?.free ?? false
        // Free models go through the BoringSSL/Bun transport with their own bearer.
        if isFreeModel {
            return try await streamFree(model: effectiveModel, sessionID: sessionID, messages: messages, tools: tools, onDelta: onDelta)
        }
        let token = await currentToken()
        let candidates = baseCandidates
        var primary: ZenError?
        for (index, base) in candidates.enumerated() {
            let gateway = base.contains("/go/") ? "OpenCode Go" : "Pay-as-you-go"
            do {
                let result = try await streamOnce(base: base, token: token, model: effectiveModel,
                                                  sessionID: sessionID, messages: messages,
                                                  tools: tools, onDelta: onDelta)
                if config.zenBase != base { config.zenBase = base }
                AppLog.zen.info("request \(effectiveModel) via \(gateway): answered")
                return result
            } catch let error as ZenError {
                if index == 0 { primary = error }
                AppLog.zen.error("request \(effectiveModel) via \(gateway): HTTP \(error.status) — \(error.message)")
                // A Go key at the pay-as-you-go URL and vice versa gives a
                // misleading quota/auth response. Try the other gateway once.
                if index + 1 < candidates.count, [401, 402, 403, 429].contains(error.status) {
                    continue
                }
                throw primary ?? error
            } catch {
                AppLog.zen.error("request \(effectiveModel) via \(gateway): \(shortError(error))")
                if let primary { throw primary }
                throw error
            }
        }
        throw primary ?? ZenError(status: 0, message: "Нет доступного шлюза OpenCode")
    }

    private func makeRequest(url: URL, token: String, sid: String, body: Data) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        applyAuth(&req, token: token)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(sid, forHTTPHeaderField: "x-opencode-session-id")
        req.setValue(sid, forHTTPHeaderField: "x-opencode-session")
        req.setValue("cli", forHTTPHeaderField: "x-opencode-client")
        req.setValue("global", forHTTPHeaderField: "x-opencode-project")
        req.setValue(newID("msg_"), forHTTPHeaderField: "x-opencode-request")
        req.httpBody = body
        return req
    }

    private func streamOnce(base: String,
                            token: String,
                            model: String,
                            sessionID: String? = nil,
                            messages: [[String: Any]],
                            tools: [[String: Any]],
                            onDelta: @escaping (_ field: String, _ delta: String) -> Void) async throws -> ZenResult {
        guard let url = URL(string: base + "/chat/completions") else {
            throw ZenError(status: 0, message: "Некорректный адрес API")
        }
        var body: [String: Any] = [
            "model": model,
            "messages": messages,
            "max_tokens": maxOutputTokens(model),
            "stream": true,
            "stream_options": ["include_usage": true]
        ]
        if !tools.isEmpty {
            body["tools"] = tools
            body["tool_choice"] = "auto"
        }
        let payload = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        let sid = sessionID ?? newSessionID()
        var req = makeRequest(url: url, token: token, sid: sid, body: payload)
        let cancelled = ZenError(status: 0, message: "Запрос отменён", cancelled: true)

        var refreshed = false
        var attempt = 0
        while true {
            attempt += 1
            let bytes: URLSession.AsyncBytes
            let response: URLResponse
            do {
                (bytes, response) = try await session.bytes(for: req)
            } catch {
                record(status: 0, model: model, note: "no response")
                throw streamFailure(error)
            }
            guard let http = response as? HTTPURLResponse else {
                record(status: 0, model: model, note: "no response")
                throw ZenError(status: 0, message: "Нет ответа от API")
            }
            record(status: http.statusCode, model: model)
            if (200..<300).contains(http.statusCode) {
                // From the first chunk on the response is never retried.
                let parser = ZenSSEParser(status: http.statusCode, onDelta: onDelta)
                var chunk = Data()
                do {
                    for try await b in bytes {
                        if Task.isCancelled { throw cancelled }
                        chunk.append(b)
                        if chunk.count >= 4096 || b == 0x0A {
                            parser.feed(chunk)
                            chunk.removeAll(keepingCapacity: true)
                            if parser.failed { break }
                        }
                    }
                    if !chunk.isEmpty { parser.feed(chunk) }
                } catch {
                    throw streamFailure(error)
                }
                return try parser.finish()
            }

            var data = Data()
            do {
                for try await b in bytes {
                    if Task.isCancelled { throw cancelled }
                    data.append(b)
                    if data.count > 32_000 { break }
                }
            } catch {
                throw streamFailure(error)
            }
            let failure = parseError(data, status: http.statusCode)

            // An expired access token with a refresh token present: refresh once, retry once.
            if http.statusCode == 401, !refreshed, !hasKey, !config.zenRefresh.isEmpty {
                refreshed = true
                if let fresh = await refreshToken(), !fresh.isEmpty {
                    req = makeRequest(url: url, token: fresh, sid: sid, body: payload)
                    continue
                }
            }
            // Transient failures that arrived before any stream chunk: retry twice with backoff.
            if [429, 502, 503, 504].contains(http.statusCode), attempt <= 2 {
                try await sleepBeforeRetry(seconds: retryDelay(retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
                                                               attempt: attempt))
                continue
            }
            throw failure
        }
    }
}
