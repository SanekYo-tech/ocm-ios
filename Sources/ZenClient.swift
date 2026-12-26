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

/// A refused model request, sorted the way the official client sorts it
/// (`classifyProviderFailure`, then `toSessionError`).
struct ZenError: Error {
    enum Kind: Equatable {
        /// `FreeUsageLimitError`: the free allowance is spent — or the gateway did not take the
        /// request for the official client's own, which it refuses the same way.
        case freeLimit
        /// `FreeLimitGoActiveError`: the workspace has OpenCode Go and the request named a free model.
        case goActive
        /// `GoUsageLimitError`: a Go allowance (rolling, weekly or monthly) is spent; its name
        /// when the answer says which.
        case goLimit(String)
        /// `BudgetLimitError`: a spending budget of the workspace is reached.
        case budgetLimit
        /// Any other limit of the account: HTTP 402 or a billing code.
        case quota
        /// Throttled, a bare 429: sending again later is worth it.
        case rateLimit
        /// The credential was not accepted.
        case authentication
        /// The gateway does not serve this model.
        case unavailable
        /// The request was rejected as sent.
        case invalidRequest
        /// The gateway, or the model behind it, failed.
        case server
        /// Nothing answered, or what answered could not be read.
        case transport
        /// An answer that is none of the above.
        case unknown
    }

    let status: Int
    let message: String
    var kind: Kind
    /// The answer's body, for the log and the diagnostics report.
    var body: String?
    /// `Retry-After` of the answer, in seconds.
    var retryAfter: TimeInterval?
    /// The provider's own word (`x-should-retry`) about sending the request again.
    var shouldRetry: Bool?
    /// The request was stopped by the user (Stop button), not by the provider.
    var cancelled = false

    init(status: Int, message: String, kind: Kind? = nil, body: String? = nil,
         retryAfter: TimeInterval? = nil, shouldRetry: Bool? = nil, cancelled: Bool = false) {
        self.status = status
        self.message = message
        self.kind = kind ?? Self.classify(status: status, message: message, body: body)
        self.body = body
        self.retryAfter = retryAfter
        self.shouldRetry = shouldRetry
        self.cancelled = cancelled
    }

    /// Whether the official client sends the request again (`isRetryable` of its error kinds):
    /// a throttle or the server's own failure, yes; a limit, a credential or a rejected
    /// request, never.
    var isRetryable: Bool {
        if let shouldRetry { return shouldRetry }
        switch kind {
        case .rateLimit, .server: return true
        default: return false
        }
    }

    /// A refusal about an allowance: the free limit, a spent quota, a throttle. The request
    /// itself was fine.
    var isAllowance: Bool {
        switch kind {
        case .freeLimit, .goLimit, .budgetLimit, .quota, .rateLimit, .goActive: return true
        default: return false
        }
    }

    /// The refusals a key meant for the other gateway imitates on this one: the credential,
    /// a limit, a throttle.
    var isCredentialOrLimit: Bool {
        switch kind {
        case .authentication, .quota, .rateLimit, .freeLimit, .goLimit, .goActive, .budgetLimit: return true
        default: return false
        }
    }

    /// `classifyProviderFailure`: a quota code is affirmative evidence and is read before
    /// the status; then come the credential, the throttle and the server's own failures.
    static func classify(status: Int, message: String, body: String?) -> Kind {
        let text = [message, body ?? ""].joined(separator: "\n").lowercased()
        func has(_ codes: [String]) -> Bool { codes.contains { text.contains($0) } }
        func matches(_ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        // Zen reports account caps as typed 429/402 errors that are not throttles.
        let quota = status == 402
            || has(["insufficient_quota", "usage_not_included", "billing_error", "gousagelimiterror",
                    "budgetlimiterror", "freeusagelimiterror", "freelimitgoactiveerror", "creditlimitexceeded"])
            || (status == 429
                && matches(#"insufficient[-_\s]?(quota|balance)|(?<!token_)quota[-_\s]?exceeded|budget exceeded|usage limit|(?<!rate[-_\s]?)limit exhausted|package has expired|plan does not yet include"#))
        if quota {
            if text.contains("freelimitgoactiveerror") { return .goActive }
            if text.contains("freeusagelimiterror") { return .freeLimit }
            if text.contains("budgetlimiterror") { return .budgetLimit }
            if text.contains("gousagelimiterror") { return .goLimit(limitName(body)) }
            return .quota
        }
        if status == 401 || status == 403
            || has(["authentication_error", "permission_error", "permission_denied", "api_key_invalid"]) {
            return .authentication
        }
        if status == 429 || has(["rate_limit", "too_many_requests", "throttlingexception"])
            || matches(#"rate increased too quickly|rate[-_\s]?limit|too[_\s]?many[_\s]?requests"#) {
            return .rateLimit
        }
        if has(["model is unavailable", "model_not_found", "model not found"]) { return .unavailable }
        let server = status == 408 || status == 409 || status >= 500
            || has(["api_error", "internal_error", "server_error", "overloaded_error", "service_unavailable",
                    "serviceunavailableexception", "slow_down"])
            || matches(#"\b(?:try again|at capacity|overloaded|temporarily unavailable|service[-_\s]?unavailable|(?:server|internal)[-_\s]?error|upstream (?:connect|connection|request))\b"#)
        return server ? .server : (status >= 400 ? .invalidRequest : .unknown)
    }

    /// The Go allowance an answer names, as Console writes it in its metadata.
    static func limitName(_ body: String?) -> String {
        // `"limitName": "rolling"`, read by hand: a quote inside a raw string is more trouble.
        guard let body, let key = body.range(of: "\"limitName\"") else { return "" }
        let rest = body[key.upperBound...]
        guard let colon = rest.firstIndex(of: ":"), let open = rest[colon...].firstIndex(of: "\"") else { return "" }
        let value = rest[rest.index(after: open)...]
        guard let close = value.firstIndex(of: "\"") else { return "" }
        return String(value[..<close])
    }

    /// What to tell the user: the official client's message for the kind, and the fix it asks for.
    func userMessage(model: String) -> String {
        switch kind {
        case .freeLimit:
            return "Бесплатные сообщения на сегодня израсходованы — это лимит OpenCode для бесплатных моделей, и он общий для всех бесплатных моделей. Чтобы продолжить, дождитесь, пока лимит обновится, добавьте API-ключ или оформите OpenCode Go — или выберите платную модель."
        case .goActive:
            return "OpenCode Go подключён. Переключитесь на модель OpenCode Go, чтобы продолжить."
        case .goLimit(let name):
            return "Лимит OpenCode Go\(name.isEmpty ? "" : " (\(name))") исчерпан. Переключитесь на бесплатную модель или включите Extra Usage на странице Go в OpenCode Console."
        case .budgetLimit:
            return "Достигнут лимит расходов рабочего пространства. Модели приостановлены, пока лимит не сбросится."
        case .quota:
            return "Лимит аккаунта OpenCode: \(message)"
        case .rateLimit:
            guard let retryAfter, retryAfter > 0 else {
                return "Слишком много запросов. Подождите немного и отправьте снова."
            }
            return "Слишком много запросов. Отправьте снова через \(Self.waitText(retryAfter))."
        case .authentication:
            return "Нужен вход в аккаунт OpenCode или действующий API-ключ. Откройте Настройки → Аккаунт opencode."
        case .unavailable:
            return "OpenCode больше не обслуживает модель «\(model)». Выберите другую в списке моделей."
        case .server:
            return "Шлюз OpenCode или модель не справились с запросом: \(message)"
        case .invalidRequest:
            return "Запрос отклонён: \(message)"
        case .transport, .unknown:
            return message
        }
    }

    private static func waitText(_ seconds: TimeInterval) -> String {
        let rounded = Int(seconds.rounded(.up))
        return rounded >= 60 ? "\(Int((Double(rounded) / 60).rounded(.up))) мин" : "\(rounded) с"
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
            // Sorted like any other refusal: an error frame can carry the free limit too.
            throw ZenError(status: status, message: msg, body: raw)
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

    /// A Console gateway: what the settings call it, and where the official client sends
    /// a chat request for it.
    private struct Gateway {
        let label: String
        /// The base URL as the settings store it.
        let base: String
        let path: String

        static let pay = Gateway(label: "Pay-as-you-go",
                                  base: "https://opencode.ai/inference/openai/v1",
                                  path: ZenWire.chatCompletions)
        static let go = Gateway(label: "OpenCode Go",
                                base: "https://opencode.ai/inference/go/openai/v1",
                                path: ZenWire.goChatCompletions)
    }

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

    /// The catalog as the gateway listed it on 2026-12-26 (`/inference/v1/models`), for when it
    /// cannot be read: every free chat model, then the cheap paid ones. Only models that speak
    /// Chat Completions are here; the Claude, GPT and Gemini entries are served through their
    /// own APIs, which this client does not speak.
    static let fallbackModels: [ZenModel] = [
        ZenModel(id: "big-pickle", name: "Big Pickle", context: 200_000, maxOutput: 32_000, free: true, tools: true, reasoning: true),
        ZenModel(id: "mimo-v2.6-flash-free", name: "MiMo-V2.6-Flash Free", context: 200_000, maxOutput: 32_000, free: true, tools: true, reasoning: true),
        ZenModel(id: "deepseek-v4.1-flash-free", name: "DeepSeek V4.1 Flash 1214 Free", context: 200_000, maxOutput: 32_000, free: true, tools: true, reasoning: true),
        ZenModel(id: "iceman-free", name: "Iceman Free", context: 262_144, maxOutput: 131_072, free: true, tools: true, reasoning: true),
        ZenModel(id: "nemotron-3.5-super-vl-free", name: "Nemotron 3.5 Super VL Free", context: 1_048_576, maxOutput: 131_072, free: true, tools: true, reasoning: true),
        ZenModel(id: "nemotron-3.5-lightning-free", name: "Nemotron 3.5 Lightning Free", context: 262_144, maxOutput: 262_144, free: true, tools: true, reasoning: true),
        ZenModel(id: "hy4-flash-free", name: "Hy4.1 flash Free", context: 1_048_576, maxOutput: 65_536, free: true, tools: true, reasoning: true),
        ZenModel(id: "flint-v1.1-free", name: "Flint 1.1 Free", context: 262_144, maxOutput: 262_144, free: true, tools: true, reasoning: true),
        // Paid models are available as soon as an API key or Console login exists.
        ZenModel(id: "deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash 1214", context: 1_000_000, maxOutput: 384_000, free: false, tools: true, reasoning: true),
        ZenModel(id: "glm-5.3-flash", name: "GLM-5.3-Flash", context: 1_000_000, maxOutput: 131_072, free: false, tools: true, reasoning: true),
        ZenModel(id: "minimax-m3.1-flash", name: "MiniMax M3.1 Flash", context: 1_000_000, maxOutput: 524_288, free: false, tools: true, reasoning: true),
        ZenModel(id: "glm-5.3", name: "GLM-5.3", context: 1_000_000, maxOutput: 131_072, free: false, tools: true, reasoning: true),
        ZenModel(id: "kimi-k3", name: "Kimi K3", context: 1_048_576, maxOutput: 1_048_576, free: false, tools: true, reasoning: true),
        ZenModel(id: "qwen3.8-max", name: "Qwen3.8 Max", context: 262_144, maxOutput: 131_072, free: false, tools: true, reasoning: true)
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
            for id in ["deepseek-v4.1-flash", "glm-5.3-flash", "minimax-m3.1-flash"] {
                if let m = list.first(where: { $0.id == id }) { return m.id }
            }
            if let paid = list.first(where: { !$0.free }) { return paid.id }
        }
        if let p = list.first(where: { $0.id == "big-pickle" }) { return p.id }
        return list.first?.id ?? ""
    }

    /// The gateways the chat asks, in order: free models only the pay-as-you-go one; a key
    /// may be for either gateway, so both are tried, the one that last answered first.
    private func gateways(free: Bool) -> [Gateway] {
        if free || !hasKey { return [.pay] }
        var list: [Gateway] = [.pay, .go]
        let saved = config.zenBase
        if let last = list.first(where: { $0.base == saved }) {
            list.removeAll { $0.base == saved }
            list.insert(last, at: 0)
        }
        return list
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
        guard let url = URL(string: "https://" + ZenWire.host + "/inference/v1/models") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue(ZenWire.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let rows = obj["data"] as? [[String: Any]] else { return false }
            var parsed: [ZenModel] = []
            for row in rows {
                guard let id = row["id"] as? String,
                      (row["type"] as? String ?? "chat") == "chat",
                      Self.speaksChatCompletions(row["api"]) else { continue }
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
            replaceCatalog(parsed)
            return true
        } catch {
            // offline: fallback list stays
            return false
        }
    }

    /// The catalog is the list, as it is for the official client: a model the gateway
    /// stopped serving is not kept selectable. Synchronous, so the lock is never held
    /// across an `await`.
    private func replaceCatalog(_ parsed: [ZenModel]) {
        lock.lock()
        defer { lock.unlock() }
        catalog = parsed
    }

    /// Whether the catalog entry says the model is served over Chat Completions at the
    /// OpenCode-compatible endpoint, the one API this client speaks. An entry without `api`
    /// is read as served there.
    static func speaksChatCompletions(_ api: Any?) -> Bool {
        guard let api = api as? [String: Any] else { return api == nil }
        guard let chat = api["chat-completions"] as? [String: Any] else { return false }
        let base = (chat["base_url"] as? String ?? "").lowercased()
        return base.isEmpty || base.hasSuffix("/inference/openai/v1") || base.hasSuffix("/inference/openai/v1/")
    }

    // MARK: - auth / token

    private func basicJSON(_ body: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    /// The answer's message in the layouts the official client reads (`providerErrorMessage`),
    /// and the refusal sorted by `classify`.
    private func failure(status: Int, body: Data, headers: [String: String] = [:]) -> ZenError {
        var message = "HTTP \(status)"
        if let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
            if let err = obj["error"] as? [String: Any] {
                message = err["message"] as? String ?? err["type"] as? String ?? message
            } else if let err = obj["error"] as? String {
                message = err
            } else if let msg = obj["message"] as? String {
                message = msg
            } else if let detail = obj["detail"] as? String {
                message = detail
            }
        } else if status < 500, !body.isEmpty {
            // No recognised layout: the text itself is the explanation, unless it is markup.
            let text = String(decoding: body.prefix(2_000), as: UTF8.self)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !trimmed.hasPrefix("<") { message = trimmed }
        }
        let hint = headers["x-should-retry"]
        return ZenError(status: status,
                        message: message,
                        body: String(decoding: body.prefix(32_000), as: UTF8.self),
                        retryAfter: Self.parseRetryAfter(headers["retry-after"], milliseconds: headers["retry-after-ms"]),
                        shouldRetry: hint == "true" ? true : hint == "false" ? false : nil)
    }

    /// `retryAfterMs` of the official client: `retry-after-ms` first, then `retry-after` as
    /// a number of seconds or as an HTTP date.
    static func parseRetryAfter(_ header: String?, milliseconds: String? = nil) -> TimeInterval? {
        if let raw = milliseconds?.trimmingCharacters(in: .whitespaces), let ms = Double(raw) {
            return max(0, ms / 1000)
        }
        guard let raw = header?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if let seconds = Double(raw) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) { return max(0, date.timeIntervalSinceNow) }
        return nil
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

    // MARK: - probe

    /// What one probe of a gateway found.
    struct GatewayProbe {
        let gateway: String
        let model: String
        /// The answer's status; 0 when nothing answered.
        let status: Int
        /// The refusal the gateway answered with, sorted; nil for a 2xx.
        let failure: ZenError?
        /// Why no answer came at all: no route, a certificate, a timeout.
        let transportError: String?

        /// One paragraph for the settings screen and the report.
        var report: String {
            if let transportError { return "\(gateway): \(transportError)" }
            guard let failure else { return "\(gateway): HTTP \(status), запрос принят" }
            return "\(gateway): HTTP \(status) — \(failure.userMessage(model: model))"
        }
    }

    /// Asks every gateway the chat would ask, with the request the chat sends: for a free
    /// model that has to be the official agent's own, prompt and tools included, or the
    /// gateway refuses it; a paid model is asked plainly. Streaming, a short answer.
    func probeGateway() async -> [GatewayProbe] {
        let model = defaultModel().isEmpty ? "big-pickle" : defaultModel()
        let free = self.model(model)?.free ?? false
        let session = newSessionID()
        let body = probeBody(model: model, free: free).data
        let bearer = await self.bearer(free: free)
        let orgID = self.orgID(free: free)
        var probes: [GatewayProbe] = []
        for gateway in gateways(free: free) {
            do {
                let response = try await BoringTransport.post(host: ZenWire.host, path: gateway.path,
                                                              headers: requestHeaders(gateway, bearer: bearer, session: session, orgID: orgID),
                                                              body: body)
                let failure = (200..<300).contains(response.status)
                    ? nil : self.failure(status: response.status, body: response.body, headers: response.headers)
                record(status: response.status, model: model, note: "probe")
                AppLog.zen.info("probe \(gateway.label), model \(model): HTTP \(response.status)\(failure.map { " — \(String(describing: $0.kind))" } ?? "")")
                probes.append(GatewayProbe(gateway: gateway.label, model: model, status: response.status,
                                           failure: failure, transportError: nil))
            } catch {
                let reason = Task.isCancelled || BoringTransport.isCancellation(error) ? "Запрос отменён" : shortError(error)
                record(status: 0, model: model, note: "probe error")
                AppLog.zen.error("probe \(gateway.label), model \(model): \(reason)")
                probes.append(GatewayProbe(gateway: gateway.label, model: model, status: 0,
                                           failure: nil, transportError: reason))
            }
        }
        return probes
    }

    /// The probe's body: the agent's request for a free model (the official prompt and its
    /// tools, as the chat sends them), a plain question for a paid one.
    private func probeBody(model: String, free: Bool) -> WireJSON {
        let question: [WireJSON] = [
            .object([("role", .string("user")), ("content", .string("Reply with the single word: pong"))])
        ]
        guard free, FreeAgentProfile.shared.available else {
            return ZenWire.chatCompletions(model: model, messages: question, tools: [], maxOutputTokens: 100)
        }
        let system: [WireJSON] = [
            .object([("role", .string("system")), ("content", .string(FreeAgentProfile.shared.system(model: model)))])
        ]
        return ZenWire.chatCompletions(model: model, messages: system + question,
                                       tools: FreeAgentProfile.shared.tools(readOnly: false), maxOutputTokens: 100)
    }

    /// The probes as text, a paragraph per gateway, for the settings screen.
    func probeFreeAccess() async -> String {
        await probeGateway().map { $0.report }.joined(separator: "\n\n")
    }

    /// The official client's fields for a request, plus `x-org-id` on the Go gateway of a
    /// Console sign-in (an API key already selects its workspace).
    private func requestHeaders(_ gateway: Gateway, bearer: String, session: String, orgID: String?) -> [String: String] {
        var fields = ZenWire.headerFields(bearer: bearer, session: session, project: ZenProject.current(),
                                          trace: ZenWire.Trace.make())
        if let orgID, gateway.base == Gateway.go.base {
            fields.append(("x-org-id", orgID))
        }
        return Dictionary(fields, uniquingKeysWith: { first, _ in first })
    }

    private func orgID(free: Bool) -> String? {
        guard !free, !hasKey else { return nil }
        let id = config.zenOrgID
        return id.isEmpty ? nil : id
    }

    /// Free models: the signed-in user's own allowance when there is one, else the anonymous
    /// bearer the official client sends. Paid models need the key or the sign-in.
    private func bearer(free: Bool) async -> String {
        if free, !isLoggedIn { return "public" }
        return await currentToken()
    }

    // MARK: - retries

    /// The official schedule (`model-retry.ts`): 2 s doubling to at most 10 s per gap,
    /// jittered by a fifth either way, and never shorter than the answer's `Retry-After`
    /// (at most a quarter of an hour).
    private func retryDelay(_ retry: Int, retryAfter: TimeInterval?) -> TimeInterval {
        let gap = min(pow(2.0, Double(retry)), 10.0) * Double.random(in: 0.8...1.2)
        var delay = gap
        if let retryAfter { delay = max(delay, min(retryAfter, 900)) }
        return delay.rounded(.up)
    }

    private func sleepBeforeRetry(seconds: TimeInterval) async throws {
        do {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        } catch {
            throw streamFailure(error)
        }
    }

    private func firstLine(_ text: String) -> String {
        text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
    }

    // MARK: - streaming chat

    func stream(model: String,
                sessionID: String? = nil,
                messages: [[String: Any]],
                tools: [WireJSON],
                onDelta: @escaping (_ field: String, _ delta: String) -> Void) async throws -> ZenResult {
        let info = self.model(model)
        let free = info?.free ?? false
        // The body is built once, in the official client's Chat Completions layout.
        let lowered = messages.map(ZenWire.lowerMessage)
        var prompt = tools.reduce(0) { $0 + $1.text.count }
        for message in lowered { prompt += message.text.count }
        let limit = ZenWire.outputLimit(context: info?.context ?? 0, output: info?.maxOutput ?? 0,
                                        inputTokens: ZenWire.estimatedTokens(characters: prompt))
        let body = ZenWire.chatCompletions(model: model, messages: lowered, tools: tools, maxOutputTokens: limit).data
        let session = sessionID ?? newSessionID()
        let routes = gateways(free: free)
        let orgID = self.orgID(free: free)
        var primary: ZenError?
        for (index, gateway) in routes.enumerated() {
            var bearer = await self.bearer(free: free)
            while true {
                do {
                    let result = try await send(gateway: gateway, model: model, body: body, session: session,
                                                bearer: bearer, orgID: orgID, onDelta: onDelta)
                    if config.zenBase != gateway.base { config.zenBase = gateway.base }
                    return result
                } catch let error as ZenError {
                    if error.cancelled { throw error }
                    AppLog.zen.error("request \(model) via \(gateway.label): HTTP \(error.status) — \(firstLine(error.message))")
                    if index == 0 { primary = error }
                    // A signed-in user's token was not accepted for a free model: the anonymous
                    // allowance is asked once.
                    if free, bearer != "public", error.kind == .authentication {
                        bearer = "public"
                        continue
                    }
                    // A key for the other gateway answers this one with a misleading limit or
                    // credential error, so that gateway is asked once.
                    if index + 1 < routes.count, error.isCredentialOrLimit { break }
                    throw primary ?? error
                } catch {
                    if Task.isCancelled || BoringTransport.isCancellation(error) {
                        throw ZenError(status: 0, message: "Запрос отменён", cancelled: true)
                    }
                    AppLog.zen.error("request \(model) via \(gateway.label): \(shortError(error))")
                    if let primary { throw primary }
                    throw ZenError(status: 0, message: shortError(error), kind: .transport)
                }
            }
        }
        throw primary ?? ZenError(status: 0, message: "Нет доступного шлюза OpenCode", kind: .unknown)
    }

    /// One request over the official client's transport, sent again on the official schedule
    /// while the failure is one the client retries. Nothing is retried once the answer
    /// started streaming.
    private func send(gateway: Gateway, model: String, body: Data, session: String, bearer: String,
                      orgID: String?, onDelta: @escaping (_ field: String, _ delta: String) -> Void) async throws -> ZenResult {
        var retries = 0
        var timeouts = 0
        while true {
            let parser = ZenSSEParser(status: 200, onDelta: onDelta)
            let response: BoringHTTPResult
            do {
                // Token by token: the transport hands over body bytes while the response is
                // still arriving. `parser` is only touched here and in that callback,
                // which finishes before `post` returns.
                response = try await BoringTransport.post(host: ZenWire.host, path: gateway.path,
                                                          headers: requestHeaders(gateway, bearer: bearer, session: session, orgID: orgID),
                                                          body: body) { chunk in parser.feed(chunk) }
            } catch {
                if Task.isCancelled || BoringTransport.isCancellation(error) {
                    throw ZenError(status: 0, message: "Запрос отменён", cancelled: true)
                }
                // Nothing left this device when the name did not resolve or no connection was
                // made: worth a few more tries. A certificate or a malformed answer is not.
                let ns = error as NSError
                let code = ns.domain == BoringHTTPErrorDomain ? BoringHTTPErrorCode(rawValue: ns.code) : nil
                let notSent = code == .DNS || code == .connect
                let timedOut = code == .timeout
                if (notSent && retries < 3) || (timedOut && timeouts < 3 && retries < 10) {
                    retries += 1
                    if timedOut { timeouts += 1 }
                    AppLog.zen.error("request \(model) via \(gateway.label): \(shortError(error)); attempt \(retries + 1)")
                    try await sleepBeforeRetry(seconds: retryDelay(retries, retryAfter: nil))
                    continue
                }
                AppLog.zen.error("request \(model) via \(gateway.label): \(shortError(error))")
                throw ZenError(status: 0, message: shortError(error), kind: .transport)
            }
            record(status: response.status, model: model)
            if (200..<300).contains(response.status) {
                AppLog.zen.info("request \(model) via \(gateway.label): HTTP \(response.status), \(response.body.count) body bytes")
                return try parser.finish()
            }
            let failure = self.failure(status: response.status, body: response.body, headers: response.headers)
            AppLog.zen.error("request \(model) via \(gateway.label): HTTP \(failure.status) — \(firstLine(failure.message))")
            guard failure.isRetryable, retries < 10 else { throw failure }
            retries += 1
            try await sleepBeforeRetry(seconds: retryDelay(retries, retryAfter: failure.retryAfter))
        }
    }
}
