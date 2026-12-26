import Foundation

/// What another app, a shortcut or the system hands over through `onOpenURL`: a link
/// in the app's own scheme, or a file to open.
enum AppLink: Equatable {
    case run(String)        // a new session, and the text is sent at once
    case draft(String)      // a new session, the text waits in the composer
    case session(String)    // an existing session is opened
    case newSession

    /// `opencodemobile` is the documented scheme, `ocm` its short alias.
    static let schemes: Set<String> = ["opencodemobile", "ocm"]
    static let maxText = 32_000          // characters; longer text is cut

    /// What `url` asks for; nil when it is not the app's or says nothing.
    ///
    /// `ocm://run?text=…`, `ocm://prompt?text=…` (a draft), `ocm://new`, `ocm://session?id=…`.
    /// Host and parameter names are matched case-insensitively; the text comes from the
    /// `text` parameter (also accepted in the fragment's query, `…#text=…`, because some
    /// apps put the query there). Text without a host is a draft: `ocm://?text=…`.
    /// A `run` without a text is only a new session; a `prompt`, or a host-less link,
    /// without a text says nothing.
    static func parse(_ url: URL) -> AppLink? {
        guard let scheme = url.scheme?.lowercased(), schemes.contains(scheme),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let value = Self.text(in: components).trimmingCharacters(in: .whitespacesAndNewlines)
        let content = value.isEmpty ? nil : String(value.prefix(maxText))
        switch components.host?.lowercased() ?? "" {
        case "run":
            if let content { return .run(content) }
            return .newSession
        case "prompt", "":
            if let content { return .draft(content) }
            return nil
        case "new":
            return .newSession
        case "session":
            guard let raw = Self.parameter("id", in: components.percentEncodedQuery) else { return nil }
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return nil }
            return .session(id)
        default:
            return nil
        }
    }

    /// Files arrive through `onOpenURL` too.
    static func isFile(_ url: URL) -> Bool {
        url.isFileURL
    }

    /// Copies or takes note of a file the system handed over, and returns the prompt to show
    /// for it, or nil when nothing could be done with it.
    ///
    /// The system puts a file it opens into `Documents/Inbox/`, which is inside the workspace,
    /// or hands over a location in another app's container that is only readable inside a
    /// security scope: the first stays where it is, the second is copied into `Inbox/`.
    static func importedFilePrompt(_ url: URL) -> String? {
        guard url.isFileURL else { return nil }
        if let path = Self.workspaceRelativePath(url) {
            guard Self.isRegularFile(url) else { return nil }
            return "Файл: \(path)\n\n"
        }
        guard let copy = Self.copyToInbox(url) else { return nil }
        return "Файл: \(AgentPaths.relative(copy))\n\n"
    }

    // MARK: - files

    /// The path of `url` inside the workspace, or nil when it lies outside:
    /// `AgentPaths.relative` answers with the absolute path for anything outside.
    private static func workspaceRelativePath(_ url: URL) -> String? {
        let path = AgentPaths.relative(url)
        return path.hasPrefix("/") ? nil : path
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
        return !isDirectory.boolValue
    }

    /// Copies a file from outside the workspace into `Inbox/`, under a name that is free.
    private static func copyToInbox(_ url: URL) -> URL? {
        let fm = FileManager.default
        let inbox = AgentPaths.workspace.appendingPathComponent("Inbox", isDirectory: true)
        // A location in another app's container is only readable inside its scope.
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard isRegularFile(url) else { return nil }
        try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let destination = freeName(in: inbox, for: url.lastPathComponent)
        do {
            try fm.copyItem(at: url, to: destination)
        } catch {
            return nil
        }
        return destination
    }

    /// `<folder>/<name>`, with a timestamp in front of the name when that file exists.
    private static func freeName(in folder: URL, for name: String) -> URL {
        let fm = FileManager.default
        let plain = folder.appendingPathComponent(name)
        guard fm.fileExists(atPath: plain.path) else { return plain }
        let stamp = stampFormatter.string(from: Date())
        var candidate = folder.appendingPathComponent("\(stamp)-\(name)")
        var attempt = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(stamp)-\(attempt)-\(name)")
            attempt += 1
        }
        return candidate
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    // MARK: - links

    /// The `text` parameter of the query, else of the fragment's query; "" without one.
    private static func text(in components: URLComponents) -> String {
        if let value = parameter("text", in: components.percentEncodedQuery), !value.isEmpty {
            return value
        }
        return parameter("text", in: components.percentEncodedFragment) ?? ""
    }

    /// The first parameter named `name` (case-insensitively) of a percent-encoded query.
    private static func parameter(_ name: String, in query: String?) -> String? {
        guard let query else { return nil }
        guard let items = URLComponents(string: "ocm://query?\(query)")?.queryItems else { return nil }
        return items.first { $0.name.lowercased() == name }?.value
    }
}
