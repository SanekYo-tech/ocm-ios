import XCTest
import Foundation
@testable import BashCore

/// Stage 5: the whole differential corpus through the interpreter. Each case runs in
/// a fresh temporary home/work layout with the same captured environment as the bash
/// run that produced the expectations, and stdout, stderr, exit status and files
/// created under `work` are compared byte for byte.
final class RuntimeCorpusTests: XCTestCase {
    static let expectedDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()      // BashCoreTests
        .deletingLastPathComponent()      // Tests
        .deletingLastPathComponent()      // package root
        .appendingPathComponent("Tests/Fixtures/BashCorpus/expected")

    struct Case {
        var category: String
        var name: String
        var script: String
        var stdin: String
        var files: [String: String]
        var env: [String: String]
        var params: [String]
        var shopts: [String]
        var locale: String?
        var expectedStdout: String
        var expectedStderr: String
        var expectedStatus: Int
        var expectedFilesAfter: [String: String]
    }

    static func loadCases() throws -> [Case] {
        guard FileManager.default.fileExists(atPath: expectedDirectory.path) else {
            throw XCTSkip("the corpus fixtures are not checked out: \(expectedDirectory.path)")
        }
        let files = try FileManager.default.contentsOfDirectory(at: expectedDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var result: [Case] = []
        for file in files {
            // JSONSerialization drops a leading U+FEFF from decoded strings; keep
            // the corpus's BOM case intact through a private-use placeholder.
            var rawText = try String(contentsOf: file, encoding: .utf8)
            rawText = rawText.replacingOccurrences(of: "\u{FEFF}", with: "\u{E000}")
            let data = Data(rawText.utf8)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let category = json["category"] as? String, let cases = json["cases"] as? [[String: Any]] else {
                XCTFail("cannot read \(file.lastPathComponent)")
                continue
            }
            if category == "syntax-errors" { continue }
            for entry in cases {
                let name = entry["name"] as? String ?? "?"
                let script = (entry["script"] as? String ?? "").replacingOccurrences(of: "\u{E000}", with: "\u{FEFF}")
                var env: [String: String] = [:]
                if let rawEnv = entry["env"] as? [String: Any] {
                    for (key, value) in rawEnv {
                        env[key] = String(describing: value)
                    }
                }
                result.append(Case(
                    category: category,
                    name: name,
                    script: script,
                    stdin: entry["stdin"] as? String ?? "",
                    files: entry["files"] as? [String: String] ?? [:],
                    env: env,
                    params: entry["params"] as? [String] ?? [],
                    shopts: entry["shopt"] as? [String] ?? [],
                    locale: entry["locale"] as? String,
                    expectedStdout: entry["stdout"] as? String ?? "",
                    expectedStderr: entry["stderr"] as? String ?? "",
                    expectedStatus: entry["exit_status"] as? Int ?? -1,
                    expectedFilesAfter: entry["files_after"] as? [String: String] ?? [:]
                ))
            }
        }
        return result
    }

    static func collectFiles(under workDirectory: URL) -> [String: String] {
        var result: [String: String] = [:]
        let basePath = workDirectory.standardizedFileURL.path
        guard let enumerator = FileManager.default.enumerator(at: workDirectory,
                                                              includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                              options: []) else {
            return result
        }
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(basePath + "/") else { continue }
            let relative = String(path.dropFirst(basePath.count + 1)).replacingOccurrences(of: "\\", with: "/")
            let data = (try? Data(contentsOf: url)) ?? Data()
            result[relative] = String(decoding: data, as: UTF8.self)
        }
        return result
    }

    static func escaped(_ bytes: [UInt8], limit: Int = 600) -> String {
        let slice = bytes.count > limit ? Array(bytes.prefix(limit)) : bytes
        return String(decoding: slice, as: UTF8.self)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
            .replacingOccurrences(of: "\r", with: "\\r")
        + (bytes.count > limit ? "…(\(bytes.count) bytes)" : "")
    }

    static func escapedString(_ text: String, limit: Int = 600) -> String {
        return escaped(Array(text.utf8), limit: limit)
    }

    func testRuntimeCorpus() throws {
        let cases = try RuntimeCorpusTests.loadCases()
        XCTAssertFalse(cases.isEmpty)
        let startTime = Date()
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("bashcore-corpus-\(getpid())-\(UInt32.random(in: 0..<UInt32.max))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var passedByCategory: [String: Int] = [:]
        var totalByCategory: [String: Int] = [:]
        var categoryOrder: [String] = []
        var failures: [(category: String, name: String, reason: String)] = []
        let maxReportedFailures = 400

        for (caseIndex, entry) in cases.enumerated() {
            if totalByCategory[entry.category] == nil {
                categoryOrder.append(entry.category)
                totalByCategory[entry.category] = 0
                passedByCategory[entry.category] = 0
            }
            totalByCategory[entry.category]! += 1

            let caseRoot = root.appendingPathComponent("case-\(caseIndex)")
            let home = caseRoot.appendingPathComponent("home")
            let work = caseRoot.appendingPathComponent("work")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            for (relativePath, content) in entry.files {
                let url = work.appendingPathComponent(relativePath)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(content.utf8).write(to: url)
            }

            var environment: [String: String] = [
                "PATH": "/usr/bin:/bin",
                "LC_ALL": "C",
                "LANG": "C",
                "TZ": "UTC",
                "TERM": "dumb",
                "HOME": home.path,
            ]
            for (key, value) in entry.env {
                environment[key] = value
            }
            if let locale = entry.locale {
                environment["LC_ALL"] = locale
                environment["LANG"] = locale
            }
            let stdinBytes = Array(entry.stdin.utf8)
            let result = RuntimeTestHarness.run(
                script: entry.script,
                environment: environment,
                directory: work.path,
                homeDirectory: home.path,
                stdinBytes: stdinBytes,
                positionals: entry.params,
                shopts: entry.shopts
            )
            let filesAfter = RuntimeCorpusTests.collectFiles(under: work)
            let expectedStdoutBytes = Array(entry.expectedStdout.utf8)
            let expectedStderrBytes = Array(entry.expectedStderr.utf8)
            var reasons: [String] = []
            if result.stdout != expectedStdoutBytes {
                reasons.append("stdout differs:\n      expected: \(RuntimeCorpusTests.escaped(expectedStdoutBytes))\n      actual:   \(RuntimeCorpusTests.escaped(result.stdout))")
            }
            if result.stderr != expectedStderrBytes {
                reasons.append("stderr differs:\n      expected: \(RuntimeCorpusTests.escaped(expectedStderrBytes))\n      actual:   \(RuntimeCorpusTests.escaped(result.stderr))")
            }
            if Int(result.status) != entry.expectedStatus {
                reasons.append("status differs: expected \(entry.expectedStatus), actual \(result.status)")
            }
            if filesAfter != entry.expectedFilesAfter {
                let expectedKeys = entry.expectedFilesAfter.keys.sorted()
                let actualKeys = filesAfter.keys.sorted()
                reasons.append("files after differ:\n      expected: \(expectedKeys.map { "\($0)=\(RuntimeCorpusTests.escapedString(entry.expectedFilesAfter[$0] ?? "", limit: 120))" })\n      actual:   \(actualKeys.map { "\($0)=\(RuntimeCorpusTests.escapedString(filesAfter[$0] ?? "", limit: 120))" })")
            }
            if reasons.isEmpty {
                passedByCategory[entry.category]! += 1
            } else {
                failures.append((entry.category, entry.name, reasons.joined(separator: "\n    ")))
            }
            try? FileManager.default.removeItem(at: caseRoot)
        }

        let elapsed = Date().timeIntervalSince(startTime)
        print("=== runtime corpus: \(cases.count - failures.count)/\(cases.count) passed in \(String(format: "%.2f", elapsed))s ===")
        for category in categoryOrder {
            print(String(format: "  %-36@ %4d/%-4d", category as NSString,
                         passedByCategory[category] ?? 0, totalByCategory[category] ?? 0))
        }
        if !failures.isEmpty {
            print("=== first \(min(failures.count, maxReportedFailures)) failures ===")
            for failure in failures.prefix(maxReportedFailures) {
                print("FAIL \(failure.category)/\(failure.name):\n    \(failure.reason)")
            }
        }
        if !failures.isEmpty {
            let summary = failures.prefix(15).map { "\($0.category)/\($0.name): \($0.reason.split(separator: "\n").first ?? "")" }.joined(separator: "\n")
            XCTFail("\(failures.count) of \(cases.count) corpus cases failed; first \(min(failures.count, 15)):\n\(summary)")
        }
    }
}
