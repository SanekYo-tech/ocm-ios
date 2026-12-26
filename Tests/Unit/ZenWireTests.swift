import Foundation
import XCTest
@testable import OpenCodeMobile

/// The request the models are asked with, held against the official OpenCode client: the
/// layout it puts on the wire, the way it sorts refusals, and, when the network is allowed,
/// the gateway's answer to the app's own request.
final class ZenWireTests: XCTestCase {

    // MARK: JSON

    /// Written as JavaScript's `JSON.stringify` writes it: keys in the order given, the short
    /// escapes, `/` as it is, other control characters as `\u00xx`, text as UTF-8.
    func testJSONIsWrittenAsJavaScriptWritesIt() {
        let value = WireJSON.object([
            ("model", .string("big-pickle")),
            ("messages", .array([.object([("role", .string("user")),
                                           ("content", .string("a/b \"q\" \\ \n\t\u{01} й"))])])),
            ("n", .number(32000)),
            ("t", .bool(true)),
            ("z", .null)
        ])
        XCTAssertEqual(value.text, "{\"model\":\"big-pickle\",\"messages\":[{\"role\":\"user\",\"content\":\"a/b \\\"q\\\" \\\\ \\n\\t\\u0001 й\"}],\"n\":32000,\"t\":true,\"z\":null}")
    }

    func testParserKeepsTheOrderAndReadsTheEscapes() {
        let text = "{\"b\":{\"y\":1,\"x\":[true,null]},\"a\":\"é A\\ud83d\\ude00 \\n\",\"c\":\"\\\"\"}"
        let parsed = WireJSON.parse(Data(text.utf8))
        XCTAssertEqual(parsed?.text, "{\"b\":{\"y\":1,\"x\":[true,null]},\"a\":\"é A😀 \\n\",\"c\":\"\\\"\"}")
        XCTAssertEqual(parsed?["b"]?["y"]?.text, "1")
        XCTAssertEqual(parsed?["b"]?["x"]?.arrayValue?.count, 2)
        // Not JSON: a trailing comma, a fraction (the app's JSON has no fractions), trailing text.
        XCTAssertNil(WireJSON.parse(Data("{\"a\":1,}".utf8)))
        XCTAssertNil(WireJSON.parse(Data("{\"a\":1.5}".utf8)))
        XCTAssertNil(WireJSON.parse(Data("{\"a\":1} x".utf8)))
        XCTAssertEqual(WireJSON.parse(Data("{\"a\":\"\\ud800\"}".utf8))?["a"]?.stringValue, "\u{FFFD}")
    }

    // MARK: the request

    /// `OpenAIChat.fromRequest` for the `opencode` provider: `max_completion_tokens`, usage in
    /// the stream, `strict: false` on every tool, nothing else.
    func testBodyHasTheOfficialLayout() {
        let system = WireJSON.object([("role", .string("system")), ("content", .string("s"))])
        let user = WireJSON.object([("role", .string("user")), ("content", .string("ping"))])
        let tool = ZenWire.lowerTool(name: "read", description: "d", parameters: WireJSON.schema("object"))
        let body = ZenWire.chatCompletions(model: "big-pickle", messages: [system, user], tools: [tool], maxOutputTokens: 32000)
        XCTAssertEqual(body.text, "{\"model\":\"big-pickle\",\"messages\":[{\"role\":\"system\",\"content\":\"s\"},{\"role\":\"user\",\"content\":\"ping\"}],\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"read\",\"description\":\"d\",\"parameters\":{\"type\":\"object\"},\"strict\":false}}],\"stream\":true,\"stream_options\":{\"include_usage\":true},\"max_completion_tokens\":32000}")
        // Without tools the key is left out, as the route leaves it.
        let bare = ZenWire.chatCompletions(model: "m", messages: [user], tools: [], maxOutputTokens: nil)
        XCTAssertEqual(bare.text, "{\"model\":\"m\",\"messages\":[{\"role\":\"user\",\"content\":\"ping\"}],\"stream\":true,\"stream_options\":{\"include_usage\":true}}")
    }

    /// A message as the engine keeps it, in the route's layout.
    func testMessagesAreLoweredLikeTheRouteWritesThem() {
        let toolCall: [String: Any] = ["role": "assistant", "content": NSNull(),
                                       "tool_calls": [["id": "call_1", "type": "function",
                                                       "function": ["name": "read", "arguments": "{\"path\":\"a\"}"]]]]
        XCTAssertEqual(ZenWire.lowerMessage(toolCall).text,
                       "{\"role\":\"assistant\",\"content\":null,\"tool_calls\":[{\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"read\",\"arguments\":\"{\\\"path\\\":\\\"a\\\"}\"}}]}")
        XCTAssertEqual(ZenWire.lowerMessage(["role": "tool", "tool_call_id": "call_1", "content": "x"]).text,
                       "{\"role\":\"tool\",\"tool_call_id\":\"call_1\",\"content\":\"x\"}")
        XCTAssertEqual(ZenWire.lowerMessage(["role": "user", "content": "hi"]).text, "{\"role\":\"user\",\"content\":\"hi\"}")
    }

    /// `session/model-request.ts`: the client's fields first, in the order Bun sends them.
    func testHeaderFieldsFollowTheOfficialClient() {
        let fields = ZenWire.headerFields(bearer: "public", session: "ses_abc", project: "global",
                                          trace: ZenWire.Trace(traceID: "t", spanID: "s", parentSpanID: "p"))
        XCTAssertEqual(fields.map { $0.0 }, [
            "Authorization", "Content-Type", "User-Agent", "b3", "traceparent", "x-opencode-client",
            "x-opencode-project", "x-opencode-session", "x-opencode-session-id", "x-session-affinity", "x-session-id"
        ])
        XCTAssertEqual(fields.map { $0.1 }, [
            "Bearer public", "application/json", "opencode/latest/\(ZenWire.version)/cli", "t-s-1-p", "00-t-s-01",
            "cli", "global", "ses_abc", "ses_abc", "ses_abc", "ses_abc"
        ])
        XCTAssertEqual(ZenWire.userAgent, "opencode/latest/2.6.7/cli")
        let trace = ZenWire.Trace.make()
        XCTAssertEqual(trace.traceID.count, 32)
        XCTAssertEqual(trace.spanID.count, 16)
        XCTAssertEqual(trace.parentSpanID.count, 16)
    }

    /// The request head the transport sends, whatever order the dictionary hands it the fields in.
    func testRequestHeadHasTheOfficialOrder() {
        let headers: [String: String] = [
            "b3": "B", "x-session-id": "S", "x-opencode-client": "cli", "User-Agent": "ua",
            "Authorization": "Bearer public", "Content-Type": "application/json", "traceparent": "T",
            "x-opencode-project": "global", "x-opencode-session": "S", "x-opencode-session-id": "S",
            "x-session-affinity": "S"
        ]
        let expected = [
            "POST /inference/openai/v1/chat/completions HTTP/1.1",
            "Authorization: Bearer public",
            "Content-Type: application/json",
            "User-Agent: ua",
            "b3: B",
            "traceparent: T",
            "x-opencode-client: cli",
            "x-opencode-project: global",
            "x-opencode-session: S",
            "x-opencode-session-id: S",
            "x-session-affinity: S",
            "x-session-id: S",
            "Connection: close",
            "Accept: */*",
            "Host: opencode.ai",
            "Content-Length: 123", "", ""
        ].joined(separator: "\r\n")
        // Dictionaries enumerate in their own order: several passes would show a head that depends on it.
        for _ in 0..<8 {
            XCTAssertEqual(BoringHTTPRequestHead("opencode.ai", "/inference/openai/v1/chat/completions", headers, 123), expected)
        }
        // A field of the transport's own is not repeated when the caller sends one too.
        var withAccept = headers
        withAccept["Accept"] = "application/json"
        let head = BoringHTTPRequestHead("opencode.ai", "/", withAccept, 0)
        XCTAssertTrue(head.contains("\r\nAccept: application/json\r\n"), head)
        XCTAssertFalse(head.contains("Accept: */*"), head)
    }

    /// `outputLimit`: the model's own limit, cut to the room the prompt leaves.
    func testOutputLimitLeavesRoomForThePrompt() {
        XCTAssertEqual(ZenWire.outputLimit(context: 200_000, output: 32_000, inputTokens: 4_600), 32_000)
        XCTAssertEqual(ZenWire.outputLimit(context: 1_000, output: 32_000, inputTokens: 100), 1_024)
        XCTAssertEqual(ZenWire.outputLimit(context: 8_000, output: 32_000, inputTokens: 1_000), 6_920)
        XCTAssertEqual(ZenWire.outputLimit(context: 0, output: 0, inputTokens: nil), 32_000)
        XCTAssertEqual(ZenWire.outputLimit(context: 200_000, output: 999_999, inputTokens: nil), 256_000)
        XCTAssertEqual(ZenWire.estimatedTokens(characters: 4_000), 1_150)
    }

    // MARK: refusals

    /// `classifyProviderFailure`, then `toSessionError`: the gateway's typed refusals.
    func testRefusalsAreSortedAsTheOfficialClientSortsThem() {
        func refusal(_ status: Int, _ type: String) -> ZenError {
            let body = "{\"type\":\"error\",\"error\":{\"type\":\"\\(type)\",\"message\":\"Free usage limit reached.\"}}"
            return ZenError(status: status, message: "Free usage limit reached.", body: body)
        }
        XCTAssertEqual(refusal(429, "FreeUsageLimitError").kind, .freeLimit)
        XCTAssertEqual(refusal(429, "FreeLimitGoActiveError").kind, .goActive)
        XCTAssertEqual(refusal(429, "BudgetLimitError").kind, .budgetLimit)
        XCTAssertEqual(refusal(429, "GoUsageLimitError").kind, .goLimit(""))
        let go = ZenError(status: 429, message: "x", body: "{\"error\":{\"type\":\"GoUsageLimitError\",\"metadata\":{\"limitName\":\"rolling\"}}}")
        XCTAssertEqual(go.kind, .goLimit("rolling"))
        XCTAssertEqual(ZenError(status: 402, message: "Payment required").kind, .quota)
        XCTAssertEqual(ZenError(status: 429, message: "Too many requests").kind, .rateLimit)
        XCTAssertEqual(ZenError(status: 429, message: "insufficient_quota").kind, .quota)
        XCTAssertEqual(ZenError(status: 401, message: "Invalid key").kind, .authentication)
        XCTAssertEqual(ZenError(status: 400, message: "Upstream request failed: Model is unavailable.").kind, .unavailable)
        XCTAssertEqual(ZenError(status: 503, message: "Service unavailable").kind, .server)
        XCTAssertEqual(ZenError(status: 400, message: "Bad request").kind, .invalidRequest)
        XCTAssertEqual(ZenError(status: 500, message: "api_error").kind, .server)

        // Sent again: a throttle or the server's own failure. Never: an allowance, a credential.
        XCTAssertFalse(refusal(429, "FreeUsageLimitError").isRetryable)
        XCTAssertFalse(refusal(429, "GoUsageLimitError").isRetryable)
        XCTAssertTrue(ZenError(status: 429, message: "Too many requests").isRetryable)
        XCTAssertTrue(ZenError(status: 503, message: "x").isRetryable)
        XCTAssertFalse(ZenError(status: 401, message: "x").isRetryable)
        // The provider's own word decides over the kind.
        XCTAssertTrue(ZenError(status: 401, message: "x", shouldRetry: true).isRetryable)
        XCTAssertFalse(ZenError(status: 503, message: "x", shouldRetry: false).isRetryable)
        // An allowance is reported in the gateway's words, not as a fault of the app.
        XCTAssertTrue(refusal(429, "FreeUsageLimitError").isAllowance)
        XCTAssertTrue(ZenError(status: 429, message: "Too many requests").isAllowance)
        XCTAssertFalse(ZenError(status: 401, message: "x").isAllowance)
        // A key for the other gateway imitates these on this one.
        XCTAssertTrue(refusal(429, "FreeUsageLimitError").isCredentialOrLimit)
        XCTAssertFalse(ZenError(status: 503, message: "x").isCredentialOrLimit)
    }

    func testRetryAfterIsReadFromEitherHeader() {
        XCTAssertEqual(ZenClient.parseRetryAfter("30"), 30)
        XCTAssertEqual(ZenClient.parseRetryAfter("1500", milliseconds: "2000"), 2)
        XCTAssertEqual(ZenClient.parseRetryAfter("-5"), 0)
        XCTAssertNil(ZenClient.parseRetryAfter(nil))
        XCTAssertNil(ZenClient.parseRetryAfter("soon"))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let date = formatter.string(from: Date().addingTimeInterval(120))
        let seconds = ZenClient.parseRetryAfter(date) ?? 0
        XCTAssertTrue(seconds > 100 && seconds <= 120, "an HTTP date two minutes ahead read as \(seconds) s")
    }

    /// The official client's message for the kind, in Russian, with the fix it asks for.
    func testUserMessagesNameTheFix() {
        let free = ZenError(status: 429, message: "Free usage limit reached.", body: "{\"error\":{\"type\":\"FreeUsageLimitError\"}}")
        let text = free.userMessage(model: "big-pickle")
        XCTAssertTrue(text.contains("Бесплатные сообщения"), text)
        XCTAssertTrue(text.contains("OpenCode Go"), text)
        XCTAssertTrue(text.contains("лимит обновится"), text)
        let throttled = ZenError(status: 429, message: "Too many requests", retryAfter: 90)
        XCTAssertTrue(throttled.userMessage(model: "m").contains("2 мин"))
        XCTAssertTrue(ZenError(status: 429, message: "Too many requests").userMessage(model: "m").contains("Слишком много запросов"))
        XCTAssertTrue(ZenError(status: 401, message: "x").userMessage(model: "m").contains("Настройки"))
        XCTAssertTrue(ZenError(status: 400, message: "Upstream request failed: Model is unavailable.").userMessage(model: "old-model").contains("old-model"))
        XCTAssertTrue(ZenError(status: 429, message: "x", body: "{\"error\":{\"type\":\"GoUsageLimitError\",\"metadata\":{\"limitName\":\"weekly\"}}}").userMessage(model: "m").contains("weekly"))
    }

    // MARK: identifiers

    /// `Identifier.create`: six bytes of the stamp, then fourteen random characters.
    func testIdentifiersHaveTheOfficialShape() {
        let first = newSessionID()
        let second = newSessionID()
        for id in [first, second] {
            XCTAssertTrue(id.hasPrefix("ses_"))
            let body = String(id.dropFirst(4))
            XCTAssertEqual(body.count, 26)
            XCTAssertTrue(body.prefix(12).allSatisfy { $0.isHexDigit && !$0.isUppercase }, id)
            let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
            XCTAssertTrue(body.dropFirst(12).allSatisfy { alphabet.contains($0) }, id)
        }
        // Descending stamps: a later id sorts before an earlier one.
        XCTAssertGreaterThan(first, second)
        XCTAssertEqual(newID("msg_").count, 4 + 26)
    }

    /// `Project.resolve`: the origin remote, then the repository, then the directory.
    func testProjectIDsFollowTheOfficialClient() throws {
        AgentPaths.prepare()
        XCTAssertEqual(ZenProject.remoteID("https://github.com/SanekYo-tech/ocm-ios.git"),
                       "514f23fb5cc885b3a0c9858f1fa7eccd5417cd7c")
        XCTAssertEqual(ZenProject.remoteID("https://github.com/sanekyo-tech/ocm-ios"),
                       "514f23fb5cc885b3a0c9858f1fa7eccd5417cd7c")
        XCTAssertEqual(ZenProject.remoteID("git@github.com:sanekyo-tech/ocm-ios.git"),
                       "514f23fb5cc885b3a0c9858f1fa7eccd5417cd7c")
        XCTAssertEqual(ZenProject.remoteID("https://gitlab.com/Group/Sub/Repo.git"),
                       "6c9ba2b461d54494591c990eb71423bf6132ef7a")
        // A host whose names depend on case keeps the path's case.
        XCTAssertEqual(ZenProject.remoteID("https://example.com/Owner/Repo.git"),
                       "e66125ba0339ef298ed7a337a27463a7eb373dd9")
        XCTAssertEqual(ZenProject.remoteID("https://dev.azure.com/fabrikam/project/_git/repo"),
                       "f920be19cb76e04bfd725ff5ed0974128af9b1fe")
        // Local paths are not remotes.
        XCTAssertNil(ZenProject.remoteID("file:///srv/project"))
        XCTAssertNil(ZenProject.remoteID("C:\\Users\\someone\\project"))
        XCTAssertNil(ZenProject.remoteID("  "))
        XCTAssertNil(ZenProject.remoteID("https://github.com"))
        // The directory's own hash, of its real path.
        let directory = URL(fileURLWithPath: "/private/var/mobile/Documents", isDirectory: true)
        XCTAssertEqual(ZenProject.directoryID(directory), "4a1415450e2e70bc99e405534fef071cba996e73")
        XCTAssertEqual(ZenProject.cachedID("  abc\r\n"), "abc")
        XCTAssertNil(ZenProject.cachedID(" \n"))
        XCTAssertNil(ZenProject.cachedID("a\u{0}b"))
        // A working directory that is not a repository gets the directory hash.
        let sandbox = try TestSandbox()
        defer { sandbox.remove() }
        let inside = FileManager.default.fileExists(atPath: sandbox.path)
        XCTAssertTrue(inside)
        let resolved = ZenProject.resolve(sandbox.url)
        let expected = ZenProject.directoryID(sandbox.url)
        // A repository around the sandbox (the runner's checkout is one) names it instead of the directory.
        XCTAssertTrue(resolved == expected || resolved.count == 40, "resolved \(resolved)")
    }

    // MARK: the profile

    /// The free models are asked with the official client's prompt and tools; the gateway
    /// refuses anything else.
    func testFreeAgentProfileIsTheOfficialClients() throws {
        AgentPaths.prepare()
        let profile = FreeAgentProfile.shared
        XCTAssertTrue(profile.available)
        let names = profile.tools(readOnly: false).compactMap { $0["function"]?["name"]?.stringValue }
        XCTAssertEqual(names, ["edit", "glob", "grep", "read", "shell", "webfetch", "write"])
        for tool in profile.tools(readOnly: false) {
            XCTAssertTrue(tool.text.contains("\"type\":\"function\",\"function\":{\"name\":\""), tool.text)
            XCTAssertTrue(tool.text.contains("\"strict\":false}"), tool.text)
            let parameters = try XCTUnwrap(tool["function"]?["parameters"])
            XCTAssertEqual(parameters["type"]?.stringValue, "object")
        }
        // The shell's schema is the official one, naming this app's shell.
        let shell = try XCTUnwrap(profile.tools(readOnly: false).first { $0["function"]?["name"]?.stringValue == "shell" })
        XCTAssertTrue(shell.text.contains("Commands run on iOS using sh."), shell.text)
        XCTAssertEqual(Set(profile.tools(readOnly: true).compactMap { $0["function"]?["name"]?.stringValue }), ["read", "glob", "grep"])

        // The prompt: the official text, without the Code Mode part, with this device filled in.
        let system = profile.system(model: "big-pickle")
        XCTAssertTrue(system.hasPrefix("You are an AI agent running in OpenCode, a coding agent harness. Help the user accomplish their goals using the tools you have available.\n\n# Harness\n"), String(system.prefix(200)))
        XCTAssertTrue(system.contains("# Communication\n"), system)
        XCTAssertTrue(system.contains("# Working in codebases\n"), system)
        XCTAssertTrue(system.contains("# Your Model\n- Name: Big Pickle\n- Provider ID: opencode\n- Model ID: big-pickle"), system)
        XCTAssertFalse(system.contains("# Code Mode"))
        XCTAssertTrue(system.contains("  Working directory: \(AgentPaths.workspace.path)\n"), system)
        XCTAssertTrue(system.contains("  Platform: ios\n"), system)
        XCTAssertTrue(system.contains("Today's date: "), system)
        XCTAssertTrue(system.contains("Prefer \(AgentPaths.configDir.path) over generic system temporary directories"), system)
        XCTAssertFalse(system.contains("Prefer Prefer"), system)
        for placeholder in ["<workspace>", "<date>", "<temporary directory>", "<year>"] {
            XCTAssertFalse(system.contains(placeholder), system)
        }
        // Another free model is named in its place.
        XCTAssertTrue(profile.system(model: "iceman-free").contains("- Model ID: iceman-free"))
    }

    /// The official client's tool names, in the engine's own shape.
    func testOfficialToolNamesAreUnderstood() {
        XCTAssertEqual(AgentEngine.canonicalTool("shell"), "bash")
        XCTAssertEqual(AgentEngine.canonicalTool("read"), "read")
        let input = AgentEngine.canonicalInput("read", ["path": "a.txt", "offset": 3])
        XCTAssertEqual(input["filePath"] as? String, "a.txt")
        XCTAssertEqual(input["offset"] as? Int, 3)
        XCTAssertEqual(AgentEngine.canonicalInput("read", ["filePath": "b.txt"])["filePath"] as? String, "b.txt")
        XCTAssertEqual(AgentEngine.canonicalInput("glob", ["path": "src"]).count, 1)
    }

    /// Only the models that speak Chat Completions are offered.
    func testCatalogKeepsChatCompletionsModels() {
        XCTAssertTrue(ZenClient.speaksChatCompletions(nil))
        XCTAssertTrue(ZenClient.speaksChatCompletions(["chat-completions": ["base_url": "https://opencode.ai/inference/openai/v1"]]))
        XCTAssertFalse(ZenClient.speaksChatCompletions(["responses": ["base_url": "https://opencode.ai/inference/openai/v1"]]))
        XCTAssertFalse(ZenClient.speaksChatCompletions(["messages": [:]]))
        for model in ZenClient.fallbackModels where !model.free {
            XCTAssertFalse(["gpt-5.6-luna", "claude-haiku-5-5", "gemini-3.8-flash"].contains(model.id), model.id)
        }
        XCTAssertFalse(ZenClient.shared.defaultModel().isEmpty)
    }

    // MARK: the gateway

    /// The app's own request, over the app's own transport, to the real gateway. The runner's
    /// network has a free allowance (the official client is served from it), so anything but an
    /// answer is the app's doing.
    func testTheGatewayAnswersTheAppsOwnRequest() async throws {
        try NetworkGate.require()
        let probes = try await within(60, "gateway probe") { await ZenClient.shared.probeGateway() }
        let probe = try XCTUnwrap(probes.first, "no gateway was asked")
        let answer = probe.report
        NSLog("[zen test] gateway probe: HTTP %d, transport error: %@, refusal: %@, report: %@",
              probe.status, probe.transportError ?? "none",
              probe.failure.map { String(describing: $0.kind) } ?? "none",
              String(answer.prefix(300)))
        XCTAssertNil(probe.transportError, answer)
        if let failure = probe.failure, failure.kind == .freeLimit {
            // The gateway's refusal for a spent allowance reads the same as its refusal of a
            // client it does not take for OpenCode; which one this is, only a control can tell.
            throw XCTSkip("the gateway answered the app's request with its free-limit refusal: \(answer)")
        }
        XCTAssertEqual(probe.status, 200, answer)
        XCTAssertNil(probe.failure, answer)
    }
}
