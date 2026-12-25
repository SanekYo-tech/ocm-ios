import XCTest
@testable import ShellCore

final class ScriptTokenizerTests: XCTestCase {
    private func tokenize(_ script: String) throws -> [ShellToken] {
        try ScriptTokenizer.tokenize(script)
    }

    private func commands(_ script: String) throws -> [ShellCommand] {
        try tokenize(script).compactMap { token in
            if case .command(let command) = token {
                return command
            }
            return nil
        }
    }

    private func texts(_ script: String) throws -> [String] {
        try commands(script).map { $0.text }
    }

    private func assertSyntaxError(_ script: String, _ expected: ShellSyntaxError,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try ScriptTokenizer.tokenize(script), file: file, line: line) { error in
            XCTAssertEqual(error as? ShellSyntaxError, expected, file: file, line: line)
        }
    }

    // MARK: operators

    func testOperatorsSplitCommands() throws {
        let tokens = try tokenize("ls -l && cat a.txt || echo fail; pwd")
        let expected: [ShellToken] = [
            .command(ShellCommand(text: "ls -l")),
            .and,
            .command(ShellCommand(text: "cat a.txt")),
            .or,
            .command(ShellCommand(text: "echo fail")),
            .seq,
            .command(ShellCommand(text: "pwd")),
        ]
        XCTAssertEqual(tokens, expected)
    }

    func testNewlineSeparatesLikeSemicolon() throws {
        let tokens = try tokenize("ls\npwd")
        XCTAssertEqual(tokens, [.command(ShellCommand(text: "ls")), .seq, .command(ShellCommand(text: "pwd"))])
    }

    func testOperatorsWithoutSpaces() throws {
        let tokens = try tokenize("echo a&&echo b||echo c")
        XCTAssertEqual(tokens.count, 5)
        XCTAssertEqual(try texts("echo a&&echo b||echo c"), ["echo a", "echo b", "echo c"])
        XCTAssertEqual(tokens[1], .and)
        XCTAssertEqual(tokens[3], .or)
        // No stray `&` or `|` words.
        XCTAssertEqual(try commands("echo a&&echo b").map(\.name), ["echo", "echo"])
        XCTAssertTrue(try commands("echo a&&echo b").allSatisfy { !$0.text.contains("&") })
    }

    func testOperatorsInsideQuotesAreLiteral() throws {
        XCTAssertEqual(try texts("echo \"a && b\" && ls"), ["echo \"a && b\"", "ls"])
        XCTAssertEqual(try texts("echo 'a;b'; ls"), ["echo 'a;b'", "ls"])
        XCTAssertEqual(try tokenize("echo 'a;b'; ls").count, 3)
        XCTAssertEqual(try tokenize("echo 'a;b'; ls")[1], .seq)
        XCTAssertEqual(try texts("echo 'x || y' || ls"), ["echo 'x || y'", "ls"])
        XCTAssertEqual(try texts("echo \"line1\nline2\""), ["echo \"line1\nline2\""])
    }

    func testOperatorsInsideQuotesDoNotSplit() throws {
        XCTAssertEqual(try commands("echo \"a && b\"").count, 1)
        XCTAssertEqual(try commands("echo 'a\nb'").count, 1)
    }

    // MARK: whitespace, blank lines, empty scripts

    func testCRLFBehavesLikeLF() throws {
        let lf = try tokenize("ls\n\npwd\n")
        let crlf = try tokenize("ls\r\n\r\npwd\r\n")
        XCTAssertEqual(crlf, lf)
        XCTAssertEqual(lf, [.command(ShellCommand(text: "ls")), .seq, .command(ShellCommand(text: "pwd"))])
    }

    func testEmptyStatementsAreSkipped() throws {
        XCTAssertEqual(try tokenize(""), [])
        XCTAssertEqual(try tokenize("  \n\t\n   "), [])
        XCTAssertEqual(try tokenize("&&"), [])
        XCTAssertEqual(try tokenize("|| ;"), [])
        XCTAssertEqual(try tokenize(";"), [])
        XCTAssertEqual(try tokenize("\n\n"), [])
        XCTAssertEqual(try texts("  ls -l  "), ["ls -l"])
        XCTAssertEqual(try texts("a;;b"), ["a", "b"])
        XCTAssertEqual(try texts("a && ; b"), ["a", "b"])
    }

    func testDanglingOperatorIsDropped() throws {
        XCTAssertEqual(try tokenize("ls &&"), [.command(ShellCommand(text: "ls"))])
        // A trailing newline adds a separator that separates nothing, and the
        // surviving command keeps its pipe flag.
        let tokens = try tokenize("ls | wc\n")
        XCTAssertEqual(tokens.count, 1)
        guard case .command(let command) = tokens[0] else {
            return XCTFail("expected a command, got \(tokens)")
        }
        XCTAssertEqual(command.text, "ls | wc")
        XCTAssertTrue(command.hasPipe)
    }

    // MARK: comments

    func testCommentLineIsRemoved() throws {
        XCTAssertEqual(try texts("# Count lines\nwc -l file.txt"), ["wc -l file.txt"])
        XCTAssertEqual(try commands("# Count lines\nwc -l file.txt").count, 1)
        XCTAssertEqual(try texts("# only a comment\n"), [])
        XCTAssertEqual(try texts("   # indented comment\nls"), ["ls"])
    }

    func testCommentInsideCommandTextIsKept() throws {
        XCTAssertEqual(try texts("ls # comment"), ["ls"])
        XCTAssertEqual(try texts("ls; # trailing"), ["ls"])
        XCTAssertEqual(try texts("echo a#b"), ["echo a#b"])
        XCTAssertEqual(try texts("echo \"# x\""), ["echo \"# x\""])
        XCTAssertEqual(try texts("git commit -m \"fix #12\""), ["git commit -m \"fix #12\""])
        XCTAssertEqual(try texts("echo '# not a comment'"), ["echo '# not a comment'"])
    }

    // MARK: line continuation

    func testLineContinuationJoinsLines() throws {
        XCTAssertEqual(try texts("ls \\\n-l"), ["ls -l"])
        XCTAssertEqual(try texts("echo \"a\\\nb\""), ["echo \"ab\""])
        XCTAssertEqual(try texts("echo a\\\nb && ls"), ["echo ab", "ls"])
    }

    func testTrailingBackslashIsLiteral() throws {
        XCTAssertEqual(try texts("ls \\"), ["ls \\"])
    }

    // MARK: backslash and quotes

    func testBackslashInsideSingleQuotesIsLiteral() throws {
        let tokens = try tokenize("echo 'C:\\'; ls")
        let expected: [ShellToken] = [
            .command(ShellCommand(text: "echo 'C:\\'")),
            .seq,
            .command(ShellCommand(text: "ls")),
        ]
        XCTAssertEqual(tokens, expected)
    }

    func testBackslashInsideDoubleQuotesIsKept() throws {
        XCTAssertEqual(try texts("echo \"a\\nb\" && ls"), ["echo \"a\\nb\"", "ls"])
        XCTAssertEqual(try texts("echo \"C:\\Users\\name\""), ["echo \"C:\\Users\\name\""])
    }

    func testEscapedOperatorIsLiteral() throws {
        XCTAssertEqual(try texts("echo a\\;b"), ["echo a\\;b"])
        XCTAssertEqual(try texts("echo \\&\\&"), ["echo \\&\\&"])
    }

    func testUnterminatedQuote() {
        assertSyntaxError("echo \"unterminated", .unterminatedQuote)
        assertSyntaxError("echo it's ok; ls", .unterminatedQuote)
        assertSyntaxError("echo 'x", .unterminatedQuote)
        XCTAssertEqual(ShellSyntaxError.unterminatedQuote.message, "незакрытая кавычка")
    }

    // MARK: command substitution

    func testCommandSubstitutionIsRejected() {
        assertSyntaxError("echo \"$(grep \"a;b\" f)\" && ls", .unsupportedCommandSubstitution)
        assertSyntaxError("echo $(ls)", .unsupportedCommandSubstitution)
        assertSyntaxError("echo `ls`", .unsupportedCommandSubstitution)
        assertSyntaxError("echo \"`ls`\"", .unsupportedCommandSubstitution)
        assertSyntaxError("echo \"$(date)\"", .unsupportedCommandSubstitution)
        XCTAssertEqual(ShellSyntaxError.unsupportedCommandSubstitution.message,
                       "подстановка команд не поддерживается")
    }

    func testQuotedOrEscapedSubstitutionIsLiteral() throws {
        XCTAssertEqual(try texts("echo '$(ls)'"), ["echo '$(ls)'"])
        XCTAssertEqual(try texts("echo \\$(ls)"), ["echo \\$(ls)"])
        XCTAssertEqual(try texts("echo \"\\$(ls)\" && ls"), ["echo \"\\$(ls)\"", "ls"])
        XCTAssertEqual(try texts("echo '`ls`'"), ["echo '`ls`'"])
        // A backslash also escapes a backtick inside double quotes.
        XCTAssertEqual(try texts("echo \"\\`ls\\`\""), ["echo \"\\`ls\\`\""])
    }

    func testEscapedQuoteInsideDoubleQuotesIsLiteral() throws {
        XCTAssertEqual(try texts("echo \"a\\\"b\" && ls"), ["echo \"a\\\"b\"", "ls"])
        XCTAssertEqual(try texts("echo \"a\\\\\""), ["echo \"a\\\\\""])
        // The escaped quote does not close the string.
        assertSyntaxError("echo \"unterminated\\\"", .unterminatedQuote)
    }

    // MARK: heredocs

    func testHeredocBodyIsAttachedAsStdin() throws {
        let tokens = try tokenize("cat > n.txt <<EOF\nrm -rf build\nEOF\nls")
        XCTAssertEqual(tokens.count, 3)
        guard case .command(let command) = tokens[0] else {
            return XCTFail("expected a command, got \(tokens)")
        }
        XCTAssertEqual(command.text, "cat > n.txt <<EOF")
        XCTAssertEqual(command.stdin, "rm -rf build\n")
        XCTAssertTrue(command.hasRedirect)
        XCTAssertFalse(command.hasPipe)
        XCTAssertEqual(tokens[1], .seq)
        XCTAssertEqual(tokens[2], .command(ShellCommand(text: "ls")))
    }

    func testHeredocVariants() throws {
        let quoted = try commands("cat <<'EOF'\nbody \"quoted\"\nEOF")
        XCTAssertEqual(quoted[0].text, "cat <<'EOF'")
        XCTAssertEqual(quoted[0].stdin, "body \"quoted\"\n")
        XCTAssertTrue(quoted[0].hasRedirect)

        let doubleQuoted = try commands("cat <<\"EOF\"\nline\nEOF")
        XCTAssertEqual(doubleQuoted[0].text, "cat <<\"EOF\"")
        XCTAssertEqual(doubleQuoted[0].stdin, "line\n")

        let spaced = try commands("cat << EOF\nline\nEOF")
        XCTAssertEqual(spaced[0].text, "cat << EOF")
        XCTAssertEqual(spaced[0].stdin, "line\n")
    }

    func testHeredocWithDashStripsLeadingTabs() throws {
        let parsed = try commands("cat <<-EOF\n\tindented\n\tEOF\npwd")
        XCTAssertEqual(parsed.map(\.text), ["cat <<-EOF", "pwd"])
        XCTAssertEqual(parsed[0].stdin, "indented\n")
    }

    func testHeredocBodyIsNeverParsed() throws {
        let parsed = try commands("cat <<EOF\n# not a comment && ls; rm -rf /\nEOF\npwd")
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].stdin, "# not a comment && ls; rm -rf /\n")
        XCTAssertEqual(parsed[1].text, "pwd")
    }

    func testHeredocAfterSemicolonStillReadsNextLines() throws {
        let tokens = try tokenize("cat <<EOF; echo hi\nbody\nEOF")
        XCTAssertEqual(tokens.count, 3)
        guard case .command(let cat) = tokens[0] else { return XCTFail("expected cat") }
        guard case .command(let echo) = tokens[2] else { return XCTFail("expected echo") }
        XCTAssertEqual(cat.text, "cat <<EOF")
        XCTAssertEqual(cat.stdin, "body\n")
        XCTAssertEqual(echo.text, "echo hi")
    }

    func testEmptyHeredoc() throws {
        let parsed = try commands("cat <<EOF\nEOF")
        XCTAssertEqual(parsed[0].stdin, "")
    }

    func testMissingHeredocTerminator() {
        assertSyntaxError("cat <<EOF\nbody", .unterminatedHeredoc)
        assertSyntaxError("cat <<EOF", .unterminatedHeredoc)
        XCTAssertEqual(ShellSyntaxError.unterminatedHeredoc.message, "heredoc не закрыт")
    }

    // MARK: pipes, redirects, background

    func testPipeSetsFlag() throws {
        let command = try commands("ls x | wc -l")[0]
        XCTAssertTrue(command.hasPipe)
        XCTAssertFalse(command.hasRedirect)
        XCTAssertEqual(command.text, "ls x | wc -l")
        // A single `|` is not `||`.
        XCTAssertEqual(try tokenize("ls x | wc -l").count, 1)
    }

    func testRedirectsSetFlagWithoutBecomingOperators() throws {
        let scripts = ["cmd > f", "cmd >> f", "cmd 2>&1", "cmd &> f", "cmd < f", "cmd 2> /dev/null",
                       "cmd &>f", "cmd >&2"]
        for script in scripts {
            let tokens = try tokenize(script)
            XCTAssertEqual(tokens.count, 1, script)
            let command = try commands(script)[0]
            XCTAssertTrue(command.hasRedirect, script)
            XCTAssertFalse(command.hasBackground, script)
            XCTAssertFalse(command.hasPipe, script)
            XCTAssertEqual(command.text, script)
        }
    }

    func testBackgroundSetsFlag() throws {
        let command = try commands("sleep 1 &")[0]
        XCTAssertTrue(command.hasBackground)
        XCTAssertFalse(command.hasRedirect)
        XCTAssertEqual(try tokenize("sleep 1 &").count, 1)
    }

    func testGroupingIsRejected() {
        assertSyntaxError("(cd x && ls)", .unsupportedGrouping)
        assertSyntaxError("{ ls; }", .unsupportedGrouping)
        assertSyntaxError("(ls)", .unsupportedGrouping)
        assertSyntaxError("echo a(b)", .unsupportedGrouping)
        XCTAssertEqual(ShellSyntaxError.unsupportedGrouping.message, "группировка команд не поддерживается")
    }

    func testBracesInsideArgumentsAreNotGroups() throws {
        XCTAssertEqual(try texts("echo {a,b}"), ["echo {a,b}"])
    }

    func testEscapedParenthesisIsLiteral() throws {
        XCTAssertEqual(try texts("echo a\\(b\\)"), ["echo a\\(b\\)"])
        XCTAssertEqual(try texts("echo \"(x)\""), ["echo \"(x)\""])
    }

    // MARK: assignments and names

    func testAssignmentPrefixIsParsedSeparately() throws {
        let command = try commands("FOO=bar BAZ=qux echo hi")[0]
        XCTAssertEqual(command.name, "echo")
        XCTAssertEqual(command.assignments.map(\.name), ["FOO", "BAZ"])
        XCTAssertEqual(command.assignments.map(\.value), ["bar", "qux"])
        XCTAssertEqual(command.text, "FOO=bar BAZ=qux echo hi")
    }

    func testAssignmentValues() throws {
        let quoted = try commands("X=\"a b\" cmd")[0]
        XCTAssertEqual(quoted.assignments.first?.value, "\"a b\"")
        XCTAssertEqual(quoted.name, "cmd")
        let empty = try commands("X= cmd")[0]
        XCTAssertEqual(empty.assignments.first?.value, "")
        XCTAssertEqual(try commands("FOO=bar")[0].name, "")
        XCTAssertEqual(try commands("FOO=bar")[0].assignments.map(\.name), ["FOO"])
        // Not a leading assignment: nothing is split off.
        XCTAssertEqual(try commands("echo FOO=bar")[0].assignments, [])
        XCTAssertEqual(try commands("FOO-x=bar")[0].assignments, [])
    }

    func testNameIsFirstWordWithQuotesRemoved() throws {
        XCTAssertEqual(try commands("\"echo\" hi")[0].name, "echo")
        XCTAssertEqual(try commands("ls -l")[0].name, "ls")
        XCTAssertEqual(try commands("cd ~")[0].name, "cd")
    }

    // MARK: unicode

    func testUnicodeSurvivesByteForByte() throws {
        let text = "echo \"Привет 🌍 👨‍👩‍👧\""
        let command = try commands("\(text) && ls")[0]
        XCTAssertEqual(command.text, text)
        XCTAssertEqual(Array(command.text.unicodeScalars), Array(text.unicodeScalars))
        XCTAssertEqual(command.text.utf8.count, text.utf8.count)
    }
}
