import Foundation
import MetricKit

/// What the diagnostics screen shows about the newest report in the diagnostics directory.
struct CrashSummary: Equatable {
    let date: Date
    /// `crash`, `hang`, `diskWriteException` (MetricKit) or `exception` (uncaught, this process).
    let kind: String
    /// The exception type with the start of its reason, in a few words for hangs and disk writes.
    let headline: String
    /// Up to 12 frames, innermost first: symbol names where MetricKit has them, else addresses.
    let frames: [String]
}

/// Collects what goes wrong so that a tester has something to send back.
///
/// * MetricKit delivers diagnostic payloads (crashes, hangs, disk write exceptions) on the day
///   after they happened; each payload becomes one JSON file in `<stateDir>/diagnostics`, named by
///   kind and timestamp. The newest five files are kept.
/// * An `NSException` that nobody caught is written at once as `exception-<timestamp>.json`, then
///   the handler that was installed before ours runs.
///
/// Where it is started: the constructor in AppLogShim.m runs before `main` and queues
/// `CrashReporter.start()` on the main queue, so the reporter is live from the first turn of the
/// main run loop. `DiagnosticsView.task` calls `start()` again; that is a no-op.
@objc(CrashReporter)
final class CrashReporter: NSObject, MXMetricManagerSubscriber {
    static let shared = CrashReporter()

    private static let keep = 5
    private static let queue = DispatchQueue(label: "app.opencodemob.ios.crash", qos: .utility)
    private static let startLock = NSLock()
    private static var started = false
    /// The handler that was installed before ours, if any; it runs after ours.
    private static var previousHandler: (@convention(c) (NSException) -> Void)?

    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static var directory: URL {
        AgentPaths.stateDir.appendingPathComponent("diagnostics", isDirectory: true)
    }

    /// Registers with MetricKit and installs the exception handler, once. The log bridge is
    /// installed first, so a line written from here has somewhere to go. Idempotent: the launch
    /// hook, `AppLog.install()` and `DiagnosticsView.task` all call it, only the first one runs.
    @objc static func start() {
        AppLog.install()
        startLock.lock()
        let first = !started
        started = true
        startLock.unlock()
        guard first else { return }
        MXMetricManager.shared.add(shared)
        // The setter returns nothing on this platform; read the previous handler first.
        let previous = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            CrashReporter.writeUncaught(exception)
            CrashReporter.previousHandler?(exception)
        }
        previousHandler = previous
        AppLog.crash.info("crash reporter started")
    }

    // MARK: - MXMetricManagerSubscriber

    /// Crashes, hangs and disk write exceptions: a few payloads per day at most.
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        Self.queue.async {
            for payload in payloads { Self.store(payload) }
        }
    }

    /// Metrics are not collected; only failures matter to the tester.
    func didReceive(_ payloads: [MXMetricPayload]) {}

    private static func store(_ payload: MXDiagnosticPayload) {
        let crashes = payload.crashDiagnostics ?? []
        let hangs = payload.hangDiagnostics ?? []
        let writes = payload.diskWriteExceptionDiagnostics ?? []
        if !crashes.isEmpty { write("crash", payload: payload, crashes.map { $0.jsonRepresentation() }) }
        if !hangs.isEmpty { write("hang", payload: payload, hangs.map { $0.jsonRepresentation() }) }
        if !writes.isEmpty { write("diskWriteException", payload: payload, writes.map { $0.jsonRepresentation() }) }
    }

    private static func write(_ kind: String, payload: MXDiagnosticPayload, _ diagnostics: [Data]) {
        var items: [Any] = []
        for data in diagnostics {
            if let parsed = try? JSONSerialization.jsonObject(with: data) { items.append(parsed) }
        }
        let file: [String: Any] = [
            "kind": kind,
            "savedAt": iso.string(from: Date()),
            "timeStampBegin": iso.string(from: payload.timeStampBegin),
            "timeStampEnd": iso.string(from: payload.timeStampEnd),
            "diagnostics": items
        ]
        save(file, named: "\(kind)-\(stamp(Date())).json")
    }

    // MARK: - Files

    private static func save(_ object: [String: Any], named name: String) {
        let folder = directory
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            AppLog.crash.error("could not serialize diagnostic report \(name)")
            return
        }
        do {
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch {
            AppLog.crash.error("could not write \(name): \(error.localizedDescription)")
            return
        }
        prune(folder)
        AppLog.crash.info("saved diagnostic report \(name)")
    }

    /// Keeps the newest `keep` reports.
    private static func prune(_ folder: URL) {
        let manager = FileManager.default
        for report in reports(in: folder).dropFirst(keep) {
            try? manager.removeItem(at: report.url)
        }
    }

    /// The JSON files of `folder`, newest first. The timestamp in the name decides.
    private static func reports(in folder: URL) -> [(url: URL, date: Date)] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls
            .filter { $0.pathExtension == "json" }
            .map { url in (url: url, date: Date(timeIntervalSince1970: Double(stamp(of: url)) / 1000)) }
            .sorted { $0.date > $1.date }
    }

    /// Milliseconds since 1970 as a string: the sortable part of a file name.
    private static func stamp(_ date: Date) -> String {
        String(Int64((date.timeIntervalSince1970 * 1000).rounded()))
    }

    private static func stamp(of url: URL) -> Int64 {
        Int64(url.deletingPathExtension().lastPathComponent.split(separator: "-").last ?? "") ?? 0
    }

    // MARK: - Reading back

    /// The newest report, or nil when nothing was written. The files are a few kilobytes, so
    /// this reads them synchronously; safe to call on the main thread.
    static func latest() -> CrashSummary? {
        guard let newest = reports(in: directory).first,
              let data = try? Data(contentsOf: newest.url),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return summary(root, date: newest.date)
    }

    private static func summary(_ root: [String: Any], date: Date) -> CrashSummary {
        let kind = root["kind"] as? String ?? "unknown"
        if kind == "exception" {
            let name = root["name"] as? String ?? "NSException"
            let reason = root["reason"] as? String ?? ""
            let headline = reason.isEmpty ? name : "\(name): \(reason.prefix(200))"
            let symbols = (root["callStackSymbols"] as? [String] ?? []).prefix(12)
            return CrashSummary(date: date, kind: kind, headline: headline, frames: Array(symbols))
        }
        let first = (root["diagnostics"] as? [[String: Any]])?.first ?? [:]
        let headline: String
        switch kind {
        case "hang":
            headline = "зависание на \(text(first["hangDuration"]))"
        case "diskWriteException":
            headline = "исключение записи на диск: \(text(first["totalWritesCaused"]))"
        default:
            let type = (first["exceptionType"] as? String) ?? (first["signal"] as? String) ?? "crash"
            let reason = (first["exceptionMessage"] as? String)
                ?? (first["terminationReason"] as? String)
                ?? (first["exceptionCode"] as? String)
                ?? ""
            headline = reason.isEmpty ? type : "\(type): \(reason.prefix(200))"
        }
        return CrashSummary(date: date, kind: kind, headline: headline, frames: callStackFrames(first["callStackTree"]))
    }

    private static func text(_ value: Any?) -> String {
        switch value {
        case let string as String: return string
        case let number as NSNumber: return number.stringValue
        default: return "?"
        }
    }

    /// MetricKit nests the frames of a thread (`callStackRootFrames`, then `subFrames`). The
    /// attributed thread comes first; depth first, innermost frame first.
    private static func callStackFrames(_ tree: Any?) -> [String] {
        guard let tree = tree as? [String: Any],
              let stacks = tree["callStacks"] as? [[String: Any]] else { return [] }
        let ordered = stacks.sorted { left, right in
            let l = (left["threadAttributed"] as? Bool) ?? false
            let r = (right["threadAttributed"] as? Bool) ?? false
            return l && !r
        }
        var frames: [String] = []
        func walk(_ frame: [String: Any]) {
            if frames.count >= 12 { return }
            frames.append(describe(frame))
            for child in (frame["subFrames"] as? [[String: Any]]) ?? [] { walk(child) }
        }
        for stack in ordered {
            for root in (stack["callStackRootFrames"] as? [[String: Any]]) ?? [] { walk(root) }
            if !frames.isEmpty { break }
        }
        return frames
    }

    private static func describe(_ frame: [String: Any]) -> String {
        if let symbol = frame["callStackFrame.symbolName"] as? String, !symbol.isEmpty { return symbol }
        let binary = frame["callStackFrame.binaryName"] as? String ?? "?"
        let offset = frame["callStackFrame.offsetIntoBinaryTextSegment"] as? Int ?? 0
        let address = frame["callStackFrame.address"] as? Int ?? 0
        return "\(binary) + 0x\(String(offset, radix: 16)) @ 0x\(String(address, radix: 16))"
    }

    // MARK: - Uncaught exceptions

    /// Runs while the process is dying after an uncaught `NSException`. Foundation only: no
    /// logging, no Swift closures, nothing that could fail in an interesting way. The dictionary
    /// goes to disk with `writeToFile:atomically:`, which is what the name says.
    private static func writeUncaught(_ exception: NSException?) {
        guard let exception = exception else { return }
        let file: [String: Any] = [
            "kind": "exception",
            "name": exception.name.rawValue,
            "reason": exception.reason ?? "",
            "callStackSymbols": exception.callStackSymbols,
            "savedAt": iso.string(from: Date())
        ]
        let folder = directory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("exception-\(stamp(Date())).json").path
        (file as NSDictionary).write(toFile: path, atomically: true)
    }
}
