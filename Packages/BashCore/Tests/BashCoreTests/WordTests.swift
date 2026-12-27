import XCTest
@testable import BashCore

final class WordTests: XCTestCase {
    func testANSICQuoting() throws {
        try expectTable([
            ("echo $'a\\tb'", "(program (echo $'a\\tb')@1:1)"),
            ("echo $'a\\nb'", "(program (echo $'a\\nb')@1:1)"),
            ("echo $'a\\\\b'", "(program (echo $'a\\\\b')@1:1)"),
            ("echo $'\\\\'", "(program (echo $'\\\\')@1:1)"),
            ("echo $'\\''", "(program (echo $'\\'')@1:1)"),
            ("echo $'\\\"'", "(program (echo $'\"')@1:1)"),
            ("echo $'\\?'", "(program (echo $'?')@1:1)"),
            ("echo $'\\a\\b\\e\\E\\f\\r\\v'", "(program (echo $'\\x07\\x08\\x1b\\x1b\\x0c\\r\\x0b')@1:1)"),
            ("echo $'\\101'", "(program (echo $'A')@1:1)"),
            ("echo $'\\0101'", "(program (echo $'\\x081')@1:1)"),
            ("echo $'\\1'", "(program (echo $'\\x01')@1:1)"),
            ("echo $'\\7'", "(program (echo $'\\x07')@1:1)"),
            ("echo $'\\8'", "(program (echo $'\\\\8')@1:1)"),
            ("echo $'\\777'", "(program (echo $'\\u{ff}')@1:1)"),
            ("echo $'\\x41'", "(program (echo $'A')@1:1)"),
            ("echo $'\\x4'", "(program (echo $'\\x04')@1:1)"),
            ("echo $'\\x'", "(program (echo $'\\\\x')@1:1)"),
            ("echo $'\\xGG'", "(program (echo $'\\\\xGG')@1:1)"),
            ("echo $'\\xff'", "(program (echo $'\\u{ff}')@1:1)"),
            ("echo $'\\u00e9'", "(program (echo $'\\u{e9}')@1:1)"),
            ("echo $'\\U0001F600'", "(program (echo $'\\u{1f600}')@1:1)"),
            ("echo $'\\U110000'", "(program (echo $'\\\\U110000')@1:1)"),
            ("echo $'\\ud800'", "(program (echo $'\\\\ud800')@1:1)"),
            ("echo $'\\cA'", "(program (echo $'\\x01')@1:1)"),
            ("echo $'\\ca'", "(program (echo $'\\x01')@1:1)"),
            ("echo $'\\c?'", "(program (echo $'\\x7f')@1:1)"),
            ("echo $'\\c@'", "(program (echo $'\\x00')@1:1)"),
            ("echo $'\\c'", "(program (echo $'\\\\c')@1:1)"),
            ("echo $'\\q'", "(program (echo $'\\\\q')@1:1)"),
            ("echo $'\\.'", "(program (echo $'\\\\.')@1:1)"),
            ("echo $'a\\'b'", "(program (echo $'a\\'b')@1:1)"),
            ("echo $'a$b'", "(program (echo $'a$b')@1:1)"),
            ("echo $'a\\$b'", "(program (echo $'a\\\\$b')@1:1)"),
            ("echo $'a`b'", "(program (echo $'a`b')@1:1)"),
            ("echo $\"x\"", "(program (echo <\"x\">)@1:1)"),
            ("echo $\"a b\"", "(program (echo <\"a b\">)@1:1)"),
            ("echo $\"a\\tb\"", "(program (echo <\"a\\\\tb\">)@1:1)"),
            ("echo $\"a\\$b\"", "(program (echo <\"a$b\">)@1:1)"),
            ("echo $\"a\\\"b\"", "(program (echo <\"a\\\"b\">)@1:1)"),
            ("echo \"$'a\\tb'\"", "(program (echo <\"$'a\\\\tb'\">)@1:1)"),
        ])
    }

    func testArithmetic() throws {
        try expectTable([
            ("echo $((1+2*3))", "(program (echo $(( 1+2*3 )))@1:1)"),
            ("echo $(( 1 + 2 ))", "(program (echo $(( 1 + 2 )))@1:1)"),
            ("echo $(())", "(program (echo $((  )))@1:1)"),
            ("echo $(( ))", "(program (echo $((  )))@1:1)"),
            ("echo $(( (1) ))", "(program (echo $(( (1) )))@1:1)"),
            ("echo $((a[i]))", "(program (echo $(( a[i] )))@1:1)"),
            ("echo $((1 + (2 * 3)))", "(program (echo $(( 1 + (2 * 3) )))@1:1)"),
            ("echo $(( $(echo 1) + 1 ))", "(program (echo $(( $(echo 1) + 1 )))@1:1)"),
            ("echo $((`echo 1`))", "(program (echo $(( `echo 1` )))@1:1)"),
            ("echo $[1+1]", "(program (echo $(( 1+1 )))@1:1)"),
            ("echo $[x]", "(program (echo $(( x )))@1:1)"),
            ("((0))", "(program (( 0 ))@1:1)"),
            ("(( 1 ))", "(program (( 1 ))@1:1)"),
            ("((\n1+1\n))", "(program (( 1+1 ))@1:1)"),
            ("(( 1 ); echo; )", "(program (subshell (program (subshell (program (1)@1:4))@1:2 (echo)@1:9))@1:1)"),
            ("echo $( (echo x) )", "(program (echo $((program (subshell (program (echo x)@1:10))@1:9)))@1:1)"),
            ("echo $(( (a) ) )", "(program (echo $((program (subshell (program (subshell (program (a)@1:11))@1:10))@1:8)))@1:1)"),
            ("echo $((1+1) )", "(program (echo $((program (subshell (program (1+1)@1:9))@1:8)))@1:1)"),
        ])
    }

    func testCommandSubstitution() throws {
        try expectTable([
            ("echo $(echo hi)", "(program (echo $((program (echo hi)@1:8)))@1:1)"),
            ("echo $(echo $(echo nested))", "(program (echo $((program (echo $((program (echo nested)@1:15)))@1:8)))@1:1)"),
            ("var=$(case $1 in a) echo 1;; *) echo 2;; esac)",
             "(program (var=$((program (case ${1}(item a (program (echo 1)@1:21) ;;) (item \"*\" (program (echo 2)@1:33) ;;))@1:7)))@1:1)"),
            ("echo $(ls | wc)", "(program (echo $((program [(ls) | (wc)]@1:8)))@1:1)"),
            ("echo $(exit 3)", "(program (echo $((program (exit 3)@1:8)))@1:1)"),
            ("echo \"$(echo \"a b\")\"", "(program (echo <\"$((program (echo <\"a b\">)@1:9))\">)@1:1)"),
            ("echo \"${x:-$(echo y)}\"", "(program (echo <\"${x :-$((program (echo y)@1:14))}\">)@1:1)"),
            ("echo $(printf '%s' a)b", "(program (echo <$((program (printf <'%s'> a)@1:8))b>)@1:1)"),
            ("echo $(cat <<EOF\nbody\nEOF\n)", "(program (echo $((program (cat <<EOF{body\\n})@1:8)))@1:1)"),
            ("echo \"[$(cat <<EOF; echo hi)]\"\nbody\nEOF\necho after",
             "(program (echo <\"[$((program (cat <<EOF{body\\n})@1:10 (echo hi)@1:21))]\">)@1:1) (echo after)@4:1)"),
        ])
    }

    func testBackticks() throws {
        try expectTable([
            ("echo `date`", "(program (echo `date`)@1:1)"),
            ("echo `echo \\`inner\\``", "(program (echo `echo \\`inner\\``)@1:1)"),
            ("echo a`b`c", "(program (echo <a`b`c>)@1:1)"),
            ("echo \"`echo \\\"x\\\"`\"", "(program (echo <\"`echo \\\"x\\\"`\">)@1:1)"),
            ("echo `echo a\\nb`", "(program (echo `echo a\\nb`)@1:1)"),
            ("echo `echo \\$x`", "(program (echo `echo \\$x`)@1:1)"),
        ])
    }

    func testProcessSubstitution() throws {
        try expectTable([
            ("<(cmd)", "(program (<((program (cmd)@1:3)))@1:1)"),
            (">(cmd)", "(program (" + ">(" + "((program (cmd)@1:3)))" + "@1:1)"),
            ("x=<(cmd)", "(program (x=<((program (cmd)@1:5)))@1:1)"),
            ("echo pre<(echo x)", "(program (echo <pre<((program (echo x)@1:11))>)@1:1)"),
            ("echo \"<(cmd)\"", "(program (echo <\"<(cmd)\">)@1:1)"),
            ("diff <(sort a) <(sort b)", "(program (diff <((program (sort a)@1:8)) <((program (sort b)@1:18)))@1:1)"),
            ("cat < <(echo hi)", "(program (cat <<((program (echo hi)@1:9)))@1:1)"),
            ("echo x< <(cat)", "(program (echo x <<((program (cat)@1:11)))@1:1)"),
        ])
    }
}
