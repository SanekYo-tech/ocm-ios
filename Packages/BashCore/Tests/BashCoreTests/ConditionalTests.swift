import XCTest
@testable import BashCore

// Checked against bash 5.2: each valid script parses to the tree shown, each invalid one
// fails with bash's message (what `bash -n` prints) at the place named.
final class ConditionalTests: XCTestCase {
    func testExpressions() throws {
        try expectTable([
            ("[[ a ]]", "(program [[ a ]]@1:1)"),
            ("[[ \"\" ]]", "(program [[ <\"\"> ]]@1:1)"),
            ("[[ -n \"\" ]]", "(program [[ (-n <\"\">) ]]@1:1)"),
            ("[[ -z \"$s\" ]]", "(program [[ (-z <\"${s}\">) ]]@1:1)"),
            ("[[ -f $f ]]", "(program [[ (-f ${f}) ]]@1:1)"),
            ("[[ -t 1 ]]", "(program [[ (-t 1) ]]@1:1)"),
            ("[[ -v HOME ]]", "(program [[ (-v HOME) ]]@1:1)"),
            ("[[ -R x ]]", "(program [[ (-R x) ]]@1:1)"),
            ("[[ -o noglob ]]", "(program [[ (-o noglob) ]]@1:1)"),
            ("[[ -G file ]]", "(program [[ (-G file) ]]@1:1)"),
            ("[[ -O file ]]", "(program [[ (-O file) ]]@1:1)"),
            ("[[ -N file ]]", "(program [[ (-N file) ]]@1:1)"),
            ("[[ -L file ]]", "(program [[ (-L file) ]]@1:1)"),
            ("[[ -S file ]]", "(program [[ (-S file) ]]@1:1)"),
            ("[[ -p file ]]", "(program [[ (-p file) ]]@1:1)"),
            ("[[ -b file ]]", "(program [[ (-b file) ]]@1:1)"),
            ("[[ -c file ]]", "(program [[ (-c file) ]]@1:1)"),
            ("[[ -g file ]]", "(program [[ (-g file) ]]@1:1)"),
            ("[[ -k file ]]", "(program [[ (-k file) ]]@1:1)"),
            ("[[ -r file ]]", "(program [[ (-r file) ]]@1:1)"),
            ("[[ -s file ]]", "(program [[ (-s file) ]]@1:1)"),
            ("[[ -u file ]]", "(program [[ (-u file) ]]@1:1)"),
            ("[[ -w file ]]", "(program [[ (-w file) ]]@1:1)"),
            ("[[ -x file ]]", "(program [[ (-x file) ]]@1:1)"),
            ("[[ -h file ]]", "(program [[ (-h file) ]]@1:1)"),
            ("[[ -e file ]]", "(program [[ (-e file) ]]@1:1)"),
            ("[[ -d file ]]", "(program [[ (-d file) ]]@1:1)"),
            ("[[ -a file ]]", "(program [[ (-a file) ]]@1:1)"),
            ("[[ a == b ]]", "(program [[ (a == b) ]]@1:1)"),
            ("[[ a = b ]]", "(program [[ (a = b) ]]@1:1)"),
            ("[[ a != b ]]", "(program [[ (a != b) ]]@1:1)"),
            ("[[ a < b ]]", "(program [[ (a < b) ]]@1:1)"),
            ("[[ a > b ]]", "(program [[ (a > b) ]]@1:1)"),
            ("[[ a == b* ]]", "(program [[ (a == \"b*\") ]]@1:1)"),
            ("[[ abc != b* ]]", "(program [[ (abc != \"b*\") ]]@1:1)"),
            ("[[ \"a b\" == \"a b\" ]]", "(program [[ (<\"a b\"> == <\"a b\">) ]]@1:1)"),
            ("[[ $x == \"$y\" ]]", "(program [[ (${x} == <\"${y}\">) ]]@1:1)"),
            ("[[ 3 -gt 2 ]]", "(program [[ (3 -gt 2) ]]@1:1)"),
            ("[[ 3 -eq 3 ]]", "(program [[ (3 -eq 3) ]]@1:1)"),
            ("[[ 3 -ne 4 ]]", "(program [[ (3 -ne 4) ]]@1:1)"),
            ("[[ 3 -lt 4 ]]", "(program [[ (3 -lt 4) ]]@1:1)"),
            ("[[ 3 -le 3 ]]", "(program [[ (3 -le 3) ]]@1:1)"),
            ("[[ 3 -ge 3 ]]", "(program [[ (3 -ge 3) ]]@1:1)"),
            ("[[ a -nt b ]]", "(program [[ (a -nt b) ]]@1:1)"),
            ("[[ a -ot b ]]", "(program [[ (a -ot b) ]]@1:1)"),
            ("[[ a -ef b ]]", "(program [[ (a -ef b) ]]@1:1)"),
            ("[[ $x =~ ^[0-9]+$ ]]", "(program [[ (${x} =~ \"^[0-9]+$\") ]]@1:1)"),
            ("[[ x =~ ^(a)$ ]]", "(program [[ (x =~ \"^(a)$\") ]]@1:1)"),
            ("[[ x =~ (a) ]]", "(program [[ (x =~ \"(a)\") ]]@1:1)"),
            ("[[ x =~ x\"y\"z ]]", "(program [[ (x =~ <x\"y\"z>) ]]@1:1)"),
            ("[[ x =~ x$y ]]", "(program [[ (x =~ <x${y}>) ]]@1:1)"),
            ("[[ x =~ \"a b\" ]]", "(program [[ (x =~ <\"a b\">) ]]@1:1)"),
            ("[[ x =~ $b ]]", "(program [[ (x =~ ${b}) ]]@1:1)"),
            ("[[ x =~ \"$b\" ]]", "(program [[ (x =~ <\"${b}\">) ]]@1:1)"),
            ("[[ x =~ \\. ]]", "(program [[ (x =~ \"\\\\.\") ]]@1:1)"),
            ("[[ x =~ ^$ ]]", "(program [[ (x =~ \"^$\") ]]@1:1)"),
            ("[[ x =~ * ]]", "(program [[ (x =~ \"*\") ]]@1:1)"),
            ("[[ x =~ / ]]", "(program [[ (x =~ /) ]]@1:1)"),
            ("[[ x =~ \\\\ ]]", "(program [[ (x =~ \"\\\\\\\\\") ]]@1:1)"),
            ("[[ x =~ \"a\" ]]", "(program [[ (x =~ <\"a\">) ]]@1:1)"),
            ("[[ x =~ 'a' ]]", "(program [[ (x =~ <'a'>) ]]@1:1)"),
            ("[[ x =~ (a)(b) ]]", "(program [[ (x =~ \"(a)(b)\") ]]@1:1)"),
            ("[[ x =~ a{1,2} ]]", "(program [[ (x =~ \"a{1,2}\") ]]@1:1)"),
            ("[[ x =~ $ ]]", "(program [[ (x =~ \"$\") ]]@1:1)"),
            ("[[ x =~ ~ ]]", "(program [[ (x =~ ~) ]]@1:1)"),
            ("[[ x =~ a~ ]]", "(program [[ (x =~ \"a~\") ]]@1:1)"),
            ("[[ x =~ $x ]]", "(program [[ (x =~ ${x}) ]]@1:1)"),
            ("[[ x =~ ${x} ]]", "(program [[ (x =~ ${x}) ]]@1:1)"),
            ("[[ x =~ \\d ]]", "(program [[ (x =~ \"\\\\d\") ]]@1:1)"),
            ("[[ x =~ \"a\\\"b\" ]]", "(program [[ (x =~ <\"a\\\"b\">) ]]@1:1)"),
            ("[[ x =~ a\\ b ]]", "(program [[ (x =~ \"a\\\\ b\") ]]@1:1)"),
            ("[[ x =~ a\\b ]]", "(program [[ (x =~ \"a\\\\b\") ]]@1:1)"),
            ("[[ x =~ a\\\nb ]]", "(program [[ (x =~ ab) ]]@1:1)"),
            ("[[ x =~ a && y ]]", "(program [[ ((x =~ a) && y) ]]@1:1)"),
            ("[[ x =~ a || y ]]", "(program [[ ((x =~ a) || y) ]]@1:1)"),
            ("[[ x =~ ! ]]", "(program [[ (x =~ \"!\") ]]@1:1)"),
            ("[[ x =~ -f ]]", "(program [[ (x =~ -f) ]]@1:1)"),
            ("[[ x =~ == ]]", "(program [[ (x =~ ==) ]]@1:1)"),
            ("[[ x =~ \"==\" ]]", "(program [[ (x =~ <\"==\">) ]]@1:1)"),
            ("[[ x =~ \";;\" ]]", "(program [[ (x =~ <\";;\">) ]]@1:1)"),
            ("[[ x =~ | ]]", "(program [[ (x =~ \"|\") ]]@1:1)"),
            ("[[ x =~ \"||\" ]]", "(program [[ (x =~ <\"||\">) ]]@1:1)"),
            ("[[ x =~ \"&&\" ]]", "(program [[ (x =~ <\"&&\">) ]]@1:1)"),
            ("[[ ! a ]]", "(program [[ !a ]]@1:1)"),
            ("[[ ! -f x ]]", "(program [[ !(-f x) ]]@1:1)"),
            ("[[ ! ! a ]]", "(program [[ !!a ]]@1:1)"),
            ("[[ (a == b) ]]", "(program [[ ((a == b)) ]]@1:1)"),
            ("[[ ((a)) ]]", "(program [[ ((a)) ]]@1:1)"),
            ("[[ ( (a == b) ) ]]", "(program [[ (((a == b))) ]]@1:1)"),
            ("[[ !(a == b) ]]", "(program [[ !((a == b)) ]]@1:1)"),
            ("[[ a == b && c == d ]]", "(program [[ ((a == b) && (c == d)) ]]@1:1)"),
            ("[[ a == b || c == d ]]", "(program [[ ((a == b) || (c == d)) ]]@1:1)"),
            ("[[ a && b || c ]]", "(program [[ ((a && b) || c) ]]@1:1)"),
            ("[[ a || b && c ]]", "(program [[ (a || (b && c)) ]]@1:1)"),
            ("[[ a && (b || c) ]]", "(program [[ (a && ((b || c))) ]]@1:1)"),
            ("[[ (a || b) && c ]]", "(program [[ (((a || b)) && c) ]]@1:1)"),
            ("[[ -f $f && ! -z $s || $a == $b* ]]", "(program [[ (((-f ${f}) && !(-z ${s})) || (${a} == <${b}\"*\">)) ]]@1:1)"),
            ("[[ ($a == b) && ($c != d) ]]", "(program [[ (((${a} == b)) && ((${c} != d))) ]]@1:1)"),
            ("[[ a ]] && echo", "(program ([[ a ]]@1:1 && (echo)@1:12))"),
            ("[[ a ]] >f", "(program [[ a ]]@1:1 >f)"),
            ("[[ af ]]", "(program [[ af ]]@1:1)"),
            ("[[ abc == ab* ]]", "(program [[ (abc == \"ab*\") ]]@1:1)"),
            ("[[ $x == y ]]", "(program [[ (${x} == y) ]]@1:1)"),
            ("[[ a == \"b c\" ]]", "(program [[ (a == <\"b c\">) ]]@1:1)"),
            ("[[ \"a\" == \"b\" ]]", "(program [[ (<\"a\"> == <\"b\">) ]]@1:1)"),
            ("[[ 'a' && b ]]", "(program [[ (<'a'> && b) ]]@1:1)"),
            ("[[ a == \"-f\" ]]", "(program [[ (a == <\"-f\">) ]]@1:1)"),
            ("[[ ! \"-f\" ]]", "(program [[ !<\"-f\"> ]]@1:1)"),
            ("[[ -f \"$x\" ]]", "(program [[ (-f <\"${x}\">) ]]@1:1)"),
            ("[[ \"-f\" ]]", "(program [[ <\"-f\"> ]]@1:1)"),
            ("[[ a == \"-eq\" ]]", "(program [[ (a == <\"-eq\">) ]]@1:1)"),
            ("[[ a -ef b && c -nt d ]]", "(program [[ ((a -ef b) && (c -nt d)) ]]@1:1)"),
            ("[[ a = b && c = d ]]", "(program [[ ((a = b) && (c = d)) ]]@1:1)"),
            ("[[ -z \"\" && -n \"x\" ]]", "(program [[ ((-z <\"\">) && (-n <\"x\">)) ]]@1:1)"),
            ("[[ ! -z \"\" || ! -n \"\" ]]", "(program [[ (!(-z <\"\">) || !(-n <\"\">)) ]]@1:1)"),
            ("[[ -n \"$x$y\" ]]", "(program [[ (-n <\"${x}${y}\">) ]]@1:1)"),
            ("[[ $x == \"$y\"* ]]", "(program [[ (${x} == <\"${y}\"\"*\">) ]]@1:1)"),
            ("[[ $x == *\"$y\" ]]", "(program [[ (${x} == <\"*\"\"${y}\">) ]]@1:1)"),
            ("[[ $x == \"$y\"*\"$z\" ]]", "(program [[ (${x} == <\"${y}\"\"*\"\"${z}\">) ]]@1:1)"),
            ("[[ $x == a\"b\"c ]]", "(program [[ (${x} == <a\"b\"c>) ]]@1:1)"),
            ("[[ $x == 'a b' ]]", "(program [[ (${x} == <'a b'>) ]]@1:1)"),
            ("[[ a == b ]] & ", "(program ([[ (a == b) ]]@1:1 & @1:1))"),
            ("[[ a == b ]] && echo", "(program ([[ (a == b) ]]@1:1 && (echo)@1:17))"),
            ("[[ a == b ]] | cat", "(program [[[ (a == b) ]] | (cat)]@1:1)"),
            ("[[ a == b ]] || echo", "(program ([[ (a == b) ]]@1:1 || (echo)@1:17))"),
            ("[[ a == b ]] 2>&1", "(program [[ (a == b) ]]@1:1 2>&1)"),
            ("[[ a == b ]] <<<x", "(program [[ (a == b) ]]@1:1 <<<x)"),
            ("[[ a == b ]] #c", "(program [[ (a == b) ]]@1:1)"),
            ("[[ a == b ]] #c\necho", "(program [[ (a == b) ]]@1:1 (echo)@2:1)"),
            ("[[ \"a\" < \"b\" ]]", "(program [[ (<\"a\"> < <\"b\">) ]]@1:1)"),
            ("[[ 1 -lt 2 && 2 -lt 3 ]]", "(program [[ ((1 -lt 2) && (2 -lt 3)) ]]@1:1)"),
            ("[[ -f /etc/hosts && -f /etc/passwd ]]", "(program [[ ((-f /etc/hosts) && (-f /etc/passwd)) ]]@1:1)"),
            ("[[ x =~ (a)b ]]", "(program [[ (x =~ \"(a)b\") ]]@1:1)"),
            ("[[ x =~ (a|b) ]]", "(program [[ (x =~ \"(a|b)\") ]]@1:1)"),
            ("[[ x =~ [[:alpha:]] ]]", "(program [[ (x =~ \"[[:alpha:]]\") ]]@1:1)"),
            ("[[ x =~ [^a] ]]", "(program [[ (x =~ \"[^a]\") ]]@1:1)"),
            ("[[ x =~ a{2,} ]]", "(program [[ (x =~ \"a{2,}\") ]]@1:1)"),
            ("[[ x =~ \\$ ]]", "(program [[ (x =~ \"$\") ]]@1:1)"),
            ("[[ x =~ \\.\\. ]]", "(program [[ (x =~ \"\\\\.\\\\.\") ]]@1:1)"),
            ("[[ x =~ \"\\(\" ]]", "(program [[ (x =~ <\"\\\\(\">) ]]@1:1)"),
            ("[[ x =~ \"(\" ]]", "(program [[ (x =~ <\"(\">) ]]@1:1)"),
            ("[[ x =~ \"\\)\" ]]", "(program [[ (x =~ <\"\\\\)\">) ]]@1:1)"),
            ("[[ x =~ \")\" ]]", "(program [[ (x =~ <\")\">) ]]@1:1)"),
            ("[[ x =~ (\\)) ]]", "(program [[ (x =~ \"(\\\\))\") ]]@1:1)"),
            ("[[ x =~ () ]]", "(program [[ (x =~ \"()\") ]]@1:1)"),
            ("[[ x =~ a[]b ]]", "(program [[ (x =~ \"a[]b\") ]]@1:1)"),
            ("[[ x =~ a[ ]]", "(program [[ (x =~ \"a[\") ]]@1:1)"),
            ("[[ x =~ ] ]]", "(program [[ (x =~ \"]\") ]]@1:1)"),
            ("[[ x =~ } ]]", "(program [[ (x =~ \"}\") ]]@1:1)"),
            ("[[ x =~ { ]]", "(program [[ (x =~ \"{\") ]]@1:1)"),
            ("[[ x =~ {a} ]]", "(program [[ (x =~ \"{a}\") ]]@1:1)"),
            ("[[ x =~ \"a }\" ]]", "(program [[ (x =~ <\"a }\">) ]]@1:1)"),
            ("[[ x =~ ${x}y ]]", "(program [[ (x =~ <${x}y>) ]]@1:1)"),
            ("[[ x =~ \"$x\"y ]]", "(program [[ (x =~ <\"${x}\"y>) ]]@1:1)"),
            ("[[ x =~ ~root ]]", "(program [[ (x =~ ~root) ]]@1:1)"),
            ("[[ x =~ a=b ]]", "(program [[ (x =~ a=b) ]]@1:1)"),
            ("[[ x =~ \"a=b\" ]]", "(program [[ (x =~ <\"a=b\">) ]]@1:1)"),
            ("[[ x=y ]]", "(program [[ x=y ]]@1:1)"),
            ("[[ a=b == a=b ]]", "(program [[ (a=b == a=b) ]]@1:1)"),
            ("[[ x =~ a|b ]]", "(program [[ (x =~ \"a|b\") ]]@1:1)"),
            ("[[ x =~ (a|b) ]]", "(program [[ (x =~ \"(a|b)\") ]]@1:1)"),
            ("[[ x =~ (a;b) ]]", "(program [[ (x =~ \"(a;b)\") ]]@1:1)"),
            ("[[ x =~ (a&b) ]]", "(program [[ (x =~ \"(a&b)\") ]]@1:1)"),
            ("[[ x =~ (a b) ]]", "(program [[ (x =~ \"(a b)\") ]]@1:1)"),
            ("[[ x =~ (a>b) ]]", "(program [[ (x =~ \"(a>b)\") ]]@1:1)"),
            ("[[ x =~ (a<b) ]]", "(program [[ (x =~ \"(a<b)\") ]]@1:1)"),
            ("[[ x =~ () ]]", "(program [[ (x =~ \"()\") ]]@1:1)"),
            ("[[ x =~ ( ) ]]", "(program [[ (x =~ \"( )\") ]]@1:1)"),
            ("[[ x =~ (a\\(b) ]]", "(program [[ (x =~ \"(a\\\\(b)\") ]]@1:1)"),
            ("[[ x =~ \"(a|b)\" ]]", "(program [[ (x =~ <\"(a|b)\">) ]]@1:1)"),
            ("[[ x =~ (a' 'b) ]]", "(program [[ (x =~ <\"(a\"' '\"b)\">) ]]@1:1)"),
            ("[[ x =~ (a$b) ]]", "(program [[ (x =~ <\"(a\"${b}\")\">) ]]@1:1)"),
            ("[[ x =~ ([)] ]]", "(program [[ (x =~ \"([)]\") ]]@1:1)"),
            ("[[ x =~ (a/) ]]", "(program [[ (x =~ \"(a/)\") ]]@1:1)"),
            ("[[ x =~ || ]]", "(program [[ (x =~ \"||\") ]]@1:1)"),
            ("[[ x =~ | ]]", "(program [[ (x =~ \"|\") ]]@1:1)"),
            ("[[ a ]] ;", "(program [[ a ]]@1:1)"),
            ("[[ a ]];", "(program [[ a ]]@1:1)"),
        ])
    }

    func testQuotedOperands() throws {
        try expectTable([
            ("[[ \"-f\" ]]", "(program [[ <\"-f\"> ]]@1:1)"),
            ("[[ \"a\" == \"b\" ]]", "(program [[ (<\"a\"> == <\"b\">) ]]@1:1)"),
            ("[[ 'a' && b ]]", "(program [[ (<'a'> && b) ]]@1:1)"),
            ("[[ a == \"-\"eq ]]", "(program [[ (a == <\"-\"eq>) ]]@1:1)"),
            ("[[ ! \"-f\" ]]", "(program [[ !<\"-f\"> ]]@1:1)"),
            ("[[ \"a b\" ]]", "(program [[ <\"a b\"> ]]@1:1)"),
            ("[[ \"a b\" == \"a b\" ]]", "(program [[ (<\"a b\"> == <\"a b\">) ]]@1:1)"),
            ("[[ \"a\"\"b\" == ab ]]", "(program [[ (<\"a\"\"b\"> == ab) ]]@1:1)"),
            ("[[ $'a b' ]]", "(program [[ $'a b' ]]@1:1)"),
            ("[[ ${x:-\"-f\"} ]]", "(program [[ ${x :-<\"-f\">} ]]@1:1)"),
            ("[[ \"-f\" == \"-f\" ]]", "(program [[ (<\"-f\"> == <\"-f\">) ]]@1:1)"),
        ])
    }

    func testErrors() throws {
        try expectError("[[ ]]", "syntax error near `]]'", atLine: 1, column: 4)
        try expectError("[[", "unexpected token `EOF' in conditional command", atLine: 1, column: 3)
        try expectError("[[ a", "unexpected token `newline', conditional binary operator expected", atLine: 1, column: 5)
        try expectError("[[ a == ]]", "unexpected argument `]]' to conditional binary operator", atLine: 1, column: 9)
        try expectError("[[ a != ]]", "unexpected argument `]]' to conditional binary operator", atLine: 1, column: 9)
        try expectError("[[ a = ]]", "unexpected argument `]]' to conditional binary operator", atLine: 1, column: 8)
        try expectError("[[ a -eq ]]", "unexpected argument `]]' to conditional binary operator", atLine: 1, column: 10)
        try expectError("[[ a =~ ]]", "unexpected argument `]]' to conditional binary operator", atLine: 1, column: 9)
        try expectError("[[ -f ]]", "unexpected argument `]]' to conditional unary operator", atLine: 1, column: 7)
        try expectError("[[ -t ]]", "unexpected argument `]]' to conditional unary operator", atLine: 1, column: 7)
        try expectError("[[ -v ]]", "unexpected argument `]]' to conditional unary operator", atLine: 1, column: 7)
        try expectError("[[ a b ]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ =~ a ]]", "conditional binary operator expected", atLine: 1, column: 7)
        try expectError("[[ -eq b ]]", "conditional binary operator expected", atLine: 1, column: 8)
        try expectError("[[ a b c ]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a == b c ]]", "syntax error in conditional expression", atLine: 1, column: 11)
        try expectError("[[ -z a b ]]", "syntax error in conditional expression", atLine: 1, column: 9)
        try expectError("[[ -f x y ]]", "syntax error in conditional expression", atLine: 1, column: 9)
        try expectError("[[ a == b == c ]]", "syntax error in conditional expression", atLine: 1, column: 11)
        try expectError("[[ a > b > c ]]", "syntax error in conditional expression: unexpected token `>'", atLine: 1, column: 10)
        try expectError("[[ -f x -a y ]]", "syntax error in conditional expression", atLine: 1, column: 9)
        try expectError("[[ 1 -eq 1 -o 2 -eq 2 ]]", "syntax error in conditional expression", atLine: 1, column: 12)
        try expectError("[[ -t 1 2 ]]", "syntax error in conditional expression", atLine: 1, column: 9)
        try expectError("[[ (a ]]", "unexpected token `]]', expected `)'", atLine: 1, column: 7)
        try expectError("[[ ( ]]", "syntax error near `]]'", atLine: 1, column: 6)
        try expectError("[[ (a == b", "unexpected token `EOF', expected `)'", atLine: 1, column: 11)
        try expectError("[[ a ) ]]", "syntax error in conditional expression: unexpected token `)'", atLine: 1, column: 6)
        try expectError("[[ () ]]", "unexpected token `)' in conditional command", atLine: 1, column: 5)
        try expectError("[[ ) ]]", "unexpected token `)' in conditional command", atLine: 1, column: 4)
        try expectError("[[ a && ]]", "syntax error near `]]'", atLine: 1, column: 9)
        try expectError("[[ a || ]]", "syntax error near `]]'", atLine: 1, column: 9)
        try expectError("[[ ! ]]", "syntax error near `]]'", atLine: 1, column: 6)
        try expectError("[[ && a ]]", "unexpected token `&&' in conditional command", atLine: 1, column: 4)
        try expectError("[[ || a ]]", "unexpected token `||' in conditional command", atLine: 1, column: 4)
        try expectError("[[ a == (b) ]]", "unexpected argument `(' to conditional binary operator", atLine: 1, column: 9)
        try expectError("[[ a =~ ( ]]", "unexpected EOF while looking for matching `)'", atLine: 1, column: 13)
        try expectError("[[ a =~ (a ]]", "unexpected EOF while looking for matching `)'", atLine: 1, column: 14)
        try expectError("[[ a =~ a) ]]", "syntax error in conditional expression: unexpected token `)'", atLine: 1, column: 10)
        try expectError("[[ a =~ (a)) ]]", "syntax error in conditional expression: unexpected token `)'", atLine: 1, column: 12)
        try expectError("[[ a == b]]", "unexpected EOF while looking for `]]'", atLine: 1, column: 12)
        try expectError("[[ a ]]]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ 2>1 ]]", "unexpected token 284 in conditional command", atLine: 1, column: 4)
        try expectError("[[ < a ]]", "unexpected token `<' in conditional command", atLine: 1, column: 4)
        try expectError("[[ a; ]]", "unexpected token `;', conditional binary operator expected", atLine: 1, column: 5)
        try expectError("[[ a | b ]]", "unexpected token `|', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a & b ]]", "unexpected token `&', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a\n]]", "unexpected token `newline', conditional binary operator expected", atLine: 1, column: 5)
        try expectError("[[ a ==\nb ]]", "unexpected argument `newline' to conditional binary operator", atLine: 1, column: 8)
        try expectError("[[ a ]] ]]", "syntax error near unexpected token `]]'", atLine: 1, column: 9)
        try expectError("[[ \"-f\" x ]]", "conditional binary operator expected", atLine: 1, column: 9)
        try expectError("[[ -f x && ]]", "syntax error near `]]'", atLine: 1, column: 12)
        try expectError("[[ ! -f x && ]]", "syntax error near `]]'", atLine: 1, column: 14)
        try expectError("[[ a == ]] ", "unexpected argument `]]' to conditional binary operator", atLine: 1, column: 9)
        try expectError("[[ a == \"b\" c ]]", "syntax error in conditional expression", atLine: 1, column: 13)
        try expectError("[[ a 2>f ]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a >&1 ]]", "unexpected token `>&', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a >>f ]]", "unexpected token `>>', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a <<<x ]]", "unexpected token `<<<', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a <<EOF ]]", "unexpected token `<<', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a &&&& b ]]", "unexpected token `&&' in conditional command", atLine: 1, column: 8)
        try expectError("[[ a |||| b ]]", "unexpected token `||' in conditional command", atLine: 1, column: 8)
        try expectError("[[ a && || b ]]", "unexpected token `||' in conditional command", atLine: 1, column: 9)
        try expectError("[[ a || && b ]]", "unexpected token `&&' in conditional command", atLine: 1, column: 9)
        try expectError("[[ ((a ]] ", "unexpected token `]]', expected `)'", atLine: 1, column: 8)
        try expectError("[[ a)) ]]", "syntax error in conditional expression: unexpected token `)'", atLine: 1, column: 5)
        try expectError("[[ (( )) ]]", "unexpected token `)' in conditional command", atLine: 1, column: 7)
        try expectError("[[ !( ]] ", "syntax error near `]]'", atLine: 1, column: 7)
        try expectError("[[ !) ]]", "unexpected token `)' in conditional command", atLine: 1, column: 5)
        try expectError("[[ ( ! ) ]]", "unexpected token `)' in conditional command", atLine: 1, column: 8)
        try expectError("[[ a -a b ]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a -o b ]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ -- a ]]", "conditional binary operator expected", atLine: 1, column: 7)
        try expectError("[[ a -- ]] ", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ +f x ]]", "conditional binary operator expected", atLine: 1, column: 7)
        try expectError("[[ x ==f ]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ x == y ==z ]]", "syntax error in conditional expression", atLine: 1, column: 11)
        try expectError("[[ x =~y ]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ x!= y ]]", "conditional binary operator expected", atLine: 1, column: 8)
        try expectError("[[ x -eqy ]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ x -eq -eq y ]]", "syntax error in conditional expression", atLine: 1, column: 14)
        try expectError("[[ [[ a ]] ]]", "conditional binary operator expected", atLine: 1, column: 7)
        try expectError("[[ a ]] ]] ", "syntax error near unexpected token `]]'", atLine: 1, column: 9)
        try expectError("[[ ", "unexpected token `EOF' in conditional command", atLine: 1, column: 4)
        try expectError("[[ a b c d ]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ x =~ (a(b) ]]", "unexpected EOF while looking for matching `)'", atLine: 1, column: 17)
        try expectError("[[ x =~ (a)) ]]", "syntax error in conditional expression: unexpected token `)'", atLine: 1, column: 12)
        try expectError("[[ x =~ (( ]]", "unexpected EOF while looking for matching `)'", atLine: 1, column: 14)
        try expectError("[[ x =~ (a`b) ]]", "unexpected EOF while looking for matching ``'", atLine: 1, column: 11)
        try expectError("[[ x =~ ( ]]", "unexpected EOF while looking for matching `)'", atLine: 1, column: 13)
        try expectError("[[ x =~ ) ]]", "syntax error in conditional expression: unexpected token `)'", atLine: 1, column: 9)
        try expectError("[[ x =~ ;; ]]", "syntax error in conditional expression: unexpected token `;;'", atLine: 1, column: 9)
        try expectError("[[ x =~ >f ]]", "syntax error in conditional expression: unexpected token `>'", atLine: 1, column: 9)
        try expectError("[[ x =~ < ]]", "syntax error in conditional expression: unexpected token `<'", atLine: 1, column: 9)
        try expectError("[[ x =~ \" ]]", "unexpected EOF while looking for matching `\"'", atLine: 1, column: 9)
        try expectError("[[ x =~ ' ]]", "unexpected EOF while looking for matching `''", atLine: 1, column: 9)
        try expectError("[[ x =~ ` ]]", "unexpected EOF while looking for matching ``'", atLine: 1, column: 9)
        try expectError("[[ x =~ ${x ]]", "unexpected EOF while looking for matching `}'", atLine: 1, column: 10)
        try expectError("[[ a == ]]", "unexpected argument `]]' to conditional binary operator", atLine: 1, column: 9)
        try expectError("[[ -f ]]", "unexpected argument `]]' to conditional unary operator", atLine: 1, column: 7)
        try expectError("[[ a ==\nb ]]", "unexpected argument `newline' to conditional binary operator", atLine: 1, column: 8)
        try expectError("[[ x =~\na ]]", "unexpected argument `newline' to conditional binary operator", atLine: 1, column: 8)
        try expectError("[[ a ( ]]", "unexpected token `(', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a ; ]]", "unexpected token `;', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a | b ]]", "unexpected token `|', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a & b ]]", "unexpected token `&', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a >&1 ]]", "unexpected token `>&', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a <&1 ]]", "unexpected token `<&', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a >>f ]]", "unexpected token `>>', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a <<<x ]]", "unexpected token `<<<', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a <<EOF ]]", "unexpected token `<<', conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a 2>f ]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ a 2>&1 ]]", "conditional binary operator expected", atLine: 1, column: 6)
        try expectError("[[ 2>1 ]]", "unexpected token 284 in conditional command", atLine: 1, column: 4)
        try expectError("[[ 1<2 ]]", "unexpected token 284 in conditional command", atLine: 1, column: 4)
        try expectError("[[ ( ]]", "syntax error near `]]'", atLine: 1, column: 6)
    }
}
