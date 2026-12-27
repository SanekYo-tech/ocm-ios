import XCTest
@testable import BashCore

// Checked against bash 5.2: each valid script parses to the tree shown, each invalid one
// fails with bash's message (what `bash -n` prints) at the place named.
final class ExtendedPatternTests: XCTestCase {
    /// The `extglob` option, as `bash -O extglob` has it.
    static let extglob = BashParserOptions(extendedGlobbing: true)

    /// `expectError` with the `extglob` option.
    private func expectPatternError(_ input: String, _ message: String, atLine: Int, column: Int,
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        try expectError(input, message, atLine: atLine, column: column, options: ExtendedPatternTests.extglob, file: file, line: line)
    }

    func testPatterns() throws {
        // With the `extglob` option, as bash was run with `-O extglob`; the trees were reviewed by hand.
        try expectTable([
            ("echo !(b)", "(program (echo \"!(b)\")@1:1)"),
            ("echo a!(b)", "(program (echo \"a!(b)\")@1:1)"),
            ("echo \"a\"!(b)", "(program (echo <\"a\"\"!(b)\">)@1:1)"),
            ("echo $x!(b)", "(program (echo <${x}\"!(b)\">)@1:1)"),
            ("echo x@(b)", "(program (echo \"x@(b)\")@1:1)"),
            ("echo @(b)", "(program (echo \"@(b)\")@1:1)"),
            ("echo a+(b)", "(program (echo \"a+(b)\")@1:1)"),
            ("echo a?(b)", "(program (echo \"a?(b)\")@1:1)"),
            ("echo a*(b)", "(program (echo \"a*(b)\")@1:1)"),
            ("echo @(a|b)c", "(program (echo \"@(a|b)c\")@1:1)"),
            ("echo @(a|b)c@(d)", "(program (echo \"@(a|b)c@(d)\")@1:1)"),
            ("echo @((a))", "(program (echo \"@((a))\")@1:1)"),
            ("echo @(a(b))", "(program (echo \"@(a(b))\")@1:1)"),
            ("echo @()", "(program (echo \"@()\")@1:1)"),
            ("echo @( )", "(program (echo \"@( )\")@1:1)"),
            ("echo @(a;b)", "(program (echo \"@(a;b)\")@1:1)"),
            ("echo @(a b)", "(program (echo \"@(a b)\")@1:1)"),
            ("echo @(a>b)", "(program (echo \"@(a>b)\")@1:1)"),
            ("echo @(\"a(b\")", "(program (echo <\"@\"\"(\"\"a(b\"\")\">)@1:1)"),
            ("echo @('a(b')", "(program (echo <\"@\"\"(\"'a(b'\")\">)@1:1)"),
            ("echo @(a\\(b)", "(program (echo \"@(a\\\\(b)\")@1:1)"),
            ("echo @(a$\\(b\\))", "(program (echo \"@(a$\\\\(b\\\\))\")@1:1)"),
            ("echo @($(echo a))", "(program (echo <\"@\"\"(\"$((program (echo a)@1:10))\")\">)@1:1)"),
            ("echo @(${x})", "(program (echo <\"@\"\"(\"${x}\")\">)@1:1)"),
            ("echo a@(b)c", "(program (echo \"a@(b)c\")@1:1)"),
            ("echo a?@(b)", "(program (echo \"a?@(b)\")@1:1)"),
            ("echo *@(txt|dat)", "(program (echo \"*@(txt|dat)\")@1:1)"),
            ("echo +@(a)", "(program (echo \"+@(a)\")@1:1)"),
            ("echo ?(a)", "(program (echo \"?(a)\")@1:1)"),
            ("echo @(a)|(b)", "(program [(echo \"@(a)\") | (subshell (program (b)@1:12))]@1:1)"),
            ("echo `a`@(b)", "(program (echo <`a`\"@(b)\">)@1:1)"),
            ("echo @(a)`b`", "(program (echo <\"@(a)\"`b`>)@1:1)"),
            ("echo @(a)$x", "(program (echo <\"@(a)\"${x}>)@1:1)"),
            ("echo $x@(b)", "(program (echo <${x}\"@(b)\">)@1:1)"),
            ("echo \"$x\"@(\"a\")", "(program (echo <\"${x}\"\"@\"\"(\"\"a\"\")\">)@1:1)"),
            ("echo a@(\"b\"c)", "(program (echo <\"a@\"\"(\"\"b\"c\")\">)@1:1)"),
            ("echo a@(b'c')", "(program (echo <\"a@\"\"(\"b'c'\")\">)@1:1)"),
            ("echo !!(b)", "(program (echo \"!!(b)\")@1:1)"),
            ("echo !(a)!(b)", "(program (echo \"!(a)!(b)\")@1:1)"),
            ("echo a!(b)!(c)", "(program (echo \"a!(b)!(c)\")@1:1)"),
            ("echo a@(!(b))", "(program (echo \"a@(!(b))\")@1:1)"),
            ("echo !(!(a))", "(program (echo \"!(!(a))\")@1:1)"),
            ("echo x!(a)@(!)", "(program (echo \"x!(a)@(!)\")@1:1)"),
            ("a=(@(b))", "(program (a=<\"(\"\"@(b)\"\")\">)@1:1)"),
            ("a=@(b)", "(program (a=\"@(b)\")@1:1)"),
            ("a=x!(b)", "(program (a=\"x!(b)\")@1:1)"),
            ("case x in @(a)) echo;; esac", "(program (case x(item \"@(a)\" (program (echo)@1:17) ;;))@1:1)"),
            ("case x in a+(b)) echo;; esac", "(program (case x(item \"a+(b)\" (program (echo)@1:18) ;;))@1:1)"),
            ("case x in x) echo @(a);; esac", "(program (case x(item x (program (echo \"@(a)\")@1:14) ;;))@1:1)"),
            ("for x in +(a); do :; done", "(program (for x in \"+(a)\" (program (:)@1:19))@1:1)"),
            ("for x in !(a); do :; done", "(program (for x in \"!(a)\" (program (:)@1:19))@1:1)"),
            ("for x in a!(b); do :; done", "(program (for x in \"a!(b)\" (program (:)@1:20))@1:1)"),
            ("[[ a == @(b) ]]", "(program [[ (a == \"@(b)\") ]]@1:1)"),
            ("[[ a == a!(b) ]]", "(program [[ (a == \"a!(b)\") ]]@1:1)"),
            ("[[ a =~ @(b) ]]", "(program [[ (a =~ \"@(b)\") ]]@1:1)"),
            ("[[ @(a) ]]", "(program [[ \"@(a)\" ]]@1:1)"),
            ("[[ a == @(a|b) && b == c ]]", "(program [[ ((a == \"@(a|b)\") && (b == c)) ]]@1:1)"),
            ("x=$(echo @(a))", "(program (x=$((program (echo \"@(a)\")@1:5)))@1:1)"),
            ("echo \"$(echo @(a))\"", "(program (echo <\"$((program (echo \"@(a)\")@1:9))\">)@1:1)"),
            ("echo `echo @(a)`", "(program (echo `echo @(a)`)@1:1)"),
            ("echo ${x:-@(a)}", "(program (echo ${x :-\"@(a)\"})@1:1)"),
            ("echo ${x:-a!(b)}", "(program (echo ${x :-\"a!(b)\"})@1:1)"),
            ("echo ${x/@(a)/b}", "(program (echo ${x /\"@(a)\"/b})@1:1)"),
            ("echo ${x/a/@(b)}", "(program (echo ${x /a/\"@(b)\"})@1:1)"),
            ("echo ${x:0:1@(b)}", "(program (echo ${x : 0:1@(b)})@1:1)"),
            ("echo ${a[@(b)]}", "(program (echo ${a[@(b)]})@1:1)"),
            ("echo ${a[!(b)]}", "(program (echo ${a[!(b)]})@1:1)"),
            ("echo @'(a)'", "(program (echo <\"@\"'(a)'>)@1:1)"),
            ("echo @( \\\na)", "(program (echo \"@( a)\")@1:1)"),
            ("echo @(\na)", "(program (echo \"@(\\na)\")@1:1)"),
            ("echo @(a\nb)", "(program (echo \"@(a\\nb)\")@1:1)"),
            ("echo !(*.txt)", "(program (echo \"!(*.txt)\")@1:1)"),
            ("echo !(a b)", "(program (echo \"!(a b)\")@1:1)"),
            ("echo @@(a)", "(program (echo \"@@(a)\")@1:1)"),
            ("echo @( @(a) )", "(program (echo \"@( @(a) )\")@1:1)"),
            ("echo a@@(b)", "(program (echo \"a@@(b)\")@1:1)"),
            ("echo a@((b))", "(program (echo \"a@((b))\")@1:1)"),
            ("echo @(a@(b))", "(program (echo \"@(a@(b))\")@1:1)"),
            ("echo -@(a)", "(program (echo \"-@(a)\")@1:1)"),
            ("echo --@(a)", "(program (echo \"--@(a)\")@1:1)"),
            ("echo x--@(a)", "(program (echo \"x--@(a)\")@1:1)"),
            ("echo @(a)-@(b)", "(program (echo \"@(a)-@(b)\")@1:1)"),
            ("f() { echo @(a); }", "(program (function f@1:1 (group (program (echo \"@(a)\")@1:7)))@1:1)"),
            ("alias x=@(a)", "(program (alias \"x=@(a)\")@1:1)"),
            ("let @(a)", "(program (let \"@(a)\")@1:1)"),
            ("time @(a)", "(program (time (\"@(a)\")@1:6)@1:1)"),
            ("coproc @(a)", "(program (coproc nil (group (program (\"@(a)\")@1:8)))@1:1)"),
            ("echo | @(a)", "(program [(echo) | (\"@(a)\")]@1:1)"),
            ("echo && @(a)", "(program ((echo)@1:1 && (\"@(a)\")@1:9))"),
            ("! @(a)", "(program !(\"@(a)\")@1:1)"),
            ("echo a|@(b)", "(program [(echo a) | (\"@(b)\")]@1:1)"),
            ("printf '[%s]' *.@(txt|dat); echo; printf '[%s]' !(b*).txt; echo; printf '[%s]' +(a|b).txt; echo; printf '[%s]' ?(a).txt; echo", "(program (printf <'[%s]'> \"*.@(txt|dat)\")@1:1 (echo)@1:29 (printf <'[%s]'> \"!(b*).txt\")@1:35 (echo)@1:60 (printf <'[%s]'> \"+(a|b).txt\")@1:66 (echo)@1:92 (printf <'[%s]'> \"?(a).txt\")@1:98 (echo)@1:122)"),
            ("shopt -p extglob; case foo in @(foo|bar)) echo eg;; esac; case foo in f+(o)) echo plus;; esac; case foo in ?(foo)) echo opt;; esac; case bar in !(foo)) echo not-foo;; esac; case baz in *(a)) echo star-a;; *) echo star-default;; esac", "(program (shopt -p extglob)@1:1 (case foo(item \"@(foo|bar)\" (program (echo eg)@1:43) ;;))@1:19 (case foo(item \"f+(o)\" (program (echo plus)@1:78) ;;))@1:59 (case foo(item \"?(foo)\" (program (echo opt)@1:116) ;;))@1:96 (case bar(item \"!(foo)\" (program (echo not-foo)@1:153) ;;))@1:133 (case baz(item \"*(a)\" (program (echo star-a)@1:192) ;;) (item \"*\" (program (echo star-default)@1:209) ;;))@1:174)"),
        ], options: ExtendedPatternTests.extglob)
    }

    func testErrors() throws {
        try expectPatternError("echo @(a)b)", "syntax error near unexpected token `)'", atLine: 1, column: 11)
        try expectPatternError("echo @(a", "unexpected EOF while looking for matching `)'", atLine: 1, column: 7)
        try expectPatternError("echo @(a<(b)", "unexpected EOF while looking for matching `)'", atLine: 1, column: 7)
        try expectPatternError("echo @(a\\)(b)", "unexpected EOF while looking for matching `)'", atLine: 1, column: 7)
        try expectPatternError("echo [a](b)", "syntax error near unexpected token `('", atLine: 1, column: 9)
        try expectPatternError("echo ! (b)", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectPatternError("echo !(b)!(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 11)
        try expectPatternError("echo a!(b", "unexpected EOF while looking for matching `)'", atLine: 1, column: 8)
        try expectPatternError("echo a@(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 8)
        try expectPatternError("echo !(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 7)
        try expectPatternError("echo @(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 7)
        try expectPatternError("echo a@(b))", "syntax error near unexpected token `)'", atLine: 1, column: 11)
        try expectPatternError("echo ((a))", "syntax error near unexpected token `('", atLine: 1, column: 7)
        try expectPatternError("echo a=(b)", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectPatternError("echo @(a\\", "unexpected EOF while looking for matching `)'", atLine: 1, column: 7)
        try expectPatternError("echo !+-(a)", "syntax error near unexpected token `('", atLine: 1, column: 9)
        try expectPatternError("echo @\\(a)", "syntax error near unexpected token `)'", atLine: 1, column: 10)
        try expectPatternError("echo @(a\"", "unexpected EOF while looking for matching `\"'", atLine: 1, column: 9)
        try expectPatternError("echo @(a`", "unexpected EOF while looking for matching ``'", atLine: 1, column: 9)
    }

    func testWithoutTheOption() throws {
        try expectError("echo !(b)", "syntax error near unexpected token `('", atLine: 1, column: 7)
        try expectError("echo x@(b)", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("echo *@(txt|dat)", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("case foo in @(foo|bar)) echo eg;; esac", "syntax error near unexpected token `('", atLine: 1, column: 14)
        try expectError("echo a@(\"b\")", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("echo $x@(\"a\")", "syntax error near unexpected token `('", atLine: 1, column: 9)
    }
}
