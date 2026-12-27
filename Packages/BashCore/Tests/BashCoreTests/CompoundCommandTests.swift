import XCTest
@testable import BashCore

// Checked against bash 5.2: each valid script parses to the tree shown, each invalid one
// fails with bash's message (what `bash -n` prints) at the place named.
final class CompoundCommandTests: XCTestCase {
    func testIf() throws {
        try expectTable([
            ("if true; echo; then echo; fi", "(program (if (program (true)@1:4 (echo)@1:10) then (program (echo)@1:21))@1:1)"),
            ("if (( )); then :; fi", "(program (if (program ((  ))@1:4) then (program (:)@1:16))@1:1)"),
            ("if time; then :; fi", "(program (if (program (time nil)@1:4) then (program (:)@1:15))@1:1)"),
            ("if true; then echo a; fi", "(program (if (program (true)@1:4) then (program (echo a)@1:15))@1:1)"),
            ("if true; then echo a; else echo c; fi", "(program (if (program (true)@1:4) then (program (echo a)@1:15) else (program (echo c)@1:28))@1:1)"),
            ("if true; then echo a; elif false; then echo b; else echo c; fi", "(program (if (program (true)@1:4) then (program (echo a)@1:15) elif (program (false)@1:28) then (program (echo b)@1:40) else (program (echo c)@1:53))@1:1)"),
            ("if true; then echo a\nelif false; then echo b\nelse echo c\nfi", "(program (if (program (true)@1:4) then (program (echo a)@1:15) elif (program (false)@2:6) then (program (echo b)@2:18) else (program (echo c)@3:6))@1:1)"),
            ("if true; then echo a\nelse echo c\nfi", "(program (if (program (true)@1:4) then (program (echo a)@1:15) else (program (echo c)@2:6))@1:1)"),
            ("if true; then\necho a\nfi", "(program (if (program (true)@1:4) then (program (echo a)@2:1))@1:1)"),
            ("if true; then echo a; fi\necho b", "(program (if (program (true)@1:4) then (program (echo a)@1:15))@1:1 (echo b)@2:1)"),
            ("if true; then echo a; fi >f", "(program (if (program (true)@1:4) then (program (echo a)@1:15))@1:1 >f)"),
            ("if ls | grep q; then echo; fi", "(program (if (program [(ls) | (grep q)]@1:4) then (program (echo)@1:22))@1:1)"),
            ("if true && false; then echo; fi", "(program (if (program ((true)@1:4 && (false)@1:12)) then (program (echo)@1:24))@1:1)"),
            ("if ! true; then echo; fi", "(program (if (program !(true)@1:4) then (program (echo)@1:17))@1:1)"),
            ("if true; then if false; then echo; fi; fi", "(program (if (program (true)@1:4) then (program (if (program (false)@1:18) then (program (echo)@1:30))@1:15))@1:1)"),
            ("if true; then echo a; elif false; then echo b; fi", "(program (if (program (true)@1:4) then (program (echo a)@1:15) elif (program (false)@1:28) then (program (echo b)@1:40))@1:1)"),
            ("if true; then echo a; else if false; then echo b; fi; fi", "(program (if (program (true)@1:4) then (program (echo a)@1:15) else (program (if (program (false)@1:31) then (program (echo b)@1:43))@1:28))@1:1)"),
            ("if (true); then echo; fi", "(program (if (program (subshell (program (true)@1:5))@1:4) then (program (echo)@1:17))@1:1)"),
            ("if { true; }; then echo; fi", "(program (if (program (group (program (true)@1:6))@1:4) then (program (echo)@1:20))@1:1)"),
            ("if true | false; then echo; fi", "(program (if (program [(true) | (false)]@1:4) then (program (echo)@1:23))@1:1)"),
            ("if true; then echo; fi 2>&1", "(program (if (program (true)@1:4) then (program (echo)@1:15))@1:1 2>&1)"),
            ("if true; then echo; fi | cat", "(program [(if (program (true)@1:4) then (program (echo)@1:15)) | (cat)]@1:1)"),
            ("if true; then echo; fi && echo", "(program ((if (program (true)@1:4) then (program (echo)@1:15))@1:1 && (echo)@1:27))"),
            ("if true; then echo; fi &", "(program ((if (program (true)@1:4) then (program (echo)@1:15))@1:1 & @1:1))"),
            ("if true; then echo; fi;", "(program (if (program (true)@1:4) then (program (echo)@1:15))@1:1)"),
            ("if true; then echo; fi #c", "(program (if (program (true)@1:4) then (program (echo)@1:15))@1:1)"),
            ("if true; then echo; fi #c\necho", "(program (if (program (true)@1:4) then (program (echo)@1:15))@1:1 (echo)@2:1)"),
            ("if true\nthen echo\nfi", "(program (if (program (true)@1:4) then (program (echo)@2:6))@1:1)"),
            ("if true; then\n  echo a\n  echo b\nfi", "(program (if (program (true)@1:4) then (program (echo a)@2:3 (echo b)@3:3))@1:1)"),
            ("if true; then echo a; elif false; then echo b; elif true; then echo c; fi", "(program (if (program (true)@1:4) then (program (echo a)@1:15) elif (program (false)@1:28) then (program (echo b)@1:40) elif (program (true)@1:53) then (program (echo c)@1:64))@1:1)"),
            ("if time true; then echo; fi", "(program (if (program (time (true)@1:9)@1:4) then (program (echo)@1:20))@1:1)"),
            ("if true; then time echo; fi", "(program (if (program (true)@1:4) then (program (time (echo)@1:20)@1:15))@1:1)"),
            ("if coproc true; then echo; fi", "(program (if (program (coproc nil (group (program (true)@1:11)))@1:4) then (program (echo)@1:22))@1:1)"),
            ("if f() { :; }; then echo; fi", "(program (if (program (function f@1:4 (group (program (:)@1:10)))@1:4) then (program (echo)@1:21))@1:1)"),
            ("if [[ a ]]; then echo; fi", "(program (if (program [[ a ]]@1:4) then (program (echo)@1:18))@1:1)"),
            ("if ((1)); then echo; fi", "(program (if (program (( 1 ))@1:4) then (program (echo)@1:16))@1:1)"),
            ("if ! ! true; then echo; fi", "(program (if (program (true)@1:4) then (program (echo)@1:19))@1:1)"),
            ("if ! true | false; then echo; fi", "(program (if (program ![(true) | (false)]@1:4) then (program (echo)@1:25))@1:1)"),
            ("if true; then echo a\nelif false; then echo b\nelif true; then echo c\nelse echo d\nfi", "(program (if (program (true)@1:4) then (program (echo a)@1:15) elif (program (false)@2:6) then (program (echo b)@2:18) elif (program (true)@3:6) then (program (echo c)@3:17) else (program (echo d)@4:6))@1:1)"),
            ("if :; then :; else :; fi", "(program (if (program (:)@1:4) then (program (:)@1:12) else (program (:)@1:20))@1:1)"),
            ("if true; then echo; fi <<<x", "(program (if (program (true)@1:4) then (program (echo)@1:15))@1:1 <<<x)"),
            ("if true; then echo; fi {fd}>f", "(program (if (program (true)@1:4) then (program (echo)@1:15))@1:1 {fd}>f)"),
            ("if true; then echo; fi 2>err", "(program (if (program (true)@1:4) then (program (echo)@1:15))@1:1 2>err)"),
            ("if true; then echo; fi <f", "(program (if (program (true)@1:4) then (program (echo)@1:15))@1:1 <f)"),
            ("if true; then echo; fi >f 2>&1", "(program (if (program (true)@1:4) then (program (echo)@1:15))@1:1 >f 2>&1)"),
            ("if true; then echo; fi & echo", "(program ((if (program (true)@1:4) then (program (echo)@1:15))@1:1 & @1:1) (echo)@1:26)"),
            ("if true; then echo; fi; echo", "(program (if (program (true)@1:4) then (program (echo)@1:15))@1:1 (echo)@1:25)"),
            ("if true; then echo; fi || echo", "(program ((if (program (true)@1:4) then (program (echo)@1:15))@1:1 || (echo)@1:27))"),
            ("if true; then echo; fi |& cat", "(program [(if (program (true)@1:4) then (program (echo)@1:15)) |& (cat)]@1:1)"),
        ])
    }

    func testIfErrors() throws {
        try expectError("if true; then; fi", "syntax error near unexpected token `;'", atLine: 1, column: 14)
        try expectError("if true; then fi", "syntax error near unexpected token `fi'", atLine: 1, column: 15)
        try expectError("if true; then\nfi", "syntax error near unexpected token `fi'", atLine: 2, column: 1)
        try expectError("if true; then\n  # comment\nfi", "syntax error near unexpected token `fi'", atLine: 3, column: 1)
        try expectError("if true; then echo; else\nfi", "syntax error near unexpected token `fi'", atLine: 2, column: 1)
        try expectError("if true; then echo; elif false; then\nfi", "syntax error near unexpected token `fi'", atLine: 2, column: 1)
        try expectError("if true; then echo; else; echo; fi", "syntax error near unexpected token `;'", atLine: 1, column: 25)
        try expectError("if true; then echo a; else echo b; else echo c; fi", "syntax error near unexpected token `else'", atLine: 1, column: 36)
        try expectError("if true; then echo; done", "syntax error near unexpected token `done'", atLine: 1, column: 21)
        try expectError("if true; then echo; esac", "syntax error near unexpected token `esac'", atLine: 1, column: 21)
        try expectError("if true; then echo; fi\nfi", "syntax error near unexpected token `fi'", atLine: 2, column: 1)
        try expectError("if", "syntax error: unexpected end of file", atLine: 1, column: 3)
        try expectError("if;", "syntax error near unexpected token `;'", atLine: 1, column: 3)
        try expectError("if true", "syntax error: unexpected end of file", atLine: 1, column: 8)
        try expectError("if true;", "syntax error: unexpected end of file", atLine: 1, column: 9)
        try expectError("if true; then", "syntax error: unexpected end of file", atLine: 1, column: 14)
        try expectError("if true; then echo;", "syntax error: unexpected end of file", atLine: 1, column: 20)
        try expectError("if true; then echo; else", "syntax error: unexpected end of file", atLine: 1, column: 25)
        try expectError("if true; then echo; elif", "syntax error: unexpected end of file", atLine: 1, column: 25)
        try expectError("if true; then echo; elif false", "syntax error: unexpected end of file", atLine: 1, column: 31)
        try expectError("if true; then echo; elif false;", "syntax error: unexpected end of file", atLine: 1, column: 32)
        try expectError("if true; then echo; elif false; then", "syntax error: unexpected end of file", atLine: 1, column: 37)
        try expectError("if then", "syntax error near unexpected token `then'", atLine: 1, column: 4)
        try expectError("if echo; then echo; fi fi", "syntax error near unexpected token `fi'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi fi", "syntax error near unexpected token `fi'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi done", "syntax error near unexpected token `done'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi esac", "syntax error near unexpected token `esac'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi in", "syntax error near unexpected token `in'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi }", "syntax error near unexpected token `}'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi !", "syntax error near unexpected token `!'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi time", "syntax error near unexpected token `time'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi a", "syntax error near unexpected token `a'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi ;;", "syntax error near unexpected token `;;'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi ;;&", "syntax error near unexpected token `;;&'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi )", "syntax error near unexpected token `)'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi (", "syntax error near unexpected token `('", atLine: 1, column: 24)
        try expectError("if () { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 5)
        try expectError("if [[ ]]; then :; fi", "syntax error near `;'", atLine: 1, column: 7)
        try expectError("if coproc; then :; fi", "syntax error near unexpected token `;'", atLine: 1, column: 10)
        try expectError("if function; then :; fi", "syntax error near unexpected token `;'", atLine: 1, column: 12)
        try expectError("if true; then echo\n;\nfi", "syntax error near unexpected token `;'", atLine: 2, column: 1)
        try expectError("if true; then echo; fi 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 26)
        try expectError("if true; then echo; fi a=b", "syntax error near unexpected token `a=b'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi $x", "syntax error near unexpected token `$x'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi \"a\"", "syntax error near unexpected token `\"a\"'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi f() { :; }", "syntax error near unexpected token `f'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi function f { :; }", "syntax error near unexpected token `function'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi coproc ls", "syntax error near unexpected token `coproc'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi (echo)", "syntax error near unexpected token `('", atLine: 1, column: 24)
        try expectError("if true; then echo; fi { echo; }", "syntax error near unexpected token `{'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi [[ a ]]", "syntax error near unexpected token `[['", atLine: 1, column: 24)
        try expectError("if true; then echo; fi ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 26)
        try expectError("if true; then echo; fi then", "syntax error near unexpected token `then'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi do", "syntax error near unexpected token `do'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi elif", "syntax error near unexpected token `elif'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi else", "syntax error near unexpected token `else'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi <(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi >(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 24)
    }

    func testLoops() throws {
        try expectTable([
            ("for ((a b;c;d)); do :; done", "(program (for ((a b;c;d)) (program (:)@1:21))@1:1)"),
            ("for ((a;b c;d)); do :; done", "(program (for ((a;b c;d)) (program (:)@1:21))@1:1)"),
            ("for ((a;b;c d)); do :; done", "(program (for ((a;b;c d)) (program (:)@1:21))@1:1)"),
            ("for (( a[0];b;c)); do :; done", "(program (for ((a[0];b;c)) (program (:)@1:23))@1:1)"),
            ("for \"x y\" in a; do :; done", "(program (for x y in a (program (:)@1:20))@1:1)"),
            ("for $x in a; do :; done", "(program (for $x in a (program (:)@1:17))@1:1)"),
            ("for x[0] in a; do :; done", "(program (for x[0] in a (program (:)@1:19))@1:1)"),
            ("for x+ in a; do :; done", "(program (for x+ in a (program (:)@1:17))@1:1)"),
            ("for x-y in a; do :; done", "(program (for x-y in a (program (:)@1:18))@1:1)"),
            ("for x=y in a; do :; done", "(program (for x=y in a (program (:)@1:18))@1:1)"),
            ("while time; do :; done", "(program (while (program (time nil)@1:7) do (program (:)@1:16))@1:1)"),
            ("while (( )); do :; done", "(program (while (program ((  ))@1:7) do (program (:)@1:17))@1:1)"),
            ("while true; do echo; done", "(program (while (program (true)@1:7) do (program (echo)@1:16))@1:1)"),
            ("while read -r l; do echo \"$l\"; done < f", "(program (while (program (read -r l)@1:7) do (program (echo <\"${l}\">)@1:21))@1:1 <f)"),
            ("until false; do :; done", "(program (until (program (false)@1:7) do (program (:)@1:17))@1:1)"),
            ("while true; do\necho\ndone", "(program (while (program (true)@1:7) do (program (echo)@2:1))@1:1)"),
            ("for x in a b; do echo; done", "(program (for x in a b (program (echo)@1:18))@1:1)"),
            ("for x in; do :; done", "(program (for x in (program (:)@1:14))@1:1)"),
            ("for x; do :; done", "(program (for x <nil> (program (:)@1:11))@1:1)"),
            ("for x do :; done", "(program (for x <nil> (program (:)@1:10))@1:1)"),
            ("for x in a b\ndo echo; done", "(program (for x in a b (program (echo)@2:4))@1:1)"),
            ("for x in a b; #c\ndo echo; done", "(program (for x in a b (program (echo)@2:4))@1:1)"),
            ("for x in a b #c\ndo echo; done", "(program (for x in a b (program (echo)@2:4))@1:1)"),
            ("for \"x\" in a; do :; done", "(program (for x in a (program (:)@1:18))@1:1)"),
            ("for x in if [[ then; do echo \"$x\"; done", "(program (for x in if \"[[\" then (program (echo <\"${x}\">)@1:25))@1:1)"),
            ("for x in \"$@\"; do echo; done", "(program (for x in <\"${@}\"> (program (echo)@1:19))@1:1)"),
            ("for x in a; do echo; done >f", "(program (for x in a (program (echo)@1:16))@1:1 >f)"),
            ("for ((i=0;i<3;i++)); do echo $i; done", "(program (for ((i=0;i<3;i++)) (program (echo ${i})@1:25))@1:1)"),
            ("for ((;;)); do echo; done", "(program (for ((nil;nil;nil)) (program (echo)@1:16))@1:1)"),
            ("for (( ; ; )) do echo; done", "(program (for ((nil;nil;nil)) (program (echo)@1:18))@1:1)"),
            ("for ((i=0;;i++)); do echo; done", "(program (for ((i=0;nil;i++)) (program (echo)@1:22))@1:1)"),
            ("for (( ; i<3 ; )); do echo; done", "(program (for ((nil;i<3;nil)) (program (echo)@1:23))@1:1)"),
            ("for ((\n1;2;3\n)) do :; done", "(program (for ((1;2;3)) (program (:)@3:7))@1:1)"),
            ("for ((a=\";\";b;c)); do :; done", "(program (for ((a=\";\";b;c)) (program (:)@1:23))@1:1)"),
            ("for ((a=$(echo 1; echo 2);b;c)); do :; done", "(program (for ((a=$(echo 1; echo 2);b;c)) (program (:)@1:35))@1:1)"),
            ("for ((a;b;c))\ndo :; done", "(program (for ((a;b;c)) (program (:)@2:4))@1:1)"),
            ("for ((a;b;c));\ndo :; done", "(program (for ((a;b;c)) (program (:)@2:4))@1:1)"),
            ("for ((a;b;c)) # c\ndo :; done", "(program (for ((a;b;c)) (program (:)@2:4))@1:1)"),
            ("for ((a;b;c)) do :; done;", "(program (for ((a;b;c)) (program (:)@1:18))@1:1)"),
            ("for ((a;b;c)) do :; done & ", "(program ((for ((a;b;c)) (program (:)@1:18))@1:1 & @1:1))"),
            ("for ((a;b;c)) do :; done | cat", "(program [(for ((a;b;c)) (program (:)@1:18)) | (cat)]@1:1)"),
            ("for ((1;2;3)) do :; done", "(program (for ((1;2;3)) (program (:)@1:18))@1:1)"),
            ("for (( 1 ; 2 ; 3 )) do :; done", "(program (for ((1;2;3)) (program (:)@1:24))@1:1)"),
            ("select c in a b; do break; done", "(program (select c in a b (program (break)@1:21))@1:1)"),
            ("select c; do break; done", "(program (select c <nil> (program (break)@1:14))@1:1)"),
            ("select x in a b\ndo break; done", "(program (select x in a b (program (break)@2:4))@1:1)"),
            ("select x in a; do break; done >f", "(program (select x in a (program (break)@1:19))@1:1 >f)"),
            ("select \"y\" in a; do break; done", "(program (select y in a (program (break)@1:21))@1:1)"),
            ("while true; do echo; done >f", "(program (while (program (true)@1:7) do (program (echo)@1:16))@1:1 >f)"),
            ("while true; do echo; done & ", "(program ((while (program (true)@1:7) do (program (echo)@1:16))@1:1 & @1:1))"),
            ("until true; do :; done", "(program (until (program (true)@1:7) do (program (:)@1:16))@1:1)"),
            ("while ! false; do :; done", "(program (while (program !(false)@1:7) do (program (:)@1:19))@1:1)"),
            ("while read l; do echo \"$l\"; done <f", "(program (while (program (read l)@1:7) do (program (echo <\"${l}\">)@1:18))@1:1 <f)"),
            ("while ((i < 3)); do ((i++)); done", "(program (while (program (( i < 3 ))@1:7) do (program (( i++ ))@1:21))@1:1)"),
            ("while [[ -n \"$x\" ]]; do :; done", "(program (while (program [[ (-n <\"${x}\">) ]]@1:7) do (program (:)@1:25))@1:1)"),
            ("while time true; do :; done", "(program (while (program (time (true)@1:12)@1:7) do (program (:)@1:21))@1:1)"),
            ("while coproc true; do :; done", "(program (while (program (coproc nil (group (program (true)@1:14)))@1:7) do (program (:)@1:23))@1:1)"),
            ("while f() { :; }; do :; done", "(program (while (program (function f@1:7 (group (program (:)@1:13)))@1:7) do (program (:)@1:22))@1:1)"),
            ("while true | false; do :; done", "(program (while (program [(true) | (false)]@1:7) do (program (:)@1:24))@1:1)"),
            ("for x in a b; do echo \"$x\"; done", "(program (for x in a b (program (echo <\"${x}\">)@1:18))@1:1)"),
            ("for x in *.txt; do echo; done", "(program (for x in \"*.txt\" (program (echo)@1:20))@1:1)"),
            ("for x in \"a b\" c; do echo; done", "(program (for x in <\"a b\"> c (program (echo)@1:22))@1:1)"),
            ("for x in $@; do echo; done", "(program (for x in ${@} (program (echo)@1:17))@1:1)"),
            ("for x in a; do echo; done;", "(program (for x in a (program (echo)@1:16))@1:1)"),
            ("for x in a; do echo; done #c", "(program (for x in a (program (echo)@1:16))@1:1)"),
            ("for x in a; do echo; done #c\necho", "(program (for x in a (program (echo)@1:16))@1:1 (echo)@2:1)"),
            ("for x in a; do continue; done", "(program (for x in a (program (continue)@1:16))@1:1)"),
            ("for x in a; do for y in b; do echo \"$x$y\"; done; done", "(program (for x in a (program (for y in b (program (echo <\"${x}${y}\">)@1:31))@1:16))@1:1)"),
            ("for ((i=0; i<3; i++)) { echo; }", "(program (for ((i=0;i<3;i++)) (program (echo)@1:25))@1:1)"),
            ("for ((i=0; i<3; i++))\n{ echo; }", "(program (for ((i=0;i<3;i++)) (program (echo)@2:3))@1:1)"),
            ("for ((;;)); do break; done", "(program (for ((nil;nil;nil)) (program (break)@1:16))@1:1)"),
            ("for ((;1;)); do break; done", "(program (for ((nil;1;nil)) (program (break)@1:17))@1:1)"),
            ("for ((;;)); do :; done; echo", "(program (for ((nil;nil;nil)) (program (:)@1:16))@1:1 (echo)@1:25)"),
            ("for x in a \\\nb; do echo; done", "(program (for x in a b (program (echo)@2:7))@1:1)"),
            ("for x\nin a b; do echo; done", "(program (for x in a b (program (echo)@2:12))@1:1)"),
            ("for x in a; do :; done 2>&1", "(program (for x in a (program (:)@1:16))@1:1 2>&1)"),
            ("for x in a; do echo; done <<<x", "(program (for x in a (program (echo)@1:16))@1:1 <<<x)"),
            ("for x in a; do echo; done {fd}>f", "(program (for x in a (program (echo)@1:16))@1:1 {fd}>f)"),
            ("for x in a; do echo; done <f", "(program (for x in a (program (echo)@1:16))@1:1 <f)"),
            ("for x in a; do echo; done & echo", "(program ((for x in a (program (echo)@1:16))@1:1 & @1:1) (echo)@1:29)"),
            ("for x in a; do echo; done || echo", "(program ((for x in a (program (echo)@1:16))@1:1 || (echo)@1:30))"),
            ("for x in a; do echo; done |& cat", "(program [(for x in a (program (echo)@1:16)) |& (cat)]@1:1)"),
            ("for x in a b; do echo \"$x\"; done\necho \"$x\"", "(program (for x in a b (program (echo <\"${x}\">)@1:18))@1:1 (echo <\"${x}\">)@2:1)"),
            ("for (( i = 0 ; i < 3 ; i++ )); do echo; done", "(program (for ((i = 0;i < 3;i++)) (program (echo)@1:35))@1:1)"),
            ("for ((a=';';b;c)); do :; done", "(program (for ((a=';';b;c)) (program (:)@1:23))@1:1)"),
            ("for ((a=b;c;d)); do :; done", "(program (for ((a=b;c;d)) (program (:)@1:21))@1:1)"),
            ("for ((`echo 1`;2;3)); do :; done", "(program (for ((`echo 1`;2;3)) (program (:)@1:26))@1:1)"),
            ("for (($((1));2;3)); do :; done", "(program (for (($((1));2;3)) (program (:)@1:24))@1:1)"),
            ("for ((${x};2;3)); do :; done", "(program (for ((${x};2;3)) (program (:)@1:22))@1:1)"),
            ("select x in a b c; do echo \"$REPLY\"; done", "(program (select x in a b c (program (echo <\"${REPLY}\">)@1:23))@1:1)"),
            ("select x in \"$@\"; do break; done", "(program (select x in <\"${@}\"> (program (break)@1:22))@1:1)"),
            ("select x in a; do echo; done 2>&1", "(program (select x in a (program (echo)@1:19))@1:1 2>&1)"),
            ("until true; do :; done & ", "(program ((until (program (true)@1:7) do (program (:)@1:16))@1:1 & @1:1))"),
            ("until true; do :; done | cat", "(program [(until (program (true)@1:7) do (program (:)@1:16)) | (cat)]@1:1)"),
            ("until true; do :; done ; echo", "(program (until (program (true)@1:7) do (program (:)@1:16))@1:1 (echo)@1:26)"),
            ("for ((i=0;i<2;i++)) { echo $i; }", "(program (for ((i=0;i<2;i++)) (program (echo ${i})@1:23))@1:1)"),
            ("for ((;;)) { :; }", "(program (for ((nil;nil;nil)) (program (:)@1:14))@1:1)"),
            ("for ((i=0;i<2;i++)) ; { echo; }", "(program (for ((i=0;i<2;i++)) (program (echo)@1:25))@1:1)"),
            ("for ((;;))\n{ :; }", "(program (for ((nil;nil;nil)) (program (:)@2:3))@1:1)"),
            ("for ((;;)) ; { :; } >f", "(program (for ((nil;nil;nil)) (program (:)@1:16))@1:1 >f)"),
            ("for ((;;)) { :; } 2>&1", "(program (for ((nil;nil;nil)) (program (:)@1:14))@1:1 2>&1)"),
            ("for x in\ndo :; done", "(program (for x in (program (:)@2:4))@1:1)"),
            ("select x in\ndo break; done", "(program (select x in (program (break)@2:4))@1:1)"),
            ("for x\nin a b; do echo; done", "(program (for x in a b (program (echo)@2:12))@1:1)"),
            ("for x\n\nin a b; do echo; done", "(program (for x in a b (program (echo)@3:12))@1:1)"),
            ("select x\nin a b; do break; done", "(program (select x in a b (program (break)@2:12))@1:1)"),
            ("for x in a b\ndo echo; done", "(program (for x in a b (program (echo)@2:4))@1:1)"),
        ])
    }

    func testLoopErrors() throws {
        try expectError("for x in\na b; do echo; done", "syntax error near unexpected token `a'", atLine: 2, column: 1)
        try expectError("for x in a b do echo; done", "syntax error near unexpected token `done'", atLine: 1, column: 23)
        try expectError("for x foo; do :; done", "syntax error near unexpected token `foo'", atLine: 1, column: 7)
        try expectError("for x in a b; echo; done", "syntax error near unexpected token `echo'", atLine: 1, column: 15)
        try expectError("for x in a b; echo x; do echo; done", "syntax error near unexpected token `echo'", atLine: 1, column: 15)
        try expectError("for", "syntax error near unexpected token `newline'", atLine: 1, column: 4)
        try expectError("for;", "syntax error near unexpected token `;'", atLine: 1, column: 4)
        try expectError("for x", "syntax error: unexpected end of file", atLine: 1, column: 6)
        try expectError("for x in", "syntax error: unexpected end of file", atLine: 1, column: 9)
        try expectError("for x in a", "syntax error: unexpected end of file", atLine: 1, column: 11)
        try expectError("for ((a;b)); do :; done", "syntax error: arithmetic expression required", atLine: 1, column: 5)
        try expectError("for ((a;b;c;d)); do :; done", "syntax error: `;' unexpected", atLine: 1, column: 5)
        try expectError("for ((;;c;)); do :; done", "syntax error: `;' unexpected", atLine: 1, column: 5)
        try expectError("for (( )); do :; done", "syntax error: arithmetic expression required", atLine: 1, column: 5)
        try expectError("for (( ; ; ) ); do :; done", "syntax error near `)'", atLine: 1, column: 12)
        try expectError("for ((a;b;c;d;e)); do :; done", "syntax error: `;' unexpected", atLine: 1, column: 5)
        try expectError("for ((a;b)) do :; done", "syntax error: arithmetic expression required", atLine: 1, column: 5)
        try expectError("for ((a;b;c", "unexpected EOF while looking for matching `)'", atLine: 1, column: 5)
        try expectError("for ((a;b;c)) do", "syntax error: unexpected end of file", atLine: 1, column: 17)
        try expectError("for ((a;b;c)) done", "syntax error near unexpected token `done'", atLine: 1, column: 15)
        try expectError("for ((a;b;c)) echo", "syntax error near unexpected token `echo'", atLine: 1, column: 15)
        try expectError("for ((a;b;c)) ; ; do :; done", "syntax error near unexpected token `;'", atLine: 1, column: 17)
        try expectError("for x in a b && c; do echo; done", "syntax error near unexpected token `&&'", atLine: 1, column: 14)
        try expectError("for x in a b | c; do echo; done", "syntax error near unexpected token `|'", atLine: 1, column: 14)
        try expectError("for x in a b & do echo; done", "syntax error near unexpected token `&'", atLine: 1, column: 14)
        try expectError("for x in a b; do; done", "syntax error near unexpected token `;'", atLine: 1, column: 17)
        try expectError("for x in a b; do done", "syntax error near unexpected token `done'", atLine: 1, column: 18)
        try expectError("for x in a b; do echo; fi", "syntax error near unexpected token `fi'", atLine: 1, column: 24)
        try expectError("for x in a b; do echo; if", "syntax error: unexpected end of file", atLine: 1, column: 26)
        try expectError("for x in a b; do echo;\ndone done", "syntax error near unexpected token `done'", atLine: 2, column: 6)
        try expectError("for x in a b; do echo; done done", "syntax error near unexpected token `done'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done fi", "syntax error near unexpected token `fi'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done esac", "syntax error near unexpected token `esac'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done;;", "syntax error near unexpected token `;;'", atLine: 1, column: 28)
        try expectError("for x in a b; do echo; done; ;", "syntax error near unexpected token `;'", atLine: 1, column: 30)
        try expectError("for x in a b; do echo; done ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done then", "syntax error near unexpected token `then'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done in", "syntax error near unexpected token `in'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done {", "syntax error near unexpected token `{'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done !", "syntax error near unexpected token `!'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done time", "syntax error near unexpected token `time'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done [[", "syntax error near unexpected token `[['", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done }", "syntax error near unexpected token `}'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done [[ ]]", "syntax error near unexpected token `[['", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done time ls", "syntax error near unexpected token `time'", atLine: 1, column: 29)
        try expectError("for x in a b; do echo; done a", "syntax error near unexpected token `a'", atLine: 1, column: 29)
        try expectError("for x() in a; do :; done", "syntax error near unexpected token `('", atLine: 1, column: 6)
        try expectError("for in a; do :; done", "syntax error near unexpected token `a'", atLine: 1, column: 8)
        try expectError("for (( ", "unexpected EOF while looking for matching `)'", atLine: 1, column: 5)
        try expectError("for ))", "syntax error near unexpected token `)'", atLine: 1, column: 5)
        try expectError("for (); do :; done", "syntax error near unexpected token `('", atLine: 1, column: 5)
        try expectError("select x in a b; echo; done", "syntax error near unexpected token `echo'", atLine: 1, column: 18)
        try expectError("select", "syntax error near unexpected token `newline'", atLine: 1, column: 7)
        try expectError("select x in a b", "syntax error: unexpected end of file", atLine: 1, column: 16)
        try expectError("select x in\na b; do break; done", "syntax error near unexpected token `a'", atLine: 2, column: 1)
        try expectError("select x in a b do break; done", "syntax error near unexpected token `done'", atLine: 1, column: 27)
        try expectError("select ((a;b)); do :; done", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("select x in a b; do; done", "syntax error near unexpected token `;'", atLine: 1, column: 20)
        try expectError("select x in a b; done", "syntax error near unexpected token `done'", atLine: 1, column: 18)
        try expectError("select x in a b; do break; fi", "syntax error near unexpected token `fi'", atLine: 1, column: 28)
        try expectError("select x in a b; do break; done done", "syntax error near unexpected token `done'", atLine: 1, column: 33)
        try expectError("select x in a b; do break; done;;", "syntax error near unexpected token `;;'", atLine: 1, column: 32)
        try expectError("select x in a b; do break; done in", "syntax error near unexpected token `in'", atLine: 1, column: 33)
        try expectError("while true; do; done", "syntax error near unexpected token `;'", atLine: 1, column: 15)
        try expectError("while true; do done", "syntax error near unexpected token `done'", atLine: 1, column: 16)
        try expectError("while true; done", "syntax error near unexpected token `done'", atLine: 1, column: 13)
        try expectError("while", "syntax error: unexpected end of file", atLine: 1, column: 6)
        try expectError("while;", "syntax error near unexpected token `;'", atLine: 1, column: 6)
        try expectError("while true", "syntax error: unexpected end of file", atLine: 1, column: 11)
        try expectError("while true;", "syntax error: unexpected end of file", atLine: 1, column: 12)
        try expectError("while true; do", "syntax error: unexpected end of file", atLine: 1, column: 15)
        try expectError("while true; do echo; fi", "syntax error near unexpected token `fi'", atLine: 1, column: 22)
        try expectError("while true; do echo; done done", "syntax error near unexpected token `done'", atLine: 1, column: 27)
        try expectError("while true; do echo; done;;", "syntax error near unexpected token `;;'", atLine: 1, column: 26)
        try expectError("while do; done", "syntax error near unexpected token `do'", atLine: 1, column: 7)
        try expectError("until", "syntax error: unexpected end of file", atLine: 1, column: 6)
        try expectError("until false; do", "syntax error: unexpected end of file", atLine: 1, column: 16)
        try expectError("until false; do :; fi", "syntax error near unexpected token `fi'", atLine: 1, column: 20)
        try expectError("until false; do :; done done", "syntax error near unexpected token `done'", atLine: 1, column: 25)
        try expectError("while true | false; do; done", "syntax error near unexpected token `;'", atLine: 1, column: 23)
        try expectError("while [[ ]]; do :; done", "syntax error near `;'", atLine: 1, column: 10)
        try expectError("while true; do echo; done & &", "syntax error near unexpected token `&'", atLine: 1, column: 29)
        try expectError("while true; do echo; done &&", "syntax error: unexpected end of file", atLine: 1, column: 29)
        try expectError("while true; do echo; done |", "syntax error: unexpected end of file", atLine: 1, column: 28)
        try expectError("for x in a; do echo; done a", "syntax error near unexpected token `a'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done a=b", "syntax error near unexpected token `a=b'", atLine: 1, column: 27)
        try expectError("while true; do :; done $x", "syntax error near unexpected token `$x'", atLine: 1, column: 24)
        try expectError("select x in a; do :; done \"a\"", "syntax error near unexpected token `\"a\"'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done f() { :; }", "syntax error near unexpected token `f'", atLine: 1, column: 27)
        try expectError("while true; do :; done coproc ls", "syntax error near unexpected token `coproc'", atLine: 1, column: 24)
        try expectError("for x in a; do echo; done ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 29)
        try expectError("for x in a; do echo; done [[", "syntax error near unexpected token `[['", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done (", "syntax error near unexpected token `('", atLine: 1, column: 27)
        try expectError("while true; do :; done 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 26)
        try expectError("select x in a; do :; done <(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 27)
        try expectError("for ((i=0;i<2;i++)) (echo $i)", "syntax error near unexpected token `('", atLine: 1, column: 21)
        try expectError("for ((i=0;i<2;i++)) [[ a ]]", "syntax error near unexpected token `[['", atLine: 1, column: 21)
        try expectError("for ((i=0;i++;i++)) ; echo", "syntax error near unexpected token `echo'", atLine: 1, column: 23)
        try expectError("for ((i=0;i<2;i++)) do { echo; }", "syntax error: unexpected end of file", atLine: 1, column: 33)
        try expectError("for ((i=0;i<2;i++)) done", "syntax error near unexpected token `done'", atLine: 1, column: 21)
        try expectError("for ((i=0;i<2;i++)) fi", "syntax error near unexpected token `fi'", atLine: 1, column: 21)
        try expectError("for ((i=0;i++;i++)) a", "syntax error near unexpected token `a'", atLine: 1, column: 21)
        try expectError("for ((i=0;i++;i++)) ; (echo)", "syntax error near unexpected token `('", atLine: 1, column: 23)
        try expectError("for ((i=0;i<2;i++)) ; [[ a ]]", "syntax error near unexpected token `[['", atLine: 1, column: 23)
        try expectError("for ((i=0;i++;i++)) ; ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 25)
        try expectError("for ((i=0;i++;i++)) ;", "syntax error: unexpected end of file", atLine: 1, column: 22)
        try expectError("for ((i=0;i++;i++)) #c", "syntax error: unexpected end of file", atLine: 1, column: 23)
        try expectError("for ((i=0;i++;i++))", "syntax error: unexpected end of file", atLine: 1, column: 20)
        try expectError("for x in\n; do :; done", "syntax error near unexpected token `;'", atLine: 2, column: 1)
        try expectError("for x in\na b\ndo echo; done", "syntax error near unexpected token `a'", atLine: 2, column: 1)
        try expectError("for x in a b\n; do echo; done", "syntax error near unexpected token `;'", atLine: 2, column: 1)
    }

    func testCase() throws {
        try expectTable([
            ("case x in a) echo 1;; esac #c\nd\n", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 (d)@2:1)"),
            ("case $x in a|b) echo 1;; c) ;; esac", "(program (case ${x}(item a|b (program (echo 1)@1:17) ;;) (item c nil ;;))@1:1)"),
            ("case $x in (a) echo;; esac", "(program (case ${x}(item a (program (echo)@1:16) ;;))@1:1)"),
            ("case $x in a) echo; esac", "(program (case ${x}(item a (program (echo)@1:15) ;;))@1:1)"),
            ("case $x in esac", "(program (case ${x})@1:1)"),
            ("case $x in\nesac", "(program (case ${x})@1:1)"),
            ("case x in a) echo 1;; b) echo 2 ;;& c) echo 3 ;& esac", "(program (case x(item a (program (echo 1)@1:14) ;;) (item b (program (echo 2)@1:26) ;;&) (item c (program (echo 3)@1:40) ;&))@1:1)"),
            ("case x in a) echo 1;; b) echo 2;; c) echo 3;; esac >f", "(program (case x(item a (program (echo 1)@1:14) ;;) (item b (program (echo 2)@1:26) ;;) (item c (program (echo 3)@1:38) ;;))@1:1 >f)"),
            ("case x in a) echo;; (b) echo;; (c) echo;; esac", "(program (case x(item a (program (echo)@1:14) ;;) (item b (program (echo)@1:25) ;;) (item c (program (echo)@1:36) ;;))@1:1)"),
            ("case x in a | b) echo;; esac", "(program (case x(item a|b (program (echo)@1:18) ;;))@1:1)"),
            ("case x in \"a b\") echo;; esac", "(program (case x(item <\"a b\"> (program (echo)@1:18) ;;))@1:1)"),
            ("case x in a) ;; b) ;; esac", "(program (case x(item a nil ;;) (item b nil ;;))@1:1)"),
            ("case x in a) echo 1; esac", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1)"),
            ("case x in a) ;; b) echo 2; esac", "(program (case x(item a nil ;;) (item b (program (echo 2)@1:20) ;;))@1:1)"),
            ("case $x in\na) echo;;\nesac", "(program (case ${x}(item a (program (echo)@2:4) ;;))@1:1)"),
            ("case $x in\n(a) echo;;\nesac", "(program (case ${x}(item a (program (echo)@2:5) ;;))@1:1)"),
            ("case $x in a)\necho;;\nesac", "(program (case ${x}(item a (program (echo)@2:1) ;;))@1:1)"),
            ("case $x in a)\n\necho;;\nesac", "(program (case ${x}(item a (program (echo)@3:1) ;;))@1:1)"),
            ("case $x\nin\na) echo;;\nesac", "(program (case ${x}(item a (program (echo)@3:4) ;;))@1:1)"),
            ("case x in a) echo 1;; b) echo 2;;\nesac", "(program (case x(item a (program (echo 1)@1:14) ;;) (item b (program (echo 2)@1:26) ;;))@1:1)"),
            ("case x in a) echo 1;; b) echo 2;; esac \necho\n", "(program (case x(item a (program (echo 1)@1:14) ;;) (item b (program (echo 2)@1:26) ;;))@1:1 (echo)@2:1)"),
            ("case x in a) echo 1;; esac && echo", "(program ((case x(item a (program (echo 1)@1:14) ;;))@1:1 && (echo)@1:31))"),
            ("case x in a) echo 1;; esac | cat", "(program [(case x(item a (program (echo 1)@1:14) ;;)) | (cat)]@1:1)"),
            ("case x in a) echo 1;; esac &", "(program ((case x(item a (program (echo 1)@1:14) ;;))@1:1 & @1:1))"),
            ("case x in a) echo 1 ;; esac", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1)"),
            ("case x in a) echo;; b | c) echo;; esac", "(program (case x(item a (program (echo)@1:14) ;;) (item b|c (program (echo)@1:28) ;;))@1:1)"),
            ("case x in *) echo;; esac", "(program (case x(item \"*\" (program (echo)@1:14) ;;))@1:1)"),
            ("case x in $y) echo;; esac", "(program (case x(item ${y} (program (echo)@1:15) ;;))@1:1)"),
            ("case x in $(echo a)) echo;; esac", "(program (case x(item $((program (echo a)@1:13)) (program (echo)@1:22) ;;))@1:1)"),
            ("case \"a b\" in a) echo;; esac", "(program (case <\"a b\">(item a (program (echo)@1:18) ;;))@1:1)"),
            ("case x in a) echo 1;; esac || echo", "(program ((case x(item a (program (echo 1)@1:14) ;;))@1:1 || (echo)@1:31))"),
            ("case x in a) echo 1;; esac 2>&1", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 2>&1)"),
            ("case x in a) echo 1;; esac<<<x", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 <<<x)"),
            ("case x in a) echo 1;; esac<<EOF\nbody\nEOF", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 <<EOF{body\\n})"),
            ("case x in a) echo 1;; esac #c", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1)"),
            ("case x in a) echo 1;; b) echo 2;; esac # comment\necho", "(program (case x(item a (program (echo 1)@1:14) ;;) (item b (program (echo 2)@1:26) ;;))@1:1 (echo)@2:1)"),
            ("case x in\n  a) echo;;\n  b) echo;;\nesac", "(program (case x(item a (program (echo)@2:6) ;;) (item b (program (echo)@3:6) ;;))@1:1)"),
            ("case x in\n  a)\n    echo\n    ;;\n  b) echo ;;\nesac", "(program (case x(item a (program (echo)@3:5) ;;) (item b (program (echo)@5:6) ;;))@1:1)"),
            ("case x in a) (echo) ;; esac", "(program (case x(item a (program (subshell (program (echo)@1:15))@1:14) ;;))@1:1)"),
            ("case x in a) (echo);; esac", "(program (case x(item a (program (subshell (program (echo)@1:15))@1:14) ;;))@1:1)"),
            ("case x in a) { echo; };; esac", "(program (case x(item a (program (group (program (echo)@1:16))@1:14) ;;))@1:1)"),
            ("case x in a) echo | cat;; esac", "(program (case x(item a (program [(echo) | (cat)]@1:14) ;;))@1:1)"),
            ("case x in a) echo && cat;; esac", "(program (case x(item a (program ((echo)@1:14 && (cat)@1:22)) ;;))@1:1)"),
            ("case x in a) echo & ;; esac", "(program (case x(item a (program ((echo)@1:14 & @1:14)) ;;))@1:1)"),
            ("case x in a) time echo;; esac", "(program (case x(item a (program (time (echo)@1:19)@1:14) ;;))@1:1)"),
            ("case x in a) ! echo;; esac", "(program (case x(item a (program !(echo)@1:14) ;;))@1:1)"),
            ("case x in a) coproc echo;; esac", "(program (case x(item a (program (coproc nil (group (program (echo)@1:21)))@1:14) ;;))@1:1)"),
            ("case x in a) f() { :; };; esac", "(program (case x(item a (program (function f@1:14 (group (program (:)@1:20)))@1:14) ;;))@1:1)"),
            ("case x in a) if true; then echo; fi;; esac", "(program (case x(item a (program (if (program (true)@1:17) then (program (echo)@1:28))@1:14) ;;))@1:1)"),
            ("case x in a) while false; do :; done;; esac", "(program (case x(item a (program (while (program (false)@1:20) do (program (:)@1:30))@1:14) ;;))@1:1)"),
            ("case x in a) for y in b; do echo; done;; esac", "(program (case x(item a (program (for y in b (program (echo)@1:29))@1:14) ;;))@1:1)"),
            ("case x in a) echo;; b) ;; c) echo;; esac", "(program (case x(item a (program (echo)@1:14) ;;) (item b nil ;;) (item c (program (echo)@1:30) ;;))@1:1)"),
            ("case x in a|b|c) echo;; esac", "(program (case x(item a|b|c (program (echo)@1:18) ;;))@1:1)"),
            ("case x in a |b| c) echo;; esac", "(program (case x(item a|b|c (program (echo)@1:20) ;;))@1:1)"),
            ("case x in a) ;; b) echo 1;; esac", "(program (case x(item a nil ;;) (item b (program (echo 1)@1:20) ;;))@1:1)"),
            ("case x in a) echo 1;; esac;", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1)"),
            ("case x in a) echo 1;; esac ; echo", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 (echo)@1:30)"),
            ("case x in a) echo 1;; b) echo 2;; c) echo 3;; esac", "(program (case x(item a (program (echo 1)@1:14) ;;) (item b (program (echo 2)@1:26) ;;) (item c (program (echo 3)@1:38) ;;))@1:1)"),
            ("case x in a) echo 1; echo 2;; esac", "(program (case x(item a (program (echo 1)@1:14 (echo 2)@1:22) ;;))@1:1)"),
            ("case x in a) echo 1; echo 2; esac", "(program (case x(item a (program (echo 1)@1:14 (echo 2)@1:22) ;;))@1:1)"),
            ("case x in a) echo 1;; esac >f 2>&1", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 >f 2>&1)"),
            ("case x in a) echo 1;; esac {fd}>f", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 {fd}>f)"),
            ("case x in a) echo 1;; esac <f", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 <f)"),
            ("case x in a) echo 1;; esac\necho", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 (echo)@2:1)"),
            ("case x in a) echo 1;; esac\n\necho", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 (echo)@3:1)"),
            ("case x in a) echo 1;; b) echo 2;; esac & echo", "(program ((case x(item a (program (echo 1)@1:14) ;;) (item b (program (echo 2)@1:26) ;;))@1:1 & @1:1) (echo)@1:42)"),
            ("case x in a) echo 1;; esac >f", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 >f)"),
            ("case x in a) echo 1;; esac 3>&2", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 3>&2)"),
            ("case x in a) echo 1;; esac < <(echo)", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 <<((program (echo)@1:32)))"),
            ("case x in a) echo 1;; esac &>f", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 &>f)"),
            ("case x in a) echo 1;; esac &>>f", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 &>>f)"),
            ("case x in a) echo 1;; esac 2>&1 | cat", "(program [(case x(item a (program (echo 1)@1:14) ;;)) 2>&1 | (cat)]@1:1)"),
            ("case x in a) echo 1;; esac 2>&1 && echo", "(program ((case x(item a (program (echo 1)@1:14) ;;))@1:1 2>&1 && (echo)@1:36))"),
            ("case x in a) echo 1;; esac 2>&1; echo", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 2>&1 (echo)@1:34)"),
            ("case x in a) echo 1;; esac >f; echo", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 >f (echo)@1:32)"),
            ("case x in a) echo 1;; esac # c\necho", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 (echo)@2:1)"),
            ("case x in a) echo 1;; esac; #c\necho", "(program (case x(item a (program (echo 1)@1:14) ;;))@1:1 (echo)@2:1)"),
        ])
    }

    func testCaseErrors() throws {
        try expectError("case x in a) echo", "syntax error: unexpected end of file", atLine: 1, column: 18)
        try expectError("case x in a) echo;;", "syntax error: unexpected end of file", atLine: 1, column: 20)
        try expectError("case x in", "syntax error: unexpected end of file", atLine: 1, column: 10)
        try expectError("case x", "syntax error: unexpected end of file", atLine: 1, column: 7)
        try expectError("case", "syntax error near unexpected token `newline'", atLine: 1, column: 5)
        try expectError("case x in a", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("case x in a)", "syntax error: unexpected end of file", atLine: 1, column: 13)
        try expectError("case x in ((*) echo;; esac", "syntax error near unexpected token `('", atLine: 1, column: 12)
        try expectError("case x in a|b|) echo;; esac", "syntax error near unexpected token `)'", atLine: 1, column: 15)
        try expectError("case x in |a) echo;; esac", "syntax error near unexpected token `|'", atLine: 1, column: 11)
        try expectError("case x in a) echo;; |) echo;; esac", "syntax error near unexpected token `|'", atLine: 1, column: 21)
        try expectError("case x in a) echo;; b |) echo;; esac", "syntax error near unexpected token `)'", atLine: 1, column: 24)
        try expectError("case x in) echo;; esac", "syntax error near unexpected token `)'", atLine: 1, column: 10)
        try expectError("case x in ;; esac", "syntax error near unexpected token `;;'", atLine: 1, column: 11)
        try expectError("case x in ( ;; esac", "syntax error near unexpected token `;;'", atLine: 1, column: 13)
        try expectError("case x in () echo;; esac", "syntax error near unexpected token `)'", atLine: 1, column: 12)
        try expectError("case x in a) ; echo;; esac", "syntax error near unexpected token `;'", atLine: 1, column: 14)
        try expectError("case x in a) echo 1;; b) echo 2;; ; esac", "syntax error near unexpected token `;'", atLine: 1, column: 35)
        try expectError("case x in a) echo 1;; b) echo 2;; esac d", "syntax error near unexpected token `d'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac;;", "syntax error near unexpected token `;;'", atLine: 1, column: 39)
        try expectError("case x in a) echo 1;; b) echo 2;; esac )", "syntax error near unexpected token `)'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac fi", "syntax error near unexpected token `fi'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac done", "syntax error near unexpected token `done'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac then", "syntax error near unexpected token `then'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac else", "syntax error near unexpected token `else'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac echo", "syntax error near unexpected token `echo'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac {", "syntax error near unexpected token `{'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac !", "syntax error near unexpected token `!'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac [[", "syntax error near unexpected token `[['", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac (", "syntax error near unexpected token `('", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac a=b", "syntax error near unexpected token `a=b'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac $x", "syntax error near unexpected token `$x'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac \"a\"", "syntax error near unexpected token `\"a\"'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac ~", "syntax error near unexpected token `~'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac -a", "syntax error near unexpected token `-a'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac f() { :; }", "syntax error near unexpected token `f'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac function f { :; }", "syntax error near unexpected token `function'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac coproc ls", "syntax error near unexpected token `coproc'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac time ls", "syntax error near unexpected token `time'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac [[ a ]]", "syntax error near unexpected token `[['", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 42)
        try expectError("case x in a) echo 1;; b) echo 2;; esac (echo)", "syntax error near unexpected token `('", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac { echo; }", "syntax error near unexpected token `{'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac <(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 42)
        try expectError("case x in a) echo 1;; b) echo 2;; esac >", "syntax error near unexpected token `newline'", atLine: 1, column: 41)
        try expectError("case x in a) echo 1;; b) echo 2;; esac ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac ;;&", "syntax error near unexpected token `;;&'", atLine: 1, column: 40)
        try expectError("case x in a) echo 1;; b) echo 2;; esac |&", "syntax error: unexpected end of file", atLine: 1, column: 42)
        try expectError("case x in a) echo;; & esac", "syntax error near unexpected token `&'", atLine: 1, column: 21)
        try expectError("case x in a) echo;; && esac", "syntax error near unexpected token `&&'", atLine: 1, column: 21)
        try expectError("case x in a) echo 1;; esac 2>&1 d", "syntax error near unexpected token `d'", atLine: 1, column: 33)
        try expectError("case x in a) echo 1;; esac >f a=b", "syntax error near unexpected token `a=b'", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f f() { :; }", "syntax error near unexpected token `f'", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f (echo)", "syntax error near unexpected token `('", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f { echo; }", "syntax error near unexpected token `{'", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f [[", "syntax error near unexpected token `[['", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f in", "syntax error near unexpected token `in'", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f !", "syntax error near unexpected token `!'", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f time", "syntax error near unexpected token `time'", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f coproc ls", "syntax error near unexpected token `coproc'", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f -a", "syntax error near unexpected token `-a'", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f ;;", "syntax error near unexpected token `;;'", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f )", "syntax error near unexpected token `)'", atLine: 1, column: 31)
        try expectError("case x in a) echo 1;; esac >f 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 33)
        try expectError("case x in a) echo 1;; esac >f <(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 31)
        try expectError("case $x in a) echo;; esac done", "syntax error near unexpected token `done'", atLine: 1, column: 27)
        try expectError("case $x in a) echo;; esac in", "syntax error near unexpected token `in'", atLine: 1, column: 27)
        try expectError("case $x in a) echo;; esac [", "syntax error near unexpected token `['", atLine: 1, column: 27)
        try expectError("case x in a", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
    }

    func testGroupsAndSubshells() throws {
        try expectTable([
            ("{ echo & }", "(program (group (program ((echo)@1:3 & @1:3)))@1:1)"),
            ("(echo &)", "(program (subshell (program ((echo)@1:2 & @1:2)))@1:1)"),
            ("{ echo; }", "(program (group (program (echo)@1:3))@1:1)"),
            ("{ echo a; } 2>err", "(program (group (program (echo a)@1:3))@1:1 2>err)"),
            ("{ echo a; } >f 2>&1", "(program (group (program (echo a)@1:3))@1:1 >f 2>&1)"),
            ("{ echo a; } | b", "(program [(group (program (echo a)@1:3)) | (b)]@1:1)"),
            ("{ echo a; } & ", "(program ((group (program (echo a)@1:3))@1:1 & @1:1))"),
            ("{\necho a\n}", "(program (group (program (echo a)@2:1))@1:1)"),
            ("{ echo; echo; }", "(program (group (program (echo)@1:3 (echo)@1:9))@1:1)"),
            ("(cd /tmp && ls)", "(program (subshell (program ((cd /tmp)@1:2 && (ls)@1:13)))@1:1)"),
            ("(echo a) >f", "(program (subshell (program (echo a)@1:2))@1:1 >f)"),
            ("(echo a) | b", "(program [(subshell (program (echo a)@1:2)) | (b)]@1:1)"),
            ("( echo; )", "(program (subshell (program (echo)@1:3))@1:1)"),
            ("(\necho\n)", "(program (subshell (program (echo)@2:1))@1:1)"),
            ("( (echo x) )", "(program (subshell (program (subshell (program (echo x)@1:4))@1:3))@1:1)"),
            ("(time ls)", "(program (subshell (program (time (ls)@1:7)@1:2))@1:1)"),
            ("(f() { :; })", "(program (subshell (program (function f@1:2 (group (program (:)@1:8)))@1:2))@1:1)"),
            ("{ local x; }", "(program (group (program (local x)@1:3))@1:1)"),
            ("{ echo; }; echo", "(program (group (program (echo)@1:3))@1:1 (echo)@1:12)"),
            ("(echo); echo", "(program (subshell (program (echo)@1:2))@1:1 (echo)@1:9)"),
            ("{ echo; } && echo", "(program ((group (program (echo)@1:3))@1:1 && (echo)@1:14))"),
            ("(echo) || echo", "(program ((subshell (program (echo)@1:2))@1:1 || (echo)@1:11))"),
            ("{ echo; } & echo", "(program ((group (program (echo)@1:3))@1:1 & @1:1) (echo)@1:13)"),
            ("{ echo; } #c", "(program (group (program (echo)@1:3))@1:1)"),
            ("{ echo; } #c\necho", "(program (group (program (echo)@1:3))@1:1 (echo)@2:1)"),
            ("{ echo; }; ", "(program (group (program (echo)@1:3))@1:1)"),
            ("(echo); ", "(program (subshell (program (echo)@1:2))@1:1)"),
            ("{ echo a; }; { echo b; }", "(program (group (program (echo a)@1:3))@1:1 (group (program (echo b)@1:16))@1:14)"),
            ("(echo a); (echo b)", "(program (subshell (program (echo a)@1:2))@1:1 (subshell (program (echo b)@1:12))@1:11)"),
            ("{ echo; } 2>&1", "(program (group (program (echo)@1:3))@1:1 2>&1)"),
            ("{ echo; } <<EOF\nbody\nEOF", "(program (group (program (echo)@1:3))@1:1 <<EOF{body\\n})"),
            ("(echo) <<<x", "(program (subshell (program (echo)@1:2))@1:1 <<<x)"),
            ("{ echo; } {fd}>f", "(program (group (program (echo)@1:3))@1:1 {fd}>f)"),
            ("{ echo; } <<<x", "(program (group (program (echo)@1:3))@1:1 <<<x)"),
            ("{ echo; } 0<&1", "(program (group (program (echo)@1:3))@1:1 0<&1)"),
            ("{ echo; } &>f", "(program (group (program (echo)@1:3))@1:1 &>f)"),
            ("(echo) &>>f", "(program (subshell (program (echo)@1:2))@1:1 &>>f)"),
            ("{ echo; } 2>err | cat", "(program [(group (program (echo)@1:3)) 2>err | (cat)]@1:1)"),
            ("{ ! echo; }", "(program (group (program !(echo)@1:3))@1:1)"),
            ("{ time echo; }", "(program (group (program (time (echo)@1:8)@1:3))@1:1)"),
            ("{ coproc echo; }", "(program (group (program (coproc nil (group (program (echo)@1:10)))@1:3))@1:1)"),
            ("{ f() { :; }; }", "(program (group (program (function f@1:3 (group (program (:)@1:9)))@1:3))@1:1)"),
            ("{ if true; then :; fi; }", "(program (group (program (if (program (true)@1:6) then (program (:)@1:17))@1:3))@1:1)"),
            ("(while false; do :; done)", "(program (subshell (program (while (program (false)@1:8) do (program (:)@1:18))@1:2))@1:1)"),
            ("(for x in a; do :; done)", "(program (subshell (program (for x in a (program (:)@1:17))@1:2))@1:1)"),
            ("(case x in a) ;; esac)", "(program (subshell (program (case x(item a nil ;;))@1:2))@1:1)"),
            ("(select x in a; do break; done)", "(program (subshell (program (select x in a (program (break)@1:20))@1:2))@1:1)"),
            ("( [[ a ]] )", "(program (subshell (program [[ a ]]@1:3))@1:1)"),
            ("{ ((1)); }", "(program (group (program (( 1 ))@1:3))@1:1)"),
            ("{ a=1; }", "(program (group (program (a=1)@1:3))@1:1)"),
            ("(a=1)", "(program (subshell (program (a=1)@1:2))@1:1)"),
            ("(>f)", "(program (subshell (program (>f)@1:2))@1:1)"),
            ("{ >f; }", "(program (group (program (>f)@1:3))@1:1)"),
            ("(echo) 2>&1", "(program (subshell (program (echo)@1:2))@1:1 2>&1)"),
            ("{ echo; } |& cat", "(program [(group (program (echo)@1:3)) |& (cat)]@1:1)"),
            ("{ echo; } | cat | cat", "(program [(group (program (echo)@1:3)) | (cat) | (cat)]@1:1)"),
            ("{ { echo; }; }", "(program (group (program (group (program (echo)@1:5))@1:3))@1:1)"),
            ("((echo))", "(program (( echo ))@1:1)"),
            ("(((echo)))", "(program (( (echo) ))@1:1)"),
            ("{ echo; } 2>&1 | cat", "(program [(group (program (echo)@1:3)) 2>&1 | (cat)]@1:1)"),
            ("( (echo) )", "(program (subshell (program (subshell (program (echo)@1:4))@1:3))@1:1)"),
            ("( ( echo; ) )", "(program (subshell (program (subshell (program (echo)@1:5))@1:3))@1:1)"),
            ("{ a=1 b=2 cmd; }", "(program (group (program (a=1 b=2 cmd)@1:3))@1:1)"),
            ("(ls | wc)", "(program (subshell (program [(ls) | (wc)]@1:2))@1:1)"),
            ("{ ls | wc; }", "(program (group (program [(ls) | (wc)]@1:3))@1:1)"),
            ("(echo) | { echo; }", "(program [(subshell (program (echo)@1:2)) | (group (program (echo)@1:12))]@1:1)"),
            ("{ echo; }; (echo)", "(program (group (program (echo)@1:3))@1:1 (subshell (program (echo)@1:13))@1:12)"),
            ("(\necho a\necho b\n)", "(program (subshell (program (echo a)@2:1 (echo b)@3:1))@1:1)"),
            ("{\n\necho a\n\n}", "(program (group (program (echo a)@3:1))@1:1)"),
            ("(echo\n)", "(program (subshell (program (echo)@1:2))@1:1)"),
            ("{ echo; } 2>&1 3>&1", "(program (group (program (echo)@1:3))@1:1 2>&1 3>&1)"),
            ("(echo) <<<\"a b\"", "(program (subshell (program (echo)@1:2))@1:1 <<<<\"a b\">)"),
            ("{ echo \"$(echo)\"; }", "(program (group (program (echo <\"$((program (echo)@1:11))\">)@1:3))@1:1)"),
            ("(echo `echo`)", "(program (subshell (program (echo `echo`)@1:2))@1:1)"),
            ("{ echo; } <<<a\\<", "(program (group (program (echo)@1:3))@1:1 <<<\"a\\\\<\")"),
            ("(echo) 2>err", "(program (subshell (program (echo)@1:2))@1:1 2>err)"),
            ("{ echo; } 2>err 3>&1", "(program (group (program (echo)@1:3))@1:1 2>err 3>&1)"),
            ("(echo) |& (echo)", "(program [(subshell (program (echo)@1:2)) |& (subshell (program (echo)@1:12))]@1:1)"),
            ("{ echo; } |& { echo; }", "(program [(group (program (echo)@1:3)) |& (group (program (echo)@1:16))]@1:1)"),
            ("{ echo; } |\\\n cat", "(program [(group (program (echo)@1:3)) | (cat)]@1:1)"),
            ("(echo a) \\\n| cat", "(program [(subshell (program (echo a)@1:2)) | (cat)]@1:1)"),
            ("{ :; } & { :; }", "(program ((group (program (:)@1:3))@1:1 & @1:1) (group (program (:)@1:12))@1:10)"),
            ("( : ) & ( : )", "(program ((subshell (program (:)@1:3))@1:1 & @1:1) (subshell (program (:)@1:11))@1:9)"),
            ("{ :; } && { :; } || { :; }", "(program ((group (program (:)@1:3))@1:1 && (group (program (:)@1:13))@1:11 || (group (program (:)@1:23))@1:21))"),
            ("( ( ( echo ) ) )", "(program (subshell (program (subshell (program (subshell (program (echo)@1:7))@1:5))@1:3))@1:1)"),
            ("{ { { :; }; }; }", "(program (group (program (group (program (group (program (:)@1:7))@1:5))@1:3))@1:1)"),
            ("(echo; (echo))", "(program (subshell (program (echo)@1:2 (subshell (program (echo)@1:9))@1:8))@1:1)"),
            ("{ echo; (echo); }", "(program (group (program (echo)@1:3 (subshell (program (echo)@1:10))@1:9))@1:1)"),
            ("{ echo x; } >f", "(program (group (program (echo x)@1:3))@1:1 >f)"),
            ("(echo x) >f", "(program (subshell (program (echo x)@1:2))@1:1 >f)"),
            ("{ echo x; } >>f", "(program (group (program (echo x)@1:3))@1:1 >>f)"),
            ("(echo x) >>f", "(program (subshell (program (echo x)@1:2))@1:1 >>f)"),
            ("{ echo x; } <>f", "(program (group (program (echo x)@1:3))@1:1 <>f)"),
            ("(echo x) <>f", "(program (subshell (program (echo x)@1:2))@1:1 <>f)"),
            ("{ echo x; } >|f", "(program (group (program (echo x)@1:3))@1:1 >|f)"),
            ("(echo x) >|f", "(program (subshell (program (echo x)@1:2))@1:1 >|f)"),
            ("{ echo x; } <&-", "(program (group (program (echo x)@1:3))@1:1 <&-)"),
            ("(echo x) <&-", "(program (subshell (program (echo x)@1:2))@1:1 <&-)"),
            ("{ echo x; } 3<&0", "(program (group (program (echo x)@1:3))@1:1 3<&0)"),
            ("(echo x) 3>&1", "(program (subshell (program (echo x)@1:2))@1:1 3>&1)"),
            ("{ echo x; } {v}>f", "(program (group (program (echo x)@1:3))@1:1 {v}>f)"),
            ("(echo x) {v}>f", "(program (subshell (program (echo x)@1:2))@1:1 {v}>f)"),
            ("{ echo x; } 2<<<x", "(program (group (program (echo x)@1:3))@1:1 2<<<x)"),
            ("(echo x) 2<<<x", "(program (subshell (program (echo x)@1:2))@1:1 2<<<x)"),
            ("{ echo x; } 2<<EOF\nbody\nEOF", "(program (group (program (echo x)@1:3))@1:1 2<<EOF{body\\n})"),
            ("(echo x) 2<<EOF\nbody\nEOF", "(program (subshell (program (echo x)@1:2))@1:1 2<<EOF{body\\n})"),
            ("{ echo x; } <<-\"EOF\"\nbody\nEOF", "(program (group (program (echo x)@1:3))@1:1 <<-<\"EOF\">{body\\n})"),
        ])
    }

    func testGroupErrors() throws {
        try expectError("{ }", "syntax error near unexpected token `}'", atLine: 1, column: 3)
        try expectError("{ ; }", "syntax error near unexpected token `;'", atLine: 1, column: 3)
        try expectError("{ echo hi }", "syntax error: unexpected end of file", atLine: 1, column: 12)
        try expectError("{echo;}", "syntax error near unexpected token `}'", atLine: 1, column: 7)
        try expectError("{{echo;};}", "syntax error near unexpected token `}'", atLine: 1, column: 8)
        try expectError("( )", "syntax error near unexpected token `)'", atLine: 1, column: 3)
        try expectError("( ; )", "syntax error near unexpected token `;'", atLine: 1, column: 3)
        try expectError("(echo a", "syntax error: unexpected end of file", atLine: 1, column: 8)
        try expectError("{", "syntax error: unexpected end of file", atLine: 1, column: 2)
        try expectError("}", "syntax error near unexpected token `}'", atLine: 1, column: 1)
        try expectError(")", "syntax error near unexpected token `)'", atLine: 1, column: 1)
        try expectError("echo )", "syntax error near unexpected token `)'", atLine: 1, column: 6)
        try expectError("echo (a", "syntax error near unexpected token `a'", atLine: 1, column: 7)
        try expectError("(( 1 )))", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("(echo a))", "syntax error near unexpected token `)'", atLine: 1, column: 9)
        try expectError("(echo);)", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("{ echo; } }", "syntax error near unexpected token `}'", atLine: 1, column: 11)
        try expectError("{ echo; }; }", "syntax error near unexpected token `}'", atLine: 1, column: 12)
        try expectError("((", "unexpected EOF while looking for matching `)'", atLine: 1, column: 1)
        try expectError("(()", "syntax error near unexpected token `)'", atLine: 1, column: 3)
        try expectError("( )", "syntax error near unexpected token `)'", atLine: 1, column: 3)
        try expectError("{ )", "syntax error near unexpected token `)'", atLine: 1, column: 3)
        try expectError("( }", "syntax error near unexpected token `}'", atLine: 1, column: 3)
        try expectError("(;;)", "syntax error near unexpected token `;;'", atLine: 1, column: 2)
        try expectError("(;; echo)", "syntax error near unexpected token `;;'", atLine: 1, column: 2)
        try expectError("{ ;; }", "syntax error near unexpected token `;;'", atLine: 1, column: 3)
        try expectError("{ echo;; }", "syntax error near unexpected token `;;'", atLine: 1, column: 7)
        try expectError("(echo;;)", "syntax error near unexpected token `;;'", atLine: 1, column: 6)
        try expectError("{ echo | }", "syntax error near unexpected token `}'", atLine: 1, column: 10)
        try expectError("(echo |)", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("{ echo && }", "syntax error near unexpected token `}'", atLine: 1, column: 11)
        try expectError("(echo &&)", "syntax error near unexpected token `)'", atLine: 1, column: 9)
        try expectError("{ echo || }", "syntax error near unexpected token `}'", atLine: 1, column: 11)
        try expectError("(echo ||)", "syntax error near unexpected token `)'", atLine: 1, column: 9)
        try expectError("{ echo )", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("(echo }", "syntax error: unexpected end of file", atLine: 1, column: 8)
        try expectError("{ (echo; }", "syntax error near unexpected token `}'", atLine: 1, column: 10)
        try expectError("( { echo; )", "syntax error near unexpected token `)'", atLine: 1, column: 11)
        try expectError("{ echo; )", "syntax error near unexpected token `)'", atLine: 1, column: 9)
        try expectError("(echo; }", "syntax error near unexpected token `}'", atLine: 1, column: 8)
        try expectError("{ echo; } )", "syntax error near unexpected token `)'", atLine: 1, column: 11)
        try expectError("(echo) )", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("{ echo; } (", "syntax error near unexpected token `('", atLine: 1, column: 11)
        try expectError("(echo) (", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("{ echo; } a", "syntax error near unexpected token `a'", atLine: 1, column: 11)
        try expectError("(echo) a", "syntax error near unexpected token `a'", atLine: 1, column: 8)
        try expectError("{ echo; } a=b", "syntax error near unexpected token `a=b'", atLine: 1, column: 11)
        try expectError("(echo) \"$x\"", "syntax error near unexpected token `\"$x\"'", atLine: 1, column: 8)
        try expectError("{ echo; } [[ a ]]", "syntax error near unexpected token `[['", atLine: 1, column: 11)
        try expectError("{ echo; } ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 13)
        try expectError("(echo) (echo)", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("{ echo; } { echo; }", "syntax error near unexpected token `{'", atLine: 1, column: 11)
        try expectError("{ echo; } ! echo", "syntax error near unexpected token `!'", atLine: 1, column: 11)
        try expectError("{ echo; } in", "syntax error near unexpected token `in'", atLine: 1, column: 11)
        try expectError("{ echo; } then", "syntax error near unexpected token `then'", atLine: 1, column: 11)
        try expectError("{ echo; } done", "syntax error near unexpected token `done'", atLine: 1, column: 11)
        try expectError("{ echo; } fi", "syntax error near unexpected token `fi'", atLine: 1, column: 11)
        try expectError("{ echo; } esac", "syntax error near unexpected token `esac'", atLine: 1, column: 11)
        try expectError("{ echo; } else", "syntax error near unexpected token `else'", atLine: 1, column: 11)
        try expectError("{ echo; } elif", "syntax error near unexpected token `elif'", atLine: 1, column: 11)
        try expectError("{ echo; } ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 11)
        try expectError("{ echo; } time", "syntax error near unexpected token `time'", atLine: 1, column: 11)
        try expectError("{ echo; } coproc ls", "syntax error near unexpected token `coproc'", atLine: 1, column: 11)
        try expectError("{ echo; } function f { :; }", "syntax error near unexpected token `function'", atLine: 1, column: 11)
        try expectError("{ echo; } f() { :; }", "syntax error near unexpected token `f'", atLine: 1, column: 11)
        try expectError("(echo) function f { :; }", "syntax error near unexpected token `function'", atLine: 1, column: 8)
        try expectError("(echo) coproc ls", "syntax error near unexpected token `coproc'", atLine: 1, column: 8)
        try expectError("(echo) time ls", "syntax error near unexpected token `time'", atLine: 1, column: 8)
        try expectError("(echo) if true; then :; fi", "syntax error near unexpected token `if'", atLine: 1, column: 8)
        try expectError("(echo) while false; do :; done", "syntax error near unexpected token `while'", atLine: 1, column: 8)
        try expectError("(echo) case x in a) ;; esac", "syntax error near unexpected token `case'", atLine: 1, column: 8)
        try expectError("(echo) select x in a; do break; done", "syntax error near unexpected token `select'", atLine: 1, column: 8)
        try expectError("(echo) [[", "syntax error near unexpected token `[['", atLine: 1, column: 8)
        try expectError("(echo) ((", "unexpected EOF while looking for matching `)'", atLine: 1, column: 8)
        try expectError("(echo) ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 8)
        try expectError("(echo) !", "syntax error near unexpected token `!'", atLine: 1, column: 8)
        try expectError("(echo) in", "syntax error near unexpected token `in'", atLine: 1, column: 8)
        try expectError("(echo) then", "syntax error near unexpected token `then'", atLine: 1, column: 8)
        try expectError("(echo) done", "syntax error near unexpected token `done'", atLine: 1, column: 8)
        try expectError("(echo) else", "syntax error near unexpected token `else'", atLine: 1, column: 8)
        try expectError("{ echo; } ;;", "syntax error near unexpected token `;;'", atLine: 1, column: 11)
        try expectError("{ echo; } ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 11)
        try expectError("{ echo; } ;;&", "syntax error near unexpected token `;;&'", atLine: 1, column: 11)
        try expectError("(echo) ;;", "syntax error near unexpected token `;;'", atLine: 1, column: 8)
        try expectError("{ echo; } |&", "syntax error: unexpected end of file", atLine: 1, column: 13)
        try expectError("{ echo; } |", "syntax error: unexpected end of file", atLine: 1, column: 12)
        try expectError("{ echo; } &&", "syntax error: unexpected end of file", atLine: 1, column: 13)
        try expectError("{ echo; } ||", "syntax error: unexpected end of file", atLine: 1, column: 13)
        try expectError("{ echo; } & &", "syntax error near unexpected token `&'", atLine: 1, column: 13)
        try expectError("{ echo; } 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 13)
        try expectError("(echo) >", "syntax error near unexpected token `newline'", atLine: 1, column: 9)
        try expectError("{ echo; } <", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("(echo) >&", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("{ echo; } >>", "syntax error near unexpected token `newline'", atLine: 1, column: 13)
        try expectError("(echo) <<", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("{ echo; } <<<", "syntax error near unexpected token `newline'", atLine: 1, column: 14)
        try expectError("(echo) <&", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("{ echo; } <(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 11)
        try expectError("(echo) >(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 8)
        try expectError("{ echo; } &>", "syntax error near unexpected token `newline'", atLine: 1, column: 13)
        try expectError("{ echo; } 2>&", "syntax error near unexpected token `newline'", atLine: 1, column: 14)
        try expectError("(echo) {fd}>", "syntax error near unexpected token `newline'", atLine: 1, column: 13)
        try expectError("{ echo; } 2<<", "syntax error near unexpected token `newline'", atLine: 1, column: 14)
        try expectError("{ echo; } <<-", "syntax error near unexpected token `newline'", atLine: 1, column: 14)
        try expectError("{ echo; } 2<<<", "syntax error near unexpected token `newline'", atLine: 1, column: 15)
        try expectError("(echo (a)", "syntax error near unexpected token `a'", atLine: 1, column: 8)
        try expectError("{ echo (a)", "syntax error near unexpected token `a'", atLine: 1, column: 9)
        try expectError("(echo a; echo", "syntax error: unexpected end of file", atLine: 1, column: 14)
        try expectError("{ echo a; echo", "syntax error: unexpected end of file", atLine: 1, column: 15)
        try expectError("echo a)", "syntax error near unexpected token `)'", atLine: 1, column: 7)
        try expectError("echo (echo)", "syntax error near unexpected token `echo'", atLine: 1, column: 7)
        try expectError("echo | )", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("echo | (", "syntax error: unexpected end of file", atLine: 1, column: 9)
        try expectError("echo && )", "syntax error near unexpected token `)'", atLine: 1, column: 9)
        try expectError("echo || (", "syntax error: unexpected end of file", atLine: 1, column: 10)
        try expectError("echo ; )", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("echo & (", "syntax error: unexpected end of file", atLine: 1, column: 9)
        try expectError("echo; }", "syntax error near unexpected token `}'", atLine: 1, column: 7)
        try expectError("echo; {", "syntax error: unexpected end of file", atLine: 1, column: 8)
        try expectError("(echo)&)", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("echo ())", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("echo )(", "syntax error near unexpected token `)'", atLine: 1, column: 6)
    }

    func testFunctions() throws {
        try expectTable([
            ("f() { :; }; f a b", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f a b)@1:13)"),
            ("f() { :; }; f [[", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f \"[[\")@1:13)"),
            ("f() { :; }; f in", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f in)@1:13)"),
            ("f() { :; }; f !", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f \"!\")@1:13)"),
            ("f() { :; }; f time", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f time)@1:13)"),
            ("f() { :; }; f coproc ls", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f coproc ls)@1:13)"),
            ("echo | foo() { :; }", "(program [(echo) | (function foo@1:8 (group (program (:)@1:16)))]@1:1)"),
            ("! foo() { :; }", "(program !(function foo@1:3 (group (program (:)@1:11)))@1:1)"),
            ("echo && foo() { :; }", "(program ((echo)@1:1 && (function foo@1:9 (group (program (:)@1:17)))@1:9))"),
            ("for x in a; do f() { :; } done", "(program (for x in a (program (function f@1:16 (group (program (:)@1:22)))@1:16))@1:1)"),
            ("f() { local x; x=$(echo hi); }", "(program (function f@1:1 (group (program (local x)@1:7 (x=$((program (echo hi)@1:20)))@1:16)))@1:1)"),
            ("function g () { :; }", "(program (function g@1:1 (group (program (:)@1:17)))@1:1)"),
            ("function g { :; }", "(program (function g@1:1 (group (program (:)@1:14)))@1:1)"),
            ("function g { ( :; ) }", "(program (function g@1:1 (group (program (subshell (program (:)@1:16))@1:14)))@1:1)"),
            ("function if { :; }", "(program (function if@1:1 (group (program (:)@1:15)))@1:1)"),
            ("function [[ () { :; }", "(program (function [[@1:1 (group (program (:)@1:18)))@1:1)"),
            ("function in () { :; }", "(program (function in@1:1 (group (program (:)@1:18)))@1:1)"),
            ("func-name.with.dots() { :; }", "(program (function func-name.with.dots@1:1 (group (program (:)@1:25)))@1:1)"),
            ("a/b() { :; }", "(program (function a/b@1:1 (group (program (:)@1:9)))@1:1)"),
            ("*() { :; }", "(program (function *@1:1 (group (program (:)@1:7)))@1:1)"),
            ("\"foo\"() { :; }", "(program (function foo@1:1 (group (program (:)@1:11)))@1:1)"),
            ("foo ( ) { :; }", "(program (function foo@1:1 (group (program (:)@1:11)))@1:1)"),
            ("foo() (echo)", "(program (function foo@1:1 (subshell (program (echo)@1:8)))@1:1)"),
            ("foo() if true; then echo; fi", "(program (function foo@1:1 (if (program (true)@1:10) then (program (echo)@1:21)))@1:1)"),
            ("foo() while false; do :; done", "(program (function foo@1:1 (while (program (false)@1:13) do (program (:)@1:23)))@1:1)"),
            ("foo() for i in a; do echo; done", "(program (function foo@1:1 (for i in a (program (echo)@1:22)))@1:1)"),
            ("foo() case x in x) echo;; esac", "(program (function foo@1:1 (case x(item x (program (echo)@1:20) ;;)))@1:1)"),
            ("foo() select x in a; do break; done", "(program (function foo@1:1 (select x in a (program (break)@1:25)))@1:1)"),
            ("foo() [[ a ]]", "(program (function foo@1:1 [[ a ]])@1:1)"),
            ("foo() ((1))", "(program (function foo@1:1 (( 1 )))@1:1)"),
            ("foo() { bar() { :; }; }", "(program (function foo@1:1 (group (program (function bar@1:9 (group (program (:)@1:17)))@1:9)))@1:1)"),
            ("foo() { :; }; foo", "(program (function foo@1:1 (group (program (:)@1:9)))@1:1 (foo)@1:15)"),
            ("foo() { :; } && echo", "(program ((function foo@1:1 (group (program (:)@1:9)))@1:1 && (echo)@1:17))"),
            ("foo() { :; } | cat", "(program [(function foo@1:1 (group (program (:)@1:9))) | (cat)]@1:1)"),
            ("foo() { :; } & ", "(program ((function foo@1:1 (group (program (:)@1:9)))@1:1 & @1:1))"),
            ("  f() { :; }", "(program (function f@1:3 (group (program (:)@1:9)))@1:3)"),
            ("f()\n{ :; }", "(program (function f@1:1 (group (program (:)@2:3)))@1:1)"),
            ("function foo\n{ :; }", "(program (function foo@1:1 (group (program (:)@2:3)))@1:1)"),
            ("f() { :; } >f", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 >f)"),
            ("f() { :; } >f 2>&1", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 >f 2>&1)"),
            ("function a-b-c () { :; }", "(program (function a-b-c@1:1 (group (program (:)@1:21)))@1:1)"),
            ("function a.b { :; }", "(program (function a.b@1:1 (group (program (:)@1:16)))@1:1)"),
            ("f() { time ls; }", "(program (function f@1:1 (group (program (time (ls)@1:12)@1:7)))@1:1)"),
            ("f() { ! ls; }", "(program (function f@1:1 (group (program !(ls)@1:7)))@1:1)"),
            ("f() { coproc { :; }; }", "(program (function f@1:1 (group (program (coproc nil (group (program (:)@1:16)))@1:7)))@1:1)"),
            ("f() { :; }; f() { :; }; echo", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (function f@1:13 (group (program (:)@1:19)))@1:13 (echo)@1:25)"),
            ("f() (echo) >f", "(program (function f@1:1 (subshell (program (echo)@1:6)))@1:1 >f)"),
            ("f() (echo) | cat", "(program [(function f@1:1 (subshell (program (echo)@1:6))) | (cat)]@1:1)"),
            ("f() (echo); echo", "(program (function f@1:1 (subshell (program (echo)@1:6)))@1:1 (echo)@1:13)"),
            ("f() { :; }; echo", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (echo)@1:13)"),
            ("f() { :; } || echo", "(program ((function f@1:1 (group (program (:)@1:7)))@1:1 || (echo)@1:15))"),
            ("f() { :; } <<<x", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 <<<x)"),
            ("f() { :; } <<EOF\nbody\nEOF", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 <<EOF{body\\n})"),
            ("f() { :; } {fd}>f", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 {fd}>f)"),
            ("f() { :; } <f", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 <f)"),
            ("f() { :; } 2>&1", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 2>&1)"),
            ("f() { :; } #c\necho", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (echo)@2:1)"),
            ("f() { :; } #c", "(program (function f@1:1 (group (program (:)@1:7)))@1:1)"),
            ("function f { :; } >f", "(program (function f@1:1 (group (program (:)@1:14)))@1:1 >f)"),
            ("function f () (echo)", "(program (function f@1:1 (subshell (program (echo)@1:16)))@1:1)"),
            ("function f () [[ a ]]", "(program (function f@1:1 [[ a ]])@1:1)"),
            ("function f () ((1))", "(program (function f@1:1 (( 1 )))@1:1)"),
            ("function f () for x in a; do :; done", "(program (function f@1:1 (for x in a (program (:)@1:30)))@1:1)"),
            ("function f () while false; do :; done", "(program (function f@1:1 (while (program (false)@1:21) do (program (:)@1:31)))@1:1)"),
            ("function f () until false; do :; done", "(program (function f@1:1 (until (program (false)@1:21) do (program (:)@1:31)))@1:1)"),
            ("function f () case x in a) ;; esac", "(program (function f@1:1 (case x(item a nil ;;)))@1:1)"),
            ("function f () select x in a; do break; done", "(program (function f@1:1 (select x in a (program (break)@1:33)))@1:1)"),
            ("function f () if true; then :; fi", "(program (function f@1:1 (if (program (true)@1:18) then (program (:)@1:29)))@1:1)"),
            ("function f () { :; } | cat", "(program [(function f@1:1 (group (program (:)@1:17))) | (cat)]@1:1)"),
            ("function f () { :; } && echo", "(program ((function f@1:1 (group (program (:)@1:17)))@1:1 && (echo)@1:25))"),
            ("f() { :; } 2>/dev/null", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 2>/dev/null)"),
            ("f() { :; } 2>/dev/null & ", "(program ((function f@1:1 (group (program (:)@1:7)))@1:1 2>/dev/null & @1:1))"),
            ("f() { :; } 2>/dev/null; echo", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 2>/dev/null (echo)@1:25)"),
            ("f() { :; } 2>/dev/null || echo", "(program ((function f@1:1 (group (program (:)@1:7)))@1:1 2>/dev/null || (echo)@1:27))"),
            ("f() { :; }; f; g() { :; }; g", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f)@1:13 (function g@1:16 (group (program (:)@1:22)))@1:16 (g)@1:28)"),
            ("f() { :; }; echo \"$(f)\"", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (echo <\"$((program (f)@1:21))\">)@1:13)"),
            ("f() { :; }; echo ${x:-$(f)}", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (echo ${x :-$((program (f)@1:25))})@1:13)"),
            ("f() (echo a)", "(program (function f@1:1 (subshell (program (echo a)@1:6)))@1:1)"),
            ("f() (echo a; echo b)", "(program (function f@1:1 (subshell (program (echo a)@1:6 (echo b)@1:14)))@1:1)"),
            ("f() (echo a) | cat", "(program [(function f@1:1 (subshell (program (echo a)@1:6))) | (cat)]@1:1)"),
            ("f() { echo a; } | cat", "(program [(function f@1:1 (group (program (echo a)@1:7))) | (cat)]@1:1)"),
            ("f() { echo a; } & echo b", "(program ((function f@1:1 (group (program (echo a)@1:7)))@1:1 & @1:1) (echo b)@1:19)"),
            ("f() { :; }; f & ", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 ((f)@1:13 & @1:13))"),
            ("f() { :; }; f | cat", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 [(f) | (cat)]@1:13)"),
            ("f() { :; }; f && echo", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 ((f)@1:13 && (echo)@1:18))"),
            ("f() { :; }; f || echo", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 ((f)@1:13 || (echo)@1:18))"),
            ("f() { :; }; f;", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f)@1:13)"),
            ("f() { :; }; f &", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 ((f)@1:13 & @1:13))"),
            ("f() { :; }; f >f", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f >f)@1:13)"),
            ("f() { :; }; f 2>&1", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f 2>&1)@1:13)"),
            ("f() { :; }; f a=b", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f a=b)@1:13)"),
            ("f() { :; }; f \"$@\"", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f <\"${@}\">)@1:13)"),
            ("f() { :; }; f <<<x", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f <<<x)@1:13)"),
            ("f() { :; }; f <<EOF\nbody\nEOF", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f <<EOF{body\\n})@1:13)"),
            ("f() { :; }; f {fd}>f", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f {fd}>f)@1:13)"),
            ("f() { :; }; f <f", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f <f)@1:13)"),
            ("f() { :; }; f -a", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f -a)@1:13)"),
            ("f() { :; }; f #c", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f)@1:13)"),
            ("f() { :; }; f #c\necho", "(program (function f@1:1 (group (program (:)@1:7)))@1:1 (f)@1:13 (echo)@2:1)"),
            ("f()\n{ :; }", "(program (function f@1:1 (group (program (:)@2:3)))@1:1)"),
            ("function foo\n{ :; }", "(program (function foo@1:1 (group (program (:)@2:3)))@1:1)"),
            ("f() # c\n{ :; }", "(program (function f@1:1 (group (program (:)@2:3)))@1:1)"),
            ("f()\n{\n:; }", "(program (function f@1:1 (group (program (:)@3:1)))@1:1)"),
        ])
    }

    func testFunctionErrors() throws {
        try expectError("function", "syntax error near unexpected token `newline'", atLine: 1, column: 9)
        try expectError("function;", "syntax error near unexpected token `;'", atLine: 1, column: 9)
        try expectError("function ()", "syntax error near unexpected token `('", atLine: 1, column: 10)
        try expectError("function if", "syntax error: unexpected end of file", atLine: 1, column: 12)
        try expectError("function foo bar { :; }", "syntax error near unexpected token `bar'", atLine: 1, column: 14)
        try expectError("foo() echo hi", "syntax error near unexpected token `echo'", atLine: 1, column: 7)
        try expectError("foo() time ls", "syntax error near unexpected token `time'", atLine: 1, column: 7)
        try expectError("foo() coproc { :; }", "syntax error near unexpected token `coproc'", atLine: 1, column: 7)
        try expectError("foo() function bar() { :; }", "syntax error near unexpected token `function'", atLine: 1, column: 7)
        try expectError("foo() ! echo", "syntax error near unexpected token `!'", atLine: 1, column: 7)
        try expectError("foo() | cat", "syntax error near unexpected token `|'", atLine: 1, column: 7)
        try expectError("a=1 foo() { :; }", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError(">f foo() { :; }", "syntax error near unexpected token `('", atLine: 1, column: 7)
        try expectError("foo bar() { :; }", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("foo () () { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 9)
        try expectError("[[ () { :; }", "unexpected token `)' in conditional command", atLine: 1, column: 5)
        try expectError("if () { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 5)
        try expectError("time () { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 7)
        try expectError("! () { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 4)
        try expectError("{ () { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 4)
        try expectError("(( )) { :; }", "syntax error near unexpected token `{'", atLine: 1, column: 7)
        try expectError("() { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 2)
        try expectError("in() { :; }", "syntax error near unexpected token `in'", atLine: 1, column: 1)
        try expectError("do() { :; }", "syntax error near unexpected token `do'", atLine: 1, column: 1)
        try expectError("done() { :; }", "syntax error near unexpected token `done'", atLine: 1, column: 1)
        try expectError("then() { :; }", "syntax error near unexpected token `then'", atLine: 1, column: 1)
        try expectError("fi() { :; }", "syntax error near unexpected token `fi'", atLine: 1, column: 1)
        try expectError("else() { :; }", "syntax error near unexpected token `else'", atLine: 1, column: 1)
        try expectError("elif() { :; }", "syntax error near unexpected token `elif'", atLine: 1, column: 1)
        try expectError("esac() { :; }", "syntax error near unexpected token `esac'", atLine: 1, column: 1)
        try expectError("for() { :; }", "syntax error near unexpected token `('", atLine: 1, column: 4)
        try expectError("while() { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 7)
        try expectError("until() { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 7)
        try expectError("case() { :; }", "syntax error near unexpected token `('", atLine: 1, column: 5)
        try expectError("select() { :; }", "syntax error near unexpected token `('", atLine: 1, column: 7)
        try expectError("coproc() { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("function() { :; }", "syntax error near unexpected token `('", atLine: 1, column: 9)
        try expectError("time() { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 6)
        try expectError("]] () { :; }", "syntax error near unexpected token `]]'", atLine: 1, column: 1)
        try expectError("} () { :; }", "syntax error near unexpected token `}'", atLine: 1, column: 1)
        try expectError("a=() { :; }", "syntax error near unexpected token `}'", atLine: 1, column: 11)
        try expectError("f()", "syntax error: unexpected end of file", atLine: 1, column: 4)
        try expectError("f(", "syntax error near unexpected token `newline'", atLine: 1, column: 3)
        try expectError("f() {", "syntax error: unexpected end of file", atLine: 1, column: 6)
        try expectError("f() { :;", "syntax error: unexpected end of file", atLine: 1, column: 9)
        try expectError("f() ()", "syntax error near unexpected token `)'", atLine: 1, column: 6)
        try expectError("f() ( )", "syntax error near unexpected token `)'", atLine: 1, column: 7)
        try expectError("f() ()() { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 6)
        try expectError("f() a", "syntax error near unexpected token `a'", atLine: 1, column: 5)
        try expectError("f() a=b", "syntax error near unexpected token `a=b'", atLine: 1, column: 5)
        try expectError("f() $x", "syntax error near unexpected token `$x'", atLine: 1, column: 5)
        try expectError("f() ;; ", "syntax error near unexpected token `;;'", atLine: 1, column: 5)
        try expectError("f() ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 5)
        try expectError("f() )", "syntax error near unexpected token `)'", atLine: 1, column: 5)
        try expectError("f() ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 5)
        try expectError("f() }", "syntax error near unexpected token `}'", atLine: 1, column: 5)
        try expectError("f() (", "syntax error: unexpected end of file", atLine: 1, column: 6)
        try expectError("f() [[", "unexpected token `EOF' in conditional command", atLine: 1, column: 7)
        try expectError("function (( { :; }", "syntax error near unexpected token `('", atLine: 1, column: 10)
        try expectError("function () { :; }", "syntax error near unexpected token `('", atLine: 1, column: 10)
        try expectError("function f g", "syntax error near unexpected token `g'", atLine: 1, column: 12)
        try expectError("function f () ()", "syntax error near unexpected token `)'", atLine: 1, column: 16)
        try expectError("function f () ( )", "syntax error near unexpected token `)'", atLine: 1, column: 17)
        try expectError("function f () a", "syntax error near unexpected token `a'", atLine: 1, column: 15)
        try expectError("function f () ;; ", "syntax error near unexpected token `;;'", atLine: 1, column: 15)
        try expectError("function f () )", "syntax error near unexpected token `)'", atLine: 1, column: 15)
        try expectError("function f () }", "syntax error near unexpected token `}'", atLine: 1, column: 15)
        try expectError("function f () f", "syntax error near unexpected token `f'", atLine: 1, column: 15)
        try expectError("function f () time ls", "syntax error near unexpected token `time'", atLine: 1, column: 15)
        try expectError("function f () coproc ls", "syntax error near unexpected token `coproc'", atLine: 1, column: 15)
        try expectError("function f () function g { :; }", "syntax error near unexpected token `function'", atLine: 1, column: 15)
        try expectError("function f () ! ls", "syntax error near unexpected token `!'", atLine: 1, column: 15)
        try expectError("function f () | cat", "syntax error near unexpected token `|'", atLine: 1, column: 15)
        try expectError("echo foo() { :; }", "syntax error near unexpected token `('", atLine: 1, column: 9)
        try expectError("f() { :; } a", "syntax error near unexpected token `a'", atLine: 1, column: 12)
        try expectError("f() { :; } a=b", "syntax error near unexpected token `a=b'", atLine: 1, column: 12)
        try expectError("f() { :; } $x", "syntax error near unexpected token `$x'", atLine: 1, column: 12)
        try expectError("f() { :; } \"a\"", "syntax error near unexpected token `\"a\"'", atLine: 1, column: 12)
        try expectError("f() { :; } ;; ", "syntax error near unexpected token `;;'", atLine: 1, column: 12)
        try expectError("f() { :; } ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 12)
        try expectError("f() { :; } )", "syntax error near unexpected token `)'", atLine: 1, column: 12)
        try expectError("f() { :; } (", "syntax error near unexpected token `('", atLine: 1, column: 12)
        try expectError("f() { :; } ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 12)
        try expectError("f() { :; } !", "syntax error near unexpected token `!'", atLine: 1, column: 12)
        try expectError("f() { :; } in", "syntax error near unexpected token `in'", atLine: 1, column: 12)
        try expectError("f() { :; } then", "syntax error near unexpected token `then'", atLine: 1, column: 12)
        try expectError("f() { :; } done", "syntax error near unexpected token `done'", atLine: 1, column: 12)
        try expectError("f() { :; } fi", "syntax error near unexpected token `fi'", atLine: 1, column: 12)
        try expectError("f() { :; } esac", "syntax error near unexpected token `esac'", atLine: 1, column: 12)
        try expectError("f() { :; } else", "syntax error near unexpected token `else'", atLine: 1, column: 12)
        try expectError("f() { :; } elif", "syntax error near unexpected token `elif'", atLine: 1, column: 12)
        try expectError("f() { :; } time", "syntax error near unexpected token `time'", atLine: 1, column: 12)
        try expectError("f() { :; } coproc ls", "syntax error near unexpected token `coproc'", atLine: 1, column: 12)
        try expectError("f() { :; } function g { :; }", "syntax error near unexpected token `function'", atLine: 1, column: 12)
        try expectError("f() { :; } f", "syntax error near unexpected token `f'", atLine: 1, column: 12)
        try expectError("f() { :; } echo", "syntax error near unexpected token `echo'", atLine: 1, column: 12)
        try expectError("f() { :; } [[", "syntax error near unexpected token `[['", atLine: 1, column: 12)
        try expectError("f() { :; } ((", "unexpected EOF while looking for matching `)'", atLine: 1, column: 12)
        try expectError("f() { :; } (echo)", "syntax error near unexpected token `('", atLine: 1, column: 12)
        try expectError("f() { :; } { echo; }", "syntax error near unexpected token `{'", atLine: 1, column: 12)
        try expectError("f() { :; } [[ a ]]", "syntax error near unexpected token `[['", atLine: 1, column: 12)
        try expectError("f() { :; } ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 14)
        try expectError("f() { :; } 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 14)
        try expectError("f() { :; } >", "syntax error near unexpected token `newline'", atLine: 1, column: 13)
        try expectError("f() { :; } <", "syntax error near unexpected token `newline'", atLine: 1, column: 13)
        try expectError("f() { :; } <(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 12)
        try expectError("f() { :; } >(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 12)
        try expectError("f() { :; } |&", "syntax error: unexpected end of file", atLine: 1, column: 14)
        try expectError("f() { :; } |", "syntax error: unexpected end of file", atLine: 1, column: 13)
        try expectError("f() { :; } &&", "syntax error: unexpected end of file", atLine: 1, column: 14)
        try expectError("f() { :; } ||", "syntax error: unexpected end of file", atLine: 1, column: 14)
        try expectError("f() { :; } & &", "syntax error near unexpected token `&'", atLine: 1, column: 14)
        try expectError("f() { :; } <<", "syntax error near unexpected token `newline'", atLine: 1, column: 14)
        try expectError("f() { :; } <<<", "syntax error near unexpected token `newline'", atLine: 1, column: 15)
        try expectError("f() { :; } &>", "syntax error near unexpected token `newline'", atLine: 1, column: 14)
        try expectError("f() { :; } 2>&", "syntax error near unexpected token `newline'", atLine: 1, column: 15)
        try expectError("f() { :; } {fd}>", "syntax error near unexpected token `newline'", atLine: 1, column: 17)
        try expectError("f() { :; } ;;&", "syntax error near unexpected token `;;&'", atLine: 1, column: 12)
        try expectError("f() { :; } 2>&1 a", "syntax error near unexpected token `a'", atLine: 1, column: 17)
        try expectError("f() { :; } >f a", "syntax error near unexpected token `a'", atLine: 1, column: 15)
        try expectError("f() { :; } >f a=b", "syntax error near unexpected token `a=b'", atLine: 1, column: 15)
        try expectError("f() { :; } >f (echo)", "syntax error near unexpected token `('", atLine: 1, column: 15)
        try expectError("f() { :; } >f { echo; }", "syntax error near unexpected token `{'", atLine: 1, column: 15)
        try expectError("f() { :; } >f [[", "syntax error near unexpected token `[['", atLine: 1, column: 15)
        try expectError("f() { :; } >f in", "syntax error near unexpected token `in'", atLine: 1, column: 15)
        try expectError("f() { :; } >f !", "syntax error near unexpected token `!'", atLine: 1, column: 15)
        try expectError("f() { :; } >f time", "syntax error near unexpected token `time'", atLine: 1, column: 15)
        try expectError("f() { :; } >f coproc ls", "syntax error near unexpected token `coproc'", atLine: 1, column: 15)
        try expectError("f() { :; } >f -a", "syntax error near unexpected token `-a'", atLine: 1, column: 15)
        try expectError("f() { :; } >f ;;", "syntax error near unexpected token `;;'", atLine: 1, column: 15)
        try expectError("f() { :; } >f ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 15)
        try expectError("f() { :; } >f )", "syntax error near unexpected token `)'", atLine: 1, column: 15)
        try expectError("f() { :; } >f (", "syntax error near unexpected token `('", atLine: 1, column: 15)
        try expectError("f() { :; } >f 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 17)
        try expectError("f() { :; } >f <(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 15)
        try expectError("f() { :; }; f f() { :; }", "syntax error near unexpected token `('", atLine: 1, column: 16)
        try expectError("f() { :; }; f (echo)", "syntax error near unexpected token `echo'", atLine: 1, column: 16)
        try expectError("f() { :; }; f { echo; }", "syntax error near unexpected token `}'", atLine: 1, column: 23)
        try expectError("f() { :; }; f ;;", "syntax error near unexpected token `;;'", atLine: 1, column: 15)
        try expectError("f() { :; }; f ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 15)
        try expectError("f() { :; }; f )", "syntax error near unexpected token `)'", atLine: 1, column: 15)
        try expectError("f() { :; }; f (", "syntax error near unexpected token `newline'", atLine: 1, column: 16)
        try expectError("f() { :; }; f 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 17)
        try expectError("f() { :; }; f <(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 15)
        try expectError("f (x)", "syntax error near unexpected token `x'", atLine: 1, column: 4)
        try expectError("f (", "syntax error near unexpected token `newline'", atLine: 1, column: 4)
        try expectError("f (\n) { :; }", "syntax error near unexpected token `newline'", atLine: 1, column: 4)
        try expectError("\"a\" (x)", "syntax error near unexpected token `x'", atLine: 1, column: 6)
        try expectError("$x (y)", "syntax error near unexpected token `y'", atLine: 1, column: 5)
        try expectError("f() { :; } f (x)", "syntax error near unexpected token `f'", atLine: 1, column: 12)
        try expectError("echo | f (x)", "syntax error near unexpected token `x'", atLine: 1, column: 11)
        try expectError("for() { :; }", "syntax error near unexpected token `('", atLine: 1, column: 4)
    }

    func testCoprocesses() throws {
        try expectTable([
            ("coproc foo", "(program (coproc nil (group (program (foo)@1:8)))@1:1)"),
            ("coproc a=1", "(program (coproc nil (group (program (a=1)@1:8)))@1:1)"),
            ("coproc time ls", "(program (coproc nil (group (program (time ls)@1:8)))@1:1)"),
            ("coproc foo bar baz\n{ :; }", "(program (coproc nil (group (program (foo bar baz)@1:8)))@1:1 (group (program (:)@2:3))@2:1)"),
            ("coproc sed 's/a/b/'", "(program (coproc nil (group (program (sed <'s/a/b/'>)@1:8)))@1:1)"),
            ("coproc foo { echo; }", "(program (coproc foo (group (program (echo)@1:14)))@1:1)"),
            ("coproc foo bar", "(program (coproc nil (group (program (foo bar)@1:8)))@1:1)"),
            ("coproc foo\n{ :; }", "(program (coproc foo (group (program (:)@2:3)))@1:1)"),
            ("coproc if true; then echo; fi", "(program (coproc nil (if (program (true)@1:11) then (program (echo)@1:22)))@1:1)"),
            ("coproc NAME ls -l | cat", "(program [(coproc nil (group (program (NAME ls -l)@1:8))) | (cat)]@1:1)"),
            ("coproc foo ( echo )", "(program (coproc foo (subshell (program (echo)@1:14)))@1:1)"),
            ("coproc [[ a ]]", "(program (coproc nil [[ a ]])@1:1)"),
            ("coproc ((1))", "(program (coproc nil (( 1 )))@1:1)"),
            ("coproc time ls", "(program (coproc nil (group (program (time ls)@1:8)))@1:1)"),
            ("coproc -x cmd", "(program (coproc nil (group (program (-x cmd)@1:8)))@1:1)"),
            ("coproc a=1 cmd", "(program (coproc nil (group (program (a=1 cmd)@1:8)))@1:1)"),
            ("coproc ls >f", "(program (coproc nil (group (program (ls >f)@1:8)))@1:1)"),
            ("coproc foo { :; } >f", "(program (coproc foo (group (program (:)@1:14)))@1:1 >f)"),
            ("coproc COPROC { echo x; }", "(program (coproc COPROC (group (program (echo x)@1:17)))@1:1)"),
            ("coproc { echo; }", "(program (coproc nil (group (program (echo)@1:10)))@1:1)"),
            ("coproc ls | cat", "(program [(coproc nil (group (program (ls)@1:8))) | (cat)]@1:1)"),
            ("coproc ls\n", "(program (coproc nil (group (program (ls)@1:8)))@1:1)"),
            ("coproc foo bar\n", "(program (coproc nil (group (program (foo bar)@1:8)))@1:1)"),
            ("coproc foo { :; }; echo", "(program (coproc foo (group (program (:)@1:14)))@1:1 (echo)@1:20)"),
            ("coproc foo { :; } & ", "(program ((coproc foo (group (program (:)@1:14)))@1:1 & @1:1))"),
            ("coproc foo { :; } | cat", "(program [(coproc foo (group (program (:)@1:14))) | (cat)]@1:1)"),
            ("coproc echo hi | cat", "(program [(coproc nil (group (program (echo hi)@1:8))) | (cat)]@1:1)"),
            ("coproc while false; do :; done", "(program (coproc nil (while (program (false)@1:14) do (program (:)@1:24)))@1:1)"),
            ("coproc for x in a; do :; done", "(program (coproc nil (for x in a (program (:)@1:23)))@1:1)"),
            ("coproc case x in a) ;; esac", "(program (coproc nil (case x(item a nil ;;)))@1:1)"),
            ("coproc select x in a; do break; done", "(program (coproc nil (select x in a (program (break)@1:26)))@1:1)"),
            ("coproc until false; do :; done", "(program (coproc nil (until (program (false)@1:14) do (program (:)@1:24)))@1:1)"),
            ("coproc [[ a ]] && echo", "(program ((coproc nil [[ a ]])@1:1 && (echo)@1:19))"),
            ("coproc ((1)) && echo", "(program ((coproc nil (( 1 )))@1:1 && (echo)@1:17))"),
            ("coproc a b c", "(program (coproc nil (group (program (a b c)@1:8)))@1:1)"),
            ("coproc \"a b\"", "(program (coproc nil (group (program (<\"a b\">)@1:8)))@1:1)"),
            ("coproc 'a b'", "(program (coproc nil (group (program (<'a b'>)@1:8)))@1:1)"),
            ("coproc $x", "(program (coproc nil (group (program (${x})@1:8)))@1:1)"),
            ("coproc \"$x\"", "(program (coproc nil (group (program (<\"${x}\">)@1:8)))@1:1)"),
            ("coproc $(echo x)", "(program (coproc nil (group (program ($((program (echo x)@1:10)))@1:8)))@1:1)"),
            ("coproc -p", "(program (coproc nil (group (program (-p)@1:8)))@1:1)"),
            ("coproc --", "(program (coproc nil (group (program (--)@1:8)))@1:1)"),
            ("coproc -", "(program (coproc nil (group (program (-)@1:8)))@1:1)"),
            ("coproc ./cmd", "(program (coproc nil (group (program (./cmd)@1:8)))@1:1)"),
            ("coproc /bin/ls", "(program (coproc nil (group (program (/bin/ls)@1:8)))@1:1)"),
            ("coproc a=1", "(program (coproc nil (group (program (a=1)@1:8)))@1:1)"),
            ("coproc a=1 b=2", "(program (coproc nil (group (program (a=1 b=2)@1:8)))@1:1)"),
            ("coproc ls 2>&1", "(program (coproc nil (group (program (ls 2>&1)@1:8)))@1:1)"),
            ("coproc foo { :; } 2>&1", "(program (coproc foo (group (program (:)@1:14)))@1:1 2>&1)"),
            ("coproc { :; } 2>&1", "(program (coproc nil (group (program (:)@1:10)))@1:1 2>&1)"),
            ("coproc ls <<<x", "(program (coproc nil (group (program (ls <<<x)@1:8)))@1:1)"),
            ("coproc foo (echo) 2>&1", "(program (coproc foo (subshell (program (echo)@1:13)))@1:1 2>&1)"),
            ("coproc foo bar | cat | cat", "(program [(coproc nil (group (program (foo bar)@1:8))) | (cat) | (cat)]@1:1)"),
            ("coproc foo bar & ", "(program ((coproc nil (group (program (foo bar)@1:8)))@1:1 & @1:1))"),
            ("coproc foo bar && echo", "(program ((coproc nil (group (program (foo bar)@1:8)))@1:1 && (echo)@1:19))"),
            ("coproc foo bar; echo", "(program (coproc nil (group (program (foo bar)@1:8)))@1:1 (echo)@1:17)"),
            ("coproc time { :; }", "(program (coproc time (group (program (:)@1:15)))@1:1)"),
            ("coproc time ls", "(program (coproc nil (group (program (time ls)@1:8)))@1:1)"),
            ("coproc a=1", "(program (coproc nil (group (program (a=1)@1:8)))@1:1)"),
            ("coproc \"a\" { :; }", "(program (coproc a (group (program (:)@1:14)))@1:1)"),
            ("coproc $x { :; }", "(program (coproc $x (group (program (:)@1:13)))@1:1)"),
            ("coproc a-b { :; }", "(program (coproc a-b (group (program (:)@1:14)))@1:1)"),
            ("coproc - { :; }", "(program (coproc - (group (program (:)@1:12)))@1:1)"),
            ("coproc -- { :; }", "(program (coproc -- (group (program (:)@1:13)))@1:1)"),
            ("coproc ./x { :; }", "(program (coproc ./x (group (program (:)@1:14)))@1:1)"),
        ])
    }

    func testCoprocessErrors() throws {
        try expectError("coproc", "syntax error near unexpected token `newline'", atLine: 1, column: 7)
        try expectError("coproc\nls\n", "syntax error near unexpected token `newline'", atLine: 1, column: 7)
        try expectError("coproc ! ls", "syntax error near unexpected token `!'", atLine: 1, column: 8)
        try expectError("coproc function f { :; }", "syntax error near unexpected token `function'", atLine: 1, column: 8)
        try expectError("coproc coproc { :; }", "syntax error near unexpected token `coproc'", atLine: 1, column: 8)
        try expectError("coproc in", "syntax error near unexpected token `in'", atLine: 1, column: 8)
        try expectError("coproc do", "syntax error near unexpected token `do'", atLine: 1, column: 8)
        try expectError("coproc done", "syntax error near unexpected token `done'", atLine: 1, column: 8)
        try expectError("coproc [[ ]] ", "syntax error near `]]'", atLine: 1, column: 11)
        try expectError("coproc (( ", "unexpected EOF while looking for matching `)'", atLine: 1, column: 8)
        try expectError("coproc {", "syntax error: unexpected end of file", atLine: 1, column: 9)
        try expectError("coproc (", "syntax error: unexpected end of file", atLine: 1, column: 9)
        try expectError("coproc ls\n| cat\n", "syntax error near unexpected token `|'", atLine: 2, column: 1)
        try expectError("coproc >", "syntax error near unexpected token `newline'", atLine: 1, column: 9)
        try expectError("coproc if", "syntax error: unexpected end of file", atLine: 1, column: 10)
        try expectError("coproc then", "syntax error near unexpected token `then'", atLine: 1, column: 8)
        try expectError("coproc fi", "syntax error near unexpected token `fi'", atLine: 1, column: 8)
        try expectError("coproc else", "syntax error near unexpected token `else'", atLine: 1, column: 8)
        try expectError("coproc elif", "syntax error near unexpected token `elif'", atLine: 1, column: 8)
        try expectError("coproc esac", "syntax error near unexpected token `esac'", atLine: 1, column: 8)
        try expectError("coproc ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 8)
        try expectError("coproc }", "syntax error near unexpected token `}'", atLine: 1, column: 8)
        try expectError("coproc ;; ", "syntax error near unexpected token `;;'", atLine: 1, column: 8)
        try expectError("coproc ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 8)
        try expectError("coproc )", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("coproc (", "syntax error: unexpected end of file", atLine: 1, column: 9)
        try expectError("coproc select", "syntax error near unexpected token `newline'", atLine: 1, column: 14)
        try expectError("coproc for", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("coproc while", "syntax error: unexpected end of file", atLine: 1, column: 13)
        try expectError("coproc until", "syntax error: unexpected end of file", atLine: 1, column: 13)
        try expectError("coproc case", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("coproc [[", "unexpected token `EOF' in conditional command", atLine: 1, column: 10)
        try expectError("coproc ls 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 13)
        try expectError("coproc ls >", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("coproc foo { :; } a", "syntax error near unexpected token `a'", atLine: 1, column: 19)
        try expectError("coproc foo { :; } a=b", "syntax error near unexpected token `a=b'", atLine: 1, column: 19)
        try expectError("coproc foo { :; } f", "syntax error near unexpected token `f'", atLine: 1, column: 19)
        try expectError("coproc foo { :; } (echo)", "syntax error near unexpected token `('", atLine: 1, column: 19)
        try expectError("coproc foo { :; } [[ a ]]", "syntax error near unexpected token `[['", atLine: 1, column: 19)
        try expectError("coproc foo { :; } ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 21)
        try expectError("coproc foo { :; } ;;", "syntax error near unexpected token `;;'", atLine: 1, column: 19)
        try expectError("coproc foo { :; } ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 19)
        try expectError("coproc foo { :; } )", "syntax error near unexpected token `)'", atLine: 1, column: 19)
        try expectError("coproc foo { :; } in", "syntax error near unexpected token `in'", atLine: 1, column: 19)
        try expectError("coproc foo { :; } !", "syntax error near unexpected token `!'", atLine: 1, column: 19)
        try expectError("coproc foo { :; } time", "syntax error near unexpected token `time'", atLine: 1, column: 19)
        try expectError("coproc foo { :; } coproc ls", "syntax error near unexpected token `coproc'", atLine: 1, column: 19)
        try expectError("coproc foo { :; } 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 21)
        try expectError("coproc foo { :; } <(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 19)
        try expectError("coproc foo { echo; } }", "syntax error near unexpected token `}'", atLine: 1, column: 22)
        try expectError("coproc foo { echo; } echo", "syntax error near unexpected token `echo'", atLine: 1, column: 22)
        try expectError("coproc foo { echo; } \"a\"", "syntax error near unexpected token `\"a\"'", atLine: 1, column: 22)
        try expectError("coproc foo { echo; } $x", "syntax error near unexpected token `$x'", atLine: 1, column: 22)
        try expectError("coproc foo { echo; } -a", "syntax error near unexpected token `-a'", atLine: 1, column: 22)
        try expectError("coproc foo { echo; } f() { :; }", "syntax error near unexpected token `f'", atLine: 1, column: 22)
        try expectError("coproc foo { echo; } function g { :; }", "syntax error near unexpected token `function'", atLine: 1, column: 22)
        try expectError("coproc foo { echo; } 2>&1 a", "syntax error near unexpected token `a'", atLine: 1, column: 27)
        try expectError("coproc foo { echo; } >f a", "syntax error near unexpected token `a'", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f (echo)", "syntax error near unexpected token `('", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f f", "syntax error near unexpected token `f'", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f ;;", "syntax error near unexpected token `;;'", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f )", "syntax error near unexpected token `)'", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f (", "syntax error near unexpected token `('", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f in", "syntax error near unexpected token `in'", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 27)
        try expectError("coproc foo { echo; } >f <(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f !", "syntax error near unexpected token `!'", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f time", "syntax error near unexpected token `time'", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f coproc ls", "syntax error near unexpected token `coproc'", atLine: 1, column: 25)
        try expectError("coproc foo { echo; } >f -a", "syntax error near unexpected token `-a'", atLine: 1, column: 25)
        try expectError("coproc coproc { :; }", "syntax error near unexpected token `coproc'", atLine: 1, column: 8)
        try expectError("coproc then { :; }", "syntax error near unexpected token `then'", atLine: 1, column: 8)
        try expectError("coproc else { :; }", "syntax error near unexpected token `else'", atLine: 1, column: 8)
        try expectError("coproc fi { :; }", "syntax error near unexpected token `fi'", atLine: 1, column: 8)
        try expectError("coproc for { :; }", "syntax error near unexpected token `:'", atLine: 1, column: 14)
        try expectError("coproc in { :; }", "syntax error near unexpected token `in'", atLine: 1, column: 8)
        try expectError("coproc until { :; }", "syntax error: unexpected end of file", atLine: 1, column: 20)
        try expectError("coproc while { :; }", "syntax error: unexpected end of file", atLine: 1, column: 20)
        try expectError("coproc do { :; }", "syntax error near unexpected token `do'", atLine: 1, column: 8)
        try expectError("coproc done { :; }", "syntax error near unexpected token `done'", atLine: 1, column: 8)
        try expectError("coproc case { :; }", "syntax error near unexpected token `:'", atLine: 1, column: 15)
        try expectError("coproc esac { :; }", "syntax error near unexpected token `esac'", atLine: 1, column: 8)
        try expectError("coproc select { :; }", "syntax error near unexpected token `:'", atLine: 1, column: 17)
        try expectError("coproc function { :; }", "syntax error near unexpected token `function'", atLine: 1, column: 8)
        try expectError("coproc { { :; }", "syntax error: unexpected end of file", atLine: 1, column: 16)
        try expectError("coproc } { :; }", "syntax error near unexpected token `}'", atLine: 1, column: 8)
        try expectError("coproc [[ { :; }", "conditional binary operator expected", atLine: 1, column: 13)
        try expectError("coproc ]] { :; }", "syntax error near unexpected token `]]'", atLine: 1, column: 8)
        try expectError("coproc ! { :; }", "syntax error near unexpected token `!'", atLine: 1, column: 8)
        try expectError("coproc a=b { :; }", "syntax error near unexpected token `}'", atLine: 1, column: 17)
        try expectError("coproc ( { :; }", "syntax error: unexpected end of file", atLine: 1, column: 16)
        try expectError("coproc ) { :; }", "syntax error near unexpected token `)'", atLine: 1, column: 8)
    }

    func testArithmeticCommands() throws {
        try expectTable([
            ("(( 1 ) )", "(program (subshell (program (subshell (program (1)@1:4))@1:2))@1:1)"),
            ("(( 1) )", "(program (subshell (program (subshell (program (1)@1:4))@1:2))@1:1)"),
            ("echo $(( 1 + 2) )", "(program (echo $((program (subshell (program (1 + 2)@1:10))@1:8)))@1:1)"),
            ("echo $(( a))b", "(program (echo <$(( a ))b>)@1:1)"),
            ("echo $(( a)) b", "(program (echo $(( a )) b)@1:1)"),
            ("echo $((((1))))", "(program (echo $(( ((1)) )))@1:1)"),
            ("echo $(( 1 )) a", "(program (echo $(( 1 )) a)@1:1)"),
            ("((0))", "(program (( 0 ))@1:1)"),
            ("(( 1 ))", "(program (( 1 ))@1:1)"),
            ("(( 1+1 ))", "(program (( 1+1 ))@1:1)"),
            ("(( a=b, c=d ))", "(program (( a=b, c=d ))@1:1)"),
            ("(( a[0] ))", "(program (( a[0] ))@1:1)"),
            ("(( a=(1,2) ))", "(program (( a=(1,2) ))@1:1)"),
            ("(( $(echo 1) ))", "(program (( $(echo 1) ))@1:1)"),
            ("(( ${x} ))", "(program (( ${x} ))@1:1)"),
            ("(( x$(y)z ))", "(program (( x$(y)z ))@1:1)"),
            ("(( 'a' ))", "(program (( 'a' ))@1:1)"),
            ("(( \"a\" ))", "(program (( \"a\" ))@1:1)"),
            ("(( a\\(b ))", "(program (( a\\(b ))@1:1)"),
            ("(( a\\)b ))", "(program (( a\\)b ))@1:1)"),
            ("(( a\\b ))", "(program (( a\\b ))@1:1)"),
            ("(( a\"b\"c ))", "(program (( a\"b\"c ))@1:1)"),
            ("(( a'b'c ))", "(program (( a'b'c ))@1:1)"),
            ("(( `echo 1` ))", "(program (( `echo 1` ))@1:1)"),
            ("(( $((1)) ))", "(program (( $((1)) ))@1:1)"),
            ("(( $[1] ))", "(program (( $[1] ))@1:1)"),
            ("((1)) >f", "(program (( 1 ))@1:1 >f)"),
            ("((1)) && echo", "(program ((( 1 ))@1:1 && (echo)@1:10))"),
            ("((1)) | cat", "(program [(( 1 )) | (cat)]@1:1)"),
            ("((\n1+1\n))", "(program (( 1+1 ))@1:1)"),
            ("(( 1 )); echo", "(program (( 1 ))@1:1 (echo)@1:10)"),
            ("(( 1 )) & ", "(program ((( 1 ))@1:1 & @1:1))"),
            ("(( 1 )) || echo", "(program ((( 1 ))@1:1 || (echo)@1:12))"),
            ("(( 1 )) 2>&1", "(program (( 1 ))@1:1 2>&1)"),
            ("(( 1 )) <<<x", "(program (( 1 ))@1:1 <<<x)"),
            ("(( 1 )) #c", "(program (( 1 ))@1:1)"),
            ("(( 1 )) #c\necho", "(program (( 1 ))@1:1 (echo)@2:1)"),
            ("(( 1 ))\necho", "(program (( 1 ))@1:1 (echo)@2:1)"),
            ("(( 1 + 2 * 3 ))", "(program (( 1 + 2 * 3 ))@1:1)"),
            ("(( 1 < 2 && 3 > 2 ))", "(program (( 1 < 2 && 3 > 2 ))@1:1)"),
            ("(( ~1, !0, -1, +1 ))", "(program (( ~1, !0, -1, +1 ))@1:1)"),
            ("(( 1 ? 2 : 3 ))", "(program (( 1 ? 2 : 3 ))@1:1)"),
            ("(( 1, 2, 3 ))", "(program (( 1, 2, 3 ))@1:1)"),
            ("(( 1 << 2 >> 1 ))", "(program (( 1 << 2 >> 1 ))@1:1)"),
            ("(( 1 & 2 | 3 ^ 1 ))", "(program (( 1 & 2 | 3 ^ 1 ))@1:1)"),
            ("(( 1 == 1, 1 != 2, 1 <= 2, 1 >= 2 ))", "(program (( 1 == 1, 1 != 2, 1 <= 2, 1 >= 2 ))@1:1)"),
            ("(( 1 && 2 || 3 ))", "(program (( 1 && 2 || 3 ))@1:1)"),
            ("(( ++1, --1, 1++, 1-- ))", "(program (( ++1, --1, 1++, 1-- ))@1:1)"),
            ("(( a += 1, a -= 1, a *= 2, a /= 2, a %= 2, a <<= 1, a >>= 1, a &= 1, a |= 1, a ^= 1 ))", "(program (( a += 1, a -= 1, a *= 2, a /= 2, a %= 2, a <<= 1, a >>= 1, a &= 1, a |= 1, a ^= 1 ))@1:1)"),
            ("(( x[y] ))", "(program (( x[y] ))@1:1)"),
            ("(( x[y[z]] ))", "(program (( x[y[z]] ))@1:1)"),
            ("(( x[++y] ))", "(program (( x[++y] ))@1:1)"),
            ("echo $(( (1) ))", "(program (echo $(( (1) )))@1:1)"),
            ("echo $((1+1) )", "(program (echo $((program (subshell (program (1+1)@1:9))@1:8)))@1:1)"),
            ("echo $(( (1) ) )", "(program (echo $((program (subshell (program (subshell (program (1)@1:11))@1:10))@1:8)))@1:1)"),
            ("echo $(( (1) ))x", "(program (echo <$(( (1) ))x>)@1:1)"),
            ("echo $( ((1)) )", "(program (echo $((program (( 1 ))@1:9)))@1:1)"),
            ("echo $( (1) )", "(program (echo $((program (subshell (program (1)@1:10))@1:9)))@1:1)"),
            ("echo \"$( ((1)) )\"", "(program (echo <\"$((program (( 1 ))@1:10))\">)@1:1)"),
            ("echo $(echo $((1)))", "(program (echo $((program (echo $(( 1 )))@1:8)))@1:1)"),
            ("echo $($(echo 1))", "(program (echo $((program ($((program (echo 1)@1:10)))@1:8)))@1:1)"),
            ("echo $(($(echo 1)+1))", "(program (echo $(( $(echo 1)+1 )))@1:1)"),
            ("echo $(( $(echo 1) ))", "(program (echo $(( $(echo 1) )))@1:1)"),
            ("echo $(( `echo 1` ))", "(program (echo $(( `echo 1` )))@1:1)"),
            ("echo $[1+1]", "(program (echo $(( 1+1 )))@1:1)"),
            ("echo $[x]", "(program (echo $(( x )))@1:1)"),
            ("echo $[]", "(program (echo $((  )))@1:1)"),
            ("echo $[ ]", "(program (echo $((  )))@1:1)"),
            ("echo $[1]", "(program (echo $(( 1 )))@1:1)"),
            ("echo $[1][2]", "(program (echo <$(( 1 ))\"[2]\">)@1:1)"),
            ("echo $[[1]]", "(program (echo $(( [1] )))@1:1)"),
            ("echo $[a[1]]", "(program (echo $(( a[1] )))@1:1)"),
            ("echo $[$[1]]", "(program (echo $(( $[1] )))@1:1)"),
            ("echo $[$((1))]", "(program (echo $(( $((1)) )))@1:1)"),
            ("echo $[\"1\"]", "(program (echo $(( \"1\" )))@1:1)"),
            ("echo $['1']", "(program (echo $(( '1' )))@1:1)"),
            ("echo $[1+1]x", "(program (echo <$(( 1+1 ))x>)@1:1)"),
            ("echo \"$( $[1] )\"", "(program (echo <\"$((program ($(( 1 )))@1:10))\">)@1:1)"),
            ("echo $( $[1] )", "(program (echo $((program ($(( 1 )))@1:9)))@1:1)"),
            ("echo $(((1)))", "(program (echo $(( (1) )))@1:1)"),
            ("echo $(( (1) ))", "(program (echo $(( (1) )))@1:1)"),
            ("echo $(( ((1)) ))", "(program (echo $(( ((1)) )))@1:1)"),
            ("echo \"$((1))\"", "(program (echo <\"$(( 1 ))\">)@1:1)"),
            ("echo '$((1))'", "(program (echo <'$((1))'>)@1:1)"),
            ("echo ${x:-$((1))}", "(program (echo ${x :-$(( 1 ))})@1:1)"),
            ("echo ${x:$((1))}", "(program (echo ${x : $((1))})@1:1)"),
            ("echo ${x:$((1)):$((2))}", "(program (echo ${x : $((1)):$((2))})@1:1)"),
            ("echo $x$((1))", "(program (echo <${x}$(( 1 ))>)@1:1)"),
            ("echo $x$((1))y", "(program (echo <${x}$(( 1 ))y>)@1:1)"),
            ("echo a$(( 1 ))b", "(program (echo <a$(( 1 ))b>)@1:1)"),
            ("echo $((1))$((2))", "(program (echo <$(( 1 ))$(( 2 ))>)@1:1)"),
            ("echo $(($((1))+1))", "(program (echo $(( $((1))+1 )))@1:1)"),
            ("echo $(( 1 + 2 ))", "(program (echo $(( 1 + 2 )))@1:1)"),
            ("echo $((1+2*3))", "(program (echo $(( 1+2*3 )))@1:1)"),
            ("echo $(())", "(program (echo $((  )))@1:1)"),
            ("echo $((a[i]))", "(program (echo $(( a[i] )))@1:1)"),
            ("echo $(( 1 + (2 * 3) ))", "(program (echo $(( 1 + (2 * 3) )))@1:1)"),
            ("echo $(( `echo 1` + 1 ))", "(program (echo $(( `echo 1` + 1 )))@1:1)"),
            ("echo $(( 'a' + \"b\" ))", "(program (echo $(( 'a' + \"b\" )))@1:1)"),
            ("echo $(( a\\ b ))", "(program (echo $(( a\\ b )))@1:1)"),
            ("echo $(( a#b ))", "(program (echo $(( a#b )))@1:1)"),
            ("echo $(( a;b ))", "(program (echo $(( a;b )))@1:1)"),
            ("echo $(( a,b ))", "(program (echo $(( a,b )))@1:1)"),
            ("echo $(( a[b[c]] ))", "(program (echo $(( a[b[c]] )))@1:1)"),
            ("echo $(( $(cat <<EOF)\nbody\nEOF\n))", "(program (echo $(( $(cat <<EOF)\nbody\nEOF )))@1:1)"),
            ("echo $(( a${x}b ))", "(program (echo $(( a${x}b )))@1:1)"),
            ("echo $(( $x ))", "(program (echo $(( $x )))@1:1)"),
            ("echo $(( \"$(echo 1)\" ))", "(program (echo $(( \"$(echo 1)\" )))@1:1)"),
            ("echo $(( x\"y\"z ))", "(program (echo $(( x\"y\"z )))@1:1)"),
            ("echo $((\n1 +\n2\n))", "(program (echo $(( 1 +\n2 )))@1:1)"),
            ("echo $(( \\\n1 ))", "(program (echo $(( \\\n1 )))@1:1)"),
            ("echo $(( a\\\nb ))", "(program (echo $(( a\\\nb )))@1:1)"),
            ("(( x\"y\"z ))", "(program (( x\"y\"z ))@1:1)"),
            ("(( ${x:-1} ))", "(program (( ${x:-1} ))@1:1)"),
            ("(( $((1)) + $((2)) ))", "(program (( $((1)) + $((2)) ))@1:1)"),
            ("((\n))", "(program ((  ))@1:1)"),
            ("((\n1\n))", "(program (( 1 ))@1:1)"),
            ("(( () ))", "(program (( () ))@1:1)"),
            ("(( (1) ))", "(program (( (1) ))@1:1)"),
            ("(( ((1)) ))", "(program (( ((1)) ))@1:1)"),
            ("(((1)))", "(program (( (1) ))@1:1)"),
            ("((1)) && ((2))", "(program ((( 1 ))@1:1 && (( 2 ))@1:10))"),
            ("echo $(( (a)b ))", "(program (echo $(( (a)b )))@1:1)"),
            ("echo $((() ))", "(program (echo $(( () )))@1:1)"),
            ("echo $(()) ", "(program (echo $((  )))@1:1)"),
            ("(( 1 ); echo; )", "(program (subshell (program (subshell (program (1)@1:4))@1:2 (echo)@1:9))@1:1)"),
        ])
    }

    func testArithmeticErrors() throws {
        try expectError("(( 1)))", "syntax error near unexpected token `)'", atLine: 1, column: 7)
        try expectError("(( 1 ) ))", "syntax error near unexpected token `)'", atLine: 1, column: 9)
        try expectError("(( 1 );;", "syntax error near unexpected token `;;'", atLine: 1, column: 7)
        try expectError("(( 1 );; ", "syntax error near unexpected token `;;'", atLine: 1, column: 7)
        try expectError("(( 1 ) & ", "syntax error: unexpected end of file", atLine: 1, column: 10)
        try expectError("(( 1 ) | cat", "syntax error: unexpected end of file", atLine: 1, column: 13)
        try expectError("(( 1 ) a", "syntax error near unexpected token `a'", atLine: 1, column: 8)
        try expectError("(( 1 ) 2>&1", "syntax error: unexpected end of file", atLine: 1, column: 12)
        try expectError("(( 1 );; echo", "syntax error near unexpected token `;;'", atLine: 1, column: 7)
        try expectError("(( 1 );;&", "syntax error near unexpected token `;;&'", atLine: 1, column: 7)
        try expectError("(( 1 ) ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 8)
        try expectError("(( 1 )", "syntax error near `)'", atLine: 1, column: 6)
        try expectError("(( 1 + 2", "unexpected EOF while looking for matching `)'", atLine: 1, column: 1)
        try expectError("((echo a", "unexpected EOF while looking for matching `)'", atLine: 1, column: 1)
        try expectError("(( ", "unexpected EOF while looking for matching `)'", atLine: 1, column: 1)
        try expectError("((", "unexpected EOF while looking for matching `)'", atLine: 1, column: 1)
        try expectError("echo $((1", "unexpected EOF while looking for matching `)'", atLine: 1, column: 6)
        try expectError("echo $((", "unexpected EOF while looking for matching `)'", atLine: 1, column: 6)
        try expectError("echo $(( 1 + 2)", "unexpected EOF while looking for matching `)'", atLine: 1, column: 6)
        try expectError("echo $(( (1 )", "unexpected EOF while looking for matching `)'", atLine: 1, column: 6)
        try expectError("echo $[1", "unexpected EOF while looking for matching `]'", atLine: 1, column: 6)
        try expectError("echo $[", "unexpected EOF while looking for matching `]'", atLine: 1, column: 6)
        try expectError("echo $[a", "unexpected EOF while looking for matching `]'", atLine: 1, column: 6)
        try expectError("echo $(( (a) )) )", "syntax error near unexpected token `)'", atLine: 1, column: 17)
        try expectError("echo $(( (a) )", "unexpected EOF while looking for matching `)'", atLine: 1, column: 6)
        try expectError("echo $(( ((a) )", "unexpected EOF while looking for matching `)'", atLine: 1, column: 6)
        try expectError("echo $(( ((a)) )", "unexpected EOF while looking for matching `)'", atLine: 1, column: 6)
        try expectError("echo $(( a))b))", "syntax error near unexpected token `)'", atLine: 1, column: 14)
        try expectError("echo $(((1))", "unexpected EOF while looking for matching `)'", atLine: 1, column: 6)
        try expectError("echo $(( 1 )) )) ", "syntax error near unexpected token `)'", atLine: 1, column: 15)
        try expectError("echo $(( 1 )) (", "syntax error near unexpected token `('", atLine: 1, column: 15)
        try expectError("echo $(( 1 )) 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 17)
        try expectError("echo $(( 1 )) >(", "unexpected EOF while looking for matching `)'", atLine: 1, column: 15)
        try expectError("(( 1 )", "syntax error near `)'", atLine: 1, column: 6)
        try expectError("(( 1 )\necho", "syntax error near `)'", atLine: 1, column: 6)
        try expectError("(( a ) ; echo", "syntax error: unexpected end of file", atLine: 1, column: 14)
        try expectError("(( a)b ))", "syntax error near unexpected token `b'", atLine: 1, column: 6)
        try expectError("(( a)b", "syntax error near unexpected token `b'", atLine: 1, column: 6)
        try expectError("echo $(( a)", "unexpected EOF while looking for matching `)'", atLine: 1, column: 6)
    }

    func testReservedWordsInCommandPositionOnly() throws {
        try expectTable([
            ("echo [[ x ]]", "(program (echo \"[[\" x \"]]\")@1:1)"),
            ("echo then do done", "(program (echo then do done)@1:1)"),
            ("echo {a,b}", "(program (echo \"{a,b}\")@1:1)"),
            ("x=do", "(program (x=do)@1:1)"),
            ("x=then", "(program (x=then)@1:1)"),
            ("echo in", "(program (echo in)@1:1)"),
            ("echo time", "(program (echo time)@1:1)"),
            ("echo !", "(program (echo \"!\")@1:1)"),
            ("echo !true", "(program (echo \"!true\")@1:1)"),
            ("echo coproc function select", "(program (echo coproc function select)@1:1)"),
            ("echo if then else fi", "(program (echo if then else fi)@1:1)"),
            ("echo [[", "(program (echo \"[[\")@1:1)"),
            ("echo ]]", "(program (echo \"]]\")@1:1)"),
            ("echo }", "(program (echo \"}\")@1:1)"),
            ("echo {", "(program (echo \"{\")@1:1)"),
            ("x=if", "(program (x=if)@1:1)"),
            ("x=[[ ]]", "(program (x=\"[[\" \"]]\")@1:1)"),
            ("x=!", "(program (x=\"!\")@1:1)"),
            ("x=}", "(program (x=\"}\")@1:1)"),
            ("x=]]", "(program (x=\"]]\")@1:1)"),
            ("x=in", "(program (x=in)@1:1)"),
            ("x=time ls", "(program (x=time ls)@1:1)"),
            ("echo \"f()\"", "(program (echo <\"f()\">)@1:1)"),
            ("echo time -p", "(program (echo time -p)@1:1)"),
            ("echo \"time\"", "(program (echo <\"time\">)@1:1)"),
            ("echo {a..c}", "(program (echo \"{a..c}\")@1:1)"),
            ("echo \"{{}}\"", "(program (echo <\"{{}}\">)@1:1)"),
            ("echo ! !", "(program (echo \"!\" \"!\")@1:1)"),
            ("echo in in", "(program (echo in in)@1:1)"),
            ("echo [[\" \"]]", "(program (echo <\"[[\"\" \"\"]]\">)@1:1)"),
            ("echo \"((\"", "(program (echo <\"((\">)@1:1)"),
            ("echo \"((\" \"))\"", "(program (echo <\"((\"> <\"))\">)@1:1)"),
            ("for if in then; do echo if; done", "(program (for if in then (program (echo if)@1:20))@1:1)"),
            ("case if in then) echo esac;; esac", "(program (case if(item then (program (echo esac)@1:18) ;;))@1:1)"),
            ("echo \"|\"", "(program (echo <\"|\">)@1:1)"),
            ("echo \"&&\"", "(program (echo <\"&&\">)@1:1)"),
            ("echo \";;\"", "(program (echo <\";;\">)@1:1)"),
            ("echo \";&\"", "(program (echo <\";&\">)@1:1)"),
            ("echo \";;&\"", "(program (echo <\";;&\">)@1:1)"),
            ("echo \\;", "(program (echo \"\\\\;\")@1:1)"),
            ("echo \\\\", "(program (echo \"\\\\\\\\\")@1:1)"),
            ("echo if|cat", "(program [(echo if) | (cat)]@1:1)"),
            ("echo then|cat", "(program [(echo then) | (cat)]@1:1)"),
            ("echo }|cat", "(program [(echo \"}\") | (cat)]@1:1)"),
            ("echo ]]|cat", "(program [(echo \"]]\") | (cat)]@1:1)"),
            ("echo \"! \"x", "(program (echo <\"! \"x>)@1:1)"),
            ("echo \"!\"x", "(program (echo <\"!\"x>)@1:1)"),
            ("echo !x", "(program (echo \"!x\")@1:1)"),
            ("echo -!", "(program (echo \"-!\")@1:1)"),
            ("echo a!", "(program (echo \"a!\")@1:1)"),
            ("echo a!b", "(program (echo \"a!b\")@1:1)"),
            ("echo {a}b", "(program (echo \"{a}b\")@1:1)"),
            ("echo a{b", "(program (echo \"a{b\")@1:1)"),
            ("echo a}", "(program (echo \"a}\")@1:1)"),
            ("echo a]]b", "(program (echo \"a]]b\")@1:1)"),
            ("echo [[x]]", "(program (echo \"[[x]]\")@1:1)"),
            ("echo \"]] \"", "(program (echo <\"]] \">)@1:1)"),
            ("echo \"[[\" \"]]\"", "(program (echo <\"[[\"> <\"]]\">)@1:1)"),
            ("echo \"ti\"me", "(program (echo <\"ti\"me>)@1:1)"),
            ("echo t\\ime", "(program (echo \"t\\\\ime\")@1:1)"),
            ("echo \\time", "(program (echo \"\\\\time\")@1:1)"),
            ("echo 'time'", "(program (echo <'time'>)@1:1)"),
            ("echo in if", "(program (echo in if)@1:1)"),
            ("echo \"in\"", "(program (echo <\"in\">)@1:1)"),
            ("x=\"if\"", "(program (x=<\"if\">)@1:1)"),
            ("x=$x\"if\"", "(program (x=<${x}\"if\">)@1:1)"),
            ("x=if$y", "(program (x=<if${y}>)@1:1)"),
            ("echo $x if", "(program (echo ${x} if)@1:1)"),
            ("for x in if; do echo \"$x\"; done", "(program (for x in if (program (echo <\"${x}\">)@1:17))@1:1)"),
            ("if echo if; then echo; fi", "(program (if (program (echo if)@1:4) then (program (echo)@1:18))@1:1)"),
            ("echo \"coproc\" ls", "(program (echo <\"coproc\"> ls)@1:1)"),
            ("echo \"function\"", "(program (echo <\"function\">)@1:1)"),
            ("echo \"select\"", "(program (echo <\"select\">)@1:1)"),
            ("echo \"until\"", "(program (echo <\"until\">)@1:1)"),
            ("echo \"while\"", "(program (echo <\"while\">)@1:1)"),
            ("echo \"for\"", "(program (echo <\"for\">)@1:1)"),
            ("echo \"case\"", "(program (echo <\"case\">)@1:1)"),
            ("echo \"esac\"", "(program (echo <\"esac\">)@1:1)"),
            ("echo \"done\"", "(program (echo <\"done\">)@1:1)"),
            ("echo \"fi\"", "(program (echo <\"fi\">)@1:1)"),
            ("echo \"then\"", "(program (echo <\"then\">)@1:1)"),
            ("echo \"else\"", "(program (echo <\"else\">)@1:1)"),
            ("echo \"elif\"", "(program (echo <\"elif\">)@1:1)"),
            ("echo \"do\"", "(program (echo <\"do\">)@1:1)"),
            ("echo \"}\"", "(program (echo <\"}\">)@1:1)"),
            ("echo \"{\"", "(program (echo <\"{\">)@1:1)"),
            ("echo \"!\"", "(program (echo <\"!\">)@1:1)"),
            ("echo \"time\"", "(program (echo <\"time\">)@1:1)"),
            ("echo \"{a,b}\"", "(program (echo <\"{a,b}\">)@1:1)"),
            ("echo a{{b},c}d", "(program (echo \"a{{b},c}d\")@1:1)"),
            ("echo \"a{{b},c}d\"", "(program (echo <\"a{{b},c}d\">)@1:1)"),
            ("echo \"${a}\"", "(program (echo <\"${a}\">)@1:1)"),
            ("echo ${a-$b}", "(program (echo ${a -${b}})@1:1)"),
            ("echo ${a:-\"$b\"}", "(program (echo ${a :-<\"${b}\">})@1:1)"),
            ("echo ${a:-$b}", "(program (echo ${a :-${b}})@1:1)"),
            ("echo ${x@Q} ${x@E} ${x@A} ${x@P} ${x@a} ${x@u}", "(program (echo ${x @Q} ${x @E} ${x @A} ${x @P} ${x @a} ${x @u})@1:1)"),
            ("echo ${x@U} ${x@L} ${x@K} ${x@k}", "(program (echo ${x @U} ${x @L} ${x @K} ${x @k})@1:1)"),
        ])
    }

    func testMisplacedReservedWords() throws {
        try expectError("done", "syntax error near unexpected token `done'", atLine: 1, column: 1)
        try expectError("fi", "syntax error near unexpected token `fi'", atLine: 1, column: 1)
        try expectError("esac", "syntax error near unexpected token `esac'", atLine: 1, column: 1)
        try expectError("then", "syntax error near unexpected token `then'", atLine: 1, column: 1)
        try expectError("do", "syntax error near unexpected token `do'", atLine: 1, column: 1)
        try expectError("else", "syntax error near unexpected token `else'", atLine: 1, column: 1)
        try expectError("elif", "syntax error near unexpected token `elif'", atLine: 1, column: 1)
        try expectError("in", "syntax error near unexpected token `in'", atLine: 1, column: 1)
        try expectError("]]", "syntax error near unexpected token `]]'", atLine: 1, column: 1)
        try expectError("}", "syntax error near unexpected token `}'", atLine: 1, column: 1)
        try expectError("[[ ]] ", "syntax error near `]]'", atLine: 1, column: 4)
        try expectError("echo then; done", "syntax error near unexpected token `done'", atLine: 1, column: 12)
        try expectError("if true; then echo; fi fi", "syntax error near unexpected token `fi'", atLine: 1, column: 24)
        try expectError("for x in a; do echo; done done", "syntax error near unexpected token `done'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done fi", "syntax error near unexpected token `fi'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done esac", "syntax error near unexpected token `esac'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done then", "syntax error near unexpected token `then'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done in", "syntax error near unexpected token `in'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done {", "syntax error near unexpected token `{'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done !", "syntax error near unexpected token `!'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done time", "syntax error near unexpected token `time'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done [[", "syntax error near unexpected token `[['", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done }", "syntax error near unexpected token `}'", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done [[ ]]", "syntax error near unexpected token `[['", atLine: 1, column: 27)
        try expectError("for x in a; do echo; done time ls", "syntax error near unexpected token `time'", atLine: 1, column: 27)
        try expectError("echo | ! cat", "syntax error near unexpected token `!'", atLine: 1, column: 8)
        try expectError("ls | ! cat", "syntax error near unexpected token `!'", atLine: 1, column: 6)
        try expectError("ls |& ! cat", "syntax error near unexpected token `!'", atLine: 1, column: 7)
        try expectError("ls |\\\n! cat", "syntax error near unexpected token `!'", atLine: 2, column: 1)
        try expectError("echo a\n;\necho b", "syntax error near unexpected token `;'", atLine: 2, column: 1)
        try expectError("ls && & echo", "syntax error near unexpected token `&'", atLine: 1, column: 7)
        try expectError("echo ; ;", "syntax error near unexpected token `;'", atLine: 1, column: 8)
        try expectError("echo & &", "syntax error near unexpected token `&'", atLine: 1, column: 8)
        try expectError("echo | |", "syntax error near unexpected token `|'", atLine: 1, column: 8)
        try expectError("echo a&&& echo", "syntax error near unexpected token `&'", atLine: 1, column: 9)
        try expectError("echo a||| echo", "syntax error near unexpected token `|'", atLine: 1, column: 9)
        try expectError("echo a |&| echo", "syntax error near unexpected token `|'", atLine: 1, column: 10)
        try expectError("echo a ||& echo", "syntax error near unexpected token `&'", atLine: 1, column: 10)
        try expectError("echo a &| echo", "syntax error near unexpected token `|'", atLine: 1, column: 9)
        try expectError("echo a &&|& echo", "syntax error near unexpected token `|&'", atLine: 1, column: 10)
        try expectError("echo a &&& echo", "syntax error near unexpected token `&'", atLine: 1, column: 10)
        try expectError("ls &;& echo", "syntax error near unexpected token `;&'", atLine: 1, column: 5)
        try expectError("ls &&& echo", "syntax error near unexpected token `&'", atLine: 1, column: 6)
        try expectError("ls &; echo", "syntax error near unexpected token `;'", atLine: 1, column: 5)
        try expectError("echo a 2>&&1", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("echo a;; echo b", "syntax error near unexpected token `;;'", atLine: 1, column: 7)
        try expectError("echo a ;& echo b", "syntax error near unexpected token `;&'", atLine: 1, column: 8)
        try expectError("echo a ;;& echo b", "syntax error near unexpected token `;;&'", atLine: 1, column: 8)
        try expectError("echo a;;", "syntax error near unexpected token `;;'", atLine: 1, column: 7)
        try expectError("echo a ;&& echo", "syntax error near unexpected token `;&'", atLine: 1, column: 8)
        try expectError("echo a ;;|| echo", "syntax error near unexpected token `;;'", atLine: 1, column: 8)
        try expectError("echo (( 1 ))", "syntax error near unexpected token `('", atLine: 1, column: 7)
        try expectError("echo (", "syntax error near unexpected token `newline'", atLine: 1, column: 7)
        try expectError("echo ((", "syntax error near unexpected token `('", atLine: 1, column: 7)
        try expectError("echo (( 1 ))", "syntax error near unexpected token `('", atLine: 1, column: 7)
        try expectError("echo a( ", "syntax error near unexpected token `('", atLine: 1, column: 7)
        try expectError("echo a )", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("echo (a", "syntax error near unexpected token `a'", atLine: 1, column: 7)
        try expectError("echo )a", "syntax error near unexpected token `)'", atLine: 1, column: 6)
        try expectError("echo ( a", "syntax error near unexpected token `a'", atLine: 1, column: 8)
        try expectError("echo ) a", "syntax error near unexpected token `)'", atLine: 1, column: 6)
        try expectError("echo ))", "syntax error near unexpected token `)'", atLine: 1, column: 6)
        try expectError("echo (()", "syntax error near unexpected token `('", atLine: 1, column: 7)
        try expectError("echo ())", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("echo a (( b", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("echo a )) b", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("echo a ;;; b", "syntax error near unexpected token `;;'", atLine: 1, column: 8)
        try expectError("echo a ;;;& b", "syntax error near unexpected token `;;'", atLine: 1, column: 8)
        try expectError("echo a ;&; b", "syntax error near unexpected token `;&'", atLine: 1, column: 8)
        try expectError("echo a ;&& b", "syntax error near unexpected token `;&'", atLine: 1, column: 8)
        try expectError("echo a ;|| b", "syntax error near unexpected token `||'", atLine: 1, column: 9)
        try expectError("echo a ;| b", "syntax error near unexpected token `|'", atLine: 1, column: 9)
        try expectError("echo a ;) b", "syntax error near unexpected token `)'", atLine: 1, column: 9)
        try expectError("echo a ;( b", "syntax error: unexpected end of file", atLine: 1, column: 12)
        try expectError("echo a &&&& b", "syntax error near unexpected token `&&'", atLine: 1, column: 10)
        try expectError("echo a |||| b", "syntax error near unexpected token `||'", atLine: 1, column: 10)
        try expectError("echo a &&| b", "syntax error near unexpected token `|'", atLine: 1, column: 10)
        try expectError("echo a ||& b", "syntax error near unexpected token `&'", atLine: 1, column: 10)
        try expectError("echo a &&& b", "syntax error near unexpected token `&'", atLine: 1, column: 10)
        try expectError("echo a ||| b", "syntax error near unexpected token `|'", atLine: 1, column: 10)
        try expectError("echo a |&& b", "syntax error near unexpected token `&'", atLine: 1, column: 10)
        try expectError("echo a &;; b", "syntax error near unexpected token `;;'", atLine: 1, column: 9)
        try expectError("echo a &&; b", "syntax error near unexpected token `;'", atLine: 1, column: 10)
        try expectError("echo a ||; b", "syntax error near unexpected token `;'", atLine: 1, column: 10)
        try expectError("echo a |; b", "syntax error near unexpected token `;'", atLine: 1, column: 9)
        try expectError("echo a && ; b", "syntax error near unexpected token `;'", atLine: 1, column: 11)
        try expectError("echo a || ; b", "syntax error near unexpected token `;'", atLine: 1, column: 11)
        try expectError("echo a | ; b", "syntax error near unexpected token `;'", atLine: 1, column: 10)
        try expectError("echo a & ; b", "syntax error near unexpected token `;'", atLine: 1, column: 10)
        try expectError("echo a ; & b", "syntax error near unexpected token `&'", atLine: 1, column: 10)
        try expectError("echo a ; && b", "syntax error near unexpected token `&&'", atLine: 1, column: 10)
        try expectError("echo a ; || b", "syntax error near unexpected token `||'", atLine: 1, column: 10)
        try expectError("echo a ; | b", "syntax error near unexpected token `|'", atLine: 1, column: 10)
        try expectError("echo a & && b", "syntax error near unexpected token `&&'", atLine: 1, column: 10)
        try expectError("echo a & || b", "syntax error near unexpected token `||'", atLine: 1, column: 10)
        try expectError("echo a & | b", "syntax error near unexpected token `|'", atLine: 1, column: 10)
        try expectError("echo a | && b", "syntax error near unexpected token `&&'", atLine: 1, column: 10)
        try expectError("echo a | || b", "syntax error near unexpected token `||'", atLine: 1, column: 10)
        try expectError("echo a | & b", "syntax error near unexpected token `&'", atLine: 1, column: 10)
        try expectError("echo a && && b", "syntax error near unexpected token `&&'", atLine: 1, column: 11)
        try expectError("echo a || || b", "syntax error near unexpected token `||'", atLine: 1, column: 11)
        try expectError("echo a && || b", "syntax error near unexpected token `||'", atLine: 1, column: 11)
        try expectError("echo a || && b", "syntax error near unexpected token `&&'", atLine: 1, column: 11)
        try expectError("echo a && & b", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("echo a || & b", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("echo a | | b", "syntax error near unexpected token `|'", atLine: 1, column: 10)
        try expectError("echo a (b)", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("a=1 f (x)", "syntax error near unexpected token `('", atLine: 1, column: 7)
        try expectError("echo ((1))", "syntax error near unexpected token `('", atLine: 1, column: 7)
        try expectError("echo (a", "syntax error near unexpected token `a'", atLine: 1, column: 7)
        try expectError("echo (", "syntax error near unexpected token `newline'", atLine: 1, column: 7)
        try expectError("echo \"a\" (b)", "syntax error near unexpected token `('", atLine: 1, column: 10)
        try expectError("echo a (b) c", "syntax error near unexpected token `('", atLine: 1, column: 8)
        try expectError("echo ()", "syntax error: unexpected end of file", atLine: 1, column: 8)
        try expectError("if true; then echo; fi ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 26)
        try expectError("if true; then echo; fi ((a b))", "syntax error near unexpected token `a b'", atLine: 1, column: 26)
        try expectError("if true; then echo; fi (( ))", "syntax error near unexpected token ` '", atLine: 1, column: 26)
        try expectError("if true; then echo; fi ((", "unexpected EOF while looking for matching `)'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi \"a\"", "syntax error near unexpected token `\"a\"'", atLine: 1, column: 24)
        try expectError("if true; then echo; fi 'a b'", "syntax error near unexpected token `'a b''", atLine: 1, column: 24)
        try expectError("if true; then echo; fi a\"b\"c", "syntax error near unexpected token `a\"b\"c'", atLine: 1, column: 24)
        try expectError("while true; do :; done ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 26)
        try expectError("case x in a) echo 1;; b) echo 2;; esac ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 42)
        try expectError("{ echo; } ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 13)
        try expectError("f() { :; } ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 14)
        try expectError("f() { :; } ((", "unexpected EOF while looking for matching `)'", atLine: 1, column: 12)
        try expectError("coproc foo { :; } ((1))", "syntax error near unexpected token `1'", atLine: 1, column: 21)
    }
}
