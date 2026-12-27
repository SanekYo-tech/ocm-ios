import XCTest
import Foundation
@testable import BashCore

/// The shell scripts installed under `/usr`, `/etc`, `/bin` and `/sbin`, each read by the
/// parser and by `bash -n`: the two must agree on every one of them, message included.
final class SystemCorpusTests: XCTestCase {
    static let roots = ["/usr", "/etc", "/bin", "/sbin"]
    static let maximumSize = 200 * 1024
    static let shells: Set<String> = ["sh", "bash", "dash", "rbash", "ksh", "mksh", "zsh", "ash"]

    /// Whether a first line names a shell: `#!/bin/sh`, `#!/usr/bin/env bash`, …
    static func namesAShell(_ line: String) -> Bool {
        guard line.hasPrefix("#!") else { return false }
        var words = line.dropFirst(2).split(separator: " ")[...]
        guard var interpreter = words.popFirst() else { return false }
        if interpreter.hasSuffix("/env"), let next = words.first { interpreter = next }
        guard let name = interpreter.split(separator: "/").last else { return false }
        return shells.contains(String(name))
    }

    /// The scripts under the roots: regular files below the size limit whose first line
    /// names a shell, each once.
    static func collect() throws -> [String] {
        let manager = FileManager.default
        var seen: Set<String> = []
        var result: [String] = []
        for root in roots {
            let url = URL(fileURLWithPath: root).resolvingSymlinksInPath()
            guard seen.insert(url.path).inserted,
                  let enumerator = manager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
            for case let file as URL in enumerator {
                let resolved = file.resolvingSymlinksInPath().path
                var isDirectory: ObjCBool = false
                guard manager.fileExists(atPath: resolved, isDirectory: &isDirectory), !isDirectory.boolValue,
                      seen.insert(resolved).inserted,
                      let size = (try? manager.attributesOfItem(atPath: resolved))?[.size] as? NSNumber, size.intValue <= maximumSize,
                      let handle = FileHandle(forReadingAtPath: resolved) else { continue }
                let head = handle.readData(ofLength: 512)
                try? handle.close()
                guard let firstLine = String(data: head, encoding: .utf8)?.split(separator: "\n", omittingEmptySubsequences: false).first,
                      namesAShell(String(firstLine)) else { continue }
                result.append(resolved)
            }
        }
        return result.sorted()
    }

    /// `bash -n path`: whether bash took the script, and what it said.
    static func bashChecks(_ path: String) throws -> (accepted: Bool, message: String, line: Int?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-n", path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        let data = errors.fileHandleForReading.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        let first = text.split(separator: "\n", omittingEmptySubsequences: false).first ?? ""
        // `path: line 12: syntax error near unexpected token `fi'`, or without a line for EOF.
        guard let range = first.range(of: ": line ") else { return (process.terminationStatus == 0, String(first), nil) }
        let rest = first[range.upperBound...]
        guard let colon = rest.firstIndex(of: ":"), let line = Int(rest[..<colon]) else {
            return (process.terminationStatus == 0, String(first), nil)
        }
        return (process.terminationStatus == 0, String(rest[rest.index(after: colon)...].drop(while: { $0 == " " })), line)
    }

    func testSystemScriptsAgreeWithBash() throws {
        guard FileManager.default.isExecutableFile(atPath: "/bin/bash") else {
            throw XCTSkip("bash is not installed here, so there is no oracle")
        }
        let scripts = try SystemCorpusTests.collect()
        guard !scripts.isEmpty else {
            throw XCTSkip("no shell scripts under \(SystemCorpusTests.roots)")
        }
        var disagreements: [String] = []
        var bothReject = 0
        for path in scripts {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8), !text.contains("\0") else { continue }
            let bash = try SystemCorpusTests.bashChecks(path)
            do {
                _ = try BashParser.parse(text)
                if !bash.accepted {
                    disagreements.append("\(path): bash rejects it (\(bash.message)), the parser takes it")
                }
            } catch let error as BashSyntaxError {
                guard !bash.accepted else {
                    disagreements.append("\(path): bash takes it, the parser rejects it: \(error.message) at \(error.position.line):\(error.position.column)")
                    continue
                }
                bothReject += 1
                // Bash's second line quotes the script; only the first names the error.
                if error.message != bash.message || (bash.line != nil && bash.line != error.position.line) {
                    disagreements.append("\(path): bash: \(bash.message) (line \(bash.line ?? 0)); parser: \(error.message) "
                            + "at \(error.position.line):\(error.position.column)")
                }
            }
        }
        print("system corpus: \(scripts.count) scripts, \(bothReject) rejected by both, \(disagreements.count) disagreements")
        if !disagreements.isEmpty {
            XCTFail("\(disagreements.count) of \(scripts.count) system scripts disagree with bash -n; the first 20:\n"
                    + disagreements.prefix(20).joined(separator: "\n"))
        }
    }
}
