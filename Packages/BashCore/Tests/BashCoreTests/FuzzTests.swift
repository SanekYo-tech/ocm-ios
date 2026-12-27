import XCTest
import Foundation
@testable import BashCore

/// Random scripts, from a fixed seed so that a failure can be reproduced: the parser must
/// always either return a tree whose positions are inside the script, or throw
/// `BashSyntaxError`; nothing else, and never a crash.
final class FuzzTests: XCTestCase {
    /// splitmix64.
    struct Generator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }

        mutating func pick(_ items: [String]) -> String { items[below(items.count)] }
    }

    static let words = ["echo", "a", "x", "é", "a=b", "'q'", "\"q r\"", "$x", "${x}", "${x:-y}", "${x:1:2}", "${x/a/b}", "${x[@]}",
                        "$(echo)", "`echo`", "$((1+2))", "$[1]", "$'a\\nb'", "$\"a b\"", "<(echo)", ">(cat)", "~", "\\*", "a\\ b", "#c"]
    static let operators = ["|", "||", "&", "&&", ";", ";;", ";&", ";;&", "(", ")", "((", "))", ">", ">>", "<", "2>&1", "<&-", "<<<",
                            "|&", "2>", "{fd}>"]
    static let keywords = ["if", "then", "fi", "else", "elif", "for", "in", "do", "done", "while", "until", "case", "esac", "select",
                           "function", "{", "}", "[[", "]]", "!", "time", "coproc", "-p", "--"]
    static let heredocs = ["<<EOF\nbody\nEOF", "<<-'EOF'\n\t$x\n\tEOF", "<<EOF", "<<EOF\n", "<<A\nB\nA\nC"]
    static let blanks = [" ", " ", "  ", "\t", "\n", "\\\n", " \\\n "]
    static let noise = ["\"", "'", "`", "\\", "$", "{", "}", "[", "]", "\0", "\u{7F}", "\u{FEFF}", "\r", "日", "\u{301}"]

    static func generate(_ generator: inout Generator) -> String {
        let count = 1 + generator.below(14)
        var text = generator.pick(blanks)
        for _ in 0..<count {
            let group = generator.below(100)
            switch group {
            case ..<25: text += generator.pick(words)
            case 25..<50: text += generator.pick(operators)
            case 50..<70: text += generator.pick(keywords)
            case 70..<76: text += generator.pick(heredocs)
            case 76..<90: text += generator.pick(blanks)
            default: text += generator.pick(noise)
            }
            if generator.below(3) == 0 { text += generator.pick(blanks) }
        }
        return text + generator.pick(blanks)
    }

    /// The positions of every node are inside the script, with line and column from 1.
    func validate(_ program: BashProgram, lines: Int) {
        for command in program.commands {
            check(command.position, lines: lines)
            check(command.list.first.position, lines: lines)
            if command.background, command.list.first.commands.isEmpty { XCTFail("a background command with no command") }
            for redirection in command.redirections { check(redirection.position, lines: lines) }
            for item in command.list.rest { check(item.pipeline.position, lines: lines) }
            validate(command.list, lines: lines)
        }
    }

    func validate(_ list: BashAndOrList, lines: Int) {
        validate(list.first, lines: lines)
        for item in list.rest { validate(item.pipeline, lines: lines) }
    }

    func validate(_ pipeline: BashPipeline, lines: Int) {
        check(pipeline.position, lines: lines)
        if pipeline.commands.isEmpty && !pipeline.negated { XCTFail("a pipeline with no command") }
        for command in pipeline.commands { validate(command, lines: lines) }
    }

    func validate(_ command: BashCommand, lines: Int) {
        switch command {
        case .simple(let simple):
            for assignment in simple.assignments { check(assignment.position, lines: lines) }
            for redirection in simple.redirections { check(redirection.position, lines: lines) }
        case .compound(let statement):
            for redirection in statement.redirections { check(redirection.position, lines: lines) }
            validate(statement.command, lines: lines)
        }
    }

    func validate(_ command: BashCompoundCommand, lines: Int) {
        switch command {
        case .group(let body), .subshell(let body):
            validate(body, lines: lines)
        case .condition(let branches, let elseBody):
            for branch in branches {
                validate(branch.condition, lines: lines)
                validate(branch.body, lines: lines)
            }
            if let elseBody = elseBody { validate(elseBody, lines: lines) }
        case .loop(let kind, let body):
            if case .arithmetic(let initial, let condition, let update) = kind {
                for text in [initial, condition, update] {
                    for part in text ?? "" { XCTAssertFalse(part == "\n", "an arithmetic for header keeps no newline") }
                }
            }
            validate(body, lines: lines)
        case .whileLoop(let condition, let body, _):
            validate(condition, lines: lines)
            validate(body, lines: lines)
        case .match(_, let items):
            for item in items {
                if let body = item.body { validate(body, lines: lines) }
            }
        case .select(_, _, let body):
            validate(body, lines: lines)
        case .function(let definition):
            check(definition.position, lines: lines)
            validate(BashCompoundStatement(command: definition.body), lines: lines)
        case .coprocess(_, let body):
            validate(BashCompoundStatement(command: body), lines: lines)
        case .timed(let pipeline, _):
            if let pipeline = pipeline { validate(pipeline, lines: lines) }
        case .conditional, .arithmetic:
            break
        }
    }

    func validate(_ statement: BashCompoundStatement, lines: Int) {
        for redirection in statement.redirections { check(redirection.position, lines: lines) }
        validate(statement.command, lines: lines)
    }

    func check(_ position: BashSourcePosition, lines: Int) {
        XCTAssertGreaterThanOrEqual(position.line, 1)
        XCTAssertGreaterThanOrEqual(position.column, 1)
        XCTAssertLessThanOrEqual(position.line, lines + 1, "\(position.line):\(position.column) is past the end of the script")
    }

    func parses(_ script: String, lines: Int, file: StaticString = #filePath, line: UInt = #line) {
        do {
            let program = try BashParser.parse(script)
            validate(program, lines: lines)
        } catch let error as BashSyntaxError {
            XCTAssertFalse(error.message.isEmpty, "no message", file: file, line: line)
            XCTAssertGreaterThanOrEqual(error.position.line, 1, "for \(TreePrinter.quoted(script)): \(error.message)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(error.position.column, 1, "for \(TreePrinter.quoted(script)): \(error.message)", file: file, line: line)
        } catch {
            XCTFail("for \(TreePrinter.quoted(script)): \(error)", file: file, line: line)
        }
    }

    func testTwoThousandRandomScripts() {
        var generator = Generator(state: 0x5EED_C0DE_1234_5678)
        var accepted = 0
        for _ in 0..<2000 {
            let script = FuzzTests.generate(&generator)
            if (try? BashParser.parse(script)) != nil { accepted += 1 }
            parses(script, lines: script.split(separator: "\n", omittingEmptySubsequences: false).count)
        }
        print("fuzz: 2000 random scripts, \(accepted) parse, none crash")
        XCTAssertGreaterThan(accepted, 200, "the generator should produce some valid scripts")
    }

    /// The corpus scripts with a character changed, dropped or repeated.
    func testThousandMutatedCorpusScripts() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Tests/Fixtures/BashCorpus/expected")
        guard FileManager.default.fileExists(atPath: directory.path) else { throw XCTSkip("no corpus fixtures") }
        var scripts: [String] = []
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
            guard let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
                  let cases = json["cases"] as? [[String: Any]] else { continue }
            scripts += cases.compactMap { $0["script"] as? String }
        }
        XCTAssertGreaterThan(scripts.count, 1000)
        var generator = Generator(state: 0xD00D_F00D_2025_1227)
        let alphabet: [Character] = ["(", ")", "{", "}", "\"", "'", "`", "$", "\\", ";", "|", "&", "<", ">", " ", "\n", "[", "]", "#", "!", "*"]
        for index in 0..<1000 {
            var scalars = Array(scripts[index % scripts.count].unicodeScalars)
            for _ in 0...generator.below(3) {
                let at = generator.below(scalars.count + 1)
                switch generator.below(4) {
                case 0:
                    if at < scalars.count { scalars.remove(at: at) }
                case 1:
                    let character = alphabet[generator.below(alphabet.count)]
                    scalars.insert(contentsOf: String(character).unicodeScalars, at: at)
                case 2:
                    if at < scalars.count { scalars.insert(scalars[at], at: at) }
                default:
                    if at < scalars.count { scalars[at] = "'" }
                }
            }
            let script = String(String.UnicodeScalarView(scalars))
            parses(script, lines: script.split(separator: "\n", omittingEmptySubsequences: false).count)
        }
    }
}
