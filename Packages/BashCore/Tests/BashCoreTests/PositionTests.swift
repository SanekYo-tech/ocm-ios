import XCTest
@testable import BashCore

/// Where nodes are: `BashSourcePosition` is one-based, columns count characters, and the
/// positions survive here-documents, line continuations, comments and nesting.
final class PositionTests: XCTestCase {
    func position(_ line: Int, _ column: Int) -> BashSourcePosition { BashSourcePosition(line: line, column: column) }

    func testLinesAndBlanks() throws {
        try expectTable([
            ("echo a\necho b", "(program (echo a)@1:1 (echo b)@2:1)"),
            ("echo a;   echo b", "(program (echo a)@1:1 (echo b)@1:11)"),
            ("echo a &&\n echo b", "(program ((echo a)@1:1 && (echo b)@2:2))"),
            ("echo a ||\n\n b", "(program ((echo a)@1:1 || (b)@3:2))"),
            ("echo a &\nb", "(program ((echo a)@1:1 & @1:1) (b)@2:1)"),
            ("echo a ;\n b", "(program (echo a)@1:1 (b)@2:2)"),
            ("echo a\n\n\nb", "(program (echo a)@1:1 (b)@4:1)"),
            ("  echo a", "(program (echo a)@1:3)"),
            ("\techo a", "(program (echo a)@1:2)"),
            ("\t\techo a", "(program (echo a)@1:3)"),
            ("# comment\necho a", "(program (echo a)@2:1)"),
            ("   # c\n\n   # d\necho a", "(program (echo a)@4:1)"),
            ("echo a #c\n#d\necho b", "(program (echo a)@1:1 (echo b)@3:1)"),
            ("echo a\\\nb", "(program (echo ab)@1:1)"),
            ("\\\necho a", "(program (echo a)@2:1)"),
            ("echo a |\\\n b |\\\n c", "(program [(echo a) | (b) | (c)]@1:1)"),
            ("echo a |\\\n b && \\\n c", "(program ([(echo a) | (b)]@1:1 && (c)@3:2))"),
            ("echo a\r\necho b", "(program (echo a)@1:1 (echo b)@2:1)"),
            ("\u{FEFF}echo a", "(program (echo a)@1:1)"),
            // A byte order mark is skipped only at the very start; elsewhere it is a character.
            ("\n\u{FEFF}echo a", "(program (\"\\u{feff}echo\" a)@2:1)"),
        ])
    }

    func testColumnsCountCharacters() throws {
        // A tab is one column, and so is every character whatever its byte length.
        try expectTable([
            ("écho écho", "(program (\"\\u{e9}cho\" \"\\u{e9}cho\")@1:1)"),
            ("echo é; echo", "(program (echo \"\\u{e9}\")@1:1 (echo)@1:9)"),
            ("echo 日本語; echo", "(program (echo \"\\u{65e5}\\u{672c}\\u{8a9e}\")@1:1 (echo)@1:11)"),
            ("echo 😀; echo", "(program (echo \"\\u{1f600}\")@1:1 (echo)@1:9)"),
            ("\techo\te\t", "(program (echo e)@1:2)"),
        ])
        // A combining accent is a character of its own: the column counts Unicode scalars.
        try expect("echo e\u{301}; echo", "(program (echo \"e\\u{301}\")@1:1 (echo)@1:10)")
    }

    func testAssignmentsAndRedirections() throws {
        let program = try BashParser.parse("  a=1 b='2' cmd >f 2>&1\n>g\n")
        XCTAssertEqual(program.commands.count, 2)
        XCTAssertEqual(program.commands[0].position, position(1, 3), "a complete command starts at its first token")
        guard case .simple(let simple) = program.commands[0].list.first.commands[0] else { return XCTFail("not a simple command") }
        XCTAssertEqual(simple.position, position(1, 3))
        XCTAssertEqual(simple.assignments.map(\.position), [position(1, 3), position(1, 7)])
        XCTAssertEqual(simple.redirections.map(\.position), [position(1, 17), position(1, 20)])
        XCTAssertEqual(program.commands[1].position, position(2, 1))

        let compound = try BashParser.parse("while read l; do echo \"$l\"; done < f 2>err\n")
        guard case .compound(let statement) = compound.commands[0].list.first.commands[0] else { return XCTFail("not a compound command") }
        XCTAssertEqual(compound.commands[0].list.first.position, position(1, 1))
        XCTAssertEqual(statement.redirections.map(\.position), [position(1, 34), position(1, 38)])

        let heredoc = try BashParser.parse("cat 2<<EOF >out\nbody\nEOF\n")
        guard case .simple(let cat) = heredoc.commands[0].list.first.commands[0] else { return XCTFail("not a simple command") }
        XCTAssertEqual(cat.redirections.map(\.position), [position(1, 5), position(1, 12)])
        XCTAssertEqual(cat.redirections[0].body, "body\n")
    }

    func testFunctionsAndNestedCommands() throws {
        try expectTable([
            ("f() { echo; }", "(program (function f@1:1 (group (program (echo)@1:7)))@1:1)"),
            ("  f() { echo; }", "(program (function f@1:3 (group (program (echo)@1:9)))@1:3)"),
            ("function f() { echo; }", "(program (function f@1:1 (group (program (echo)@1:16)))@1:1)"),
            ("f\\\n() { echo; }", "(program (function f@1:1 (group (program (echo)@2:6)))@1:1)"),
            ("echo \"$(echo hi)\"", "(program (echo <\"$((program (echo hi)@1:9))\">)@1:1)"),
            ("echo $( (echo x) )", "(program (echo $((program (subshell (program (echo x)@1:10))@1:9)))@1:1)"),
            ("case $x in a) echo;; b) echo;; esac", "(program (case ${x}(item a (program (echo)@1:15) ;;) (item b (program (echo)@1:25) ;;))@1:1)"),
            ("if a; then b; elif c; then d; else e; fi", "(program (if (program (a)@1:4) then (program (b)@1:12) elif (program (c)@1:20) then (program (d)@1:28) else (program (e)@1:36))@1:1)"),
            ("for ((i=0;i<2;i++)); do echo; done", "(program (for ((i=0;i<2;i++)) (program (echo)@1:25))@1:1)"),
            ("time -p ls", "(program (time -p (ls)@1:9)@1:1)"),
            ("! ls", "(program !(ls)@1:1)"),
            (" ! ls", "(program !(ls)@1:2)"),
            ("coproc x { echo; }", "(program (coproc x (group (program (echo)@1:12)))@1:1)"),
        ])
    }

    func testPositionsAfterHereDocuments() throws {
        try expectTable([
            ("cat <<EOF\nbody\nEOF\necho x", "(program (cat <<EOF{body\\n})@1:1 (echo x)@4:1)"),
            ("cat <<EOF\nline 1\nline 2\nEOF\n\n\necho x", "(program (cat <<EOF{line 1\\nline 2\\n})@1:1 (echo x)@7:1)"),
            ("cat <<EOF;x\nbody\nEOF\necho y", "(program (cat <<EOF{body\\n})@1:1 (x)@1:11 (echo y)@4:1)"),
            ("cat <<A <<B\na\nA\nb\nB\necho x", "(program (cat <<A{a\\n} <<B{b\\n})@1:1 (echo x)@6:1)"),
            ("x=$(cat <<EOF\nbody\nEOF\n); echo \"$x\"", "(program (x=$((program (cat <<EOF{body\\n})@1:5)))@1:1 (echo <\"${x}\">)@4:4)"),
            ("cat <<EOF\nbody\nEOF\ncat <<F\nG\nF\necho", "(program (cat <<EOF{body\\n})@1:1 (cat <<F{G\\n})@4:1 (echo)@7:1)"),
        ])
    }

    func testErrorsCarryTheirPosition() throws {
        try expectError("echo 'abc", "unexpected EOF while looking for matching `''", atLine: 1, column: 6)
        try expectError("echo \"abc\nd", "unexpected EOF while looking for matching `\"'", atLine: 1, column: 6)
        try expectError("# '\necho ${x", "unexpected EOF while looking for matching `}'", atLine: 2, column: 7)
        try expectError("echo a\n  echo 'b", "unexpected EOF while looking for matching `''", atLine: 2, column: 8)
        try expectError("if true; then echo; fi\nfi", "syntax error near unexpected token `fi'", atLine: 2, column: 1)
        try expectError("echo \"$(echo 'x)\"", "unexpected EOF while looking for matching `''", atLine: 1, column: 14)
        try expectError("écho )", "syntax error near unexpected token `)'", atLine: 1, column: 6)
    }
}
