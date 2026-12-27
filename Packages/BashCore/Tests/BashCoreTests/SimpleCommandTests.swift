import XCTest
@testable import BashCore

// Helpers for the structural tests: an input, and the tree as `TreePrinter` prints it.
func expect(_ input: String, _ expected: String, options: BashParserOptions = BashParserOptions(),
            file: StaticString = #filePath, line: UInt = #line) throws {
    let program = try BashParser.parse(input, options: options)
    XCTAssertEqual(TreePrinter.printed(program), expected, "input: \(TreePrinter.quoted(input))", file: file, line: line)
}

func expectTable(_ cases: [(String, String)], options: BashParserOptions = BashParserOptions(),
                 file: StaticString = #filePath, line: UInt = #line) throws {
    for (input, expected) in cases {
        try expect(input, expected, options: options, file: file, line: line)
    }
}

func parseError(_ input: String, options: BashParserOptions = BashParserOptions(),
                file: StaticString = #filePath, line: UInt = #line) throws -> BashSyntaxError {
    do {
        let program = try BashParser.parse(input, options: options)
        XCTFail("expected a syntax error for \(TreePrinter.quoted(input)), got \(TreePrinter.printed(program))", file: file, line: line)
    } catch let error as BashSyntaxError {
        return error
    }
    return BashSyntaxError("", at: BashSourcePosition(line: 0, column: 0))
}

/// The script fails to parse with exactly bash's message, at the given position.
func expectError(_ input: String, _ message: String, atLine: Int? = nil, column: Int? = nil,
                 options: BashParserOptions = BashParserOptions(), file: StaticString = #filePath, line: UInt = #line) throws {
    let error = try parseError(input, options: options, file: file, line: line)
    XCTAssertEqual(error.message, message, "input: \(TreePrinter.quoted(input))", file: file, line: line)
    if let atLine = atLine, let column = column {
        XCTAssertEqual(error.position, BashSourcePosition(line: atLine, column: column), "input: \(TreePrinter.quoted(input))", file: file, line: line)
    }
}

final class SimpleCommandTests: XCTestCase {
    func testWords() throws {
        try expectTable([
            ("ls", "(program (ls)@1:1)"),
            ("ls -l dir", "(program (ls -l dir)@1:1)"),
            ("echo a#b", "(program (echo \"a#b\")@1:1)"),
            ("echo {a,b}", "(program (echo \"{a,b}\")@1:1)"),
            ("echo then do done", "(program (echo then do done)@1:1)"),
            ("echo in if function time coproc", "(program (echo in if function time coproc)@1:1)"),
            ("echo [[ x ]]", "(program (echo \"[[\" x \"]]\")@1:1)"),
            ("echo -n", "(program (echo -n)@1:1)"),
            ("echo --", "(program (echo --)@1:1)"),
            ("echo 'a\"b'", "(program (echo <'a\"b'>)@1:1)"),
            ("echo \"a'b\"", "(program (echo <\"a'b\">)@1:1)"),
            ("echo \"\"", "(program (echo <\"\">)@1:1)"),
            ("echo ''", "(program (echo <''>)@1:1)"),
            ("echo \"\" ''", "(program (echo <\"\"> <''>)@1:1)"),
            ("echo \"a b\" c", "(program (echo <\"a b\"> c)@1:1)"),
            ("echo \"a\"b\"c\"", "(program (echo <\"a\"b\"c\">)@1:1)"),
            ("echo 'a'b'c'", "(program (echo <'a'b'c'>)@1:1)"),
            ("echo a\\ b", "(program (echo \"a\\\\ b\")@1:1)"),
            ("echo \\*", "(program (echo \"\\\\*\")@1:1)"),
            ("echo \\\\*", "(program (echo \"\\\\\\\\*\")@1:1)"),
            ("echo \\;", "(program (echo \"\\\\;\")@1:1)"),
            ("echo \\#", "(program (echo \"\\\\#\")@1:1)"),
            ("echo a\\#b", "(program (echo \"a\\\\#b\")@1:1)"),
            ("echo \\$x", "(program (echo \"$x\")@1:1)"),
            ("echo \\`x", "(program (echo \"`x\")@1:1)"),
            ("echo \\\"x", "(program (echo \"\\\"x\")@1:1)"),
            ("echo \\'x", "(program (echo \"'x\")@1:1)"),
            ("echo a\\=b", "(program (echo \"a\\\\=b\")@1:1)"),
            ("echo a\\", "(program (echo \"a\\\\\")@1:1)"),
            ("echo a\\\nb", "(program (echo ab)@1:1)"),
            ("echo a \\\n b", "(program (echo a b)@1:1)"),
            ("echo \"a\\\nb\"", "(program (echo <\"ab\">)@1:1)"),
            ("echo 'a\\\nb'", "(program (echo <'a\\\\\\nb'>)@1:1)"),
            ("echo \"a\\qb\"", "(program (echo <\"a\\\\qb\">)@1:1)"),
            ("echo \"a\\$b\"", "(program (echo <\"a$b\">)@1:1)"),
            ("echo \"a\\`b\"", "(program (echo <\"a`b\">)@1:1)"),
            ("echo \"a\\\\\"", "(program (echo <\"a\\\\\">)@1:1)"),
            ("echo \"a\\\"b\"", "(program (echo <\"a\\\"b\">)@1:1)"),
            ("echo \"a\\'b\"", "(program (echo <\"a\\\\'b\">)@1:1)"),
            ("echo \"a\\ b\"", "(program (echo <\"a\\\\ b\">)@1:1)"),
            ("echo $x", "(program (echo ${x})@1:1)"),
            ("echo ${x}", "(program (echo ${x})@1:1)"),
            ("echo $x$y", "(program (echo <${x}${y}>)@1:1)"),
            ("echo $x-${y}", "(program (echo <${x}-${y}>)@1:1)"),
            ("echo a$b", "(program (echo <a${b}>)@1:1)"),
            ("echo $1 $12 ${12}", "(program (echo ${1} <${1}2> ${12})@1:1)"),
            ("echo $# $? $$ $! $- $0 $_ $* $@", "(program (echo ${#} ${?} ${$} ${!} ${-} ${0} ${_} ${*} ${@})@1:1)"),
            ("echo $", "(program (echo \"$\")@1:1)"),
            ("echo a$ b", "(program (echo \"a$\" b)@1:1)"),
            ("echo $x $", "(program (echo ${x} \"$\")@1:1)"),
            ("echo \"a\nb\"", "(program (echo <\"a\\nb\">)@1:1)"),
            ("echo 'a\nb'", "(program (echo <'a\\nb'>)@1:1)"),
        ])
    }

    func testLineContinuationsAndComments() throws {
        try expectTable([
            ("echo a\\\nb", "(program (echo ab)@1:1)"),
            ("echo a |\\\n b", "(program [(echo a) | (b)]@1:1)"),
            ("echo a &&\\\n b", "(program ((echo a)@1:1 && (b)@2:2))"),
            ("echo a ||\n b", "(program ((echo a)@1:1 || (b)@2:2))"),
            ("echo a &\n b", "(program ((echo a)@1:1 & @1:1) (b)@2:2)"),
            ("echo a ;\n b", "(program (echo a)@1:1 (b)@2:2)"),
            ("echo a\n\n\nb", "(program (echo a)@1:1 (b)@4:1)"),
            ("\\\necho a", "(program (echo a)@2:1)"),
            ("echo \\\n", "(program (echo)@1:1)"),
            ("# comment", "(program)"),
            ("# comment\n# another\necho a", "(program (echo a)@3:1)"),
            ("   # comment", "(program)"),
            ("echo a #b", "(program (echo a)@1:1)"),
            ("echo a #b\necho c", "(program (echo a)@1:1 (echo c)@2:1)"),
            ("echo a #b\\\necho c", "(program (echo a)@1:1 (echo c)@2:1)"),
            ("echo ''#b", "(program (echo <''\"#b\">)@1:1)"),
            ("echo \"a\"#b", "(program (echo <\"a\"\"#b\">)@1:1)"),
            ("echo $# #x", "(program (echo ${#})@1:1)"),
            ("echo a;b #c", "(program (echo a)@1:1 (b)@1:8)"),
            ("echo a #c\n#d\n", "(program (echo a)@1:1)"),
            ("", "(program)"),
            ("\n\n", "(program)"),
            ("  \t ", "(program)"),
        ])
    }

    func testAssignments() throws {
        try expectTable([
            ("a=b", "(program (a=b)@1:1)"),
            ("a=b c=d", "(program (a=b c=d)@1:1)"),
            ("a=b c=\"d e\" cmd >f 2>&1", "(program (a=b c=<\"d e\"> cmd >f 2>&1)@1:1)"),
            ("a=b c=d cmd args", "(program (a=b c=d cmd args)@1:1)"),
            ("a=b=c", "(program (a=b=c)@1:1)"),
            ("echo a=b=c", "(program (echo a=b=c)@1:1)"),
            ("cmd a=b", "(program (cmd a=b)@1:1)"),
            ("a=", "(program (a=<>)@1:1)"),
            ("a=\"\"", "(program (a=<\"\">)@1:1)"),
            ("a=$x", "(program (a=${x})@1:1)"),
            ("a=\"$x y\"", "(program (a=<\"${x} y\">)@1:1)"),
            ("a+=(x)", "(program (a+=<\"(\"x\")\">)@1:1)"),
            ("a+=(\"x\" y)", "(program (a+=<\"(\"\"x\"\" \"y\")\">)@1:1)"),
            ("a=()", "(program (a=<\"(\"\")\">)@1:1)"),
            ("a=(1 2) b", "(program (a=<\"(\"1\" \"2\")\"> b)@1:1)"),
            ("a=(\"x\" y) b=2 c", "(program (a=<\"(\"\"x\"\" \"y\")\"> b=2 c)@1:1)"),
            ("a[2]=x", "(program (a[2]=x)@1:1)"),
            ("a[2]+=x", "(program (a[2]+=x)@1:1)"),
            ("a[2+3]=x", "(program (a[2+3]=x)@1:1)"),
            ("a[b[c]]=x", "(program (a[b[c]]=x)@1:1)"),
            ("a[x y]=x", "(program (\"a[x\" \"y]=x\")@1:1)"),
            ("a-b=c", "(program (a-b=c)@1:1)"),
            ("1=a", "(program (1=a)@1:1)"),
            ("\"a\"=b", "(program (<\"a\"=b>)@1:1)"),
            ("a\\=b", "(program (\"a\\\\=b\")@1:1)"),
            ("export a=(x)", "(program (export <\"(\"x\")\">)@1:1)"),
            ("declare a=(x y)", "(program (declare <\"(\"x\" \"y\")\">)@1:1)"),
            ("PATH=~/bin:$PATH", "(program (PATH=<~/bin:${PATH}>)@1:1)"),
            ("a=~", "(program (a=~)@1:1)"),
            ("a=~root/x", "(program (a=<~root/x>)@1:1)"),
            ("a=b=~", "(program (a=\"b=~\")@1:1)"),
            ("a=b:~", "(program (a=<b:~>)@1:1)"),
            ("a=~:~", "(program (a=<~:~>)@1:1)"),
            ("a=~\"x\"", "(program (a=<\"~\"\"x\">)@1:1)"),
            ("a=~$x", "(program (a=<\"~\"${x}>)@1:1)"),
            ("a=\\~", "(program (a=\"\\\\~\")@1:1)"),
        ])
    }

    func testTilde() throws {
        try expectTable([
            ("echo ~", "(program (echo ~)@1:1)"),
            ("echo ~/", "(program (echo <~/>)@1:1)"),
            ("echo ~root/x", "(program (echo <~root/x>)@1:1)"),
            ("echo ~+", "(program (echo ~+)@1:1)"),
            ("echo ~-", "(program (echo ~-)@1:1)"),
            ("echo ~+0", "(program (echo ~+0)@1:1)"),
            ("echo x~", "(program (echo \"x~\")@1:1)"),
            ("echo a/~", "(program (echo \"a/~\")@1:1)"),
            ("echo ~$USER", "(program (echo <\"~\"${USER}>)@1:1)"),
            ("echo ~\"root\"", "(program (echo <\"~\"\"root\">)@1:1)"),
            ("echo ~'root'", "(program (echo <\"~\"'root'>)@1:1)"),
            ("echo ~\\root", "(program (echo \"~\\\\root\")@1:1)"),
            ("echo ~a\"b\"", "(program (echo <\"~a\"\"b\">)@1:1)"),
            ("echo \"~\"", "(program (echo <\"~\">)@1:1)"),
            ("echo \\~", "(program (echo \"\\\\~\")@1:1)"),
            ("echo a=~", "(program (echo <a=~>)@1:1)"),
            ("echo a=b:~", "(program (echo <a=b:~>)@1:1)"),
            ("echo a=b=~", "(program (echo \"a=b=~\")@1:1)"),
            ("echo --prefix=~/x", "(program (echo \"--prefix=~/x\")@1:1)"),
            ("echo \"a\"=~/x", "(program (echo <\"a\"\"=~/x\">)@1:1)"),
            ("echo a=b:~\"x\"", "(program (echo <\"a=b:~\"\"x\">)@1:1)"),
            ("echo a=b:~$x", "(program (echo <\"a=b:~\"${x}>)@1:1)"),
            ("echo ~#a", "(program (echo ~#a)@1:1)"),
            ("echo ~a.b-c+d", "(program (echo ~a.b-c+d)@1:1)"),
        ])
    }

    func testRedirections() throws {
        try expectTable([
            ("echo a>b", "(program (echo a >b)@1:1)"),
            ("echo a >b", "(program (echo a >b)@1:1)"),
            ("echo a > b", "(program (echo a >b)@1:1)"),
            ("echo a>>b", "(program (echo a >>b)@1:1)"),
            ("echo a>b 2>&1", "(program (echo a >b 2>&1)@1:1)"),
            ("echo a 2>&1 >b", "(program (echo a 2>&1 >b)@1:1)"),
            ("cat <f", "(program (cat <f)@1:1)"),
            ("cat 0<f", "(program (cat 0<f)@1:1)"),
            ("cat < f", "(program (cat <f)@1:1)"),
            ("echo a <>f", "(program (echo a <>f)@1:1)"),
            ("echo a >|f", "(program (echo a >|f)@1:1)"),
            ("echo a <&-", "(program (echo a <&-)@1:1)"),
            ("echo a >&-", "(program (echo a >&-)@1:1)"),
            ("echo a 2>&-", "(program (echo a 2>&-)@1:1)"),
            ("echo a 2>&1-", "(program (echo a 2>&1-)@1:1)"),
            ("echo a 2>& 1-", "(program (echo a 2>&1-)@1:1)"),
            ("echo a 2<&3-", "(program (echo a 2<&3-)@1:1)"),
            ("echo a <&2", "(program (echo a <&2)@1:1)"),
            ("echo a 10>&3", "(program (echo a 10>&3)@1:1)"),
            ("echo a &>f", "(program (echo a &>f)@1:1)"),
            ("echo a &>>f", "(program (echo a &>>f)@1:1)"),
            ("echo a >f 2>&1 &>g", "(program (echo a >f 2>&1 &>g)@1:1)"),
            ("ls >f &>g", "(program (ls >f &>g)@1:1)"),
            (">f", "(program (>f)@1:1)"),
            ("2>f", "(program (2>f)@1:1)"),
            ("echo \"2\">f", "(program (echo <\"2\"> >f)@1:1)"),
            ("echo 2x>f", "(program (echo 2x >f)@1:1)"),
            ("echo -2>f", "(program (echo -2 >f)@1:1)"),
            ("echo a {fd}>f", "(program (echo a {fd}>f)@1:1)"),
            ("exec {fd}< /dev/null", "(program (exec {fd}</dev/null)@1:1)"),
            ("echo a {x}2>f", "(program (echo a \"{x}2\" >f)@1:1)"),
            ("echo a 2{x}>f", "(program (echo a \"2{x}\" >f)@1:1)"),
            ("echo a >&2", "(program (echo a >&2)@1:1)"),
            ("echo a 0<&1", "(program (echo a 0<&1)@1:1)"),
            ("echo a >f#c", "(program (echo a >\"f#c\")@1:1)"),
            ("echo a >\"f g\"", "(program (echo a ><\"f g\">)@1:1)"),
            ("echo a >$f", "(program (echo a >${f})@1:1)"),
            ("echo a >f 2>&1", "(program (echo a >f 2>&1)@1:1)"),
            ("cat <<EOF\nbody\nEOF", "(program (cat <<EOF{body\\n})@1:1)"),
        ])
    }

    func testPipelinesAndLists() throws {
        try expectTable([
            ("ls | wc -l", "(program [(ls) | (wc -l)]@1:1)"),
            ("echo a |& cat", "(program [(echo a) |& (cat)]@1:1)"),
            ("echo a |& b | c", "(program [(echo a) |& (b) | (c)]@1:1)"),
            ("echo a && echo b", "(program ((echo a)@1:1 && (echo b)@1:11))"),
            ("echo a || echo b", "(program ((echo a)@1:1 || (echo b)@1:11))"),
            ("echo a && echo b || echo c", "(program ((echo a)@1:1 && (echo b)@1:11 || (echo c)@1:21))"),
            ("echo a; echo b", "(program (echo a)@1:1 (echo b)@1:9)"),
            ("echo a ; echo b", "(program (echo a)@1:1 (echo b)@1:10)"),
            ("echo a;echo b", "(program (echo a)@1:1 (echo b)@1:8)"),
            ("echo a\necho b", "(program (echo a)@1:1 (echo b)@2:1)"),
            ("echo a &", "(program ((echo a)@1:1 & @1:1))"),
            ("ls >f &", "(program ((ls >f)@1:1 & @1:1))"),
            ("ls & echo next", "(program ((ls)@1:1 & @1:1) (echo next)@1:6)"),
            ("ls & >f", "(program ((ls)@1:1 & @1:1) (>f)@1:6)"),
            ("ls & >f echo done", "(program ((ls)@1:1 & @1:1) (echo done >f)@1:6)"),
            ("ls & 2>&1", "(program ((ls)@1:1 & @1:1) (2>&1)@1:6)"),
            ("echo a | b &", "(program ([(echo a) | (b)]@1:1 & @1:1))"),
            ("echo a && b &", "(program ((echo a)@1:1 && (b)@1:11 & @1:1))"),
            ("(echo a; echo b) &", "(program ((subshell (program (echo a)@1:2 (echo b)@1:10))@1:1 & @1:1))"),
            ("! false", "(program !(false)@1:1)"),
            ("! false && true || false", "(program (!(false)@1:1 && (true)@1:12 || (false)@1:20))"),
            ("! echo a | b", "(program ![(echo a) | (b)]@1:1)"),
            ("! ! true", "(program (true)@1:1)"),
            ("! ls | { read f; echo \"$f\"; }", "(program ![(ls) | (group (program (read f)@1:10 (echo <\"${f}\">)@1:18))]@1:1)"),
            ("ls | { read f; echo \"$f\"; }", "(program [(ls) | (group (program (read f)@1:8 (echo <\"${f}\">)@1:16))]@1:1)"),
            ("ls | (cd /tmp && ls)", "(program [(ls) | (subshell (program ((cd /tmp)@1:7 && (ls)@1:18)))]@1:1)"),
            ("(cd /tmp && ls)", "(program (subshell (program ((cd /tmp)@1:2 && (ls)@1:13)))@1:1)"),
            ("echo | f() { :; }", "(program [(echo) | (function f@1:8 (group (program (:)@1:14)))]@1:1)"),
            ("ls | time cat", "(program [(ls) | (time cat)]@1:1)"),
            ("echo a | b | c", "(program [(echo a) | (b) | (c)]@1:1)"),
            ("echo a |\\\n b | c", "(program [(echo a) | (b) | (c)]@1:1)"),
            (": >/dev/null; echo done", "(program (: >/dev/null)@1:1 (echo done)@1:15)"),
        ])
    }

    func testTime() throws {
        try expectTable([
            ("time", "(program (time nil)@1:1)"),
            ("time;", "(program (time nil)@1:1)"),
            ("time ls", "(program (time (ls)@1:6)@1:1)"),
            ("time -p ls", "(program (time -p (ls)@1:9)@1:1)"),
            ("time -- ls", "(program (time (ls)@1:9)@1:1)"),
            ("time -p -- ls", "(program (time -p (ls)@1:12)@1:1)"),
            ("time -- -p ls", "(program (time -p (ls)@1:12)@1:1)"),
            ("time -p -p ls", "(program (time -p (-p ls)@1:9)@1:1)"),
            ("time -- -- ls", "(program (time (-- ls)@1:9)@1:1)"),
            ("time time ls", "(program (time (time ls)@1:6)@1:1)"),
            ("time ls | wc -l", "(program (time [(ls) | (wc -l)]@1:6)@1:1)"),
            ("time { ls; }", "(program (time (group (program (ls)@1:8))@1:6)@1:1)"),
            ("time (ls)", "(program (time (subshell (program (ls)@1:7))@1:6)@1:1)"),
            ("time if true; then ls; fi", "(program (time (if (program (true)@1:9) then (program (ls)@1:20))@1:6)@1:1)"),
            ("time ! true", "(program (time !(true)@1:6)@1:1)"),
            ("! time true", "(program (time !(true)@1:8)@1:1)"),
            ("time -p ! ls", "(program (time -p !(ls)@1:9)@1:1)"),
            ("time ! ls | cat", "(program (time ![(ls) | (cat)]@1:6)@1:1)"),
            ("time ls &", "(program ((time (ls)@1:6)@1:1 & @1:1))"),
            ("time echo a >f", "(program (time (echo a >f)@1:6)@1:1)"),
            ("time f() { :; }", "(program (time (function f@1:6 (group (program (:)@1:12)))@1:6)@1:1)"),
            ("time coproc { :; }", "(program (time (coproc nil (group (program (:)@1:15)))@1:6)@1:1)"),
        ])
    }
}
