import XCTest
import Foundation
@testable import BashCore

/// The differential corpus in `Tests/Fixtures/BashCorpus`: 1187 small scripts with what
/// bash 5.2.21 printed for each of them. The whole shell is compared with those
/// expectations elsewhere; the parser's share is that every script bash ran parses, and
/// that every script bash rejected fails with bash's wording.
final class CorpusFixtureTests: XCTestCase {
    struct CorpusCase {
        let category: String
        let name: String
        let script: String
        let extendedGlobbing: Bool
        let stderr: String
        let exitStatus: Int
    }

    static let fixtures = URL(fileURLWithPath: #filePath)              // Tests/BashCoreTests/CorpusFixtureTests.swift
        .deletingLastPathComponent().deletingLastPathComponent()       // <package>/Tests
        .appendingPathComponent("Fixtures/BashCorpus/expected")

    static func load() throws -> [CorpusCase] {
        guard FileManager.default.fileExists(atPath: fixtures.path) else {
            throw XCTSkip("the corpus fixtures are not checked out: \(fixtures.path)")
        }
        let files = try FileManager.default.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var result: [CorpusCase] = []
        for file in files {
            let data = try Data(contentsOf: file)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let category = json["category"] as? String, let cases = json["cases"] as? [[String: Any]] else {
                XCTFail("cannot read \(file.lastPathComponent)")
                continue
            }
            for entry in cases {
                guard let name = entry["name"] as? String, let script = entry["script"] as? String else {
                    XCTFail("a case of \(file.lastPathComponent) has no name or script")
                    continue
                }
                let shopt = entry["shopt"] as? [String] ?? []
                result.append(CorpusCase(category: category, name: name, script: script, extendedGlobbing: shopt.contains("extglob"),
                                          stderr: entry["stderr"] as? String ?? "", exitStatus: (entry["exit_status"] as? Int) ?? -1))
            }
        }
        return result
    }

    /// Bash's first line on stderr, `bashcorpus: -c: line 2: syntax error: unexpected end of
    /// file`, as its message and line.
    static func bashMessage(in stderr: String) -> (message: String, line: Int?)? {
        guard let first = stderr.split(separator: "\n", omittingEmptySubsequences: false).first else { return nil }
        let prefix = "bashcorpus: -c: line "
        guard first.hasPrefix(prefix) else { return (String(first), nil) }
        let rest = first.dropFirst(prefix.count)
        guard let colon = rest.firstIndex(of: ":"), let line = Int(rest[..<colon]) else { return (String(rest), nil) }
        return (String(rest[rest.index(after: colon)...].drop(while: { $0 == " " })), line)
    }

    /// A construct bash accepts as a program and diagnoses only when it runs it: an
    /// unterminated here-document is a warning and the shell goes on with what it read
    /// (status 0), while `${x!y}`, `${x:}`, `${a[0][1]}`, `${!a?}` and a broken `$((…))`
    /// stop the script from the expander (status 1 or 2). The parser reports them while
    /// parsing, and `BashInterpreter.run(text:)` turns that very error into bash's message
    /// and status — `RuntimeCorpusTests` compares every one of these cases with bash.
    /// Scripts that bash runs and that the parser accepts only with extended patterns
    /// recognised globally: inside `[[ … ]]` bash recognises them always, in operand
    /// position (`[[ $x == @(foo|bar) ]]` with extglob off). `BashInterpreter.run(text:)`
    /// reparses with that option on, and `RuntimeCorpusTests` compares the outcome.
    static let deferredToRuntime: Set<String> = [
        "conditionals-tests/pattern_extglob_always_recognised_in_double_bracket",
    ]

    static func isRuntimeDiagnosis(_ error: BashSyntaxError, entry: CorpusCase) -> Bool {
        if deferredToRuntime.contains("\(entry.category)/\(entry.name)") { return true }
        let message = error.message
        if entry.stderr.contains("warning: here-document at line"), message.hasPrefix("here-document at line ") { return true }
        if message.hasSuffix(": bad substitution") { return true }
        if message.hasSuffix(": invalid indirect expansion") { return true }
        if entry.exitStatus == 2, let expected = bashMessage(in: entry.stderr)?.message, expected == message { return true }
        return false
    }

    /// Every script bash ran parses, or is one of the diagnoses bash itself makes at run time.
    func testEveryScriptBashRanParses() throws {
        let corpus = try CorpusFixtureTests.load().filter { $0.category != "syntax-errors" }
        var failures: [String] = []
        var deferred: [String] = []
        for entry in corpus {
            do {
                _ = try BashParser.parse(entry.script, options: BashParserOptions(extendedGlobbing: entry.extendedGlobbing))
            } catch let error as BashSyntaxError {
                if CorpusFixtureTests.isRuntimeDiagnosis(error, entry: entry) {
                    deferred.append("\(entry.category)/\(entry.name)")
                    continue
                }
                failures.append("\(entry.category)/\(entry.name): \(error.message) at \(error.position.line):\(error.position.column)")
            }
        }
        print("corpus: \(corpus.count - failures.count - deferred.count) of \(corpus.count) scripts that bash ran parse; "
              + "\(deferred.count) are diagnosed by bash at run time (BashInterpreter.run reproduces them)")
        if !failures.isEmpty {
            XCTFail("\(failures.count) of \(corpus.count) scripts that bash ran do not parse; the first 20:\n"
                    + failures.prefix(20).joined(separator: "\n"))
        }
    }

    /// Every script bash rejected fails with the message bash printed. Bash counts the end
    /// of the input as a line of its own, so for those messages only the wording is compared.
    func testSyntaxErrorsMatchBash() throws {
        let corpus = try CorpusFixtureTests.load().filter { $0.category == "syntax-errors" }
        XCTAssertFalse(corpus.isEmpty)
        var failures: [String] = []
        for entry in corpus {
            XCTAssertEqual(entry.exitStatus, 2, entry.name)
            do {
                let program = try BashParser.parse(entry.script)
                failures.append("\(entry.name): parses as \(TreePrinter.printed(program))")
                continue
            } catch let error as BashSyntaxError {
                guard let expected = CorpusFixtureTests.bashMessage(in: entry.stderr) else {
                    failures.append("\(entry.name): bash printed nothing")
                    continue
                }
                if error.message != expected.message {
                    failures.append("\(entry.name): bash: \(expected.message) (line \(expected.line ?? 0)); parser: \(error.message) "
                                    + "at \(error.position.line):\(error.position.column)")
                } else if expected.message.hasPrefix("syntax error near unexpected token"), expected.line != error.position.line {
                    failures.append("\(entry.name): bash: line \(expected.line ?? 0); parser: line \(error.position.line)")
                }
            }
        }
        if !failures.isEmpty {
            XCTFail("\(failures.count) of \(corpus.count) syntax errors differ from bash:\n" + failures.prefix(20).joined(separator: "\n"))
        }
    }

    /// What bash printed for each of them, for the record.
    func testBashMessagesAreWhatWasVerified() throws {
        let corpus = try CorpusFixtureTests.load().filter { $0.category == "syntax-errors" }
        let messages = Set(corpus.compactMap { CorpusFixtureTests.bashMessage(in: $0.stderr)?.message })
        for message in [
            "unexpected EOF while looking for matching `\"'", "unexpected EOF while looking for matching `''",
            "unexpected EOF while looking for matching ``'", "unexpected EOF while looking for matching `)'",
            "unexpected EOF while looking for matching `}'", "unexpected EOF while looking for `]]'",
            "syntax error: unexpected end of file", "syntax error near unexpected token `fi'",
            "syntax error near unexpected token `|'", "syntax error near unexpected token `;;'", "syntax error near unexpected token `&'",
            "syntax error near unexpected token `newline'", "syntax error near `]]'", "syntax error in conditional expression",
            "conditional binary operator expected", "unexpected argument `]]' to conditional unary operator",
            "unexpected argument `]]' to conditional binary operator", "unexpected token `<' in conditional command",
            "unexpected token `]]', expected `)'",
        ] {
            XCTAssertTrue(messages.contains(message), message)
        }
    }
}
