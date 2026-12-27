import XCTest
import Foundation
@testable import BashCore

/// A script of about 200 KB, made of the constructs of real scripts, parses quickly
/// enough for an editor.
///
/// Measured in Docker (swift:6.2-noble, the CI VM): 83 ms in a release build, 333 ms in a
/// debug build — the parser keeps its state in a stack of frames on the heap so that deep
/// nesting cannot overflow the C stack, and at -Onone the dispatch through a frame costs
/// what it costs. The recursive parser this one replaced (whose deep-nesting test crashed
/// before these ran) measured 202 ms for the same script in debug. The bound is therefore
/// the release one (< 100 ms); a debug build guards against an accidental quadratic with
/// the wider limit, and `tools\bashcorpus` / `dev\devbox.ps1 swift Packages\BashCore
/// -c release --filter PerformanceTests` checks the release figure.
final class PerformanceTests: XCTestCase {
    #if DEBUG
    static let budgetFactor = 5.0
    #else
    static let budgetFactor = 1.0
    #endif
    /// A function in the style of a script's option handling; every construct of the
    /// grammar is in it, so that repeating it exercises the whole parser. The lines are
    /// written as an array so that the here-document delimiters stand alone, as bash
    /// wants them (an indented `EOF` line does not end a `<<EOF` document).
    static let lines = [
        "# parse the options, then act on the files that are left",
        "handle_options() {",
        "  local opt name value",
        "  while [[ $# -gt 0 ]]; do",
        "    case \"$1\" in",
        "      -n|--name) name=\"$2\"; shift 2 ;;",
        "      -v) verbose=$((verbose + 1)); shift ;;",
        "      --) shift; break ;;",
        "      -*) printf '%s: unknown option %s\\n' \"$0\" \"$1\" >&2; return 2 ;;",
        "      *) break ;;",
        "    esac",
        "  done",
        "  if [[ -n \"$name\" && -f \"$name\" ]]; then",
        "    for f in \"$name\"/*.txt \"$HOME\"/'a b'/*.md; do",
        "      echo \"$(head -n 1 \"$f\")\" | tr 'a-z' 'A-Z' || break",
        "    done",
        "  fi",
        "  cat <<EOF",
        "  value: ${value:-default}, ${#name} letters, ${name^^}",
        "EOF",
        "  cat <<-EOF",
        "\t${x:-$(echo y)}",
        "\tEOF",
        "  select choice in one \"two three\" $@; do",
        "    [[ -n \"$choice\" ]] && break",
        "  done",
        "  until (( count < 3 )); do",
        "    (( count++ ))",
        "  done",
        "  time -p ls |& sort >sorted 2>&1",
        "  echo 'single $quoted' \"double \\\"quoted\\\"\" $'ansi\\tc' $\"locale\" $(( 1 + 2 * 3 )) `backticks`",
        "  diff <(sort a) <(sort b) || { echo failed >&2; exit 1; }",
        "}",
        "handle_options \"$@\"",
        "",
        "",
    ]
    static let block = lines.joined(separator: "\n")
    /// The complete commands of one block: the function definition and the call.
    static let commandsPerBlock = 2

    static func largeScript() -> String {
        var script = ""
        while script.utf8.count < 200 * 1024 { script += block }
        return script
    }

    func testTwoHundredKilobytesParseInUnderAHundredMilliseconds() throws {
        let script = PerformanceTests.largeScript()
        XCTAssertGreaterThanOrEqual(script.utf8.count, 200 * 1024)
        _ = try BashParser.parse(script)
        var best = Double.infinity
        for _ in 0..<3 {
            let start = DispatchTime.now().uptimeNanoseconds
            let program = try BashParser.parse(script)
            let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            best = min(best, milliseconds)
            XCTAssertEqual(program.commands.count, (script.utf8.count / PerformanceTests.block.utf8.count) * PerformanceTests.commandsPerBlock)
        }
        print(String(format: "performance: %d KB in %.1f ms", script.utf8.count / 1024, best))
        XCTAssertLessThan(best, 100 * PerformanceTests.budgetFactor, "ms for 200 KB")
    }

    /// A script that is one very long line and one that is nothing but comments and
    /// blank lines: both must stay linear.
    func testLongLineAndCommentOnlyScripts() throws {
        let longLine = Array(repeating: "a=b c=d cmd 'quoted argument' \"double $quoted\" ${x:-y} | cmd2", count: 4000).joined(separator: " && ")
        XCTAssertGreaterThan(longLine.utf8.count, 200 * 1024)
        let start = DispatchTime.now().uptimeNanoseconds
        let program = try BashParser.parse(longLine)
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        XCTAssertEqual(program.commands.count, 1)
        XCTAssertEqual(program.commands[0].list.rest.count, 3999)
        print(String(format: "performance: one line of %d KB in %.1f ms", longLine.utf8.count / 1024, milliseconds))
        XCTAssertLessThan(milliseconds, 120 * PerformanceTests.budgetFactor)

        let comments = Array(repeating: "# a comment line with 'quotes' and $expansions and (parentheses)\n\n", count: 4000).joined()
        _ = try BashParser.parse(comments)
    }

    /// Deep nesting. The parser keeps its state on the heap, in a stack of frames, so
    /// the C stack does not grow with the nesting: every compound command parses at
    /// 4000 levels, which is what real bash 5.2.21 does for brace groups and subshells
    /// (`bash -n`, verified in Docker). Bash's own parser stack is bounded (bison's
    /// 10000 slots: `if` and `while` up to 2498 levels, `case` 1249, `for` 1110,
    /// functions 1665), and its C stack overflows past 1946 nested `$(…)`: the parser
    /// here goes further than bash at each of these.
    func testDeepNesting() throws {
        let depth = 4000
        func nested(_ open: String, _ close: String, inner: String = "echo x") -> String {
            String(repeating: open, count: depth) + inner + String(repeating: close, count: depth)
        }
        func expectCommands(_ script: String, _ count: Int, _ what: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let program = try BashParser.parse(script)
            XCTAssertEqual(program.commands.count, count, what, file: file, line: line)
        }
        // The tree is walked down one level at a time, without recursion, to check the depth.
        func depthOfGroup(_ program: BashProgram) -> Int {
            var depth = 0
            var body = program
            while case .compound(let statement) = body.commands.first?.list.first.commands.first,
                  case .group(let inner) = statement.command {
                depth += 1
                body = inner
            }
            return depth
        }
        let groups = nested("{ ", "} ", inner: "echo x; ")
        XCTAssertEqual(depthOfGroup(try BashParser.parse(groups)), depth)
        // `( echo x )`: parentheses with blanks, so that `((` is not read as arithmetic.
        let subshells = nested("( ", " )")
        let subshellProgram = try BashParser.parse(subshells)
        var subshellDepth = 0
        var body = subshellProgram
        while case .compound(let statement) = body.commands.first?.list.first.commands.first,
              case .subshell(let inner) = statement.command {
            subshellDepth += 1
            body = inner
        }
        XCTAssertEqual(subshellDepth, depth)

        // Conditions, loops, cases and functions: 4000 levels each.
        try expectCommands(nested("if true; then ", "; fi"), 1, "if")
        try expectCommands(nested("for x in a; do ", "; done"), 1, "for")
        try expectCommands(nested("for ((;;)); do ", "; done"), 1, "for ((…))")
        try expectCommands(nested("while true; do ", "; done"), 1, "while")
        try expectCommands(nested("until true; do ", "; done"), 1, "until")
        try expectCommands(nested("select x in a; do ", "; done"), 1, "select")
        try expectCommands(nested("case x in x) ", " ;; esac"), 1, "case")
        try expectCommands((0..<depth).map { "f\($0)() { " }.joined() + "echo x" + String(repeating: "; }", count: depth), 1, "functions")
        // Parentheses and `!` in `[[ ]]`, and nested arithmetic text.
        try expectCommands("[[ " + String(repeating: "( ", count: depth) + "a" + String(repeating: " )", count: depth) + " ]]", 1, "[[ ]]")
        try expectCommands("[[ " + String(repeating: "! ", count: depth) + "a ]]", 1, "[[ ! ]]")
        try expectCommands(String(repeating: "(( ", count: depth) + "1" + String(repeating: " ))", count: depth), 1, "(( ))")
        try expectCommands("echo " + String(repeating: "$(( ", count: depth) + "1" + String(repeating: " ))", count: depth), 1, "$(( ))")
        // A long pipeline and a long `&&` list are flat, not nested.
        try expectCommands("true" + String(repeating: " | cat", count: depth), 1, "pipeline")
        try expectCommands("true" + String(repeating: " && true", count: depth), 1, "&& list")
    }
}
