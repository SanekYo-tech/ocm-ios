import XCTest
@testable import ShellCore

final class SubstitutionTests: XCTestCase {
    private func scalars(_ text: String) -> [Unicode.Scalar] {
        Array(text.unicodeScalars)
    }

    /// Calls `Substitution.expand` with a fixed answer for every `$(…)` and `` `…` `` and for
    /// every `$((…))`, and collects the scripts the first were asked to run.
    private func expand(_ text: String, result: String = "x", arithmetic: Int64 = 42) throws -> (text: String, scripts: [String]) {
        var scripts: [String] = []
        let expanded = try Substitution.expand(text, command: { script in
            scripts.append(script)
            return result
        }, arithmetic: { _ in arithmetic })
        return (expanded, scripts)
    }

    private func expanded(_ text: String, result: String = "x") throws -> String {
        try expand(text, result: result).text
    }

    // MARK: finding the end

    func testParenthesizedEndClosesOnTheMatchingParenthesis() {
        func end(_ text: String) -> Int? {
            Substitution.parenthesizedEnd(scalars(text), at: 0)
        }
        func whole(_ text: String) -> Int? { text.unicodeScalars.count }
        XCTAssertEqual(end("$(ls)"), whole("$(ls)"))
        XCTAssertEqual(end("$(echo \"a)b\")"), whole("$(echo \"a)b\")"))
        XCTAssertEqual(end("$(echo ')')"), whole("$(echo ')')"))
        XCTAssertEqual(end("$(echo \\))"), whole("$(echo \\))"))
        XCTAssertEqual(end("$((1+2)*3)"), whole("$((1+2)*3)"))
        XCTAssertEqual(end("$(( (1+2) * 3 ))"), whole("$(( (1+2) * 3 ))"))
        XCTAssertEqual(end("$( (echo a) )"), whole("$( (echo a) )"))
        XCTAssertEqual(end("$(echo $(echo x))"), whole("$(echo $(echo x))"))
        XCTAssertEqual(end("$(echo `echo )`)"), whole("$(echo `echo )`)"))
        // Only the construct: the index is just past its `)`.
        XCTAssertEqual(end("$(ls) && pwd"), 5)
        XCTAssertEqual(Substitution.parenthesizedEnd(scalars("echo $(ls)"), at: 5), 10)
    }

    func testParenthesizedEndIsNilWhenTheConstructNeverCloses() {
        func end(_ text: String) -> Int? {
            Substitution.parenthesizedEnd(scalars(text), at: 0)
        }
        XCTAssertNil(end("$(ls"))
        XCTAssertNil(end("$(echo \"a)"))
        XCTAssertNil(end("$(echo 'a)"))
        XCTAssertNil(end("$(echo `x)"))
        XCTAssertNil(end("$((1 + 2"))
        XCTAssertNil(end("$( (echo a)"))
        // Not a `$(` at all.
        XCTAssertNil(Substitution.parenthesizedEnd(scalars("echo $HOME"), at: 5))
        XCTAssertNil(Substitution.parenthesizedEnd(scalars("$"), at: 0))
    }

    func testBackquoteEndClosesOnTheNextUnescapedBackquote() {
        func end(_ text: String) -> Int? {
            Substitution.backquoteEnd(scalars(text), at: 0)
        }
        func whole(_ text: String) -> Int? { text.unicodeScalars.count }
        XCTAssertEqual(end("`ls`"), whole("`ls`"))
        XCTAssertEqual(end("`echo \\`x\\``"), whole("`echo \\`x\\``"))
        // Quotes do not protect a backtick: the next unescaped one closes, as in bash.
        XCTAssertEqual(end("`echo \"`\"`"), 8)
        XCTAssertEqual(end("`echo \\``"), whole("`echo \\``"))
        XCTAssertEqual(end("`a ; b | c`"), whole("`a ; b | c`"))
        XCTAssertEqual(end("`ls` extra"), 4)
        XCTAssertNil(end("`ls"))
        XCTAssertNil(end("`echo \\`"))
    }

    func testSpanEndRecognisesBothForms() {
        XCTAssertEqual(Substitution.spanEnd(scalars("$(ls) x"), at: 0), 5)
        XCTAssertEqual(Substitution.spanEnd(scalars("x `ls`"), at: 2), 6)
        XCTAssertNil(Substitution.spanEnd(scalars("$HOME"), at: 0))
        XCTAssertNil(Substitution.spanEnd(scalars("echo"), at: 0))
        XCTAssertNil(Substitution.spanEnd(scalars(""), at: 0))
        XCTAssertNil(Substitution.spanEnd(scalars("$(ls"), at: 0))
    }

    // MARK: outside quotes

    func testResultIsSplitIntoQuotedWords() throws {
        XCTAssertEqual(try expanded("echo $(echo hi)", result: "hi\n"), "echo 'hi'")
        XCTAssertEqual(try expanded("echo $(echo a   b)", result: "a   b\n"), "echo 'a' 'b'")
        XCTAssertEqual(try expanded("echo $(printf 'a\\tb\\nc')", result: "a\tb\nc\n"), "echo 'a' 'b' 'c'")
        // Adjacent text shares a word with the first and the last piece.
        XCTAssertEqual(try expanded("a$(echo \"b c\")d", result: "b c"), "a'b' 'c'd")
        XCTAssertEqual(try expanded("pre$(echo x)post", result: "x"), "pre'x'post")
        XCTAssertEqual(try expanded("$(echo x)$(echo x)", result: "x"), "'x''x'")
        // Whitespace around the result disappears; nothing else does.
        XCTAssertEqual(try expanded("echo $(echo)", result: "  x  "), "echo 'x'")
        XCTAssertEqual(try expanded("echo $(echo \" a \")", result: " a "), "echo 'a'")
        XCTAssertEqual(try expanded("echo $(echo)", result: "a  b"), "echo 'a' 'b'")
    }

    func testTrailingNewlinesAreRemoved() throws {
        XCTAssertEqual(try expanded("echo $(echo x)", result: "x\n\n\n"), "echo 'x'")
        // The text around the result is copied as written, the space included.
        XCTAssertEqual(try expanded("echo $(echo x)", result: "\n\n"), "echo ")
        XCTAssertEqual(try expanded("pre$(echo x)post", result: "\n"), "prepost")
        // Only trailing ones, and only newlines.
        XCTAssertEqual(try expanded("echo $(echo x)", result: " \n a\n"), "echo 'a'")
        XCTAssertEqual(try expanded("echo $(echo x)", result: "x\r\n"), "echo 'x'")
    }

    func testResultIsReadBackAsData() throws {
        let environment = ShellEnvironment(variables: ["HOME": "/ws"])
        let tricky = "it's \"q\" $HOME `x` \\ a;b | c > d"
        let pieces = tricky.split(separator: " ").map(String.init)
        let text = try expanded("echo $(cat f)", result: tricky)
        // `$HOME` stays `$HOME`: nothing in a result is expanded a second time.
        XCTAssertEqual(WordSplitter.argv(text, environment: environment), ["echo"] + pieces)
        XCTAssertEqual(ScriptTokenizer.rawWords(text).count, pieces.count + 1)
        // The tokenizer sees no operator in it.
        let tokens = try ScriptTokenizer.tokenize(text + " && ls")
        XCTAssertEqual(tokens.count, 3)
        XCTAssertEqual(try ScriptTokenizer.tokenize(try expanded("echo $(echo x)", result: "#tag")),
                       [.command(ShellCommand(text: "echo '#tag'"))])
        XCTAssertEqual(try ScriptTokenizer.tokenize(try expanded("echo $(echo x)", result: "~")),
                       [.command(ShellCommand(text: "echo '~'"))])
        // An empty result leaves nothing, as in bash (`echo $(echo)` is `echo`).
        XCTAssertEqual(try ScriptTokenizer.tokenize(try expanded("echo $(echo x)", result: "")),
                       [.command(ShellCommand(text: "echo"))])
    }

    func testInnerQuoteIsWrittenAsTheUsualIdiom() {
        XCTAssertEqual(Substitution.quoted("it's"), "'it'\\''s'")
        XCTAssertEqual(Substitution.quoted("a'b'c"), "'a'\\''b'\\''c'")
        XCTAssertEqual(Substitution.quoted(""), "''")
        XCTAssertEqual(Substitution.quoted("plain"), "'plain'")
        XCTAssertEqual(WordSplitter.literal(Substitution.quoted("a'b'c")), ["a'b'c"])
    }

    func testArithmeticIsEvaluatedNotRun() throws {
        let sum = try expand("echo $((2+3*4))", arithmetic: 14)
        XCTAssertEqual(sum.text, "echo '14'")
        XCTAssertEqual(sum.scripts, [])
        let negative = try expand("echo $((-2 + 1))", arithmetic: -1)
        XCTAssertEqual(negative.text, "echo '-1'")
        XCTAssertEqual(try expanded("echo pre$((1 + 2))post", result: "x"), "echo pre'42'post")
        // A negative number is one word too.
        let around = try expand("a$((0))b", arithmetic: -5)
        XCTAssertEqual(around.text, "a'-5'b")
    }

    func testOnlyAParenthesisAfterTheDollarIsASubstitution() throws {
        var calls = 0
        let text = try Substitution.expand("echo $HOME $ ( $x ${y} $", command: { _ in calls += 1; return "x" },
                                           arithmetic: { _ in calls += 1; return 0 })
        XCTAssertEqual(text, "echo $HOME $ ( $x ${y} $")
        XCTAssertEqual(calls, 0)
    }

    func testTheScriptBetweenTheParenthesesIsHandedOverAsWritten() throws {
        let nested = try expand("echo $(echo $(echo deep))")
        XCTAssertEqual(nested.scripts, ["echo $(echo deep)"])
        XCTAssertEqual(nested.text, "echo 'x'")
        let quoted = try expand("echo $(grep \"a;b\" f)")
        XCTAssertEqual(quoted.scripts, ["grep \"a;b\" f"])
        let spaced = try expand("echo $( echo a )")
        XCTAssertEqual(spaced.scripts, [" echo a "])
        let arithmeticInside = try expand("echo $(( $(echo 1) + 2 ))")
        XCTAssertEqual(arithmeticInside.scripts, [])
    }

    func testBackquotes() throws {
        let back = try expand("echo `echo x`")
        XCTAssertEqual(back.scripts, ["echo x"])
        XCTAssertEqual(back.text, "echo 'x'")
        XCTAssertEqual(try expanded("echo `echo a   b`", result: "a   b\n"), "echo 'a' 'b'")
        XCTAssertEqual(try expanded("a`echo x`b", result: "x"), "a'x'b")
        // An escaped backtick is no substitution, and neither is one in single quotes.
        let escaped = try expand("echo \\`echo x\\`")
        XCTAssertEqual(escaped.scripts, [])
        XCTAssertEqual(escaped.text, "echo \\`echo x\\`")
        XCTAssertEqual(try expand("echo `echo \\`echo x\\``").scripts, ["echo \\`echo x\\`"])
        XCTAssertEqual(try expanded("echo '`echo x`'"), "echo '`echo x`'")
    }

    // MARK: inside quotes

    func testResultInsideDoubleQuotesIsLiteral() throws {
        let text = try expanded("echo \"$(printf 'a\\nb')\"", result: "a\nb\n")
        XCTAssertEqual(text, "echo \"a\nb\"")
        XCTAssertEqual(WordSplitter.argv(text, environment: ShellEnvironment()), ["echo", "a\nb"])
        XCTAssertEqual(try expanded("echo \"$(echo)\"", result: ""), "echo \"\"")
        XCTAssertEqual(try expanded("echo \"$(echo)\"", result: "\n"), "echo \"\"")
        XCTAssertEqual(try expanded("echo \"a$(echo x)b\"", result: " x "), "echo \"a x b\"")
        XCTAssertEqual(try expanded("echo \"$(echo a   b)\"", result: "a   b"), "echo \"a   b\"")
        XCTAssertEqual(try expanded("echo \"`echo x`\"", result: "x\n"), "echo \"x\"")
    }

    func testResultInsideDoubleQuotesEscapesWhatQuotesWouldRead() throws {
        let text = try expanded("echo \"$(cat f)\"", result: "a\"b\\c$d`e")
        XCTAssertEqual(text, "echo \"a\\\"b\\\\c\\$d\\`e\"")
        XCTAssertEqual(WordSplitter.argv(text, environment: ShellEnvironment(variables: ["d": "no"])),
                       ["echo", "a\"b\\c$d`e"])
        XCTAssertEqual(Substitution.quotedForDoubleQuotes("plain text\nwith 'quotes'"), "plain text\nwith 'quotes'")
    }

    func testDoubleQuotesInsideKeepTheirEscapes() throws {
        let text = try expand("echo \"\\$(ls) \\`x\\` \\\"q\\\"\"")
        XCTAssertEqual(text.scripts, [])
        XCTAssertEqual(text.text, "echo \"\\$(ls) \\`x\\` \\\"q\\\"\"")
        let mixed = try expand("echo \"a\\\"$(echo x)\"")
        XCTAssertEqual(mixed.text, "echo \"a\\\"x\"")
    }

    func testSingleQuotesAreOpaque() throws {
        let single = try expand("echo '$(ls)' \"a\" '$(echo x)' '`x`' $((1))")
        XCTAssertEqual(single.scripts, [])
        XCTAssertEqual(single.text, "echo '$(ls)' \"a\" '$(echo x)' '`x`' '42'")
    }

    // MARK: assignment words

    func testResultInAnAssignmentValueIsOneWord() throws {
        XCTAssertEqual(try expanded("X=$(echo a b)", result: "a b\n"), "X='a b'")
        XCTAssertEqual(try expanded("X=$(echo a b) cmd", result: "a b"), "X='a b' cmd")
        XCTAssertEqual(try expanded("export X=$(echo a b) Y=$(echo c)", result: "a  b"), "export X='a  b' Y='a  b'")
        XCTAssertEqual(try expanded("X=\"$(echo a b)\"", result: "a b"), "X=\"a b\"")
        XCTAssertEqual(try expanded("X=a$(echo x)b", result: "x"), "X=a'x'b")
        // Whitespace is kept as it was, nothing is split off; nothing becomes `X=`.
        XCTAssertEqual(try expanded("X=$(echo x)", result: " a "), "X=' a '")
        XCTAssertEqual(try expanded("X=$(echo)", result: "\n"), "X=")
        let tokens = try ScriptTokenizer.tokenize(try expanded("X=$(echo a b)", result: "a b"))
        guard case .command(let command) = tokens[0] else { return XCTFail("expected a command, got \(tokens)") }
        XCTAssertEqual(command.assignments, [ShellAssignment(name: "X", value: "'a b'")])
        XCTAssertEqual(WordSplitter.argv(command.assignments[0].value, environment: ShellEnvironment()), ["a b"])
    }

    func testAfterTheCommandWordAnAssignmentLookingWordIsSplit() throws {
        // `echo X=$(…)` passes two words to echo, as in bash.
        XCTAssertEqual(try expanded("echo X=$(echo a b)", result: "a b"), "echo X='a' 'b'")
        // An option of `export` does not end its assignments.
        XCTAssertEqual(try expanded("export -p X=$(echo a b)", result: "a b"), "export -p X='a b'")
        XCTAssertEqual(try expanded("cd X=$(echo a b)", result: "a b"), "cd X='a' 'b'")
        XCTAssertEqual(try expanded("X=1 Y=$(echo a b)", result: "a b"), "X=1 Y='a b'")
    }

    // MARK: errors

    func testUnterminatedConstructIsAnError() {
        XCTAssertThrowsError(try expanded("echo $(ls")) { error in
            XCTAssertEqual(error as? ShellSyntaxError, .unterminatedSubstitution)
        }
        XCTAssertThrowsError(try expanded("echo `ls")) { error in
            XCTAssertEqual(error as? ShellSyntaxError, .unterminatedSubstitution)
        }
        XCTAssertThrowsError(try expanded("echo \"$(ls\"")) { error in
            XCTAssertEqual(error as? ShellSyntaxError, .unterminatedSubstitution)
        }
    }

    func testErrorsOfTheClosuresPropagate() {
        struct Problem: Error {}
        XCTAssertThrowsError(try Substitution.expand("echo $(ls)", command: { _ in throw Problem() },
                                                     arithmetic: { _ in 0 }))
        XCTAssertThrowsError(try Substitution.expand("echo $((1/0))", command: { _ in "" },
                                                     arithmetic: { expression in
                                                         try ShellArithmetic.evaluate(expression) { _ in nil }
                                                     })) { error in
            XCTAssertEqual((error as? ShellArithmetic.Failure)?.reason, .divisionByZero)
        }
    }

    func testTextWithoutASubstitutionIsUnchanged() throws {
        let plain = "echo \"$HOME\" 'a b' \\$x \\`y\\` a#b ~"
        XCTAssertEqual(try expanded(plain), plain)
    }
}
