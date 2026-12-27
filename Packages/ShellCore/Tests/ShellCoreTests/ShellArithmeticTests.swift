import XCTest
@testable import ShellCore

/// `$((…))` against bash 5.2 (every value here was read off the real bash).
final class ShellArithmeticTests: XCTestCase {
    private func evaluate(_ expression: String, _ variables: [String: String] = [:]) throws -> Int64 {
        try ShellArithmetic.evaluate(expression) { variables[$0] }
    }

    private func assertEvaluates(_ expression: String, _ expected: Int64, _ variables: [String: String] = [:],
                                 line: UInt = #line) {
        let value: Int64
        do {
            value = try evaluate(expression, variables)
        } catch {
            XCTFail("\(expression) failed: \(error)", line: line)
            return
        }
        XCTAssertEqual(value, expected, expression, line: line)
    }

    private func assertFails(_ expression: String, _ reason: ShellArithmetic.Failure.Reason, token: String? = nil,
                             _ variables: [String: String] = [:], line: UInt = #line) {
        XCTAssertThrowsError(try evaluate(expression, variables), expression, file: #filePath, line: line) { error in
            guard let failure = error as? ShellArithmetic.Failure else {
                return XCTFail("\(expression): not an arithmetic failure: \(error)", line: line)
            }
            XCTAssertEqual(failure.reason, reason, expression, line: line)
            XCTAssertEqual(failure.token, token, expression, line: line)
        }
    }

    // MARK: operators

    func testPrecedenceAndAssociativity() {
        assertEvaluates("2+3*4", 14)
        assertEvaluates(" (1+2)*3 ", 9)
        assertEvaluates("((1+1))*2", 4)
        assertEvaluates("1 << 2 + 1", 8)
        assertEvaluates("1 + 2 << 1", 6)
        assertEvaluates("1 & 2 == 2", 1)
        assertEvaluates("1 ^ 2 & 2", 3)
        assertEvaluates("1 | 2 ^ 2", 1)
        assertEvaluates("1 && 2 | 4", 1)
        assertEvaluates("0 || 1 && 0", 0)
        assertEvaluates("1 < 2 && 2 < 1", 0)
        assertEvaluates("1 <= 1 && 1 >= 1", 1)
        assertEvaluates("1 < 2 < 3", 1)
        assertEvaluates("100 / 10 / 10", 1)
        assertEvaluates("2 * 3 % 4", 2)
        assertEvaluates("5 % 3 % 2", 0)
        assertEvaluates("3 - -2", 5)
        assertEvaluates("2 - - -2", 0)
        assertEvaluates("-2 * -3", 6)
    }

    func testDivisionTruncatesTowardZero() {
        assertEvaluates("7/-2", -3)
        assertEvaluates("-7/2", -3)
        assertEvaluates("-7%2", -1)
        assertEvaluates("7%-2", 1)
        assertEvaluates("1 / 2", 0)
        assertEvaluates("-1 / 2", 0)
        assertEvaluates("1 % -2", 1)
        assertEvaluates("-3 % -2", -1)
    }

    func testComparisonsAndLogicGiveZeroOrOne() {
        assertEvaluates("2 > 1", 1)
        assertEvaluates("2 < 1", 0)
        assertEvaluates("3 == 3", 1)
        assertEvaluates("3 != 3", 0)
        assertEvaluates("!0", 1)
        assertEvaluates("!5", 0)
        assertEvaluates("!!5", 1)
        assertEvaluates("1 && 0", 0)
        assertEvaluates("2 && 3", 1)
        assertEvaluates("0 || 3", 1)
        assertEvaluates("1 && 1 && 1", 1)
    }

    func testLogicShortCircuits() {
        assertEvaluates("0 && 1/0", 0)
        assertEvaluates("1 || 1/0", 1)
        assertEvaluates("0 ? 1/0 : 5", 5)
        assertEvaluates("1 ? 2 : 1/0", 2)
        assertEvaluates("0 && 2 ** -1", 0)
        // Reading still has to succeed: a branch that is not evaluated must parse.
        assertFails("0 && 1 +", .operandExpected, token: "+")
    }

    func testBitwise() {
        assertEvaluates("5 & 3", 1)
        assertEvaluates("5 | 3", 7)
        assertEvaluates("5 ^ 3", 6)
        assertEvaluates("~0", -1)
        assertEvaluates("~5", -6)
        assertEvaluates("~~5", 5)
        assertEvaluates("~1 & 3", 2)
        assertEvaluates("2 * ~1", -4)
        assertEvaluates("3 << 2", 12)
        assertEvaluates("-3 << 1", -6)
        assertEvaluates("-3 >> 1", -2)
        assertEvaluates("-1 >> 1", -1)
        assertEvaluates("1 << 63 << 1", 0)
        // The count is taken modulo 64, as bash's shift does.
        assertEvaluates("1 << 64", 1)
        assertEvaluates("1 << 65", 2)
        assertEvaluates("1 >> 64", 1)
        assertEvaluates("-3 >> 70", -1)
        assertEvaluates("1 << 63", Int64.min)
        assertEvaluates("1 << -1", Int64.min)
        assertEvaluates("1 >> -1", 0)
    }

    func testUnary() {
        assertEvaluates("+5", 5)
        assertEvaluates("- 5", -5)
        assertEvaluates("-+5", -5)
        assertEvaluates("+-5", -5)
        assertEvaluates("--5", 5)
        assertEvaluates("-(1+1)", -2)
        assertEvaluates("!(1)", 0)
        assertEvaluates("~(1)", -2)
        assertEvaluates("!1 + 1", 1)
        assertEvaluates("!0 + 1", 2)
        assertEvaluates("-!0", -1)
        assertEvaluates("- 0x10", -16)
        assertEvaluates("-010", -8)
        assertEvaluates("1 - -010", 9)
    }

    func testPower() {
        assertEvaluates("2 ** 3", 8)
        assertEvaluates("2**3", 8)
        assertEvaluates("2 ** 3 ** 2", 512)
        assertEvaluates("2 * 3 ** 2", 18)
        assertEvaluates("2 ** 2 * 3", 12)
        // Below the unary operators and on the left of `*`.
        assertEvaluates("-2 ** 2", 4)
        assertEvaluates("-2 ** 3 ** 2", -512)
        assertEvaluates("(-2) ** 3", -8)
        assertEvaluates("~2 ** 2", 9)
        assertEvaluates("!2 ** 0", 1)
        assertEvaluates("0 ** 0", 1)
        assertEvaluates("0 ** 5", 0)
        assertEvaluates("2 ** 10", 1024)
        assertEvaluates("2 ** 63", Int64.min)
        assertEvaluates("2 ** 64", 0)
        assertEvaluates("2 ** 62 * 2", Int64.min)
    }

    func testTernaryAndComma() {
        assertEvaluates("1 ? 2 : 3", 2)
        assertEvaluates("0 ? 2 : 3", 3)
        assertEvaluates("1 ? 2 : 3 ? 4 : 5", 2)
        assertEvaluates("0 ? 2 : 3 ? 4 : 5", 4)
        assertEvaluates("1 ? 0 ? 5 : 6 : 7", 6)
        assertEvaluates("3,4", 4)
        assertEvaluates("1 + 2, 3 + 4", 7)
    }

    // MARK: numbers

    func testBases() {
        assertEvaluates("0x1F", 31)
        assertEvaluates("0X1f", 31)
        assertEvaluates("0xfF", 255)
        assertEvaluates("0x", 0)
        assertEvaluates("-0x", 0)
        assertEvaluates("010", 8)
        assertEvaluates("007", 7)
        assertEvaluates("00", 0)
        assertEvaluates("2#101", 5)
        assertEvaluates("-2#101", -5)
        assertEvaluates("8#17", 15)
        assertEvaluates("8#777", 511)
        assertEvaluates("16#ff", 255)
        assertEvaluates("16#FF", 255)
        assertEvaluates("36#zZ", 1295)
        assertEvaluates("62#zz", 2205)
        assertEvaluates("63#zz", 2240)
        assertEvaluates("64#zz", 2275)
        assertEvaluates("64#@", 62)
        assertEvaluates("64#_", 63)
        assertEvaluates("64#1_0", 8128)
        assertEvaluates("10#007", 7)
        assertEvaluates("10#099", 99)
        assertEvaluates("10#0", 0)
        assertEvaluates("2#1010 + 1", 11)
    }

    func testIntmaxWraps() {
        assertEvaluates("9223372036854775807", Int64.max)
        assertEvaluates("9223372036854775807 + 1", Int64.min)
        assertEvaluates("0x7fffffffffffffff + 1", Int64.min)
        assertEvaluates("9223372036854775808", Int64.min)
        assertEvaluates("-9223372036854775808", Int64.min)
        assertEvaluates("-9223372036854775809", Int64.max)
        assertEvaluates("18446744073709551615", -1)
        assertEvaluates("99999999999999999999999", 200376420520689663)
        assertEvaluates("123456789012345678901234567890", -4362896299872285998)
        assertEvaluates("100000000000000000 * 100000000000000000", 4003012203950112768)
        assertEvaluates("4294967296 * 4294967296", 0)
        // The minimum divided by -1 wraps, as in bash.
        assertEvaluates("-9223372036854775808 / -1", Int64.min)
        assertEvaluates("-9223372036854775808 % -1", 0)
    }

    func testEmptyAndWhitespace() {
        assertEvaluates("", 0)
        assertEvaluates("   ", 0)
        assertEvaluates("\t1\t+\t2\t", 3)
        assertEvaluates("1 +\n2", 3)
        // Double quotes are dropped; a `#` starts a comment.
        assertEvaluates("\"1 + 2\"", 3)
        assertEvaluates("1 + \"2\"", 3)
        assertEvaluates("\"\"", 0)
        assertEvaluates("1 + 2 # three", 3)
        assertEvaluates("1 # 2\n + 3", 4)
    }

    // MARK: variables

    func testVariables() {
        assertEvaluates("x*2", 10, ["x": "5"])
        assertEvaluates("x + 1", 6, ["x": "5"])
        assertEvaluates("X_1 + y", 3, ["X_1": "1", "y": "2"])
        assertEvaluates("foo", 0)
        assertEvaluates("FOO_BAR", 0)
        assertEvaluates("x", 0, ["x": ""])
        assertEvaluates("x", 0, ["x": "  "])
        assertEvaluates("x", 7, ["x": " 7 "])
        assertEvaluates("x", -5, ["x": "-5"])
        assertEvaluates("x", 8, ["x": "010"])
        assertEvaluates("x", 16, ["x": "0x10"])
        assertEvaluates("x", 5, ["x": "2#101"])
        assertEvaluates("-x", 5, ["x": "-5"])
        // A value is an expression of its own.
        assertEvaluates("w * 10", 50, ["w": "2 + 3"])
        assertEvaluates("1 + w", 6, ["w": "2 + 3"])
        assertEvaluates("n", 7, ["n": "x", "x": "y", "y": "7"])
        assertEvaluates("a", 3, ["a": "b", "b": "3"])
        assertEvaluates("$x", 5, ["x": "5"])
        assertEvaluates("${x}", 5, ["x": "5"])
        assertEvaluates("$x * 2", 6, ["x": "3"])
        assertEvaluates("${x} * 2", 6, ["x": "3"])
        assertEvaluates("q + 1", 6, ["q": "5"])
        assertEvaluates("$?", 3, ["?": "3"])
        assertEvaluates("$$ + 1", 42, ["$": "41"])
        assertEvaluates("$1 + $0", 3, ["1": "2", "0": "1"])
        assertEvaluates("y", 3, ["y": "x", "x": "3"])
        assertEvaluates("$y", 3, ["y": "x", "x": "3"]) // `$y` puts `x` in place, which is then read as a name
        assertEvaluates("y + 1", 4, ["y": "x", "x": "3"])
    }

    func testDollarReferenceIsPutInPlace() {
        // `$x` is replaced by the value before the expression is read, as bash does.
        assertEvaluates("$x * 10", 60, ["x": "3*2"])
        assertEvaluates("x * 10", 60, ["x": "3*2"])
        assertEvaluates("1 $x", 1, ["x": ""])
        assertEvaluates("$x", 0)
        assertEvaluates("1 + $x", 1, ["x": "0"])
        assertFails("1 + $x", .operandExpected, token: "+ ")
        assertFails("1 + ${x}", .operandExpected, token: "+ ")
        assertFails("$x", .unexpectedToken, token: "2", ["x": "1 2"])
        assertFails("$x * 2", .unexpectedToken, token: "2 * 2", ["x": "1 2"])
    }

    func testValueThatIsNoExpression() {
        assertFails("u", .unexpectedToken, token: "2", ["u": "1 2"])
        assertFails("1 + u", .unexpectedToken, token: "2", ["u": "1 2"]) // reported for the value, as bash does
        assertFails("t", .valueTooGreatForBase, token: "12abc", ["t": "12abc"])
        assertFails("n", .divisionByZero, token: "0", ["n": "1/0"])
    }

    func testRecursionLimit() {
        // The name at which the limit is reached is reported: `a` is read at every even depth.
        assertFails("a", .recursionLimit, token: "a", ["a": "b", "b": "a"])
        var chain: [String: String] = ["v64": "7"]
        for level in stride(from: 63, through: 1, by: -1) {
            chain["v\(level)"] = "v\(level + 1)"
        }
        assertEvaluates("v1", 7, chain)
        chain["v64"] = "v1"
        assertFails("v1", .recursionLimit, token: "v1", chain)
    }

    // MARK: errors

    func testDivisionByZero() {
        assertFails("1/0", .divisionByZero, token: "0")
        assertFails("1%0", .divisionByZero, token: "0")
        assertFails("1 / (2 - 2)", .divisionByZero, token: "(2 - 2)")
        assertFails("0 / 0", .divisionByZero, token: "0")
        XCTAssertEqual(ShellArithmetic.Failure(expression: "1/0", reason: .divisionByZero, token: "0").message,
                       "1/0: division by 0 (error token is \"0\")")
    }

    func testNegativeExponent() {
        assertFails("2 ** -1", .exponentNegative, token: "-1")
        assertFails("2 ** -2", .exponentNegative, token: "-2")
    }

    func testSyntaxErrors() {
        assertFails("a b", .unexpectedToken, token: "b")
        assertFails("1 2", .unexpectedToken, token: "2")
        assertFails("1 ! 2", .unexpectedToken, token: "! 2")
        assertFails("1 ~ 2", .unexpectedToken, token: "~ 2")
        assertFails("1 (2)", .unexpectedToken, token: "(2)")
        assertFails("(1)(2)", .unexpectedToken, token: "(2)")
        assertFails("(1)2", .unexpectedToken, token: "2")
        assertFails("0(1)", .unexpectedToken, token: "(1)")
        assertFails("1 +", .operandExpected, token: "+")
        assertFails("1 + +", .operandExpected, token: "+")
        assertFails("()", .operandExpected, token: ")")
        assertFails("()1", .operandExpected, token: ")1")
        assertFails("*", .operandExpected, token: "*")
        assertFails("1 /", .operandExpected, token: "/")
        assertFails("1 &&", .operandExpected, token: "&&")
        assertFails("1 +* 2", .operandExpected, token: "* 2")
        assertFails("1 &&& 2", .operandExpected, token: "& 2")
        assertFails("1 <<<< 2", .operandExpected, token: "<< 2")
        assertFails("1 < <= 2", .operandExpected, token: "<= 2")
        assertFails("1 < < 2", .operandExpected, token: "< 2")
        assertFails("$", .operandExpected, token: "$")
        assertFails("$ 1", .operandExpected, token: "$ 1")
        assertFails("'5'", .operandExpected, token: "'5'")
        assertFails("'1 + 2'", .operandExpected, token: "'1 + 2'")
        assertFails("4 ** 0.5", .invalidOperator, token: ".5")
        assertFails("1;2", .invalidOperator, token: ";2")
        assertFails("1$", .invalidOperator, token: "$")
        assertFails("1 + 2]", .invalidOperator, token: "]")
        assertFails("1 ?", .missingExpression, token: "?")
        assertFails("1 ? 2", .missingColon, token: "2")
        assertFails("(1", .missingParenthesis, token: "")
        assertFails("((1)2)", .missingParenthesis, token: "2)")
        assertFails("${x", .badSubstitution, token: nil)
        assertFails("${ x }", .badSubstitution, token: nil)
        assertFails("${}", .badSubstitution, token: nil)
    }

    func testNumbersThatAreNotValid() {
        assertFails("12abc", .valueTooGreatForBase, token: "12abc")
        assertFails("1foo", .valueTooGreatForBase, token: "1foo")
        assertFails("08", .valueTooGreatForBase, token: "08")
        assertFails("09", .valueTooGreatForBase, token: "09")
        assertFails("0009", .valueTooGreatForBase, token: "0009")
        assertFails("1e3", .valueTooGreatForBase, token: "1e3")
        assertFails("0b101", .valueTooGreatForBase, token: "0b101")
        assertFails("1_0", .valueTooGreatForBase, token: "1_0")
        assertFails("0_", .valueTooGreatForBase, token: "0_")
        assertFails("2#1_000", .valueTooGreatForBase, token: "2#1_000")
        assertFails("2#102", .valueTooGreatForBase, token: "2#102")
        assertFails("3#_1", .valueTooGreatForBase, token: "3#_1")
        assertFails("64#", .invalidConstant, token: "64#")
        assertFails("2#-101", .invalidConstant, token: "2#")
        assertFails("2#101#1", .invalidNumber, token: "2#101#1")
        assertFails("0#5", .invalidNumber, token: "0#5")
        assertFails("0#1", .invalidNumber, token: "0#1")
        assertFails("1#1", .invalidBase, token: "1#1")
        assertFails("65#1", .invalidBase, token: "65#1")
        assertFails("12abc + 1", .valueTooGreatForBase, token: "12abc")
        XCTAssertEqual(ShellArithmetic.Failure(expression: "08", reason: .valueTooGreatForBase, token: "08").message,
                       "08: value too great for base (error token is \"08\")")
    }

    func testAssignmentIsRefused() {
        assertFails("5 = 3", .assignment, token: "= 3")
        assertFails("x = 5", .assignment, token: "= 5")
        assertFails("x += 2", .assignment, token: "+= 2")
        assertFails("x -= 2", .assignment, token: "-= 2")
        assertFails("x *= 2", .assignment, token: "*= 2")
        assertFails("x /= 2", .assignment, token: "/= 2")
        assertFails("x %= 2", .assignment, token: "%= 2")
        assertFails("x <<= 2", .assignment, token: "<<= 2")
        assertFails("x **= 2", .assignment, token: "**= 2")
        // `==` is a comparison, not an assignment.
        assertEvaluates("x == 5", 1, ["x": "5"])
    }

    func testMessagesAreDistinguishable() {
        let division = ShellArithmetic.Failure(expression: "1/0", reason: .divisionByZero, token: "0")
        let base = ShellArithmetic.Failure(expression: "08", reason: .valueTooGreatForBase, token: "08")
        let syntax = ShellArithmetic.Failure(expression: "a b", reason: .unexpectedToken, token: "b")
        XCTAssertNotEqual(division.message, base.message)
        XCTAssertNotEqual(division.message, syntax.message)
        XCTAssertEqual(syntax.message, "a b: syntax error in expression (error token is \"b\")")
        XCTAssertEqual(ShellArithmetic.Failure(expression: "${x", reason: .badSubstitution, token: nil).message,
                       "${x: bad substitution")
    }
}
