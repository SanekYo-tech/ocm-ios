import Foundation

/// What the free models are asked with: the request the official OpenCode client sends, read
/// off the wire from release 2.6.7 — its system prompt and its tool schemas, in its order.
/// The free allowance is granted to OpenCode itself, so a free model gets OpenCode's own
/// request; only the facts of this device are filled in. Paid models get the app's own prompt.
struct FreeAgentProfile {
    static let shared = FreeAgentProfile()

    private let rawSystem: String
    /// The tools in the request's layout (`type`, `function` with `strict`), in the captured order.
    private let allTools: [WireJSON]

    private init() {
        guard let url = Bundle.main.url(forResource: "free-agent", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let profile = WireJSON.parse(data),
              let system = profile["system"]?.stringValue,
              let tools = profile["tools"]?.arrayValue else {
            rawSystem = ""
            allTools = []
            return
        }
        rawSystem = system
        // The file is read in order, so every key keeps its place as the client wrote it.
        let year = String(Calendar.current.component(.year, from: Date()))
        allTools = tools.compactMap { tool in
            let text = tool.text.replacingOccurrences(of: "<year>", with: year)
            return WireJSON.parse(Data(text.utf8)).flatMap { ZenWire.lowerTool($0) }
        }
    }

    var available: Bool { !rawSystem.isEmpty && !allTools.isEmpty }

    /// The official prompt with this device's facts: the workspace, the platform, the date,
    /// the model, and the rules of the workspace where the client puts them.
    func system(model: String) -> String {
        guard available else { return "" }
        let workspace = AgentPaths.workspace.path
        var text = rawSystem
        text = replaceLine(in: text, prefix: "Working directory: ", value: workspace)
        text = replaceLine(in: text, prefix: "Workspace root folder: ", value: workspace)
        text = replaceLine(in: text, prefix: "Is directory a git repo: ",
                           value: OCMGitProjectFacts(workspace).isEmpty ? "no" : "yes")
        text = replaceLine(in: text, prefix: "Platform: ", value: "ios")
        text = replaceLine(in: text, prefix: "Today's date: ", value: Self.dateText())
        text = replaceLine(in: text, prefix: "Prefer ",
                           value: "Prefer \(AgentPaths.configDir.path) over generic system temporary directories such as /tmp; it is pre-created and approved for external access.")
        if let rules = Self.workspaceRules() {
            // After `# Your Model`, where the client puts the instructions: the model's name
            // is spliced in first, the rules follow it, the rest after them.
            text = text.replacingOccurrences(of: "\nSkills provide specialized instructions", with: "\n" + rules + "\nSkills provide specialized instructions")
        }
        text = replaceLine(in: text, prefix: "- Name: ", value: ZenClient.shared.model(model)?.name ?? model)
        text = replaceLine(in: text, prefix: "- Model ID: ", value: model)
        return text
    }

    func tools(readOnly: Bool) -> [WireJSON] {
        guard available else { return [] }
        if !readOnly { return allTools }
        let allowed: Set<String> = ["read", "glob", "grep"]
        return allTools.filter { tool in
            guard let name = tool["function"]?["name"]?.stringValue else { return false }
            return allowed.contains(name)
        }
    }

    /// The workspace's own rules for the agent, `AGENTS.md` at its root, as the client reads them.
    private static func workspaceRules() -> String? {
        let file = AgentPaths.workspace.appendingPathComponent("AGENTS.md")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func replaceLine(in text: String, prefix: String, value: String) -> String {
        let lines = text.components(separatedBy: "\n")
        let mapped = lines.map { line -> String in
            let leading = String(line.prefix { $0 == " " || $0 == "\t" })
            let content = String(line.dropFirst(leading.count))
            return content.hasPrefix(prefix) ? leading + prefix + value : line
        }
        return mapped.joined(separator: "\n")
    }

    private static func dateText() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM dd yyyy"
        return formatter.string(from: Date())
    }
}
