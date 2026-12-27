import ShellCore
import SwiftUI
import UIKit

// MARK: - Screen

/// One scrollback entry.
struct TerminalLine: Identifiable, Hashable {
    enum Kind { case output, input, notice }
    let id: Int
    let text: String
    let kind: Kind
}

/// The terminal's scrollback and the line still being written. Output arrives from any thread and is
/// shown a few times per second; the scrollback keeps only the last `maxLines` lines.
final class TerminalScreenModel: ObservableObject, @unchecked Sendable {
    static let maxLines = 2000

    @Published private(set) var lines: [TerminalLine] = []
    @Published private(set) var liveText = ""

    private let lock = NSLock()
    private var nextID = 0
    private var pending = ""
    private var flushScheduled = false
    private var accepting = false

    /// Starts collecting the output of a job.
    func open() {
        lock.lock()
        accepting = true
        pending = ""
        lock.unlock()
    }

    /// Shows everything that has arrived, keeps the last line even without a newline, and stops
    /// collecting. The streamed text is the only copy printed: the job's final text is not shown again.
    func close() {
        lock.lock()
        accepting = false
        let text = pending
        pending = ""
        flushScheduled = false
        lock.unlock()
        let whole = liveText + text
        var parts = whole.components(separatedBy: "\n")
        if whole.isEmpty || whole.hasSuffix("\n") { parts.removeLast() }
        append(parts, kind: .output)
        liveText = ""
    }

    /// Called from any thread while a job runs.
    func feed(_ chunk: String) {
        lock.lock()
        guard accepting else {
            lock.unlock()
            return
        }
        pending += chunk
        let schedule = !flushScheduled
        flushScheduled = true
        lock.unlock()
        if schedule {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.flush() }
        }
    }

    /// Main thread only.
    private func flush() {
        lock.lock()
        let text = pending
        pending = ""
        flushScheduled = false
        let open = accepting
        lock.unlock()
        guard open, !text.isEmpty else { return }
        let parts = (liveText + text).components(separatedBy: "\n")
        liveText = parts.last ?? ""
        append(Array(parts.dropLast()), kind: .output)
    }

    func append(_ texts: [String], kind: TerminalLine.Kind) {
        guard !texts.isEmpty else { return }
        var updated = lines
        for text in texts {
            updated.append(TerminalLine(id: nextID, text: text, kind: kind))
            nextID += 1
        }
        if updated.count > TerminalScreenModel.maxLines {
            updated.removeFirst(updated.count - TerminalScreenModel.maxLines)
        }
        lines = updated
    }

    /// Prints finished text, one line per entry.
    func print(_ text: String) {
        guard !text.isEmpty else { return }
        var parts = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") { parts.removeLast() }
        append(parts, kind: .output)
    }

    func clear() {
        lines = []
        liveText = ""
    }
}

/// Commands typed in the terminal, oldest first, kept across launches.
enum TerminalHistory {
    private static let key = "terminal.history"
    static let limit = 200

    static func load() -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func save(_ history: [String]) {
        let kept = history.count > limit ? Array(history.suffix(limit)) : history
        UserDefaults.standard.set(kept, forKey: key)
    }
}

// MARK: - View

struct NativeTerminalView: View {
    @StateObject private var screen = TerminalScreenModel()
    @ObservedObject private var activity = ShellRunner.shared.activity
    /// The agent's parked permission, shown as one row above the command line.
    @ObservedObject private var permissions = AgentEngine.shared.permissionActivity
    @State private var command = ""
    @State private var cwd = AgentPaths.workspace.path
    /// Set while the terminal's own job runs or waits for its turn. Stop only ever touches that job.
    @State private var ownJobID: UUID?
    @State private var jobTask: Task<Void, Never>?
    @State private var history: [String] = TerminalHistory.load()
    /// Steps back from the newest history entry while browsing it.
    @State private var historyIndex: Int?
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var ownJobRunning: Bool { ownJobID != nil }

    /// The agent's job is in front of ours: ours waits.
    private var waitingBehindAgent: Bool {
        activity.runningJobID != nil && activity.runningJobID != ownJobID
    }

    var body: some View {
        NavigationStack {
            ZStack {
                OCTheme.bg.ignoresSafeArea()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(screen.lines) { line in
                                Text(line.text.isEmpty ? " " : line.text)
                                    .font(.system(.footnote, design: .monospaced))
                                    .foregroundStyle(color(for: line))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Text(screen.liveText.isEmpty ? " " : screen.liveText)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(OCTheme.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(height: 1).id("termBottom")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: screen.lines.count) { scrollToBottom(proxy) }
                    .onChange(of: screen.liveText) { scrollToBottom(proxy) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { inputArea }
            .navigationTitle("Терминал")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            screen.clear()
                        } label: {
                            Label("Очистить", systemImage: "trash")
                        }
                        Button {
                            history = []
                            TerminalHistory.save(history)
                        } label: {
                            Label("Очистить историю", systemImage: "clock.arrow.circlepath")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .tint(OCTheme.text)
                    .accessibilityLabel("Меню")
                }
            }
            .onAppear {
                if screen.lines.isEmpty {
                    screen.append(welcomeLines, kind: .notice)
                }
            }
        }
        .tint(OCTheme.accent)
    }

    // MARK: input

    private var inputArea: some View {
        VStack(spacing: 0) {
            statusRow
            accessoryBar
            HStack(spacing: 7) {
                (Text("OpenCode:") + Text(promptPath).foregroundStyle(OCTheme.green) + Text("$"))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(OCTheme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 150, alignment: .leading)
                TextField("команда", text: $command)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(OCTheme.text)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.go)
                    .onSubmit(submit)
                    .onKeyPress(.upArrow) {
                        moveHistory(1)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        moveHistory(-1)
                        return .handled
                    }
                    .onKeyPress(.tab) {
                        completePath()
                        return .handled
                    }
                Button {
                    if ownJobRunning {
                        stop()
                    } else {
                        submit()
                    }
                } label: {
                    Image(systemName: ownJobRunning ? "stop.fill" : "return")
                        .font(.body.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(width: 32, height: 32)
                        .background(OCTheme.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ownJobRunning ? "Остановить" : "Выполнить")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .background(OCTheme.bg2)
        .overlay(alignment: .top) { OCTheme.line.frame(height: 0.5) }
        .padding(.bottom, 2)
    }

    /// Never silence: the terminal says when it is busy, when it is waiting for the agent, and when
    /// the agent waits for the user.
    @ViewBuilder
    private var statusRow: some View {
        if ownJobRunning {
            status(waitingBehindAgent ? "агент использует shell…" : "команда выполняется…")
        } else if activity.isBusy {
            status("агент использует shell…")
        }
        // The buttons are in the chat; here it is only said that the agent is parked.
        if let waiting = permissions.waiting.first {
            waitingRow(waiting)
        }
    }

    private func waitingRow(_ command: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "hand.raised")
                .font(.caption.weight(.semibold))
                .foregroundStyle(OCTheme.yellow)
                .accessibilityHidden(true)
            (Text("агент ждёт подтверждения: ")
                + Text(command).font(.system(.caption, design: .monospaced)))
                .foregroundStyle(OCTheme.muted)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Агент ждёт подтверждения: \(command)")
    }

    private func status(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.mini).tint(OCTheme.accent)
            Text(text)
        }
        .font(.caption)
        .foregroundStyle(OCTheme.muted)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
    }

    /// The keys a phone keyboard lacks: history, path completion and the characters of a path.
    private var accessoryBar: some View {
        HStack(spacing: 6) {
            keyButton("↑", label: "История: предыдущая команда") { moveHistory(1) }
            keyButton("↓", label: "История: следующая команда") { moveHistory(-1) }
            Rectangle().fill(OCTheme.line).frame(width: 1, height: 18)
            keyButton("Tab", label: "Дополнить путь") { completePath() }
            keyButton("~", label: "Вставить тильду") { insert("~") }
            keyButton("$", label: "Вставить знак доллара") { insert("$") }
            keyButton("\\", label: "Вставить обратный слэш") { insert("\\") }
            keyButton("/", label: "Вставить слэш") { insert("/") }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }

    private func keyButton(_ title: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.footnote, design: .monospaced).weight(.medium))
                .foregroundStyle(OCTheme.text)
                .frame(minWidth: 34, minHeight: 30)
                .background(OCTheme.bg3, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(OCTheme.line, lineWidth: 0.7)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: prompt

    /// The workspace is shown as the folder the user sees in Files, never as its container path.
    private var promptPath: String {
        let relative = AgentPaths.relative(URL(fileURLWithPath: cwd))
        return relative.isEmpty ? "/" : "/" + relative
    }

    private var prompt: String {
        "OpenCode:" + promptPath + "$"
    }

    private func color(for line: TerminalLine) -> Color {
        switch line.kind {
        case .input: return OCTheme.green
        case .notice: return OCTheme.muted
        case .output: return OCTheme.text
        }
    }

    private var welcomeLines: [String] {
        ["OpenCode shell · ios_system",
         "Папка: На iPhone → OpenCode",
         "help — список команд",
         "Tab — дополнение пути, ↑ ↓ — история"]
    }

    private var helpLines: [String] {
        ["Встроенные команды: cd pwd echo ls export unset set true false exit",
         "Unix (ios_system): " + OCMShellAvailableCommands().joined(separator: " "),
         "git: init status add reset commit log diff branch checkout rev-parse remote config clone",
         "python3: python3 script.py, python3 -c \"код\"; pip install <пакет> — чистые Python-пакеты; ssl и sqlite3 есть",
         "Нет node, npm и компиляторов; пакеты Python с нативными расширениями не устанавливаются.",
         "Tab — дополнение пути, ↑ ↓ — история."]
    }

    // MARK: commands

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        proxy.scrollTo("termBottom", anchor: .bottom)
    }

    private func submit() {
        // While a job is active the line stays as typed; it is not thrown away.
        guard !ownJobRunning else { return }
        let raw = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        command = ""
        historyIndex = nil
        draft = ""
        screen.append(["", "\(prompt) \(raw)"], kind: .input)
        if handleScreenCommand(raw) { return }
        if history.last != raw {
            history.append(raw)
            TerminalHistory.save(history)
        }
        let workdir = cwd
        ownJobID = UUID()
        screen.open()
        // Bound before the task: the model is thread-safe, the view is main-actor isolated.
        let outputTarget = screen
        jobTask = Task { @MainActor in
            let result: ShellResult = await ShellRunner.shared.run(raw, cwd: workdir, timeout: 120) { chunk in
                outputTarget.feed(chunk)
            }
            screen.close()
            // `cd` inside the terminal moves the terminal only.
            cwd = result.cwd
            show(result)
            ownJobID = nil
            jobTask = nil
        }
    }

    /// The output itself was streamed while the job ran; only the notices the shell adds after the
    /// last command and the exit status are printed here.
    private func show(_ result: ShellResult) {
        var text = ""
        if result.abandoned {
            text += OutputPolicy.abandonedNotice() + "\n"
        } else if result.killed {
            text += OutputPolicy.killedNotice() + "\n"
        } else if result.timedOut {
            text += OutputPolicy.timeoutNotice() + "\n"
        }
        if result.code != 0, !result.killed, !result.timedOut { text += "[код \(result.code)]\n" }
        screen.print(text)
        screen.append([prompt], kind: .input)
    }

    /// Cancels the terminal's own task; the job queue drops it or stops it, and nothing else.
    private func stop() {
        jobTask?.cancel()
    }

    /// `clear`, `help` and `exit` never reach the shell.
    private func handleScreenCommand(_ raw: String) -> Bool {
        switch raw {
        case "clear", "cls":
            screen.clear()
            return true
        case "help":
            screen.append(helpLines, kind: .notice)
            screen.append([prompt], kind: .input)
            return true
        case "exit":
            cwd = AgentPaths.workspace.path
            screen.clear()
            screen.append(["exit", "Сеанс завершён, папка сброшена в OpenCode. Введите команду, чтобы начать снова."],
                          kind: .notice)
            return true
        default:
            return false
        }
    }

    // MARK: history

    /// `step` is +1 towards older commands and -1 back towards the line being typed.
    private func moveHistory(_ step: Int) {
        focused = true
        guard !history.isEmpty else { return }
        if historyIndex == nil { draft = command }
        let position = (historyIndex ?? -1) + step
        if position < 0 {
            historyIndex = nil
            command = draft
        } else {
            let index = min(position, history.count - 1)
            historyIndex = index
            command = history[history.count - 1 - index]
        }
    }

    private func insert(_ text: String) {
        command += text
        focused = true
    }

    // MARK: path completion

    /// Completes the last word against the current directory; several matches are listed.
    private func completePath() {
        focused = true
        guard !ownJobRunning, !command.isEmpty else { return }
        let text = command
        let wordStart = text.lastIndex(where: { $0 == " " || $0 == "\t" }).map { text.index(after: $0) }
            ?? text.startIndex
        let word = String(text[wordStart...])
        let slash = word.lastIndex(of: "/")
        let directoryPart = slash.map { String(word[...$0]) } ?? ""
        let prefix = slash.map { String(word[$0...].dropFirst()) } ?? word
        guard let base = Self.expandedDirectory(directoryPart, relativeTo: cwd),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: base) else { return }
        let showHidden = prefix.hasPrefix(".")
        let matches = entries.filter { $0.hasPrefix(prefix) && (showHidden || !$0.hasPrefix(".")) }.sorted()
        guard !matches.isEmpty else { return }
        let replacement: String
        if matches.count == 1 {
            let isDirectory = Self.isDirectory(base, matches[0])
            replacement = directoryPart + matches[0] + (isDirectory ? "/" : " ")
        } else {
            replacement = directoryPart + Self.commonPrefix(matches)
            let listing = matches.map { Self.isDirectory(base, $0) ? $0 + "/" : $0 }.sorted()
            screen.append(["", listing.joined(separator: "  ")], kind: .output)
        }
        command = String(text[..<wordStart]) + replacement
    }

    /// Where a completion looks: `~` is the workspace, an absolute path outside it is re-rooted there
    /// by `AgentPaths.resolve`, a relative one is below `cwd`.
    private static func expandedDirectory(_ part: String, relativeTo cwd: String) -> String? {
        let candidate: String
        if part.hasPrefix("~") {
            candidate = (AgentPaths.workspace.path as NSString).appendingPathComponent(String(part.dropFirst()))
        } else if part.hasPrefix("/") {
            candidate = AgentPaths.resolve(part)?.path ?? ""
        } else {
            candidate = (cwd as NSString).appendingPathComponent(part)
        }
        guard let checked = AgentPaths.resolve(candidate) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: checked.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return checked.path
    }

    private static func isDirectory(_ directory: String, _ name: String) -> Bool {
        var isDirectory: ObjCBool = false
        let path = (directory as NSString).appendingPathComponent(name)
        FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return isDirectory.boolValue
    }

    private static func commonPrefix(_ names: [String]) -> String {
        guard var prefix = names.first else { return "" }
        for name in names.dropFirst() {
            while !name.hasPrefix(prefix), !prefix.isEmpty {
                prefix.removeLast()
            }
        }
        return prefix
    }
}
