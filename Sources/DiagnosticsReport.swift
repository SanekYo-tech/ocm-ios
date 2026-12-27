import AVFoundation
import Darwin
import Foundation
import SwiftUI

// MARK: - Results

/// One line of the self-test.
struct CheckResult: Identifiable, Equatable {
    let id: String
    let title: String
    var ok: Bool
    var detail: String
    var milliseconds: Int
}

/// Device and build facts, for the header of the report and of the screen.
struct DeviceFacts: Equatable {
    let version: String
    let build: String
    let system: String
    let model: String
    let uptime: TimeInterval

    static func read() -> DeviceFacts {
        let info = Bundle.main.infoDictionary ?? [:]
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return DeviceFacts(
            version: info["CFBundleShortVersionString"] as? String ?? "?",
            build: info["CFBundleVersion"] as? String ?? "?",
            system: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            model: hardwareModel(),
            uptime: ProcessInfo.processInfo.systemUptime
        )
    }

    var summary: String {
        "v\(version) (\(build)) · iOS \(system) · \(model) · работает \(Int(uptime)) с"
    }

    /// `hw.machine`, e.g. `iPhone16,1`: the real model, not the `UIDevice` class name.
    private static func hardwareModel() -> String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        guard size > 0 else { return "?" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }
}

// MARK: - Model

/// The one-tap self-test. Checks run one after another on purpose: the shell and the
/// interpreter run one job at a time, and a sequence is what a tester can read back.
///
/// Every check has a time budget and the whole run has one too; when the view goes away the
/// calling task is cancelled and the checks stop at the next await. The report at the end has one
/// line per check, the last 60 log lines and the latest crash, if any.
@MainActor
final class DiagnosticsModel: ObservableObject {
    @Published var results: [CheckResult] = []
    @Published var running = false
    @Published var report = ""
    @Published private(set) var facts = DeviceFacts.read()

    /// The whole run gives up after this many seconds; a single check gets less.
    private static let totalBudget: TimeInterval = 58
    private static let reportDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZ"
        return formatter
    }()

    private enum Outcome {
        case done(Bool, String)
        case failed(String)
        case timedOut
        case cancelled
    }

    private typealias Body = @Sendable () async throws -> (ok: Bool, detail: String)

    func runAll() async {
        guard !running else { return }
        running = true
        results = []
        report = ""
        facts = DeviceFacts.read()
        let began = Date()
        let deadline = began.addingTimeInterval(Self.totalBudget)
        // The shell is rooted in the workspace, so temporary files live here and nowhere else.
        let sandbox = AgentPaths.configDir.appendingPathComponent("diag-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: sandbox)
            running = false
        }
        AppLog.diag.info("полная проверка запущена")

        await measure("device", "Устройство и сборка", deadline: deadline, budget: 5) { try await Self.device() }
        await measure("bundle", "Целостность бандла", deadline: deadline, budget: 5) { try await Self.bundle() }
        await measure("python-ready", "Python: инициализация интерпретатора", deadline: deadline, budget: 22) {
            try await Self.pythonReady()
        }
        await measure("shell-echo", "Shell: echo ok", deadline: deadline, budget: 6) { try await Self.shellEcho() }
        await measure("shell-pipe", "Shell: конвейер ls | wc -l", deadline: deadline, budget: 15) { try await Self.shellPipe() }
        await measure("shell-cancel", "Shell: остановка tail -f (код 130)", deadline: deadline, budget: 8) {
            try await Self.shellCancel(sandbox: sandbox)
        }
        await measure("shell-timeout", "Shell: таймаут tail -f 1 с (код 124)", deadline: deadline, budget: 8) {
            try await Self.shellTimeout(sandbox: sandbox)
        }
        await measure("shell-binary", "Shell: бинарный вывод cat", deadline: deadline, budget: 10) {
            try await Self.shellBinary(sandbox: sandbox)
        }
        await measure("python-42", "Python: print(6*7) = 42", deadline: deadline, budget: 20) { try await Self.python42() }
        await measure("python-exit", "Python: sys.exit(3) → код 3", deadline: deadline, budget: 12) { try await Self.pythonExit() }
        await measure("python-cancel", "Python: остановка while True (код 130)", deadline: deadline, budget: 12) {
            try await Self.pythonCancel()
        }
        await measure("python-imports", "Python: модули ssl, sqlite3, zlib, hashlib, ctypes, decimal, lzma, bz2",
                       deadline: deadline, budget: 25) { try await Self.pythonImports() }
        await measure("git-roundtrip", "Git: init → add → commit → log", deadline: deadline, budget: 25) {
            try await Self.gitRoundTrip(sandbox: sandbox)
        }
        await measure("transport", "Сеть: запрос к OpenCode Zen", deadline: deadline, budget: 35) { try await Self.transport() }
        await measure("keychain", "Связка ключей: запись / чтение / удаление", deadline: deadline, budget: 5) {
            try await Self.keychain()
        }
        await measure("audio", "Аудио-сессия (фоновый keep-alive)", deadline: deadline, budget: 5) { try await Self.audio() }
        await measure("storage", "Хранилище: размеры", deadline: deadline, budget: 12) { try await Self.storage() }

        let seconds = Date().timeIntervalSince(began)
        report = makeReport(seconds: seconds)
        AppLog.diag.info("полная проверка завершена за \(String(format: "%.1f", seconds)) с, проверок: \(results.count)")
    }

    // MARK: running one check

    /// Runs `body` with a time budget and appends its line; nothing is appended when the task
    /// was cancelled in the meantime.
    private func measure(_ id: String, _ title: String, deadline: Date, budget: TimeInterval,
                         _ body: @escaping Body) async {
        guard !Task.isCancelled else { return }
        let remaining = deadline.timeIntervalSinceNow
        let began = Date()
        let outcome: Outcome
        if remaining <= 0 {
            outcome = .failed("пропущено: общее время проверки истекло")
        } else {
            outcome = await Self.bounded(min(budget, remaining), body)
        }
        let ms = Int(Date().timeIntervalSince(began) * 1000)
        guard !Task.isCancelled else { return }
        let result: CheckResult
        switch outcome {
        case .done(let ok, let detail):
            result = CheckResult(id: id, title: title, ok: ok, detail: detail, milliseconds: ms)
        case .failed(let message):
            result = CheckResult(id: id, title: title, ok: false, detail: message, milliseconds: ms)
        case .timedOut:
            result = CheckResult(id: id, title: title, ok: false, detail: "не завершилось за \(Int(budget)) с", milliseconds: ms)
        case .cancelled:
            // The caller is going away; a half-finished run writes no report line.
            return
        }
        withAnimation(.easeOut(duration: 0.15)) { results.append(result) }
        let mark = result.ok ? "✓" : "✗"
        AppLog.diag.info("\(mark) \(title) — \(result.detail) (\(ms) мс)")
    }

    /// First of the body and its deadline. The loser is cancelled and not waited for beyond
    /// what it needs to notice the cancellation.
    nonisolated private static func bounded(_ seconds: TimeInterval, _ body: @escaping Body) async -> Outcome {
        await withTaskGroup(of: Outcome.self) { group in
            group.addTask {
                do {
                    let value = try await body()
                    return .done(value.ok, value.detail)
                } catch is CancellationError {
                    return .cancelled
                } catch {
                    return .failed(error.localizedDescription)
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return .timedOut
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            return first
        }
    }

    // MARK: helpers

    /// Runs `work` as its own task so that cancelling the caller (the view went away, or the
    /// check ran out of time) reaches the work, which then stops its job. Waits for the result.
    nonisolated private static func stopping<Value: Sendable>(
        _ work: @escaping @Sendable () async -> Value) async -> Value {
        let holder = TaskHolder<Value>()
        return await withTaskCancellationHandler {
            let task = Task(priority: .userInitiated) { await work() }
            holder.store(task)
            return await task.value
        } onCancel: {
            holder.cancel()
        }
    }

    /// Starts a command and asks the shell to stop it after `delay` seconds, the way Stop does.
    nonisolated private static func runAndStop(_ command: String, cwd: String, after delay: TimeInterval) async -> ShellResult {
        let holder = TaskHolder<ShellResult>()
        return await withTaskCancellationHandler {
            let task = Task { await ShellRunner.shared.run(command, cwd: cwd, timeout: 15) }
            holder.store(task)
            try? await Task.sleep(for: .seconds(delay))
            task.cancel()
            return await task.value
        } onCancel: {
            holder.cancel()
        }
    }

    /// Runs blocking work on a GCD thread and waits in short cancellable sleeps, so neither the
    /// main thread nor a cooperative pool thread is blocked. nil when `limit` ran out.
    nonisolated private static func offPool<Value: Sendable>(
        _ limit: TimeInterval, _ work: @escaping @Sendable () -> Value) async -> Value? {
        let box = ResultBox<Value>()
        DispatchQueue.global(qos: .userInitiated).async { box.set(work()) }
        let deadline = Date().addingTimeInterval(limit)
        while !box.isSet {
            if Task.isCancelled || Date() > deadline { return nil }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return box.value
    }

    nonisolated private static func firstLine(_ text: String) -> String {
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        return line.isEmpty ? "(пусто)" : line
    }

    nonisolated private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func bytes(_ count: Int64) -> String {
        let value = Double(count)
        if abs(value) >= 1_073_741_824 { return String(format: "%.1f ГБ", value / 1_073_741_824) }
        if abs(value) >= 1_048_576 { return String(format: "%.0f МБ", value / 1_048_576) }
        if abs(value) >= 1_024 { return String(format: "%.0f КБ", value / 1_024) }
        return "\(count) Б"
    }

    nonisolated private static func elapsed(since began: Date) -> Int {
        Int(Date().timeIntervalSince(began) * 1000)
    }

    // MARK: 1. device

    nonisolated private static func device() async throws -> (ok: Bool, detail: String) {
        let facts = DeviceFacts.read()
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        let footprint = memoryFootprint()
        let ok = !facts.model.isEmpty && facts.model != "?"
        let detail = "\(facts.summary) · свободно \(bytes(free)) · память процесса \(bytes(footprint))"
        return (ok, detail)
    }

    /// `task_vm_info.phys_footprint`: the number the system judges the process by.
    nonisolated private static func memoryFootprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }

    // MARK: 2. bundle

    nonisolated private static func bundle() async throws -> (ok: Bool, detail: String) {
        let expected = ["ios_system", "files", "shell", "text", "awk", "tar", "curl_ios", "network_ios", "lg2", "Python", "libssh2", "openssl"]
        let manager = FileManager.default
        let frameworks = Bundle.main.privateFrameworksPath ?? ""
        let present = Set((try? manager.contentsOfDirectory(atPath: frameworks)) ?? [])
        let missing = expected.filter { !present.contains("\($0).framework") }
        // Static CPython compiles stdlib extensions into Python.framework.
        // No lib-dynload or loose .so files may appear under Resources/python.
        let resources = Bundle.main.resourcePath ?? ""
        let pythonRoot = resources + "/python"
        let hasDynload = manager.fileExists(atPath: pythonRoot + "/lib/python3.13/lib-dynload")
        let looseSo = soCountRecursive(in: pythonRoot)
        let pyExtFrameworks = (try? manager.contentsOfDirectory(atPath: frameworks))?
            .filter { $0.hasPrefix("PyExt_") && $0.hasSuffix(".framework") }.count ?? 0
        var manifestCount = 0
        let manifestPath = pythonRoot + "/PyExtManifest.json"
        if let data = manager.contents(atPath: manifestPath),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let modules = json["modules"] as? [String: Any] {
            manifestCount = modules.count
        }
        let commands = OCMShellAvailableCommands().count
        let ok = missing.isEmpty && !hasDynload && looseSo == 0 && pyExtFrameworks == manifestCount && commands > 0
        var detail = "фреймворки \(expected.count - missing.count)/\(expected.count)"
        if !missing.isEmpty { detail += ", нет: " + missing.joined(separator: ", ") }
        detail += " · static Python (lib-dynload: \(hasDynload ? "есть" : "нет"), .so: \(looseSo))"
        if manifestCount > 0 || pyExtFrameworks > 0 {
            detail += " · PyExt: \(pyExtFrameworks)/\(manifestCount)"
        }
        detail += " · команд ios_system: \(commands)"
        return (ok, detail)
    }

    nonisolated private static func soCountRecursive(in directory: String) -> Int {
        guard let enumerator = FileManager.default.enumerator(atPath: directory) else { return 0 }
        var count = 0
        for case let path as String in enumerator {
            if path.hasSuffix(".so") { count += 1 }
        }
        return count
    }

    /// `OCMPythonAvailable()` blocks until the interpreter thread has started, which can take a
    /// few seconds on a cold device; it runs off the pool with a hard limit.
    nonisolated private static func pythonReady() async throws -> (ok: Bool, detail: String) {
        let began = Date()
        let ready = await offPool(20) { OCMPythonAvailable() }
        guard let ready = ready else { return (false, "интерпретатор не ответил за 20 с") }
        let ms = elapsed(since: began)
        if ready { return (true, "интерпретатор инициализирован за \(ms) мс") }
        return (false, "рантайм недоступен, подробности в журнале (python)")
    }

    // MARK: 3. shell

    nonisolated private static func shellEcho() async throws -> (ok: Bool, detail: String) {
        let began = Date()
        let result = await stopping { await ShellRunner.shared.run("echo ok", cwd: nil, timeout: 5) }
        let ms = elapsed(since: began)
        let ok = result.code == 0 && trimmed(result.output) == "ok"
        var detail = "код \(result.code), вывод «\(firstLine(result.output))», \(ms) мс"
        if ms > 300 { detail += " (медленнее ожидаемых 300 мс)" }
        return (ok, detail)
    }

    nonisolated private static func shellPipe() async throws -> (ok: Bool, detail: String) {
        let result = await stopping {
            await ShellRunner.shared.run("ls | wc -l", cwd: AgentPaths.workspace.path, timeout: 15)
        }
        let lines = Int(trimmed(result.output))
        let ok = result.code == 0 && lines != nil
        let detail = "код \(result.code), файлов в рабочей папке: \(lines.map(String.init) ?? "не число"), вывод «\(firstLine(result.output))»"
        return (ok, detail)
    }

    nonisolated private static func shellCancel(sandbox: URL) async throws -> (ok: Bool, detail: String) {
        let file = sandbox.appendingPathComponent("tail-cancel.txt")
        try Data("line\n".utf8).write(to: file)
        let began = Date()
        let result = await runAndStop("tail -f '\(file.path)'", cwd: sandbox.path, after: 0.5)
        let ms = elapsed(since: began)
        let ok = result.code == 130 && ms < 5_000
        var detail = "код \(result.code) за \(ms) мс"
        if !result.killed { detail += ", флаг «прервано» не установлен" }
        if result.output.contains("[команда прервана]") { detail += ", есть уведомление об остановке" }
        return (ok, detail)
    }

    nonisolated private static func shellTimeout(sandbox: URL) async throws -> (ok: Bool, detail: String) {
        let file = sandbox.appendingPathComponent("tail-timeout.txt")
        try Data("line\n".utf8).write(to: file)
        let began = Date()
        let result = await stopping {
            await ShellRunner.shared.run("tail -f '\(file.path)'", cwd: sandbox.path, timeout: 1)
        }
        let ms = elapsed(since: began)
        let ok = result.code == 124 && ms < 5_000
        let detail = "код \(result.code) за \(ms) мс, таймаут: \(result.timedOut ? "да" : "нет")"
        return (ok, detail)
    }

    nonisolated private static func shellBinary(sandbox: URL) async throws -> (ok: Bool, detail: String) {
        let file = sandbox.appendingPathComponent("nul.bin")
        try Data([0x41, 0x00, 0x42, 0x00, 0x43, 0x00]).write(to: file)
        let result = await stopping { await ShellRunner.shared.run("cat '\(file.path)'", cwd: sandbox.path, timeout: 10) }
        let ok = result.output.hasPrefix("[бинарный вывод")
        let detail = "код \(result.code), «\(firstLine(result.output))»"
        return (ok, detail)
    }

    // MARK: 4. python

    nonisolated private static func python42() async throws -> (ok: Bool, detail: String) {
        let result = await stopping {
            await ShellRunner.shared.run("python3 -c \"print(6*7)\"", cwd: AgentPaths.workspace.path, timeout: 20)
        }
        let ok = result.code == 0 && trimmed(result.output) == "42"
        let detail = "код \(result.code), вывод «\(firstLine(result.output))»"
        return (ok, detail)
    }

    nonisolated private static func pythonExit() async throws -> (ok: Bool, detail: String) {
        let result = await stopping {
            await ShellRunner.shared.run("python3 -c \"import sys; sys.exit(3)\"", cwd: AgentPaths.workspace.path, timeout: 15)
        }
        let detail = "код \(result.code), вывод «\(firstLine(result.output))»"
        return (result.code == 3, detail)
    }

    nonisolated private static func pythonCancel() async throws -> (ok: Bool, detail: String) {
        let began = Date()
        let result = await runAndStop("python3 -c \"while True: pass\"", cwd: AgentPaths.workspace.path, after: 0.8)
        let ms = elapsed(since: began)
        let ok = result.code == 130 && ms < 10_000
        let detail = "код \(result.code) за \(ms) мс, «\(firstLine(result.output))»"
        return (ok, detail)
    }

    nonisolated private static func pythonImports() async throws -> (ok: Bool, detail: String) {
        // The import time is measured by the script itself: -X importtime only takes effect at
        // interpreter start, which happened long before this check.
        let script = "import sys, time; t = time.perf_counter(); import ssl, sqlite3, zlib, hashlib, ctypes, decimal, lzma, bz2; print('ok', int((time.perf_counter() - t) * 1000), len(sys.builtin_module_names))"
        let result = await stopping {
            await ShellRunner.shared.run("python3 -c \"\(script)\"", cwd: AgentPaths.workspace.path, timeout: 25)
        }
        if result.code == 0, trimmed(result.output).hasPrefix("ok") {
            let parts = trimmed(result.output).split(separator: " ")
            let ms = parts.count > 1 ? parts[1] : "?"
            let builtins = parts.count > 2 ? parts[2] : "?"
            return (true, "все импортировались, ssl первым за \(ms) мс · встроенных модулей: \(builtins)")
        }
        let pattern = "No module named '"
        if let range = result.output.range(of: pattern) {
            let rest = result.output[range.upperBound...]
            let name = rest.split(whereSeparator: { $0 == "'" }).first.map(String.init) ?? "?"
            return (false, "не импортируется \(name), код \(result.code)")
        }
        return (false, "код \(result.code), «\(firstLine(result.output))»")
    }

    // MARK: 5. git

    nonisolated private static func gitRoundTrip(sandbox: URL) async throws -> (ok: Bool, detail: String) {
        let repo = sandbox.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        let version = await stopping { await ShellRunner.shared.run("git --version", cwd: repo.path, timeout: 10) }
        let inited = await stopping { await ShellRunner.shared.run("git init", cwd: repo.path, timeout: 10) }
        try Data("diag\n".utf8).write(to: repo.appendingPathComponent("probe.txt"))
        let added = await stopping { await ShellRunner.shared.run("git add probe.txt", cwd: repo.path, timeout: 10) }
        let commit = await stopping { await ShellRunner.shared.run("git commit -m \"diag probe\"", cwd: repo.path, timeout: 15) }
        let log = await stopping { await ShellRunner.shared.run("git log --oneline", cwd: repo.path, timeout: 10) }
        let ok = version.code == 0 && inited.code == 0 && added.code == 0 && commit.code == 0
            && log.code == 0 && log.output.contains("diag probe")
        let detail = "\(firstLine(version.output)) · init \(inited.code), add \(added.code), commit \(commit.code), log: «\(firstLine(log.output))»"
        return (ok, detail)
    }

    // MARK: 6. transport

    nonisolated private static func transport() async throws -> (ok: Bool, detail: String) {
        // Every gateway the chat would use is asked with the chat's own request over the chat's
        // own transport. The check wants to know whether that path works: a refusal about an
        // allowance (the free limit, a spent quota, a throttle) is the gateway's answer, not a
        // fault of the app, and is reported in its words.
        let probes = await ZenClient.shared.probeGateway()
        var lines: [String] = []
        var ok = !probes.isEmpty
        for probe in probes {
            lines.append(probe.report)
            if probe.transportError != nil { ok = false }
            if let failure = probe.failure, !failure.isAllowance { ok = false }
        }
        return (ok, lines.joined(separator: " | "))
    }

    // MARK: 7. keychain

    nonisolated private static func keychain() async throws -> (ok: Bool, detail: String) {
        let key = "ocm.diag.probe"
        let before = ServerConfig.shared.lastKeychainError ?? "нет"
        let value = "probe-\(UUID().uuidString)"
        let status = Keychain.set(key, value)
        // These statuses mean the device or the build does not allow the probe at all.
        if status == errSecInteractionNotAllowed || status == errSecNotAvailable || status == errSecMissingEntitlement {
            return (true, "недоступно для проверки: \(Keychain.lastError ?? "код \(status)")")
        }
        guard status == errSecSuccess else {
            return (false, "запись не удалась: \(Keychain.lastError ?? "код \(status)")")
        }
        let read = Keychain.get(key)
        Keychain.set(key, "")
        let gone = Keychain.get(key) == nil
        let ok = read == value && gone
        let matched = read == value
        let outcome = ok ? "прошли" : "сбой (чтение совпало: \(matched), удалено: \(gone))"
        let detail = "запись, чтение и удаление \(outcome); " +
            "уровень доступа AfterFirstUnlockThisDeviceOnly; последняя ошибка до проверки: \(before)"
        return (ok, detail)
    }

    // MARK: 8. audio session

    /// `BackgroundKeeper` has no test hook and no state to read; whether it keeps a session alive
    /// is decided the way `NativeChatStore.stopKeeperIfIdle` does: by the session statuses.
    @MainActor
    private static func audio() async throws -> (ok: Bool, detail: String) {
        let busy = AgentStore.shared.statusesSnapshot().values.contains { $0 != "idle" }
        let session = AVAudioSession.sharedInstance()
        let previous = (category: session.category, mode: session.mode, options: session.categoryOptions)
        if busy {
            return (true, "пропущено: агент выполняет задачу, аудио-сессия занята (категория \(previous.category.rawValue))")
        }
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            return (false, "не активируется: \(error.localizedDescription)")
        }
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            return (false, "активируется, но не освобождается: \(error.localizedDescription)")
        }
        try? session.setCategory(previous.category, mode: previous.mode, options: previous.options)
        return (true, "playback + mixWithOthers активирована и освобождена, ранее категория \(previous.category.rawValue)")
    }

    // MARK: 9. storage

    nonisolated private static func storage() async throws -> (ok: Bool, detail: String) {
        let workspace = await offPool(5) { directorySize(AgentPaths.workspace, budget: 4) }
        let diagnostics = await offPool(3) { directorySize(CrashReporter.directory, budget: 2) }
        // One file per session since format 2; the folder is what the user can inspect.
        let sessions = await offPool(3) {
            directorySize(AgentPaths.stateDir.appendingPathComponent("sessions", isDirectory: true), budget: 2)
        }
        let ok = workspace != nil && diagnostics != nil
        let detail = "рабочая папка \(workspace ?? "не измерена") · сессии \(sessions ?? "не измерены") · " +
            "диагностика \(diagnostics ?? "не измерена")"
        return (ok, detail)
    }

    /// Bytes of regular files below `url`, with a time budget: a huge folder reports a partial
    /// sum and says so.
    nonisolated private static func directorySize(_ url: URL, budget: TimeInterval) -> String {
        let deadline = Date().addingTimeInterval(budget)
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else {
            return "недоступна"
        }
        var total: Int64 = 0
        var complete = true
        while let item = enumerator.nextObject() as? URL {
            if Date() > deadline {
                complete = false
                break
            }
            if let values = try? item.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return complete ? bytes(total) : bytes(total) + "+ (обход прерван)"
    }

    // MARK: report

    private func makeReport(seconds: TimeInterval) -> String {
        var lines: [String] = []
        lines.append("Отчёт диагностики OpenCode iOS")
        lines.append("Время: \(Self.reportDate.string(from: Date()))")
        lines.append("Устройство: \(facts.summary)")
        lines.append("Длительность: \(String(format: "%.1f", seconds)) с")
        lines.append("")
        if results.isEmpty { lines.append("(ни одна проверка не завершилась)") }
        for result in results {
            let mark = result.ok ? "✓" : "✗"
            lines.append("\(mark) \(result.title) — \(result.detail) (\(result.milliseconds) мс)")
        }
        let history = AppLog.recentLines().suffix(60)
        lines.append("")
        lines.append("Журнал, последние \(history.count) записей:")
        lines.append(contentsOf: history)
        lines.append("")
        if let crash = CrashReporter.latest() {
            lines.append("Последний краш (\(Self.reportDate.string(from: crash.date)), \(crash.kind)): \(crash.headline)")
            for frame in crash.frames { lines.append("  " + frame) }
        } else {
            lines.append("Последний краш: не зафиксировано")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Small boxes

/// A task handle that the cancellation handler of `stopping` can reach.
private final class TaskHolder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Value, Never>?

    func store(_ task: Task<Value, Never>) {
        lock.lock()
        self.task = task
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let current = task
        task = nil
        lock.unlock()
        current?.cancel()
    }
}

/// The result of blocking work that ran on a GCD thread, set exactly once.
private final class ResultBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stored != nil
    }

    var value: Value? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func set(_ value: Value) {
        lock.lock()
        stored = value
        lock.unlock()
    }
}
