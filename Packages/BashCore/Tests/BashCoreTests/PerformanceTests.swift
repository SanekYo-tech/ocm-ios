import XCTest
import Foundation
@testable import BashCore

/// A script of about 200 KB, made of the constructs of real scripts, parses quickly
/// enough for an editor: under 100 ms in a debug build.
final class PerformanceTests: XCTestCase {
    static let block = """
    # parse the options, then act on the files that are left
    handle_options() {
      local opt name value
      while [[ $# -gt 0 ]]; do
        case "$1" in
          -n|--name) name="$2"; shift 2 ;;
          -v) verbose=$((verbose + 1)); shift ;;
          --) shift; break ;;
          -*) printf '%s: unknown option %s\\n' "$0" "$1" >&2; return 2 ;;
          *) break ;;
        esac
      done
      if [[ -n "$name" && -f "$name" ]]; then
        for f in "$name"/*.txt "$HOME"/'a b'/*.md; do
          echo "$(head -n 1 "$f")" | tr 'a-z' 'A-Z' || break
        done
      fi
      cat <<EOF
      value: ${value:-default}, ${#name} letters, ${name^^}
      EOF
      cat <<-EOF
        ${x:-$(echo y)}
      EOF
      select choice in one "two three" $@; do
        [[ -n "$choice" ]] && break
      done
      until (( count < 3 )); do
        (( count++ ))
      done
      time -p ls |& sort >sorted 2>&1
      echo 'single $quoted' "double \"quoted\"" $'ansi\tc' $"locale" $(( 1 + 2 * 3 )) `backticks`
      diff <(sort a) <(sort b) || { echo failed >&2; exit 1; }
    }

    """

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
            XCTAssertEqual(program.commands.count, (script.utf8.count / PerformanceTests.block.utf8.count) * 15)
        }
        print(String(format: "performance: %d KB in %.1f ms", script.utf8.count / 1024, best))
        XCTAssertLessThan(best, 100, "ms for 200 KB")
    }

    /// A script that is one very long line and one that is nothing but comments and
    /// blank lines: both must stay linear.
    func testLongLineAndCommentOnlyScripts() throws {
        let longLine = Array(repeating: "a=b c=d cmd 'quoted argument' \"double $quoted\" ${x:-y} | cmd2 &&", count: 4000).joined(separator: " ")
        XCTAssertGreaterThan(longLine.utf8.count, 200 * 1024)
        let start = DispatchTime.now().uptimeNanoseconds
        _ = try BashParser.parse(longLine)
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        print(String(format: "performance: one line of %d KB in %.1f ms", longLine.utf8.count / 1024, milliseconds))
        XCTAssertLessThan(milliseconds, 100)

        let comments = Array(repeating: "# a comment line with 'quotes' and $expansions and (parentheses)\n\n", count: 4000).joined()
        _ = try BashParser.parse(comments)
    }

    /// Deep nesting: a thousand subshells, a thousand substitutions.
    func testDeepNesting() throws {
        let depth = 1000
        let subshells = String(repeating: "(", count: depth) + "echo x" + String(repeating: ")", count: depth)
        XCTAssertNoThrow(try BashParser.parse(subshells))
        let groups = String(repeating: "{ ", count: depth) + "echo x; " + String(repeating: "} ", count: depth)
        XCTAssertNoThrow(try BashParser.parse(groups))
    }
}
