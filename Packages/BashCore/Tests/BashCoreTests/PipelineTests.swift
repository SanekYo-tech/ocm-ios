import XCTest
@testable import BashCore

// Checked against bash 5.2: each valid script parses to the tree shown, each invalid one
// fails with bash's message (what `bash -n` prints) at the place named.
final class PipelineTests: XCTestCase {
    func testTimeKeyword() throws {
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
            ("time function f { :; }", "(program (time (function f@1:6 (group (program (:)@1:19)))@1:6)@1:1)"),
            ("time coproc ls", "(program (time (coproc nil (group (program (ls)@1:13)))@1:6)@1:1)"),
            ("time ! ! ls", "(program (time (ls)@1:6)@1:1)"),
            ("time ls |& cat", "(program (time [(ls) |& (cat)]@1:6)@1:1)"),
            ("time time time ls", "(program (time (time time ls)@1:6)@1:1)"),
            ("time -p -p", "(program (time -p (-p)@1:9)@1:1)"),
            ("time -- --", "(program (time (--)@1:9)@1:1)"),
            ("time -p --", "(program (time -p nil)@1:1)"),
            ("time -- -p", "(program (time -p nil)@1:1)"),
            ("time -p -p -p ls", "(program (time -p (-p -p ls)@1:9)@1:1)"),
            ("time -- -- -- ls", "(program (time (-- -- ls)@1:9)@1:1)"),
            ("time -x ls", "(program (time (-x ls)@1:6)@1:1)"),
            ("time -p -x ls", "(program (time -p (-x ls)@1:9)@1:1)"),
            ("time \"-p\" ls", "(program (time (<\"-p\"> ls)@1:6)@1:1)"),
            ("time \\-p ls", "(program (time (\"\\\\-p\" ls)@1:6)@1:1)"),
            ("time time", "(program (time (time)@1:6)@1:1)"),
            ("time time;", "(program (time (time)@1:6)@1:1)"),
            ("time -p ls | time -p cat", "(program (time -p [(ls) | (time -p cat)]@1:9)@1:1)"),
            ("time (ls) | (cat)", "(program (time [(subshell (program (ls)@1:7)) | (subshell (program (cat)@1:14))]@1:6)@1:1)"),
            ("time (ls) & ", "(program ((time (subshell (program (ls)@1:7))@1:6)@1:1 & @1:1))"),
            ("time { ls; } & ", "(program ((time (group (program (ls)@1:8))@1:6)@1:1 & @1:1))"),
            ("time f() { :; } & ", "(program ((time (function f@1:6 (group (program (:)@1:12)))@1:6)@1:1 & @1:1))"),
            ("time (ls) | cat", "(program (time [(subshell (program (ls)@1:7)) | (cat)]@1:6)@1:1)"),
            ("time (ls) | time cat", "(program (time [(subshell (program (ls)@1:7)) | (time cat)]@1:6)@1:1)"),
            ("time ! time ls", "(program (time !(time ls)@1:6)@1:1)"),
            ("! ! time ls", "(program (time (ls)@1:10)@1:1)"),
            ("time ls 2>&1", "(program (time (ls 2>&1)@1:6)@1:1)"),
            ("time ls;", "(program (time (ls)@1:6)@1:1)"),
            ("time ls && echo", "(program ((time (ls)@1:6)@1:1 && (echo)@1:12))"),
            ("time ls || echo", "(program ((time (ls)@1:6)@1:1 || (echo)@1:12))"),
            ("time ls | time cat", "(program (time [(ls) | (time cat)]@1:6)@1:1)"),
            ("time for x in a; do :; done", "(program (time (for x in a (program (:)@1:21))@1:6)@1:1)"),
            ("time while false; do :; done", "(program (time (while (program (false)@1:12) do (program (:)@1:22))@1:6)@1:1)"),
            ("time until false; do :; done", "(program (time (until (program (false)@1:12) do (program (:)@1:22))@1:6)@1:1)"),
            ("time case x in a) ;; esac", "(program (time (case x(item a nil ;;))@1:6)@1:1)"),
            ("time select x in a; do break; done", "(program (time (select x in a (program (break)@1:24))@1:6)@1:1)"),
            ("time [[ a ]]", "(program (time [[ a ]]@1:6)@1:1)"),
            ("time ((1))", "(program (time (( 1 ))@1:6)@1:1)"),
            ("time ls #c", "(program (time (ls)@1:6)@1:1)"),
            ("time ls #c\necho", "(program (time (ls)@1:6)@1:1 (echo)@2:1)"),
            ("time -p;", "(program (time -p nil)@1:1)"),
            ("time -p ls;", "(program (time -p (ls)@1:9)@1:1)"),
            ("time -- ls;", "(program (time (ls)@1:9)@1:1)"),
            ("time --;", "(program (time nil)@1:1)"),
            ("time ls & echo", "(program ((time (ls)@1:6)@1:1 & @1:1) (echo)@1:11)"),
            ("time -p", "(program (time -p nil)@1:1)"),
            ("time --", "(program (time nil)@1:1)"),
            ("time \\\nls", "(program (time (ls)@2:1)@1:1)"),
            ("time -p \\\nls", "(program (time -p (ls)@2:1)@1:1)"),
            ("time \"-p\" -p ls", "(program (time (<\"-p\"> -p ls)@1:6)@1:1)"),
            ("time -p \"-p\" ls", "(program (time -p (<\"-p\"> ls)@1:9)@1:1)"),
            ("time -- -- ls", "(program (time (-- ls)@1:9)@1:1)"),
            ("time -- -p -p ls", "(program (time -p (-p ls)@1:12)@1:1)"),
            ("time -p -- -p ls", "(program (time -p (-p ls)@1:12)@1:1)"),
            ("time -px ls", "(program (time (-px ls)@1:6)@1:1)"),
            ("time ls\n", "(program (time (ls)@1:6)@1:1)"),
            ("time\nls\n", "(program (time nil)@1:1 (ls)@2:1)"),
            ("time -p\nls\n", "(program (time -p nil)@1:1 (ls)@2:1)"),
            ("time \\\n", "(program (time nil)@1:1)"),
            ("time -p \\\n", "(program (time -p nil)@1:1)"),
            ("time ls >f 2>&1", "(program (time (ls >f 2>&1)@1:6)@1:1)"),
            ("time ls <<<x", "(program (time (ls <<<x)@1:6)@1:1)"),
            ("time ls <<EOF\nb\nEOF", "(program (time (ls <<EOF{b\\n})@1:6)@1:1)"),
            ("time !", "(program (time ![]@1:6)@1:1)"),
            ("time ! ; echo", "(program (time ![]@1:6)@1:1 (echo)@1:10)"),
            ("time -p !", "(program (time -p ![]@1:9)@1:1)"),
            ("time -- !", "(program (time ![]@1:9)@1:1)"),
            ("time ! !", "(program (time nil)@1:1)"),
        ])
    }

    func testTimeErrors() throws {
        try expectError("time |", "syntax error near unexpected token `|'", atLine: 1, column: 6)
        try expectError("time &", "syntax error near unexpected token `&'", atLine: 1, column: 6)
        try expectError("time &&", "syntax error near unexpected token `&&'", atLine: 1, column: 6)
        try expectError("time ||", "syntax error near unexpected token `||'", atLine: 1, column: 6)
        try expectError("time )", "syntax error near unexpected token `)'", atLine: 1, column: 6)
        try expectError("time }", "syntax error near unexpected token `}'", atLine: 1, column: 6)
        try expectError("time then", "syntax error near unexpected token `then'", atLine: 1, column: 6)
        try expectError("time done", "syntax error near unexpected token `done'", atLine: 1, column: 6)
        try expectError("time fi", "syntax error near unexpected token `fi'", atLine: 1, column: 6)
        try expectError("time esac", "syntax error near unexpected token `esac'", atLine: 1, column: 6)
        try expectError("time else", "syntax error near unexpected token `else'", atLine: 1, column: 6)
        try expectError("time elif", "syntax error near unexpected token `elif'", atLine: 1, column: 6)
        try expectError("time in", "syntax error near unexpected token `in'", atLine: 1, column: 6)
        try expectError("time [[", "unexpected token `EOF' in conditional command", atLine: 1, column: 8)
        try expectError("time ( ", "syntax error: unexpected end of file", atLine: 1, column: 8)
        try expectError("time {", "syntax error: unexpected end of file", atLine: 1, column: 7)
        try expectError("time -p | cat", "syntax error near unexpected token `|'", atLine: 1, column: 9)
        try expectError("time -p && ls", "syntax error near unexpected token `&&'", atLine: 1, column: 9)
        try expectError("time ;;", "syntax error near unexpected token `;;'", atLine: 1, column: 6)
        try expectError("time ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 6)
        try expectError("time ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 6)
        try expectError("time ( )", "syntax error near unexpected token `)'", atLine: 1, column: 8)
        try expectError("time { }", "syntax error near unexpected token `}'", atLine: 1, column: 8)
        try expectError("time [[ ]]", "syntax error near `]]'", atLine: 1, column: 9)
        try expectError("time function", "syntax error near unexpected token `newline'", atLine: 1, column: 14)
        try expectError("time coproc", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("time 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 8)
        try expectError("time >", "syntax error near unexpected token `newline'", atLine: 1, column: 7)
        try expectError("time <", "syntax error near unexpected token `newline'", atLine: 1, column: 7)
        try expectError("time <<", "syntax error near unexpected token `newline'", atLine: 1, column: 8)
        try expectError("time <<<", "syntax error near unexpected token `newline'", atLine: 1, column: 9)
        try expectError("time -p 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
        try expectError("time -p >", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("time -p ;;&", "syntax error near unexpected token `;;&'", atLine: 1, column: 9)
        try expectError("time -p;; ", "syntax error near unexpected token `;;'", atLine: 1, column: 8)
        try expectError("time -p )", "syntax error near unexpected token `)'", atLine: 1, column: 9)
        try expectError("time -p (", "syntax error: unexpected end of file", atLine: 1, column: 10)
        try expectError("time -p ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 9)
        try expectError("time -p }", "syntax error near unexpected token `}'", atLine: 1, column: 9)
        try expectError("time -p in", "syntax error near unexpected token `in'", atLine: 1, column: 9)
        try expectError("time -p then", "syntax error near unexpected token `then'", atLine: 1, column: 9)
        try expectError("time -p done", "syntax error near unexpected token `done'", atLine: 1, column: 9)
        try expectError("time -p fi", "syntax error near unexpected token `fi'", atLine: 1, column: 9)
        try expectError("time -p -p )", "syntax error near unexpected token `)'", atLine: 1, column: 12)
        try expectError("time -- )", "syntax error near unexpected token `)'", atLine: 1, column: 9)
        try expectError("time -- ;;", "syntax error near unexpected token `;;'", atLine: 1, column: 9)
        try expectError("time -- ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 9)
        try expectError("time -- in", "syntax error near unexpected token `in'", atLine: 1, column: 9)
        try expectError("time -- 2>", "syntax error near unexpected token `newline'", atLine: 1, column: 11)
    }

    func testLists() throws {
        try expectTable([
            ("echo a && echo b || echo c", "(program ((echo a)@1:1 && (echo b)@1:11 || (echo c)@1:21))"),
            ("ls & echo next", "(program ((ls)@1:1 & @1:1) (echo next)@1:6)"),
            ("ls & >f", "(program ((ls)@1:1 & @1:1) (>f)@1:6)"),
            ("ls & >f echo done", "(program ((ls)@1:1 & @1:1) (echo done >f)@1:6)"),
            ("ls & 2>&1", "(program ((ls)@1:1 & @1:1) (2>&1)@1:6)"),
            ("echo a | b & ", "(program ([(echo a) | (b)]@1:1 & @1:1))"),
            ("echo a && b & ", "(program ((echo a)@1:1 && (b)@1:11 & @1:1))"),
            ("(echo a; echo b) & ", "(program ((subshell (program (echo a)@1:2 (echo b)@1:10))@1:1 & @1:1))"),
            ("echo a |\\\n b | c", "(program [(echo a) | (b) | (c)]@1:1)"),
            ("echo a |& b |& c", "(program [(echo a) |& (b) |& (c)]@1:1)"),
            ("echo a |\n b", "(program [(echo a) | (b)]@1:1)"),
            ("echo a &&\n b", "(program ((echo a)@1:1 && (b)@2:2))"),
            ("echo a ||\n b", "(program ((echo a)@1:1 || (b)@2:2))"),
            ("echo a &\n b", "(program ((echo a)@1:1 & @1:1) (b)@2:2)"),
            ("echo a ;\n b", "(program (echo a)@1:1 (b)@2:2)"),
            ("echo a \\\n&& b", "(program ((echo a)@1:1 && (b)@2:4))"),
            ("echo a &&\\\n b", "(program ((echo a)@1:1 && (b)@2:2))"),
            ("echo a |&\\\n b", "(program [(echo a) |& (b)]@1:1)"),
            ("ls |\n\ncat", "(program [(ls) | (cat)]@1:1)"),
            ("ls &&\n\ncat", "(program ((ls)@1:1 && (cat)@3:1))"),
            ("ls ||\n\ncat", "(program ((ls)@1:1 || (cat)@3:1))"),
            ("ls &\n\ncat", "(program ((ls)@1:1 & @1:1) (cat)@3:1)"),
            ("echo a &&\n# c\n b", "(program ((echo a)@1:1 && (b)@3:2))"),
            ("echo a |\n# c\n b", "(program [(echo a) | (b)]@1:1)"),
            ("echo a ||\n# c\n b", "(program ((echo a)@1:1 || (b)@3:2))"),
            ("echo a &\n# c\n b", "(program ((echo a)@1:1 & @1:1) (b)@3:2)"),
            ("echo a &&\n\n\n b", "(program ((echo a)@1:1 && (b)@4:2))"),
            ("ls |&\n cat", "(program [(ls) |& (cat)]@1:1)"),
            ("ls ;\n\n echo", "(program (ls)@1:1 (echo)@3:2)"),
            ("ls &\n\n echo", "(program ((ls)@1:1 & @1:1) (echo)@3:2)"),
            ("ls && cat", "(program ((ls)@1:1 && (cat)@1:7))"),
            ("ls || cat", "(program ((ls)@1:1 || (cat)@1:7))"),
            ("ls | cat", "(program [(ls) | (cat)]@1:1)"),
            ("ls |& cat", "(program [(ls) |& (cat)]@1:1)"),
            ("ls & ", "(program ((ls)@1:1 & @1:1))"),
            ("ls ;", "(program (ls)@1:1)"),
            ("ls && cat || ls", "(program ((ls)@1:1 && (cat)@1:7 || (ls)@1:14))"),
            ("ls | cat | cat", "(program [(ls) | (cat) | (cat)]@1:1)"),
            ("ls |& cat |& cat", "(program [(ls) |& (cat) |& (cat)]@1:1)"),
            ("ls & ls & ls", "(program ((ls)@1:1 & @1:1) ((ls)@1:6 & @1:6) (ls)@1:11)"),
            ("ls; ls; ls", "(program (ls)@1:1 (ls)@1:5 (ls)@1:9)"),
            ("ls\nls\nls", "(program (ls)@1:1 (ls)@2:1 (ls)@3:1)"),
            ("ls & ls; ls | cat", "(program ((ls)@1:1 & @1:1) (ls)@1:6 [(ls) | (cat)]@1:10)"),
            ("! false && true || false", "(program (!(false)@1:1 && (true)@1:12 || (false)@1:20))"),
            ("! echo a | b", "(program ![(echo a) | (b)]@1:1)"),
            ("! ! true", "(program (true)@1:1)"),
            ("ls | { read f; echo \"$f\"; }", "(program [(ls) | (group (program (read f)@1:8 (echo <\"${f}\">)@1:16))]@1:1)"),
            ("ls | (cd /tmp && ls)", "(program [(ls) | (subshell (program ((cd /tmp)@1:7 && (ls)@1:18)))]@1:1)"),
            ("echo | f() { :; }", "(program [(echo) | (function f@1:8 (group (program (:)@1:14)))]@1:1)"),
            ("ls | time cat", "(program [(ls) | (time cat)]@1:1)"),
            ("echo a && ! echo b", "(program ((echo a)@1:1 && !(echo b)@1:11))"),
            ("echo a || ! echo b", "(program ((echo a)@1:1 || !(echo b)@1:11))"),
            ("echo a && echo b | cat", "(program ((echo a)@1:1 && [(echo b) | (cat)]@1:11))"),
            ("echo a | echo b && cat", "(program ([(echo a) | (echo b)]@1:1 && (cat)@1:20))"),
            ("echo a && (echo b) || { echo c; }", "(program ((echo a)@1:1 && (subshell (program (echo b)@1:12))@1:11 || (group (program (echo c)@1:25))@1:23))"),
            ("echo \"a|b\"", "(program (echo <\"a|b\">)@1:1)"),
            ("echo \"a&&b\"", "(program (echo <\"a&&b\">)@1:1)"),
            ("echo \"a||b\"", "(program (echo <\"a||b\">)@1:1)"),
            ("echo \"a;b\"", "(program (echo <\"a;b\">)@1:1)"),
            ("echo \"a&b\"", "(program (echo <\"a&b\">)@1:1)"),
            ("echo a\\|b", "(program (echo \"a\\\\|b\")@1:1)"),
            ("echo a\\&b", "(program (echo \"a\\\\&b\")@1:1)"),
            ("echo a\\;b", "(program (echo \"a\\\\;b\")@1:1)"),
            ("echo a\\|\\|b", "(program (echo \"a\\\\|\\\\|b\")@1:1)"),
            ("echo a\\&\\&b", "(program (echo \"a\\\\&\\\\&b\")@1:1)"),
            ("echo a\\\nb", "(program (echo ab)@1:1)"),
            ("echo a\\", "(program (echo \"a\\\\\")@1:1)"),
            ("echo a\\ ", "(program (echo \"a\\\\ \")@1:1)"),
            ("echo a\\;", "(program (echo \"a\\\\;\")@1:1)"),
            ("echo a\\&", "(program (echo \"a\\\\&\")@1:1)"),
            ("echo a\\|", "(program (echo \"a\\\\|\")@1:1)"),
            ("!", "(program ![]@1:1)"),
            ("! ;", "(program ![]@1:1)"),
            ("! ! ", "(program []@1:1)"),
            ("! ; echo", "(program ![]@1:1 (echo)@1:5)"),
            ("! ! ; echo", "(program []@1:1 (echo)@1:7)"),
            ("ls && ! ", "(program ((ls)@1:1 && ![]@1:7))"),
            ("ls && ! ; echo", "(program ((ls)@1:1 && ![]@1:7) (echo)@1:11)"),
            ("ls || ! ", "(program ((ls)@1:1 || ![]@1:7))"),
            ("! time", "(program !(time nil)@1:1)"),
            ("! time ls", "(program (time !(ls)@1:8)@1:1)"),
        ])
    }

    func testOperatorErrors() throws {
        try expectError("echo a ; ; echo b", "syntax error near unexpected token `;'", atLine: 1, column: 10)
        try expectError("echo a & & echo b", "syntax error near unexpected token `&'", atLine: 1, column: 10)
        try expectError("echo a | | cat", "syntax error near unexpected token `|'", atLine: 1, column: 10)
        try expectError("echo a ||| b", "syntax error near unexpected token `|'", atLine: 1, column: 10)
        try expectError("echo a &&& b", "syntax error near unexpected token `&'", atLine: 1, column: 10)
        try expectError("echo a |&| b", "syntax error near unexpected token `|'", atLine: 1, column: 10)
        try expectError("echo a &| b", "syntax error near unexpected token `|'", atLine: 1, column: 9)
        try expectError("echo a |& & b", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("echo a && | cat", "syntax error near unexpected token `|'", atLine: 1, column: 11)
        try expectError("echo a || | cat", "syntax error near unexpected token `|'", atLine: 1, column: 11)
        try expectError("echo a ; | cat", "syntax error near unexpected token `|'", atLine: 1, column: 10)
        try expectError("echo a & | cat", "syntax error near unexpected token `|'", atLine: 1, column: 10)
        try expectError("echo a ; && cat", "syntax error near unexpected token `&&'", atLine: 1, column: 10)
        try expectError("echo a & && cat", "syntax error near unexpected token `&&'", atLine: 1, column: 10)
        try expectError("echo a ; || cat", "syntax error near unexpected token `||'", atLine: 1, column: 10)
        try expectError("echo a & || cat", "syntax error near unexpected token `||'", atLine: 1, column: 10)
        try expectError("echo a && ; cat", "syntax error near unexpected token `;'", atLine: 1, column: 11)
        try expectError("echo a || ; cat", "syntax error near unexpected token `;'", atLine: 1, column: 11)
        try expectError("echo a && & cat", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("echo a || & cat", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("echo a | ; cat", "syntax error near unexpected token `;'", atLine: 1, column: 10)
        try expectError("echo a | & cat", "syntax error near unexpected token `&'", atLine: 1, column: 10)
        try expectError("echo a |& ; cat", "syntax error near unexpected token `;'", atLine: 1, column: 11)
        try expectError("echo a |& & cat", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("echo a | && cat", "syntax error near unexpected token `&&'", atLine: 1, column: 10)
        try expectError("echo a | || cat", "syntax error near unexpected token `||'", atLine: 1, column: 10)
        try expectError("echo a |& && cat", "syntax error near unexpected token `&&'", atLine: 1, column: 11)
        try expectError("echo a |& || cat", "syntax error near unexpected token `||'", atLine: 1, column: 11)
        try expectError("echo a && || cat", "syntax error near unexpected token `||'", atLine: 1, column: 11)
        try expectError("echo a || && cat", "syntax error near unexpected token `&&'", atLine: 1, column: 11)
        try expectError("echo a || & cat", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("echo a && & cat", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("ls |", "syntax error: unexpected end of file", atLine: 1, column: 5)
        try expectError("ls &&", "syntax error: unexpected end of file", atLine: 1, column: 6)
        try expectError("ls ||", "syntax error: unexpected end of file", atLine: 1, column: 6)
        try expectError("ls & &", "syntax error near unexpected token `&'", atLine: 1, column: 6)
        try expectError("ls ; ;", "syntax error near unexpected token `;'", atLine: 1, column: 6)
        try expectError("ls ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 4)
        try expectError("ls ;;&", "syntax error near unexpected token `;;&'", atLine: 1, column: 4)
        try expectError("ls ;;", "syntax error near unexpected token `;;'", atLine: 1, column: 4)
        try expectError("ls ;;;", "syntax error near unexpected token `;;'", atLine: 1, column: 4)
        try expectError("ls ;;;&", "syntax error near unexpected token `;;'", atLine: 1, column: 4)
        try expectError("ls ;&;", "syntax error near unexpected token `;&'", atLine: 1, column: 4)
        try expectError("ls ;&&", "syntax error near unexpected token `;&'", atLine: 1, column: 4)
        try expectError("ls ;||", "syntax error near unexpected token `||'", atLine: 1, column: 5)
        try expectError("ls ;|", "syntax error near unexpected token `|'", atLine: 1, column: 5)
        try expectError("ls ;)", "syntax error near unexpected token `)'", atLine: 1, column: 5)
        try expectError("ls ;(", "syntax error: unexpected end of file", atLine: 1, column: 6)
        try expectError("ls ;;)", "syntax error near unexpected token `;;'", atLine: 1, column: 4)
        try expectError("ls ;;&;", "syntax error near unexpected token `;;&'", atLine: 1, column: 4)
        try expectError("( ls );;", "syntax error near unexpected token `;;'", atLine: 1, column: 7)
        try expectError("( ls ) ;;&", "syntax error near unexpected token `;;&'", atLine: 1, column: 8)
        try expectError("{ ls; };&", "syntax error near unexpected token `;&'", atLine: 1, column: 8)
        try expectError("{ ls; };;", "syntax error near unexpected token `;;'", atLine: 1, column: 8)
        try expectError("if true; then ls; fi;&", "syntax error near unexpected token `;&'", atLine: 1, column: 21)
        try expectError("if true; then ls; fi;;", "syntax error near unexpected token `;;'", atLine: 1, column: 21)
        try expectError("for x in a; do ls; done;&", "syntax error near unexpected token `;&'", atLine: 1, column: 24)
        try expectError("case x in a) ls;; esac;&", "syntax error near unexpected token `;&'", atLine: 1, column: 23)
        try expectError("case x in a) ls;; esac;;", "syntax error near unexpected token `;;'", atLine: 1, column: 23)
        try expectError("echo a 2>&&1", "syntax error near unexpected token `&'", atLine: 1, column: 11)
        try expectError("echo |", "syntax error: unexpected end of file", atLine: 1, column: 7)
        try expectError("echo &&", "syntax error: unexpected end of file", atLine: 1, column: 8)
        try expectError("echo ||", "syntax error: unexpected end of file", atLine: 1, column: 8)
        try expectError("echo &;", "syntax error near unexpected token `;'", atLine: 1, column: 7)
        try expectError("echo ;&", "syntax error near unexpected token `;&'", atLine: 1, column: 6)
        try expectError("echo &&&", "syntax error near unexpected token `&'", atLine: 1, column: 8)
        try expectError("echo |||", "syntax error near unexpected token `|'", atLine: 1, column: 8)
        try expectError("echo a;;;", "syntax error near unexpected token `;;'", atLine: 1, column: 7)
        try expectError("echo a ;;;&", "syntax error near unexpected token `;;'", atLine: 1, column: 8)
        try expectError("echo a &;&", "syntax error near unexpected token `;&'", atLine: 1, column: 9)
        try expectError("echo a &&;&", "syntax error near unexpected token `;&'", atLine: 1, column: 10)
        try expectError("echo a ||;&", "syntax error near unexpected token `;&'", atLine: 1, column: 10)
        try expectError("echo a |&;;", "syntax error near unexpected token `;;'", atLine: 1, column: 10)
        try expectError("echo a ;;&;", "syntax error near unexpected token `;;&'", atLine: 1, column: 8)
        try expectError("echo a ;;;;", "syntax error near unexpected token `;;'", atLine: 1, column: 8)
        try expectError("echo a ;&&&", "syntax error near unexpected token `;&'", atLine: 1, column: 8)
        try expectError("echo a ;|||", "syntax error near unexpected token `||'", atLine: 1, column: 9)
        try expectError("echo a ;;||", "syntax error near unexpected token `;;'", atLine: 1, column: 8)
        try expectError("echo a ;&;;", "syntax error near unexpected token `;&'", atLine: 1, column: 8)
        try expectError("! && echo", "syntax error near unexpected token `&&'", atLine: 1, column: 3)
        try expectError("! || echo", "syntax error near unexpected token `||'", atLine: 1, column: 3)
        try expectError("! | cat", "syntax error near unexpected token `|'", atLine: 1, column: 3)
        try expectError("! & ", "syntax error near unexpected token `&'", atLine: 1, column: 3)
        try expectError("! fi", "syntax error near unexpected token `fi'", atLine: 1, column: 3)
        try expectError("! done", "syntax error near unexpected token `done'", atLine: 1, column: 3)
        try expectError("! esac", "syntax error near unexpected token `esac'", atLine: 1, column: 3)
        try expectError("! )", "syntax error near unexpected token `)'", atLine: 1, column: 3)
        try expectError("! }", "syntax error near unexpected token `}'", atLine: 1, column: 3)
        try expectError("! ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 3)
        try expectError("! then", "syntax error near unexpected token `then'", atLine: 1, column: 3)
        try expectError("! in", "syntax error near unexpected token `in'", atLine: 1, column: 3)
        try expectError("ls && ! && echo", "syntax error near unexpected token `&&'", atLine: 1, column: 9)
        try expectError("echo | ! ", "syntax error near unexpected token `!'", atLine: 1, column: 8)
        try expectError("echo | ! ; cat", "syntax error near unexpected token `!'", atLine: 1, column: 8)
        try expectError("time ! && echo", "syntax error near unexpected token `&&'", atLine: 1, column: 8)
        try expectError("time ! | cat", "syntax error near unexpected token `|'", atLine: 1, column: 8)
    }
}
