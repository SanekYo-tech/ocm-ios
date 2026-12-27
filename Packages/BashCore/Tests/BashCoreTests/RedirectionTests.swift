import XCTest
@testable import BashCore

// Checked against bash 5.2: each valid script parses to the tree shown, each invalid one
// fails with bash's message (what `bash -n` prints) at the place named.
final class RedirectionTests: XCTestCase {
    func testForms() throws {
        try expectTable([
            ("export a=(x)", "(program (export <\"(\"x\")\">)@1:1)"),
            ("export a=(x y)", "(program (export <\"(\"x\" \"y\")\">)@1:1)"),
            ("declare a=(x y)", "(program (declare <\"(\"x\" \"y\")\">)@1:1)"),
            ("typeset a=(x y)", "(program (typeset <\"(\"x\" \"y\")\">)@1:1)"),
            ("readonly a=(x y)", "(program (readonly <\"(\"x\" \"y\")\">)@1:1)"),
            ("local a=(x y)", "(program (local <\"(\"x\" \"y\")\">)@1:1)"),
            ("export a=(x) b=1", "(program (export <\"(\"x\")\"> b=1)@1:1)"),
            ("export -r a=(x)", "(program (export -r <\"(\"x\")\">)@1:1)"),
            ("declare -a a=(x)", "(program (declare -a <\"(\"x\")\">)@1:1)"),
            ("local a=(x) b", "(program (local <\"(\"x\")\"> b)@1:1)"),
            ("export a+=(x)", "(program (export <\"(\"x\")\">)@1:1)"),
            ("export -g a=(x)", "(program (export -g <\"(\"x\")\">)@1:1)"),
            ("declare -a a=(1 2) b=(3)", "(program (declare -a <\"(\"1\" \"2\")\"> <\"(\"3\")\">)@1:1)"),
            ("export \"a=(x)\"", "(program (export <\"a=(x)\">)@1:1)"),
            ("a=(x)y", "(program (a=<\"(\"x\")\"y>)@1:1)"),
            ("a=(x)y=z", "(program (a=<\"(\"x\")\"y=z>)@1:1)"),
            ("a=(x) y", "(program (a=<\"(\"x\")\"> y)@1:1)"),
            ("a=(x)y b", "(program (a=<\"(\"x\")\"y> b)@1:1)"),
            ("export a=(x)y", "(program (export <\"(\"x\")\"y>)@1:1)"),
            ("{fd}>f", "(program ({fd}>f)@1:1)"),
            ("{fd}> f", "(program ({fd}>f)@1:1)"),
            ("echo {fd}>f", "(program (echo {fd}>f)@1:1)"),
            ("{a}>f", "(program ({a}>f)@1:1)"),
            ("echo {a}>f", "(program (echo {a}>f)@1:1)"),
            ("{1}>f", "(program (\"{1}\" >f)@1:1)"),
            ("echo {1}>f", "(program (echo \"{1}\" >f)@1:1)"),
            ("{a-b}>f", "(program (\"{a-b}\" >f)@1:1)"),
            ("echo {a-b}>f", "(program (echo \"{a-b}\" >f)@1:1)"),
            ("{a b}>f", "(program (\"{a\" \"b}\" >f)@1:1)"),
            ("echo {a}>f", "(program (echo {a}>f)@1:1)"),
            ("exec {fd}< /dev/null", "(program (exec {fd}</dev/null)@1:1)"),
            ("echo a {x}2>f", "(program (echo a \"{x}2\" >f)@1:1)"),
            ("echo a 2{x}>f", "(program (echo a \"2{x}\" >f)@1:1)"),
            ("{x}<&-", "(program ({x}<&-)@1:1)"),
            ("{x}>&-", "(program ({x}>&-)@1:1)"),
            ("{x}>>f", "(program ({x}>>f)@1:1)"),
            ("{x}<<<x", "(program ({x}<<<x)@1:1)"),
            ("{x}< <(ls)", "(program ({x}<<((program (ls)@1:8)))@1:1)"),
            ("echo 2>&1-", "(program (echo 2>&1-)@1:1)"),
            ("echo a 2>& 1-", "(program (echo a 2>&1-)@1:1)"),
            ("echo a 2<&3-", "(program (echo a 2<&3-)@1:1)"),
            ("echo -2>f", "(program (echo -2 >f)@1:1)"),
            ("echo \"2\">f", "(program (echo <\"2\"> >f)@1:1)"),
            ("echo 2x>f", "(program (echo 2x >f)@1:1)"),
            ("echo a<>f", "(program (echo a <>f)@1:1)"),
            ("echo a >|f", "(program (echo a >|f)@1:1)"),
            ("echo a <&-", "(program (echo a <&-)@1:1)"),
            ("echo a >&-", "(program (echo a >&-)@1:1)"),
            ("echo a 10>&3", "(program (echo a 10>&3)@1:1)"),
            ("echo a &>f", "(program (echo a &>f)@1:1)"),
            ("echo a &>>f", "(program (echo a &>>f)@1:1)"),
            ("echo a >f 2>&1 &>g", "(program (echo a >f 2>&1 &>g)@1:1)"),
            ("ls >f &>g", "(program (ls >f &>g)@1:1)"),
            (">f", "(program (>f)@1:1)"),
            ("2>f", "(program (2>f)@1:1)"),
            ("echo a >f#c", "(program (echo a >\"f#c\")@1:1)"),
            ("echo a >\"f g\"", "(program (echo a ><\"f g\">)@1:1)"),
            ("echo a >$f", "(program (echo a >${f})@1:1)"),
            ("echo a >f 2>&1", "(program (echo a >f 2>&1)@1:1)"),
            ("echo a >f 2>&1 3<&1", "(program (echo a >f 2>&1 3<&1)@1:1)"),
            ("echo a 0>f", "(program (echo a 0>f)@1:1)"),
            ("echo a 00>f", "(program (echo a 0>f)@1:1)"),
            ("echo a 1>f", "(program (echo a 1>f)@1:1)"),
            ("echo a 9>f", "(program (echo a 9>f)@1:1)"),
            ("echo a 10>f", "(program (echo a 10>f)@1:1)"),
            ("echo a 2147483647>f", "(program (echo a 2147483647>f)@1:1)"),
            ("echo a 123456789012>f", "(program (echo a 123456789012 >f)@1:1)"),
            ("echo a 1 >>f", "(program (echo a 1 >>f)@1:1)"),
            ("echo a 1<<EOF\nb\nEOF", "(program (echo a 1<<EOF{b\\n})@1:1)"),
            ("echo a 1<<<x", "(program (echo a 1<<<x)@1:1)"),
            ("echo a 1< <(ls)", "(program (echo a 1<<((program (ls)@1:13)))@1:1)"),
            ("echo a 1<>f", "(program (echo a 1<>f)@1:1)"),
            ("echo a 1>|f", "(program (echo a 1>|f)@1:1)"),
            ("echo a 1>&2", "(program (echo a 1>&2)@1:1)"),
            ("echo a 1<&2", "(program (echo a 1<&2)@1:1)"),
            ("echo a 1>&-", "(program (echo a 1>&-)@1:1)"),
            ("echo a 1<&-", "(program (echo a 1<&-)@1:1)"),
            ("echo a 1>&1-", "(program (echo a 1>&1-)@1:1)"),
            ("echo a 1<&1-", "(program (echo a 1<&1-)@1:1)"),
            ("echo a 1&>f", "(program (echo a 1 &>f)@1:1)"),
            ("echo a 1&>>f", "(program (echo a 1 &>>f)@1:1)"),
            ("echo a 1{fd}>f", "(program (echo a \"1{fd}\" >f)@1:1)"),
            ("echo a >|f 2>&1", "(program (echo a >|f 2>&1)@1:1)"),
            ("echo a >|f 2>&1 3>&1", "(program (echo a >|f 2>&1 3>&1)@1:1)"),
            ("echo a >f 2>&1 3>&1 4>&1", "(program (echo a >f 2>&1 3>&1 4>&1)@1:1)"),
            ("echo a >f 2>&1 3>&2 4>&3", "(program (echo a >f 2>&1 3>&2 4>&3)@1:1)"),
            ("echo a >f 2>&1 3>&2 4>&3 5>&4", "(program (echo a >f 2>&1 3>&2 4>&3 5>&4)@1:1)"),
            ("alias a=(x)", "(program (alias <\"(\"x\")\">)@1:1)"),
            ("let a=(x)", "(program (let <\"(\"x\")\">)@1:1)"),
            ("export -r a=(x)", "(program (export -r <\"(\"x\")\">)@1:1)"),
            ("export -g a=(x)", "(program (export -g <\"(\"x\")\">)@1:1)"),
            ("declare -a a=(x)", "(program (declare -a <\"(\"x\")\">)@1:1)"),
            ("declare -a a=(1 2) b=(3)", "(program (declare -a <\"(\"1\" \"2\")\"> <\"(\"3\")\">)@1:1)"),
            ("export a=(x) b=(y)", "(program (export <\"(\"x\")\"> <\"(\"y\")\">)@1:1)"),
            ("declare x a=(y)", "(program (declare x <\"(\"y\")\">)@1:1)"),
            ("export \"a\" a=(x)", "(program (export <\"a\"> <\"(\"x\")\">)@1:1)"),
            ("export a=1 a=(x)", "(program (export a=1 <\"(\"x\")\">)@1:1)"),
            ("declare -f a=(x)", "(program (declare -f <\"(\"x\")\">)@1:1)"),
            ("readonly -- a=(x)", "(program (readonly -- <\"(\"x\")\">)@1:1)"),
            ("export -- a=(x)", "(program (export -- <\"(\"x\")\">)@1:1)"),
            ("export -p a=(x)", "(program (export -p <\"(\"x\")\">)@1:1)"),
            ("declare +x a=(x)", "(program (declare +x <\"(\"x\")\">)@1:1)"),
            ("{fd}< <(echo)", "(program ({fd}<<((program (echo)@1:9)))@1:1)"),
            ("{fd}> >(echo)", "(program ({fd}>>((program (echo)@1:9)))@1:1)"),
        ])
    }

    func testRedirectionErrors() throws {
        try expectError("echo a 2>&&1", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("echo a >|", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("echo a >&", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("echo a <&", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("echo a >>", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("echo a <>", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("echo a <", "syntax error near unexpected token `newline'", atLine: 1, column: 9)
        try expectError("echo a >", "syntax error near unexpected token `newline'", atLine: 1, column: 9)
        try expectError("echo a 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("echo a 2>&", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("echo a &>", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("echo a &>>", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("echo a <<", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("echo a <<<", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("echo a 2>&1 3>&2 4>&", "syntax error near unexpected token `newline'", atLine: 1, column: 21)
        try expectError("echo a {x}>", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("echo a >#c", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("echo a 2>#c", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("echo a >#c\necho b\n", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("echo a >>#c", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("echo a 2>&#c", "syntax error near unexpected token `newline'", atLine: 1, column: 13)
        try expectError("echo a {x}>#c", "syntax error near unexpected token `newline'", atLine: 1, column: 14)
        try expectError("echo a <<#c", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("echo a <<<#", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("echo a 1>>>", "syntax error near unexpected token `>'", atLine: 1, column: 11)
        try expectError("echo a 1>|>", "syntax error near unexpected token `>'", atLine: 1, column: 11)
        try expectError("echo a 1<>>", "syntax error near unexpected token `>'", atLine: 1, column: 11)
        try expectError("echo a 1>>|", "syntax error near unexpected token `|'", atLine: 1, column: 11)
        try expectError("echo a 1<>", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("echo a 1>&", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("echo a 1<&", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("echo a 1<<", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("echo a 1<<<", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("echo a 1<(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 9)
        try expectError("echo a 1>(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 9)
        try expectError("echo a 1{fd}>", "syntax error near unexpected token `newline'", atLine: 1, column: 14)
        try expectError("echo a 1>>", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("echo a 1>", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("echo a 1<", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("echo a 1<>&", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("echo a >f >", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("echo a >f 2>&1 3>&2 4>&", "syntax error near unexpected token `newline'", atLine: 1, column: 24)
        try expectError("echo a=(x", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("a=(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 3)
        try expectError("a=(x", "unexpected EOF while looking for matching `)'", atLine: 1, column: 3)
        try expectError("a=(a|b)", "syntax error near unexpected token `|'", atLine: 1, column: 5)
        try expectError("a=(a;b)", "syntax error near unexpected token `;'", atLine: 1, column: 5)
        try expectError("a=(a&b)", "syntax error near unexpected token `&'", atLine: 1, column: 5)
        try expectError("a=(a<b)", "syntax error near unexpected token `<'", atLine: 1, column: 5)
        try expectError("a=(a>b)", "syntax error near unexpected token `>'", atLine: 1, column: 5)
        try expectError("a=(a b", "unexpected EOF while looking for matching `)'", atLine: 1, column: 3)
        try expectError("a=(\"x", "unexpected EOF while looking for matching `\"'", atLine: 1, column: 4)
        try expectError("a=('x", "unexpected EOF while looking for matching `''", atLine: 1, column: 4)
        try expectError("a=$(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 3)
        try expectError("a=($((1)", "unexpected EOF while looking for matching `)'", atLine: 1, column: 4)
        try expectError("a=(${x", "unexpected EOF while looking for matching `}'", atLine: 1, column: 5)
        try expectError("a=(>(a)", "unexpected EOF while looking for matching `)'", atLine: 1, column: 3)
        try expectError("export a=(x", "unexpected EOF while looking for matching `)'", atLine: 1, column: 10)
        try expectError("echo a=(x) b=(y)", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("echo a=1 a=(x)", "syntax error near unexpected token `('", atLine: 1, column: 12)
        try expectError("echo a=(x", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("export a=(x", "unexpected EOF while looking for matching `)'", atLine: 1, column: 10)
        try expectError("alias a=(x", "unexpected EOF while looking for matching `)'", atLine: 1, column: 9)
        try expectError("echo export a=(x)", "syntax error near unexpected token `('", atLine: 1, column: 15)
    }
}
