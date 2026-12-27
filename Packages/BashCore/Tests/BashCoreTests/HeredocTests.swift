import XCTest
@testable import BashCore

// Checked against bash 5.2: each valid script parses to the tree shown, each invalid one
// fails with bash's message (what `bash -n` prints) at the place named.
final class HeredocTests: XCTestCase {
    func testHereDocuments() throws {
        try expectTable([
            ("cat <<EOF\nbody\nEOF\necho after", "(program (cat <<EOF{body\\n})@1:1 (echo after)@4:1)"),
            ("cat <<EOF\nbody\nEOF", "(program (cat <<EOF{body\\n})@1:1)"),
            ("cat <<EOF\nEOF", "(program (cat <<EOF{})@1:1)"),
            ("cat <<EOF\n\n\nEOF", "(program (cat <<EOF{\\n\\n})@1:1)"),
            ("cat <<EOF\n  EOF\nEOF", "(program (cat <<EOF{  EOF\\n})@1:1)"),
            ("cat <<EOF\nbody\nEOF\n", "(program (cat <<EOF{body\\n})@1:1)"),
            ("cat <<EOF\nline 1\nline 2\nline 3\nEOF\n", "(program (cat <<EOF{line 1\\nline 2\\nline 3\\n})@1:1)"),
            ("cat <<EOF\n$body\nEOF", "(program (cat <<EOF{$body\\n})@1:1)"),
            ("cat <<EOF\n$(echo body)\nEOF", "(program (cat <<EOF{$(echo body)\\n})@1:1)"),
            ("cat <<EOF\n`echo body`\nEOF", "(program (cat <<EOF{`echo body`\\n})@1:1)"),
            ("cat <<EOF\n\\EOF\nEOF", "(program (cat <<EOF{\\\\EOF\\n})@1:1)"),
            ("cat <<EOF\n\\EOF\nb\nEOF", "(program (cat <<EOF{\\\\EOF\\nb\\n})@1:1)"),
            ("cat <<EOF # comment\nbody\nEOF", "(program (cat <<EOF{body\\n})@1:1)"),
            ("cat <<EOF\t\nbody\nEOF", "(program (cat <<EOF{body\\n})@1:1)"),
            ("cat <<EOF;x\nbody\nEOF", "(program (cat <<EOF{body\\n})@1:1 (x)@1:11)"),
            ("cat <<EOF x\nbody\nEOF", "(program (cat x <<EOF{body\\n})@1:1)"),
            ("cat <<EOF>x\nbody\nEOF", "(program (cat <<EOF{body\\n} >x)@1:1)"),
            ("cat <<EOF >x 2>&1\nbody\nEOF", "(program (cat <<EOF{body\\n} >x 2>&1)@1:1)"),
            ("cat <<EOF|x\nbody\nEOF", "(program [(cat <<EOF{body\\n}) | (x)]@1:1)"),
            ("cat <<EOF&&x\nbody\nEOF", "(program ((cat <<EOF{body\\n})@1:1 && (x)@1:12))"),
            ("cat <<EOF||x\nbody\nEOF", "(program ((cat <<EOF{body\\n})@1:1 || (x)@1:12))"),
            ("cat <<EOF&\nbody\nEOF", "(program ((cat <<EOF{body\\n})@1:1 & @1:1))"),
            ("cat <<EOF | sort\nb\na\nEOF", "(program [(cat <<EOF{b\\na\\n}) | (sort)]@1:1)"),
            ("cat <<EOF <<EOF2\na\nEOF\nb\nEOF2", "(program (cat <<EOF{a\\n} <<EOF2{b\\n})@1:1)"),
            ("cat <<EOF\nEOF\nEOF", "(program (cat <<EOF{})@1:1 (EOF)@3:1)"),
            ("cat <<EOF\nx\nEOF\n", "(program (cat <<EOF{x\\n})@1:1)"),
            ("cat <<EOF\na\\\nEOF\nb\nEOF", "(program (cat <<EOF{a\\\\\\nEOF\\nb\\n})@1:1)"),
            ("cat <<EOF\nx=$HOME y\\\n$HOME\nEOF", "(program (cat <<EOF{x=$HOME y\\\\\\n$HOME\\n})@1:1)"),
            ("cat <<EOF\na\\ EOF\nb\nEOF", "(program (cat <<EOF{a\\\\ EOF\\nb\\n})@1:1)"),
            ("cat <<EOF\nEOF\n", "(program (cat <<EOF{})@1:1)"),
            ("cat <<\"EOF\"\nx\nEOF", "(program (cat <<<\"EOF\">{x\\n})@1:1)"),
            ("cat <<EOF\n'a'\nEOF", "(program (cat <<EOF{'a'\\n})@1:1)"),
            ("cat <<EOF\n\"a\"\nEOF", "(program (cat <<EOF{\\\"a\\\"\\n})@1:1)"),
            ("cat <<EOF\n{a,b}\nEOF", "(program (cat <<EOF{{a,b}\\n})@1:1)"),
            ("cat <<EOF\na#b\nEOF", "(program (cat <<EOF{a#b\\n})@1:1)"),
            ("cat <<EOF\nEOF\n\necho x", "(program (cat <<EOF{})@1:1 (echo x)@4:1)"),
        ])
    }

    func testQuotedDelimitersAndTabs() throws {
        try expectTable([
            ("cat <<\"A\"\nx\nA", "(program (cat <<<\"A\">{x\\n})@1:1)"),
            ("cat <<\"EOF\"\nx\nEOF", "(program (cat <<<\"EOF\">{x\\n})@1:1)"),
            ("cat <<'EOF'\n$x\nEOF", "(program (cat <<<'EOF'>{$x\\n})@1:1)"),
            ("cat <<'EOF'\n$(echo body)\nEOF", "(program (cat <<<'EOF'>{$(echo body)\\n})@1:1)"),
            ("cat <<\\EOF\nx\nEOF", "(program (cat <<\"\\\\EOF\"{x\\n})@1:1)"),
            ("cat <<E\"O\"F\nx\nEOF", "(program (cat <<<E\"O\"F>{x\\n})@1:1)"),
            ("cat <<'E'O\"F\"\nx\nEOF", "(program (cat <<<'E'O\"F\">{x\\n})@1:1)"),
            ("cat <<-\"EOF\"\nx\nEOF", "(program (cat <<-<\"EOF\">{x\\n})@1:1)"),
            ("cat <<-EOF\n\tbody\n\tEOF", "(program (cat <<-EOF{body\\n})@1:1)"),
            ("cat <<-EOF\n\t\tbody\nEOF", "(program (cat <<-EOF{body\\n})@1:1)"),
            ("cat <<-EOF\nbody\n\tEOF", "(program (cat <<-EOF{body\\n})@1:1)"),
            ("cat <<-EOF\n \tx\nEOF", "(program (cat <<-EOF{ \\tx\\n})@1:1)"),
            ("cat <<-EOF\n\t\tEOF", "(program (cat <<-EOF{})@1:1)"),
            ("cat <<-EOF\n\t\\body\n\tEOF", "(program (cat <<-EOF{\\\\body\\n})@1:1)"),
            ("cat <<-EOF\nbody\nEOF", "(program (cat <<-EOF{body\\n})@1:1)"),
            ("cat <<-EOF\nx\nEOF", "(program (cat <<-EOF{x\\n})@1:1)"),
        ])
    }

    func testHereDocumentsInOtherPlaces() throws {
        try expectTable([
            ("x=$(cat <<EOF\nbody\nEOF\n); echo \"[$x]\"", "(program (x=$((program (cat <<EOF{body\\n})@1:5)))@1:1 (echo <\"[${x}]\">)@4:4)"),
            ("x=$(cat <<EOF\nbody\nEOF\n)", "(program (x=$((program (cat <<EOF{body\\n})@1:5)))@1:1)"),
            ("echo \"[$(cat <<EOF; echo hi)]\"\nbody\nEOF\necho after", "(program (echo <\"[$((program (cat <<EOF{body\\n})@1:10 (echo hi)@1:21))]\">)@1:1 (echo after)@4:1)"),
            ("echo \"$(cat <<EOF)\"\nbody\nEOF\necho after", "(program (echo <\"$((program (cat <<EOF{body\\n})@1:9))\">)@1:1 (echo after)@4:1)"),
            ("echo \"[$(cat <<EOF)]\" suffix | cat\nbody\nEOF\necho after", "(program [(echo <\"[$((program (cat <<EOF{body\\n})@1:10))]\"> suffix) | (cat)]@1:1 (echo after)@4:1)"),
            ("echo \"$( (cat <<EOF) )\"\nbody\nEOF\necho after", "(program (echo <\"$((program (subshell (program (cat <<EOF{body\\n})@1:11))@1:10))\">)@1:1 (echo after)@4:1)"),
            ("echo \"$(echo \"$(cat <<EOF)\")\"\nbody\nEOF\necho after", "(program (echo <\"$((program (echo <\"$((program (cat <<EOF{body\\n})@1:17))\">)@1:9))\">)@1:1 (echo after)@4:1)"),
            ("x=${y:-$(cat <<EOF)}\nbody\nEOF\necho after", "(program (x=${y :-$((program (cat <<EOF{body\\n})@1:10))})@1:1 (echo after)@4:1)"),
            ("echo \"[$(cat <<EOF; echo hi)]\" <<G\nbody\nEOF\nge\nG\necho after", "(program (echo <\"[$((program (cat <<EOF{body\\n})@1:10 (echo hi)@1:21))]\"> <<G{ge\\n})@1:1 (echo after)@6:1)"),
            ("while read -r l; do echo \"$l\"; done <<EOF\na\nb\nEOF", "(program (while (program (read -r l)@1:7) do (program (echo <\"${l}\">)@1:21))@1:1 <<EOF{a\\nb\\n})"),
            ("f() { cat <<EOF; }\nbody\nEOF", "(program (function f@1:1 (group (program (cat <<EOF{body\\n})@1:7)))@1:1)"),
            ("if true; then cat <<EOF; fi\nbody\nEOF", "(program (if (program (true)@1:4) then (program (cat <<EOF{body\\n})@1:15))@1:1)"),
            ("case x in a) cat <<EOF;; esac\nbody\nEOF", "(program (case x(item a (program (cat <<EOF{body\\n})@1:14) ;;))@1:1)"),
            ("echo $(cat <<EOF)\nbody\nEOF", "(program (echo $((program (cat <<EOF{body\\n})@1:8)))@1:1)"),
            ("echo $(cat <<EOF; echo hi)\nbody\nEOF", "(program (echo $((program (cat <<EOF{body\\n})@1:8 (echo hi)@1:19)))@1:1)"),
            ("<(cat <<EOF)\nbody\nEOF", "(program (<((program (cat <<EOF{body\\n})@1:3)))@1:1)"),
            ("cat <<A | cat <<B\na\nA\nb\nB", "(program [(cat <<A{a\\n}) | (cat <<B{b\\n})]@1:1)"),
            ("cat <<A <<B\na\nA\nb\nB", "(program (cat <<A{a\\n} <<B{b\\n})@1:1)"),
            ("cat <<A\na\nA\ncat <<B\nb\nB", "(program (cat <<A{a\\n})@1:1 (cat <<B{b\\n})@4:1)"),
            ("cat <<\"A\"\na\nA", "(program (cat <<<\"A\">{a\\n})@1:1)"),
            ("time cat <<EOF\nbody\nEOF", "(program (time (cat <<EOF{body\\n})@1:6)@1:1)"),
            ("coproc cat <<EOF\nbody\nEOF", "(program (coproc nil (group (program (cat <<EOF{body\\n})@1:8)))@1:1)"),
            ("! cat <<EOF\nbody\nEOF", "(program !(cat <<EOF{body\\n})@1:1)"),
            ("cat <<EOF | cat\nbody\nEOF", "(program [(cat <<EOF{body\\n}) | (cat)]@1:1)"),
            ("cat <<-EOF\nbody\nEOF\ncat <<EOF\nb\nEOF", "(program (cat <<-EOF{body\\n})@1:1 (cat <<EOF{b\\n})@4:1)"),
            ("cat <<EOF\n$(cat <<A)\nA\nEOF", "(program (cat <<EOF{$(cat <<A)\\nA\\n})@1:1)"),
            ("echo \"$(cat <<EOF)x\"\nbody\nEOF", "(program (echo <\"$((program (cat <<EOF{body\\n})@1:9))x\">)@1:1)"),
            ("cat <<EOF $(echo hi)\nbody\nEOF", "(program (cat $((program (echo hi)@1:13)) <<EOF{body\\n})@1:1)"),
            ("echo ${x:-$(cat <<EOF)}\nbody\nEOF", "(program (echo ${x :-$((program (cat <<EOF{body\\n})@1:13))})@1:1)"),
            ("echo \"${x:-$(cat <<EOF)}\"\nbody\nEOF", "(program (echo <\"${x :-$((program (cat <<EOF{body\\n})@1:14))}\">)@1:1)"),
            ("echo `cat <<EOF`\nbody\nEOF", "(program (echo `cat <<EOF`)@1:1 (body)@2:1 (EOF)@3:1)"),
        ])
    }

    func testHereStrings() throws {
        try expectTable([
            ("cat <<<\"x y\"", "(program (cat <<<<\"x y\">)@1:1)"),
            ("cat <<< word", "(program (cat <<<word)@1:1)"),
            ("cat <<<$x", "(program (cat <<<${x})@1:1)"),
            ("cat <<<\"$x y\"", "(program (cat <<<<\"${x} y\">)@1:1)"),
            ("cat <<<'EOF'", "(program (cat <<<<'EOF'>)@1:1)"),
            ("cat 0<<<x", "(program (cat 0<<<x)@1:1)"),
            ("cat <<<a#b", "(program (cat <<<\"a#b\")@1:1)"),
            ("cat <<< a#b", "(program (cat <<<\"a#b\")@1:1)"),
            ("cat <<< a #b", "(program (cat <<<a)@1:1)"),
            ("cat 2<<<x", "(program (cat 2<<<x)@1:1)"),
            ("cat <<<\"a\nb\"\n", "(program (cat <<<<\"a\\nb\">)@1:1)"),
            ("cat <<<$x$y", "(program (cat <<<<${x}${y}>)@1:1)"),
            ("cat <<< $x", "(program (cat <<<${x})@1:1)"),
            ("cat <<<~", "(program (cat <<<~)@1:1)"),
            ("cat <<< $x ", "(program (cat <<<${x})@1:1)"),
            ("cat <<<\"a\"b", "(program (cat <<<<\"a\"b>)@1:1)"),
            ("cat <<<a\\<", "(program (cat <<<\"a\\\\<\")@1:1)"),
        ])
    }

    func testHereStringErrors() throws {
        try expectError("cat <<<", "syntax error near unexpected token `newline'", atLine: 1, column: 8)
        try expectError("cat <<<#c", "syntax error near unexpected token `newline'", atLine: 1, column: 10)
        try expectError("cat <<", "syntax error near unexpected token `newline'", atLine: 1, column: 7)
        try expectError("cat <<-", "syntax error near unexpected token `newline'", atLine: 1, column: 8)
        try expectError("cat 2<<<", "syntax error near unexpected token `newline'", atLine: 1, column: 9)
        try expectError("cat <<<<\"", "syntax error near unexpected token `<'", atLine: 1, column: 8)
    }

    func testRedirectionErrors() throws {
        try expectError("echo a 2>#c", "syntax error near unexpected token `newline'", atLine: 1, column: 12)
        try expectError("cat <<A <<B\na\nB\nA", "here-document at line 1 delimited by end-of-file (wanted `B')", atLine: 1, column: 9)
        try expectError("cat <<A <<B\nb\nB\na\nA", "here-document at line 1 delimited by end-of-file (wanted `B')", atLine: 1, column: 9)
    }

    func testUnterminatedHereDocument() throws {
        // Bash only warns when a here-document has no closing line and reads to the end of the
    // file; here that is a syntax error, with the wording of bash's warning.
        try expectError("cat <<EOF", "here-document at line 1 delimited by end-of-file (wanted `EOF')", atLine: 1, column: 5)
        try expectError("cat <<EOF\n", "here-document at line 1 delimited by end-of-file (wanted `EOF')", atLine: 1, column: 5)
        try expectError("cat <<EOF\nx\n", "here-document at line 1 delimited by end-of-file (wanted `EOF')", atLine: 1, column: 5)
        try expectError("cat <<EOF\nEOF # trailing\n", "here-document at line 1 delimited by end-of-file (wanted `EOF')", atLine: 1, column: 5)
        try expectError("cat <<EOF\nEOF \n", "here-document at line 1 delimited by end-of-file (wanted `EOF')", atLine: 1, column: 5)
        try expectError("cat <<EOF\nEOF\t\n", "here-document at line 1 delimited by end-of-file (wanted `EOF')", atLine: 1, column: 5)
        try expectError("cat <<-EOF\n \tx\n \tEOF", "here-document at line 1 delimited by end-of-file (wanted `EOF')", atLine: 1, column: 5)
    }
}
