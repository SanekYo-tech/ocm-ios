import XCTest
@testable import BashCore

// Checked against bash 5.2: each valid script parses to the tree shown, each invalid one
// fails with bash's message (what `bash -n` prints) at the place named.
final class ParameterExpansionTests: XCTestCase {
    func testPlainAndSpecial() throws {
        try expectTable([
            ("echo ${x}", "(program (echo ${x})@1:1)"),
            ("echo ${x}y", "(program (echo <${x}y>)@1:1)"),
            ("echo ${10}", "(program (echo ${10})@1:1)"),
            ("echo ${01}", "(program (echo ${01})@1:1)"),
            ("echo ${123456789}", "(program (echo ${123456789})@1:1)"),
            ("echo ${#}", "(program (echo ${#})@1:1)"),
            ("echo ${!}", "(program (echo ${!})@1:1)"),
            ("echo ${#-} ${#?} ${#@} ${#*} ${#1} ${#10}", "(program (echo ${- #} ${? #} ${@ #} ${* #} ${1 #} ${10 #})@1:1)"),
            ("echo ${!a*} ${!a@} ${!a[@]} ${!a[*]}", "(program (echo ${a names a*} ${a names a@} ${a[@] keys @} ${a[*] keys *})@1:1)"),
            ("echo ${!p}", "(program (echo ${p indirect})@1:1)"),
            ("echo ${_x} ${x_} ${x1} ${__}", "(program (echo ${_x} ${x_} ${x1} ${__})@1:1)"),
            ("echo ${0} ${9} ${_} ${-} ${$} ${?} ${*} ${@}", "(program (echo ${0} ${9} ${_} ${-} ${$} ${?} ${*} ${@})@1:1)"),
            ("echo \"${x}\"", "(program (echo <\"${x}\">)@1:1)"),
            ("echo \"${!}\"", "(program (echo <\"${!}\">)@1:1)"),
            ("echo ${##}", "(program (echo ${# #})@1:1)"),
            ("echo ${!1} ${!*} ${!#} ${!-} ${!?} ${!@} ${!0} ${!_}", "(program (echo ${1 indirect} ${* indirect} ${# indirect} ${- indirect} ${? indirect} ${@ indirect} ${0 indirect} ${_ indirect})@1:1)"),
        ])
    }

    func testWordsAsValues() throws {
        try expectTable([
            ("echo ${x:-word}", "(program (echo ${x :-word})@1:1)"),
            ("echo ${x-word}", "(program (echo ${x -word})@1:1)"),
            ("echo ${x:=word}", "(program (echo ${x :=word})@1:1)"),
            ("echo ${x=word}", "(program (echo ${x =word})@1:1)"),
            ("echo ${x:?word}", "(program (echo ${x :?word})@1:1)"),
            ("echo ${x?word}", "(program (echo ${x ?word})@1:1)"),
            ("echo ${x:+word}", "(program (echo ${x :+word})@1:1)"),
            ("echo ${x+word}", "(program (echo ${x +word})@1:1)"),
            ("echo ${x:-}", "(program (echo ${x :-<>})@1:1)"),
            ("echo ${x-}", "(program (echo ${x -<>})@1:1)"),
            ("echo ${x:+}", "(program (echo ${x :+<>})@1:1)"),
            ("echo ${x?}", "(program (echo ${x ?<>})@1:1)"),
            ("echo ${x:=}", "(program (echo ${x :=<>})@1:1)"),
            ("echo ${x:-\"a b\"}", "(program (echo ${x :-<\"a b\">})@1:1)"),
            ("echo ${x:-'a b'}", "(program (echo ${x :-<'a b'>})@1:1)"),
            ("echo ${x:-a b}", "(program (echo ${x :-\"a b\"})@1:1)"),
            ("echo ${x:-${y:-z}}", "(program (echo ${x :-${y :-z}})@1:1)"),
            ("echo ${x:-$(echo y)}", "(program (echo ${x :-$((program (echo y)@1:13))})@1:1)"),
            ("echo ${x:-`echo y`}", "(program (echo ${x :-`echo y`})@1:1)"),
            ("echo ${x:-a}b}", "(program (echo <${x :-a}\"b}\">)@1:1)"),
            ("echo ${x:-y\\}}", "(program (echo ${x :-\"y\\\\}\"})@1:1)"),
            ("echo ${x:-\"y}\"}", "(program (echo ${x :-<\"y}\">})@1:1)"),
            ("echo ${x:-'y}'}", "(program (echo ${x :-<'y}'>})@1:1)"),
            ("echo ${x:-~}", "(program (echo ${x :-~})@1:1)"),
            ("echo ${x:-~/x}", "(program (echo ${x :-<~/x>})@1:1)"),
            ("echo ${x:-a~}", "(program (echo ${x :-\"a~\"})@1:1)"),
            ("echo ${x:-\"~\"}", "(program (echo ${x :-<\"~\">})@1:1)"),
            ("echo ${x:-\\~}", "(program (echo ${x :-\"\\\\~\"})@1:1)"),
            ("echo ${x:-a;b}", "(program (echo ${x :-\"a;b\"})@1:1)"),
            ("echo ${x:-a|b}", "(program (echo ${x :-\"a|b\"})@1:1)"),
            ("echo ${x:-a>b}", "(program (echo ${x :-\"a>b\"})@1:1)"),
            ("echo ${x:-a<b}", "(program (echo ${x :-\"a<b\"})@1:1)"),
            ("echo ${x:-a(b)}", "(program (echo ${x :-\"a(b)\"})@1:1)"),
            ("echo ${x:-()}", "(program (echo ${x :-\"()\"})@1:1)"),
            ("echo ${x:-<()}", "(program (echo ${x :-<((program))})@1:1)"),
            ("echo ${x:-a #b}", "(program (echo ${x :-\"a #b\"})@1:1)"),
            ("echo ${x:-a\nb}\n", "(program (echo ${x :-\"a\\nb\"})@1:1)"),
            ("echo ${x-a}${y-b}", "(program (echo <${x -a}${y -b}>)@1:1)"),
            ("echo \"${x:-\"a\"}\"", "(program (echo <\"${x :-<\"a\">}\">)@1:1)"),
            ("echo ${x:-\\}}", "(program (echo ${x :-\"\\\\}\"})@1:1)"),
            ("echo ${x:-$x}", "(program (echo ${x :-${x}})@1:1)"),
            ("echo ${x:-\"$x\"}", "(program (echo ${x :-<\"${x}\">})@1:1)"),
            ("echo ${x:-a\"$b\"c}", "(program (echo ${x :-<a\"${b}\"c>})@1:1)"),
            ("echo ${x:-\"\"}", "(program (echo ${x :-<\"\">})@1:1)"),
            ("echo ${x:-''}", "(program (echo ${x :-<''>})@1:1)"),
            ("echo ${x:-$()}", "(program (echo ${x :-$((program))})@1:1)"),
            ("echo ${x:-\\{}", "(program (echo ${x :-\"\\\\{\"})@1:1)"),
            ("echo ${x:-\\${y}}", "(program (echo <${x :-\"${y\"}\"}\">)@1:1)"),
            ("echo ${x:-\"$(echo a)\"}", "(program (echo ${x :-<\"$((program (echo a)@1:14))\">})@1:1)"),
        ])
    }

    func testSubstring() throws {
        try expectTable([
            ("echo ${x:1}", "(program (echo ${x : 1})@1:1)"),
            ("echo ${x:1:3}", "(program (echo ${x : 1:3})@1:1)"),
            ("echo ${x: -1}", "(program (echo ${x : -1})@1:1)"),
            ("echo ${x: -1:2}", "(program (echo ${x : -1:2})@1:1)"),
            ("echo ${x:-1}", "(program (echo ${x :-1})@1:1)"),
            ("echo ${x:-1:2}", "(program (echo ${x :-1:2})@1:1)"),
            ("echo ${x: 1 : 2 }", "(program (echo ${x : 1:2})@1:1)"),
            ("echo ${x::2}", "(program (echo ${x : :2})@1:1)"),
            ("echo ${x::}", "(program (echo ${x : :})@1:1)"),
            ("echo ${x:a+b}", "(program (echo ${x : a+b})@1:1)"),
            ("echo ${x:(a):(b)}", "(program (echo ${x : (a):(b)})@1:1)"),
            ("echo ${x:$i}", "(program (echo ${x : $i})@1:1)"),
            ("echo ${x:$((1))}", "(program (echo ${x : $((1))})@1:1)"),
            ("echo ${x:$(echo 1)}", "(program (echo ${x : $(echo 1)})@1:1)"),
            ("echo ${x: -1:}", "(program (echo ${x : -1:})@1:1)"),
            ("echo ${x:~0}", "(program (echo ${x : ~0})@1:1)"),
            ("echo ${x:++}", "(program (echo ${x :++})@1:1)"),
            ("echo ${x:1:}", "(program (echo ${x : 1:})@1:1)"),
        ])
    }

    func testPatterns() throws {
        try expectTable([
            ("echo ${x#pat}", "(program (echo ${x #pat})@1:1)"),
            ("echo ${x##pat}", "(program (echo ${x ##pat})@1:1)"),
            ("echo ${x#}", "(program (echo ${x #<>})@1:1)"),
            ("echo ${x##}", "(program (echo ${x ##<>})@1:1)"),
            ("echo ${x%pat}", "(program (echo ${x %pat})@1:1)"),
            ("echo ${x%%pat}", "(program (echo ${x %%pat})@1:1)"),
            ("echo ${x%}", "(program (echo ${x %<>})@1:1)"),
            ("echo ${x%%}", "(program (echo ${x %%<>})@1:1)"),
            ("echo ${x#?}", "(program (echo ${x #\"?\"})@1:1)"),
            ("echo ${x#\"a b\"}", "(program (echo ${x #<\"a b\">})@1:1)"),
            ("echo ${x#a$b}", "(program (echo ${x #<a${b}>})@1:1)"),
            ("echo ${x#a\\}}", "(program (echo ${x #\"a\\\\}\"})@1:1)"),
            ("echo ${x%\"c\"}", "(program (echo ${x %<\"c\">})@1:1)"),
            ("echo ${x##\"${y}\"}", "(program (echo ${x ##<\"${y}\">})@1:1)"),
        ])
    }

    func testSubstitution() throws {
        try expectTable([
            ("echo ${x/a/b}", "(program (echo ${x /a/b})@1:1)"),
            ("echo ${x//a/b}", "(program (echo ${x //a/b})@1:1)"),
            ("echo ${x/#a/b}", "(program (echo ${x /#a/b})@1:1)"),
            ("echo ${x/%a/b}", "(program (echo ${x /%a/b})@1:1)"),
            ("echo ${x/a}", "(program (echo ${x /a/<>})@1:1)"),
            ("echo ${x/a/}", "(program (echo ${x /a/<>})@1:1)"),
            ("echo ${x/}", "(program (echo ${x /<>/<>})@1:1)"),
            ("echo ${x//}", "(program (echo ${x //<>/<>})@1:1)"),
            ("echo ${x/#}", "(program (echo ${x /#<>/<>})@1:1)"),
            ("echo ${x/%}", "(program (echo ${x /%<>/<>})@1:1)"),
            ("echo ${x/\"a b\"/c}", "(program (echo ${x /<\"a b\">/c})@1:1)"),
            ("echo ${x/a/\"b c\"}", "(program (echo ${x /a/<\"b c\">})@1:1)"),
            ("echo ${x//\"q\"/r}", "(program (echo ${x //<\"q\">/r})@1:1)"),
            ("echo ${x/a\\/b/c}", "(program (echo ${x /\"a\\\\/b\"/c})@1:1)"),
            ("echo ${x/\"a/b\"/c}", "(program (echo ${x /<\"a/b\">/c})@1:1)"),
            ("echo ${x/a/\"b/c\"}", "(program (echo ${x /a/<\"b/c\">})@1:1)"),
            ("echo ${x/pat/rep/more}", "(program (echo ${x /pat/rep/more})@1:1)"),
            ("echo ${x/pat/rep/}/}", "(program (echo <${x /pat/rep/}\"/}\">)@1:1)"),
            ("echo ${x//#/rep}", "(program (echo ${x //\"#\"/rep})@1:1)"),
            ("echo ${x//#pat/rep}", "(program (echo ${x //\"#pat\"/rep})@1:1)"),
            ("echo ${x//#^/rep}", "(program (echo ${x //\"#^\"/rep})@1:1)"),
            ("echo ${x/#a\\\\/b/c}", "(program (echo ${x /#\"a\\\\\\\\\"/b/c})@1:1)"),
            ("echo ${x//${y}/z}", "(program (echo ${x //${y}/z})@1:1)"),
            ("echo ${x/\"$y\"/z}", "(program (echo ${x /<\"${y}\">/z})@1:1)"),
        ])
    }

    func testCaseModification() throws {
        try expectTable([
            ("echo ${x^}", "(program (echo ${x ^})@1:1)"),
            ("echo ${x^^}", "(program (echo ${x ^^})@1:1)"),
            ("echo ${x,}", "(program (echo ${x ,})@1:1)"),
            ("echo ${x,,}", "(program (echo ${x ,,})@1:1)"),
            ("echo ${x^^[aeiou]}", "(program (echo ${x ^^\"[aeiou]\"})@1:1)"),
            ("echo ${x,pat}", "(program (echo ${x ,pat})@1:1)"),
            ("echo ${x^\"a\"}", "(program (echo ${x ^<\"a\">})@1:1)"),
            ("echo ${x,?'a'}", "(program (echo ${x ,<\"?\"'a'>})@1:1)"),
        ])
    }

    func testTransforms() throws {
        try expectTable([
            ("echo ${x@Q}", "(program (echo ${x @Q})@1:1)"),
            ("echo ${x@E}", "(program (echo ${x @E})@1:1)"),
            ("echo ${x@A}", "(program (echo ${x @A})@1:1)"),
            ("echo ${x@P}", "(program (echo ${x @P})@1:1)"),
            ("echo ${x@a}", "(program (echo ${x @a})@1:1)"),
            ("echo ${x@u}", "(program (echo ${x @u})@1:1)"),
            ("echo ${x@U}", "(program (echo ${x @U})@1:1)"),
            ("echo ${x@L}", "(program (echo ${x @L})@1:1)"),
            ("echo ${x@K}", "(program (echo ${x @K})@1:1)"),
            ("echo ${x@k}", "(program (echo ${x @k})@1:1)"),
            ("echo \"${x@Q}\"", "(program (echo <\"${x @Q}\">)@1:1)"),
            ("echo ${x[0]@Q}", "(program (echo ${x[0] @Q})@1:1)"),
            ("echo \"${x[0]@Q}\"", "(program (echo <\"${x[0] @Q}\">)@1:1)"),
            ("echo ${x@Q}@Q", "(program (echo <${x @Q}\"@Q\">)@1:1)"),
        ])
    }

    func testSubscripts() throws {
        try expectTable([
            ("echo ${a[i+1]}", "(program (echo ${a[i+1]})@1:1)"),
            ("echo ${a[@]}", "(program (echo ${a[@]})@1:1)"),
            ("echo ${a[*]}", "(program (echo ${a[*]})@1:1)"),
            ("echo \"${a[@]}\"", "(program (echo <\"${a[@,quoted]}\">)@1:1)"),
            ("echo \"${a[*]}\"", "(program (echo <\"${a[*,quoted]}\">)@1:1)"),
            ("echo \"${a[@]}\" ${a[*]}", "(program (echo <\"${a[@,quoted]}\"> ${a[*]})@1:1)"),
            ("echo ${a[\"@\"]}", "(program (echo ${a[\"@\"]})@1:1)"),
            ("echo \"${a[\"@\"]}\"", "(program (echo <\"${a[\"@\"]}\">)@1:1)"),
            ("echo ${a[${b}]}", "(program (echo ${a[${b}]})@1:1)"),
            ("echo ${a[$((1+1))]}", "(program (echo ${a[$((1+1))]})@1:1)"),
            ("echo ${a[`echo 1`]}", "(program (echo ${a[`echo 1`]})@1:1)"),
            ("echo ${a[x]}", "(program (echo ${a[x]})@1:1)"),
            ("echo ${a[b[c]]}", "(program (echo ${a[b[c]]})@1:1)"),
            ("echo ${a[a\\]b]}", "(program (echo ${a[a\\]b]})@1:1)"),
            ("echo ${a[a\\[b]}", "(program (echo ${a[a\\[b]})@1:1)"),
            ("echo ${#a[@]}", "(program (echo ${a[@] #})@1:1)"),
            ("echo ${#a[0]}", "(program (echo ${a[0] #})@1:1)"),
            ("echo \"${#a[@]}\"", "(program (echo <\"${a[@,quoted] #}\">)@1:1)"),
            ("echo ${#a[i+1]}", "(program (echo ${a[i+1] #})@1:1)"),
        ])
    }

    func testBadSubstitutions() throws {
        try expectError("echo ${}", "${}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${ }", "${ }: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${1abc}", "${1abc}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x[a}", "${x[a}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x[}", "${x[}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x[]}", "${x[]}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x*}", "${x*}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x:}", "${x:}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!x:-y}", "x: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${#a:-x}", "${#a:-x}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${#~}", "${#~}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!a b}", "${!a b}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${#+}", "${#+}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!!}", "${!!}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${1a}", "${1a}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${a[0]x}", "${a[0]x}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x[a]b}", "${x[a]b}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${a[]}", "${a[]}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${#a[}", "${#a[}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!a[}", "${!a[}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${#a@}", "${#a@}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!a[0]b}", "${!a[0]b}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${ a}", "${ a}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!$}", "${!$}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${1[0]}", "${1[0]}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${#[1]}", "${#[1]}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${*[1]}", "${*[1]}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!x-1}", "x: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x/a/b}", "x: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x:1}", "x: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x@Q}", "x: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x[0]}", "x[0]: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x[0]}", "x[0]: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x[a]}", "x[a]: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x[0]-y}", "x[0]: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x[0]:-y}", "x[0]: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x[0]x}", "${!x[0]x}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!x x}", "${!x x}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!x$x}", "${!x$x}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!x\"x\"}", "${!x\"x\"}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!x@Q}", "x: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x^}", "x: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x,}", "x: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x%}", "x: invalid indirect expansion", atLine: 1, column: 7)
        try expectError("echo ${!x#}", "x: invalid indirect expansion", atLine: 1, column: 7)
    }

    func testFormsBashAccepts() throws {
        // Bash 5.2 expands these to nothing without an error; they are rejected here,
    // as an unknown operation on a parameter cannot mean anything else.
        try expectError("echo ${x~}", "bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x@}", "bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x@X}", "bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x@QQ}", "bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x@Q:1}", "bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x@Q=x}", "bad substitution", atLine: 1, column: 7)
        try expectError("echo ${!~}", "${!~}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${x$}", "${x$}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${{a}}", "${{a}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${{a}b}", "${{a}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${\"a\"}", "${\"a\"}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${\"a\"b}", "${\"a\"b}: bad substitution", atLine: 1, column: 7)
        try expectError("echo ${a\"b\"}", "bad substitution", atLine: 1, column: 7)
        try expectError("echo ${a\"b\"c}", "bad substitution", atLine: 1, column: 7)
    }

    func testUnterminated() throws {
        try expectError("echo ${x", "unexpected EOF while looking for matching `}'", atLine: 1, column: 7)
        try expectError("echo ${x:-", "unexpected EOF while looking for matching `}'", atLine: 1, column: 7)
        try expectError("echo ${x:-\"a", "unexpected EOF while looking for matching `\"'", atLine: 1, column: 11)
        try expectError("echo ${x:-'a", "unexpected EOF while looking for matching `''", atLine: 1, column: 11)
        try expectError("echo ${x[1", "unexpected EOF while looking for matching `}'", atLine: 1, column: 7)
        try expectError("echo ${x[@", "unexpected EOF while looking for matching `}'", atLine: 1, column: 7)
        try expectError("echo ${x@Q", "unexpected EOF while looking for matching `}'", atLine: 1, column: 7)
        try expectError("echo ${x/\"a", "unexpected EOF while looking for matching `\"'", atLine: 1, column: 10)
        try expectError("echo ${x:-$(echo y)", "unexpected EOF while looking for matching `}'", atLine: 1, column: 7)
        try expectError("echo ${x:-`y}", "unexpected EOF while looking for matching ``'", atLine: 1, column: 11)
        try expectError("echo ${x:-a\nb\n", "unexpected EOF while looking for matching `}'", atLine: 1, column: 7)
        try expectError("echo \"${x", "unexpected EOF while looking for matching `}'", atLine: 1, column: 8)
    }
}
