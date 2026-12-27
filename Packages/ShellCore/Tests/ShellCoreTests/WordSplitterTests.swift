import XCTest
@testable import ShellCore

final class WordSplitterTests: XCTestCase {
    private let environment = ShellEnvironment(lastStatus: 0, pid: 4242, home: "/ws")

    private func argv(_ text: String, environment: ShellEnvironment? = nil, expandTilde: Bool = false) -> [String] {
        WordSplitter.argv(text, environment: environment ?? self.environment, expandTilde: expandTilde)
    }

    // MARK: quotes

    func testSingleQuotesDisableExpansion() {
        XCTAssertEqual(argv("echo '$HOME'"), ["echo", "$HOME"])
        XCTAssertEqual(argv("echo '${HOME}'"), ["echo", "${HOME}"])
        XCTAssertEqual(argv("echo 'a b' c"), ["echo", "a b", "c"])
    }

    func testDoubleQuotesExpand() {
        XCTAssertEqual(argv("echo \"$HOME\""), ["echo", "/ws"])
        XCTAssertEqual(argv("echo $HOME/sub"), ["echo", "/ws/sub"])
        XCTAssertEqual(argv("echo ${HOME}x"), ["echo", "/wsx"])
        XCTAssertEqual(argv("echo \"$HOME\"x"), ["echo", "/wsx"])
    }

    func testEscapedDollarStaysLiteral() {
        XCTAssertEqual(argv("echo \\$HOME"), ["echo", "$HOME"])
        XCTAssertEqual(argv("echo \"\\$HOME\""), ["echo", "$HOME"])
    }

    func testBackslashInsideDoubleQuotesEscapesOnlySpecials() {
        XCTAssertEqual(argv("echo \"C:\\Users\\name\""), ["echo", "C:\\Users\\name"])
        XCTAssertEqual(argv("echo 'C:\\Users\\name'"), ["echo", "C:\\Users\\name"])
        XCTAssertEqual(argv("echo \"a\\nb\""), ["echo", "a\\nb"])
        XCTAssertEqual(argv("echo \"\\$HOME \\`x\\` \\\"q\\\" \\\\\""), ["echo", "$HOME `x` \"q\" \\"])
    }

    func testBackslashOutsideQuotesEscapesAnything() {
        XCTAssertEqual(argv("echo a\\ b"), ["echo", "a b"])
        XCTAssertEqual(argv("echo \\n"), ["echo", "n"])
        XCTAssertEqual(argv("echo \\\\"), ["echo", "\\"])
    }

    // MARK: expansion

    func testSpecialParameters() {
        XCTAssertEqual(argv("echo $?"), ["echo", "0"])
        XCTAssertEqual(argv("echo $$"), ["echo", "4242"])
        XCTAssertEqual(argv("echo $1"), ["echo"])
        XCTAssertEqual(argv("echo $0"), ["echo"])
        XCTAssertEqual(argv("echo $9"), ["echo"])
        XCTAssertEqual(argv("echo $UNKNOWN"), ["echo"])
        XCTAssertEqual(argv("echo $"), ["echo", "$"])
        XCTAssertEqual(argv("echo ${"), ["echo", "${"])
        XCTAssertEqual(argv("echo $9x"), ["echo", "x"])
        XCTAssertEqual(argv("echo a$?b"), ["echo", "a0b"])
    }

    func testLastStatusAndPositionalsAreReadFromTheEnvironment() {
        var env = environment
        env.lastStatus = 7
        XCTAssertEqual(WordSplitter.argv("echo $?", environment: env), ["echo", "7"])
        env.positional = ["script", "first"]
        XCTAssertEqual(WordSplitter.argv("echo $0 $1 $2", environment: env), ["echo", "script", "first"])
    }

    func testExportThenEchoThroughOneEnvironment() {
        var env = environment
        XCTAssertEqual(WordSplitter.argv("echo $FOO", environment: env), ["echo"])
        env.export("FOO", "bar")
        XCTAssertEqual(WordSplitter.argv("echo $FOO", environment: env), ["echo", "bar"])
        XCTAssertEqual(WordSplitter.argv("echo \"${FOO}\"", environment: env), ["echo", "bar"])
    }

    func testUnsetVariableRemovesTheWord() {
        XCTAssertEqual(argv("echo $UNSET a"), ["echo", "a"])
        XCTAssertEqual(argv("echo \"$UNSET\" a"), ["echo", "", "a"])
        XCTAssertEqual(argv("echo a$UNSET"), ["echo", "a"])
    }

    // MARK: word boundaries

    func testAdjacentPiecesConcatenate() {
        XCTAssertEqual(argv("echo a\"\"b"), ["echo", "ab"])
        XCTAssertEqual(argv("echo \"\" a"), ["echo", "", "a"])
        XCTAssertEqual(argv("echo a'b'\"c\""), ["echo", "abc"])
        XCTAssertEqual(argv("echo \"a b\"c"), ["echo", "a bc"])
    }

    func testWhitespaceSplitsWords() {
        XCTAssertEqual(argv("echo\ta  b"), ["echo", "a", "b"])
    }

    func testBlankCommandGivesNoArguments() {
        XCTAssertEqual(argv(""), [])
        XCTAssertEqual(argv("   \t "), [])
        XCTAssertEqual(argv("\"\""), [""])
    }

    func testWasQuotedFlag() {
        let quoted = WordSplitter.split("ls \"*.txt\"", environment: environment)
        XCTAssertEqual(quoted.count, 2)
        XCTAssertEqual(quoted[1].value, "*.txt")
        XCTAssertTrue(quoted[1].wasQuoted)
        let bare = WordSplitter.split("ls *.txt", environment: environment)
        XCTAssertFalse(bare[0].wasQuoted)
        XCTAssertFalse(bare[1].wasQuoted)
        let escaped = WordSplitter.split("ls a\\ b", environment: environment)
        XCTAssertEqual(escaped[1].value, "a b")
        XCTAssertTrue(escaped[1].wasQuoted)
        let expanded = WordSplitter.split("ls $HOME", environment: environment)
        XCTAssertEqual(expanded[1].value, "/ws")
        XCTAssertFalse(expanded[1].wasQuoted)
    }

    func testLiteralModeKeepsDollar() {
        XCTAssertEqual(WordSplitter.literal("echo $HOME"), ["echo", "$HOME"])
        XCTAssertEqual(WordSplitter.literal("\"echo\""), ["echo"])
    }

    // MARK: substitutions

    /// The runner expands `$(…)`, `` `…` `` and `$((…))` before a text gets here; one that is
    /// still in the text is one opaque piece of its word.
    func testSubstitutionStaysAsWritten() {
        XCTAssertEqual(argv("echo $(echo a b)"), ["echo", "$(echo a b)"])
        XCTAssertEqual(argv("echo \"$(echo a b)\""), ["echo", "$(echo a b)"])
        XCTAssertEqual(argv("echo `echo a b`"), ["echo", "`echo a b`"])
        XCTAssertEqual(argv("echo $((1 + 2))"), ["echo", "$((1 + 2))"])
        XCTAssertEqual(argv("echo pre$(echo x)post $HOME"), ["echo", "pre$(echo x)post", "/ws"])
        XCTAssertEqual(argv("echo \"a`echo b`c\""), ["echo", "a`echo b`c"])
        // The piece is not expanded, not even a `$` in it.
        XCTAssertEqual(argv("echo $(echo $HOME)"), ["echo", "$(echo $HOME)"])
        XCTAssertEqual(argv("echo '$(ls)'"), ["echo", "$(ls)"])
        XCTAssertEqual(argv("echo \\$(ls)"), ["echo", "$(ls)"])
    }

    func testQuotedResultReadsBackAsOneWord() {
        // What `Substitution.expand` writes for a result: `it's o"k` in and out of quotes.
        let environment = ShellEnvironment(variables: ["HOME": "/ws"])
        XCTAssertEqual(WordSplitter.argv("echo 'it'\\''s' 'a b' '$HOME'", environment: environment),
                       ["echo", "it's", "a b", "$HOME"])
        XCTAssertEqual(WordSplitter.argv("echo \"a\\\"b\\\\c\\$d\\`e\"", environment: environment),
                       ["echo", "a\"b\\c$d`e"])
        XCTAssertEqual(WordSplitter.argv("echo \"a\nb\"", environment: environment), ["echo", "a\nb"])
    }

    // MARK: tilde

    func testTildeExpansionOnlyWhenAsked() {
        XCTAssertEqual(argv("cd ~/x", expandTilde: true), ["cd", "/ws/x"])
        XCTAssertEqual(argv("cd ~/x"), ["cd", "~/x"])
        XCTAssertEqual(argv("cd ~", expandTilde: true), ["cd", "/ws"])
        XCTAssertEqual(argv("cd ~", expandTilde: false), ["cd", "~"])
    }

    func testTildeRules() {
        XCTAssertEqual(argv("echo \"~\" a", expandTilde: true), ["echo", "~", "a"])
        XCTAssertEqual(argv("echo a~b", expandTilde: true), ["echo", "a~b"])
        XCTAssertEqual(argv("cd ~user", expandTilde: true), ["cd", "~user"])
        XCTAssertEqual(argv("cd ~/a/b", expandTilde: true), ["cd", "/ws/a/b"])
    }

    func testTildeUsesEnvironmentHome() {
        var env = environment
        env.home = "/home/me/"
        XCTAssertEqual(WordSplitter.argv("cd ~/x", environment: env, expandTilde: true), ["cd", "/home/me/x"])
    }

    // MARK: unicode

    func testUnicodeSurvives() {
        XCTAssertEqual(argv("echo Привет 🌍"), ["echo", "Привет", "🌍"])
        XCTAssertEqual(argv("echo \"👨‍👩‍👧\""), ["echo", "👨‍👩‍👧"])
    }
}
