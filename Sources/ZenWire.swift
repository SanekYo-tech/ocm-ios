import Foundation
import CryptoKit

/// JSON that keeps the order of its keys and is written the way JavaScript's
/// `JSON.stringify` writes it: the text the official OpenCode client sends.
indirect enum WireJSON {
    case string(String)
    case number(Int)
    case bool(Bool)
    case null
    case array([WireJSON])
    case object([(String, WireJSON)])

    /// Compact text, equal to `JSON.stringify` of the same value.
    var text: String {
        var out = ""
        write(into: &out)
        return out
    }

    var data: Data { Data(text.utf8) }

    /// `{"type": "<type>"}`, a JSON Schema for one kind of value.
    static func schema(_ type: String) -> WireJSON {
        .object([("type", .string(type))])
    }

    /// `{"type": "array", "items": <items>}`.
    static func listOf(_ items: WireJSON) -> WireJSON {
        .object([("type", .string("array")), ("items", items)])
    }

    /// The value of a key of an object; nil for anything else.
    subscript(key: String) -> WireJSON? {
        guard case .object(let fields) = self else { return nil }
        return fields.first { $0.0 == key }?.1
    }

    var arrayValue: [WireJSON]? {
        guard case .array(let items) = self else { return nil }
        return items
    }

    var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    private func write(into out: inout String) {
        switch self {
        case .string(let value): Self.quote(value, into: &out)
        case .number(let value): out += String(value)
        case .bool(let value): out += value ? "true" : "false"
        case .null: out += "null"
        case .array(let items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                item.write(into: &out)
            }
            out += "]"
        case .object(let fields):
            out += "{"
            for (index, field) in fields.enumerated() {
                if index > 0 { out += "," }
                Self.quote(field.0, into: &out)
                out += ":"
                field.1.write(into: &out)
            }
            out += "}"
        }
    }

    /// ECMAScript's QuoteJSONString: the short escapes, `/` left as it is, the other control
    /// characters as `\u00xx`; every other character goes out as UTF-8.
    private static func quote(_ value: String, into out: inout String) {
        out += "\""
        for scalar in value.unicodeScalars {
            if scalar == "\"" {
                out += "\\\""
            } else if scalar == "\\" {
                out += "\\\\"
            } else if scalar.value == 0x08 {
                out += "\\b"
            } else if scalar.value == 0x09 {
                out += "\\t"
            } else if scalar.value == 0x0A {
                out += "\\n"
            } else if scalar.value == 0x0C {
                out += "\\f"
            } else if scalar.value == 0x0D {
                out += "\\r"
            } else if scalar.value < 0x20 {
                out += "\\u00" + String(format: "%02x", scalar.value)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }

    // MARK: reading

    /// Reads JSON text, keeping the order of every object's keys. Numbers must be integers
    /// and text must be well formed; anything else reads as nil.
    static func parse(_ data: Data) -> WireJSON? {
        var bytes = [UInt8](data)
        var index = 0
        guard let value = parseValue(&bytes, &index) else { return nil }
        skipSpace(&bytes, &index)
        return index == bytes.count ? value : nil
    }

    private static func skipSpace(_ bytes: inout [UInt8], _ index: inout Int) {
        while index < bytes.count {
            let byte = bytes[index]
            if byte != 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D { return }
            index += 1
        }
    }

    private static func parseValue(_ bytes: inout [UInt8], _ index: inout Int) -> WireJSON? {
        skipSpace(&bytes, &index)
        guard index < bytes.count else { return nil }
        switch bytes[index] {
        case 0x7B: return parseObject(&bytes, &index)
        case 0x5B: return parseArray(&bytes, &index)
        case 0x22: return parseString(&bytes, &index).map(WireJSON.string)
        case 0x74: return parseLiteral(&bytes, &index, "true", .bool(true))
        case 0x66: return parseLiteral(&bytes, &index, "false", .bool(false))
        case 0x6E: return parseLiteral(&bytes, &index, "null", .null)
        case 0x2D, 0x30...0x39: return parseNumber(&bytes, &index)
        default: return nil
        }
    }

    private static func parseObject(_ bytes: inout [UInt8], _ index: inout Int) -> WireJSON? {
        index += 1
        var fields: [(String, WireJSON)] = []
        skipSpace(&bytes, &index)
        if index < bytes.count, bytes[index] == 0x7D {
            index += 1
            return .object(fields)
        }
        while index < bytes.count {
            skipSpace(&bytes, &index)
            guard index < bytes.count, bytes[index] == 0x22,
                  let key = parseString(&bytes, &index) else { return nil }
            skipSpace(&bytes, &index)
            guard index < bytes.count, bytes[index] == 0x3A else { return nil }
            index += 1
            guard let value = parseValue(&bytes, &index) else { return nil }
            fields.append((key, value))
            skipSpace(&bytes, &index)
            guard index < bytes.count else { return nil }
            if bytes[index] == 0x2C {
                index += 1
                continue
            }
            if bytes[index] == 0x7D {
                index += 1
                return .object(fields)
            }
            return nil
        }
        return nil
    }

    private static func parseArray(_ bytes: inout [UInt8], _ index: inout Int) -> WireJSON? {
        index += 1
        var items: [WireJSON] = []
        skipSpace(&bytes, &index)
        if index < bytes.count, bytes[index] == 0x5D {
            index += 1
            return .array(items)
        }
        while index < bytes.count {
            guard let value = parseValue(&bytes, &index) else { return nil }
            items.append(value)
            skipSpace(&bytes, &index)
            guard index < bytes.count else { return nil }
            if bytes[index] == 0x2C {
                index += 1
                continue
            }
            if bytes[index] == 0x5D {
                index += 1
                return .array(items)
            }
            return nil
        }
        return nil
    }

    private static func parseString(_ bytes: inout [UInt8], _ index: inout Int) -> String? {
        guard index < bytes.count, bytes[index] == 0x22 else { return nil }
        index += 1
        var out: [UInt8] = []
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == 0x22 { return String(decoding: out, as: UTF8.self) }
            if byte != 0x5C {
                out.append(byte)
                continue
            }
            guard index < bytes.count else { return nil }
            let escape = bytes[index]
            index += 1
            switch escape {
            case 0x22: out.append(0x22)
            case 0x5C: out.append(0x5C)
            case 0x2F: out.append(0x2F)
            case 0x62: out.append(0x08)
            case 0x66: out.append(0x0C)
            case 0x6E: out.append(0x0A)
            case 0x72: out.append(0x0D)
            case 0x74: out.append(0x09)
            case 0x75:
                guard let first = hex4(&bytes, &index) else { return nil }
                var scalar = UInt32(first)
                if (0xD800...0xDBFF).contains(first) {
                    // A high surrogate: only a low surrogate right after it makes a character.
                    var second: Int?
                    if index + 1 < bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 {
                        index += 2
                        second = hex4(&bytes, &index)
                        if second == nil { return nil }
                    }
                    if let low = second, (0xDC00...0xDFFF).contains(low) {
                        scalar = 0x10000 + ((UInt32(first) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                    } else {
                        scalar = 0xFFFD
                    }
                } else if (0xDC00...0xDFFF).contains(first) {
                    scalar = 0xFFFD
                }
                let character = UnicodeScalar(scalar).map { Character($0) } ?? "\u{FFFD}"
                out.append(contentsOf: Array(String(character).utf8))
            default: return nil
            }
        }
        return nil
    }

    private static func hex4(_ bytes: inout [UInt8], _ index: inout Int) -> Int? {
        guard index + 4 <= bytes.count else { return nil }
        var value = 0
        for _ in 0..<4 {
            let byte = bytes[index]
            let digit: Int
            switch byte {
            case 0x30...0x39: digit = Int(byte - 0x30)
            case 0x41...0x46: digit = Int(byte - 0x41 + 10)
            case 0x61...0x66: digit = Int(byte - 0x61 + 10)
            default: return nil
            }
            value = value * 16 + digit
            index += 1
        }
        return value
    }

    private static func parseNumber(_ bytes: inout [UInt8], _ index: inout Int) -> WireJSON? {
        let start = index
        while index < bytes.count {
            let byte = bytes[index]
            let isNumber = (0x30...0x39).contains(byte) || byte == 0x2D || byte == 0x2B || byte == 0x2E || byte == 0x45 || byte == 0x65
            if !isNumber { break }
            index += 1
        }
        guard index > start, let value = Int(String(decoding: bytes[start..<index], as: UTF8.self)) else { return nil }
        return .number(value)
    }

    private static func parseLiteral(_ bytes: inout [UInt8], _ index: inout Int,
                                     _ text: String, _ value: WireJSON) -> WireJSON? {
        let expected = Array(text.utf8)
        guard index + expected.count <= bytes.count,
              Array(bytes[index..<index + expected.count]) == expected else { return nil }
        index += expected.count
        return value
    }
}

/// The request the official OpenCode client sends to its Console gateway (CLI 2.6.7, read off
/// the wire on 2026-12-26): the same fields, in the same order, with the same values.
enum ZenWire {
    static let host = "opencode.ai"
    /// The release the fields below were read from; `App.useragent` of a release build is
    /// `opencode/<channel>/<version>/<name>`.
    static let version = "2.6.7"
    static let userAgent = "opencode/latest/\(version)/cli"
    /// `OPENCODE_ARTIFACT` of the compiled CLI, sent as `x-opencode-client`.
    static let client = "cli"
    static let chatCompletions = "/inference/openai/v1/chat/completions"
    static let goChatCompletions = "/inference/go/openai/v1/chat/completions"

    /// W3C trace context, as the official client's HTTP client sends it with every request.
    struct Trace {
        let traceID: String
        let spanID: String
        let parentSpanID: String

        static func make() -> Trace {
            Trace(traceID: hex(16), spanID: hex(8), parentSpanID: hex(8))
        }

        var b3: String { "\(traceID)-\(spanID)-1-\(parentSpanID)" }
        var traceparent: String { "00-\(traceID)-\(spanID)-01" }

        private static func hex(_ count: Int) -> String {
            (0..<count).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        }
    }

    /// `session/model-request.ts`: the fields a session request carries, in the order Bun's
    /// `fetch` sends them. `Connection`, `Accept`, `Host` and `Content-Length` are the transport's.
    static func headerFields(bearer: String, session: String, project: String,
                             trace: Trace) -> [(String, String)] {
        [
            ("Authorization", "Bearer \(bearer)"),
            ("Content-Type", "application/json"),
            ("User-Agent", userAgent),
            ("b3", trace.b3),
            ("traceparent", trace.traceparent),
            ("x-opencode-client", client),
            ("x-opencode-project", project),
            ("x-opencode-session", session),
            ("x-opencode-session-id", session),
            ("x-session-affinity", session),
            ("x-session-id", session)
        ]
    }

    /// `OpenAIChat.fromRequest` for the `opencode` provider: `max_completion_tokens`, usage in
    /// the stream, and no `tool_choice` or sampling field the caller did not ask for.
    static func chatCompletions(model: String, messages: [WireJSON], tools: [WireJSON],
                                maxOutputTokens: Int?) -> WireJSON {
        var fields: [(String, WireJSON)] = [
            ("model", .string(model)),
            ("messages", .array(messages))
        ]
        if !tools.isEmpty {
            fields.append(("tools", .array(tools)))
        }
        fields.append(("stream", .bool(true)))
        fields.append(("stream_options", .object([("include_usage", .bool(true))])))
        if let maxOutputTokens {
            fields.append(("max_completion_tokens", .number(maxOutputTokens)))
        }
        return .object(fields)
    }

    /// `lowerTool`: for this provider `strict` is written as `false`, not left out.
    static func lowerTool(name: String, description: String, parameters: WireJSON) -> WireJSON {
        .object([
            ("type", .string("function")),
            ("function", .object([
                ("name", .string(name)),
                ("description", .string(description)),
                ("parameters", parameters),
                ("strict", .bool(false))
            ]))
        ])
    }

    /// A tool read from a profile (`type` and `function` with `name`, `description`,
    /// `parameters`), in the layout the route sends; nil for anything else.
    static func lowerTool(_ profile: WireJSON) -> WireJSON? {
        guard profile["type"]?.stringValue == "function", let function = profile["function"],
              let name = function["name"]?.stringValue, let description = function["description"]?.stringValue,
              let parameters = function["parameters"] else { return nil }
        return lowerTool(name: name, description: description, parameters: parameters)
    }

    /// A chat message as the engine keeps it, in the route's layout: `role` and `content`
    /// first and the tool calls after; a tool result is `role`, `tool_call_id`, `content`.
    static func lowerMessage(_ message: [String: Any]) -> WireJSON {
        let role = message["role"] as? String ?? "user"
        let content = message["content"]
        let text: WireJSON = content is NSNull ? .null : .string(content as? String ?? "")
        if role == "tool" {
            return .object([
                ("role", .string("tool")),
                ("tool_call_id", .string(message["tool_call_id"] as? String ?? "")),
                ("content", text)
            ])
        }
        var fields: [(String, WireJSON)] = [("role", .string(role)), ("content", text)]
        if let calls = message["tool_calls"] as? [[String: Any]], !calls.isEmpty {
            fields.append(("tool_calls", .array(calls.map { call in
                var fields: [(String, WireJSON)] = [
                    ("id", .string(call["id"] as? String ?? "")),
                    ("type", .string("function"))
                ]
                if let function = call["function"] as? [String: Any] {
                    fields.append(("function", .object([
                        ("name", .string(function["name"] as? String ?? "")),
                        ("arguments", .string(function["arguments"] as? String ?? "{}"))
                    ])))
                }
                return .object(fields)
            })))
        }
        return .object(fields)
    }

    /// `outputLimit` of `session/model-request.ts`: the model's own limit, cut to 256k and
    /// to the room the prompt leaves in the context window, but never below 1 024.
    static func outputLimit(context: Int, output: Int, inputTokens: Int?) -> Int {
        let requested = min(output > 0 ? output : 32_000, 256_000)
        guard let inputTokens, context > 0 else { return requested }
        let room = Int(Double(context) * 0.99) - inputTokens
        return min(requested, max(1_024, room))
    }

    /// The prompt's size as the client estimates it before anyone measured it: about four
    /// characters per token.
    static func estimatedTokens(characters: Int) -> Int {
        max(1, Int((Double(characters) / 4 * 1.15).rounded(.up)))
    }
}

/// `Project.resolve` of the official client for the directory a session runs in: the id it
/// sends as `x-opencode-project`.
enum ZenProject {
    static let global = "global"

    private static let lock = NSLock()
    private static var cached: (path: String, id: String)?

    /// The id for the workspace, read once per path.
    static func current() -> String {
        let path = AgentPaths.workspace.path
        lock.lock()
        let known = cached
        lock.unlock()
        if let known, known.path == path { return known.id }
        let resolved = resolve(AgentPaths.workspace)
        lock.lock()
        cached = (path, resolved)
        lock.unlock()
        return resolved
    }

    /// `gitDiscover` then the directory: the `origin` remote, the id cached in the
    /// repository, the first root commit, and last the directory's own hash.
    static func resolve(_ directory: URL) -> String {
        let facts = OCMGitProjectFacts(directory.path)
        var origin: String?
        if let url = facts["origin"] {
            origin = remoteID(url)
        }
        if let origin { return origin }
        if let stored = facts["cached"], let cached = cachedID(stored) { return cached }
        if let root = facts["root"], !root.isEmpty { return root }
        return directoryID(directory)
    }

    /// `remoteID`: sha1 of `git-remote:<host>/<path>`; nil for a local path or what does not parse.
    static func remoteID(_ input: String) -> String? {
        guard let parsed = parseRemote(input) else { return nil }
        return sha1("git-remote:\(parsed)")
    }

    /// `parseRemote`: `<host>/<path>` without the `.git` suffix; the path in lower case on
    /// the hosts whose names do not depend on case.
    static func parseRemote(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.contains("://") {
            guard !value.lowercased().hasPrefix("file://"),
                  let url = URLComponents(string: value),
                  let scheme = url.scheme?.lowercased(), scheme != "file",
                  let host = url.host?.lowercased() else { return nil }
            return remoteParts(host: host, path: url.path)
        }
        // A Windows drive letter reads like the `host:path` form; it is a local path.
        if value.lowercased().hasPrefix("file:") || isWindowsDrivePath(value) { return nil }
        guard let regex = try? NSRegularExpression(pattern: #"^([^@/\\:]+@)?([^/\\:]+):(.+)$"#),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) else { return nil }
        // The user before `@` is not part of the id.
        return remoteParts(host: group(match, 2, in: value).lowercased(), path: group(match, 3, in: value))
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String {
        guard let range = Range(match.range(at: index), in: text) else { return "" }
        return String(text[range])
    }

    private static func isWindowsDrivePath(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard scalars.count >= 3 else { return false }
        let letter = scalars[0].value
        let isLetter = (65...90).contains(letter) || (97...122).contains(letter)
        return isLetter && scalars[1] == ":" && (scalars[2] == "\\" || scalars[2] == "/")
    }

    private static func remoteParts(host: String, path: String) -> String? {
        let caseInsensitive = ["github.com", "gitlab.com", "bitbucket.org", "dev.azure.com",
                               "ssh.dev.azure.com", "vs-ssh.visualstudio.com"].contains(host)
        var name = path
        while name.hasPrefix("/") { name.removeFirst() }
        if name.hasSuffix(".git/") {
            name = String(name.dropLast(5))
        } else if name.hasSuffix(".git") {
            name = String(name.dropLast(4))
        }
        while name.hasSuffix("/") { name.removeLast() }
        guard !host.isEmpty, !name.isEmpty else { return nil }
        return "\(host)/\(caseInsensitive ? name.lowercased() : name)"
    }

    /// `cachedID`: what the repository kept in `<common dir>/opencode`, when it is a clean line.
    static func cachedID(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let clean = value.unicodeScalars.allSatisfy { scalar in
            !(0x00...0x1F).contains(scalar.value) && scalar.value != 0x7F
        }
        return clean ? value : nil
    }

    /// `directoryID`: sha1 of `directory:<real path>`.
    static func directoryID(_ directory: URL) -> String {
        sha1("directory:\(directory.resolvingSymlinksInPath().path)")
    }

    private static func sha1(_ text: String) -> String {
        Insecure.SHA1.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
