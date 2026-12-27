import XCTest
@testable import ShellCore

/// What the shims may be combined with (plan.md §2.2): a pipe and `>` / `>>` / `2>&1`.
final class ShimPlumbingTests: XCTestCase {
    private func parts(_ text: String) throws -> ShimPlumbing.Parts {
        try ShimPlumbing.split(text).get()
    }

    private func unsupported(_ text: String) -> ShimPlumbing.Unsupported? {
        if case .failure(let reason) = ShimPlumbing.split(text) { return reason }
        return nil
    }

    // MARK: no plumbing

    func testPlainCommandIsUntouched() throws {
        XCTAssertEqual(try parts("git log"), ShimPlumbing.Parts(command: "git log", pipeTo: nil, output: nil))
        XCTAssertEqual(try parts("python3 -c \"print(1)\""),
                       ShimPlumbing.Parts(command: "python3 -c \"print(1)\"", pipeTo: nil, output: nil))
        XCTAssertEqual(try parts("  git   status  "), ShimPlumbing.Parts(command: "git   status", pipeTo: nil, output: nil))
    }

    func testOperatorsInsideArgumentsAreNotPlumbing() throws {
        XCTAssertEqual(try parts("git commit -m \"a > b | c\"").output, nil)
        XCTAssertEqual(try parts("git commit -m 'a > b'").pipeTo, nil)
        XCTAssertEqual(try parts("git log --grep=\"x|y\"").pipeTo, nil)
        XCTAssertEqual(try parts("git log --grep a\\|b").pipeTo, nil)
        XCTAssertEqual(try parts("python3 -c \"print(1 > 0)\"").output, nil)
        XCTAssertEqual(try parts("python3 -c \"print(1)\"").command, "python3 -c \"print(1)\"")
        // `>=` is a version requirement, not a redirect.
        XCTAssertEqual(try parts("pip install a>=1").output, nil)
        XCTAssertEqual(try parts("pip install a>=1").command, "pip install a>=1")
        // A digit glued to a word is not a descriptor.
        XCTAssertEqual(unsupported("git log --x2>&1"), .duplication)
    }

    // MARK: pipes

    func testPipeSplitsAtTheFirstBarOutsideQuotes() throws {
        XCTAssertEqual(try parts("git log | wc -l"), ShimPlumbing.Parts(command: "git log", pipeTo: "wc -l", output: nil))
        XCTAssertEqual(try parts("git log|head -3"), ShimPlumbing.Parts(command: "git log", pipeTo: "head -3", output: nil))
        XCTAssertEqual(try parts("git log | grep \"a | b\" | wc -l"),
                       ShimPlumbing.Parts(command: "git log", pipeTo: "grep \"a | b\" | wc -l", output: nil))
        XCTAssertEqual(try parts("python3 -c \"print(1)\" | head -1").pipeTo, "head -1")
        XCTAssertEqual(try parts("git log 2>&1 | wc -c").pipeTo, "wc -c")
        // The reader's own redirects stay with the reader.
        XCTAssertEqual(try parts("git log | grep x > out.txt"),
                       ShimPlumbing.Parts(command: "git log", pipeTo: "grep x > out.txt", output: nil))
    }

    // MARK: output redirects

    func testOutputRedirectsAreTakenOffTheCommand() throws {
        XCTAssertEqual(try parts("python3 -c \"print(1)\" > out.txt"),
                       ShimPlumbing.Parts(command: "python3 -c \"print(1)\"", pipeTo: nil, output: .create("out.txt")))
        XCTAssertEqual(try parts("python3 -c \"print(2)\" >> out.txt").output, .append("out.txt"))
        XCTAssertEqual(try parts("git log >out.txt").command, "git log")
        XCTAssertEqual(try parts("git log   >   out.txt   ").command, "git log")
        XCTAssertEqual(try parts("git diff > \"my patch.diff\"").output, .create("my patch.diff"))
        XCTAssertEqual(try parts("git diff >'my patch.diff'").output, .create("my patch.diff"))
        XCTAssertEqual(try parts("git diff > sub/dir/patch.diff").output, .create("sub/dir/patch.diff"))
        XCTAssertEqual(try parts("git log 1> out.txt").output, .create("out.txt"))
        XCTAssertEqual(try parts("git log 1>> out.txt").output, .append("out.txt"))
        XCTAssertEqual(try parts("python3 x.py > out.txt | wc -l").output, .create("out.txt"))
        XCTAssertEqual(try parts("python3 x.py > out.txt | wc -l").pipeTo, "wc -l")
        // The last of two redirects is the one written to.
        XCTAssertEqual(try parts("python3 x.py > a.txt > b.txt").output, .create("b.txt"))
    }

    func testStandardErrorIntoStandardOutputIsAccepted() throws {
        XCTAssertEqual(try parts("git log 2>&1"), ShimPlumbing.Parts(command: "git log", pipeTo: nil, output: nil))
        XCTAssertEqual(try parts("git log 2>&1 | wc -l").pipeTo, "wc -l")
        XCTAssertEqual(try parts("python3 x.py > out.txt 2>&1").output, .create("out.txt"))
        XCTAssertEqual(try parts("python3 x.py 2>&1 > out.txt").output, .create("out.txt"))
        XCTAssertEqual(try parts("python3 x.py 2>&1").command, "python3 x.py")
        XCTAssertEqual(try parts("python3 x.py 1>&1").command, "python3 x.py")
    }

    // MARK: refused forms

    func testOtherFormsAreRefused() {
        XCTAssertEqual(unsupported("git log < f"), .input)
        XCTAssertEqual(unsupported("python3 x.py <<EOF"), .input)
        XCTAssertEqual(unsupported("python3 x.py <&0"), .input)
        XCTAssertEqual(unsupported("python3 -c \"print(1)\" 2>/dev/null"), .errorOutput)
        XCTAssertEqual(unsupported("python3 x.py 2> err.txt"), .errorOutput)
        XCTAssertEqual(unsupported("python3 x.py 2>> err.txt"), .errorOutput)
        XCTAssertEqual(unsupported("git log >&2"), .duplication)
        XCTAssertEqual(unsupported("git log 1>&2"), .duplication)
        XCTAssertEqual(unsupported("git log 3>&1"), .duplication)
        XCTAssertEqual(unsupported("git log |& grep x"), .pipeAndErrors)
        XCTAssertEqual(unsupported("python3 x.py &> f"), .combined)
        XCTAssertEqual(unsupported("python3 x.py &>> f"), .combined)
        XCTAssertEqual(unsupported("python3 x.py >"), .missingTarget)
        XCTAssertEqual(unsupported("python3 x.py >  "), .missingTarget)
        XCTAssertEqual(unsupported("python3 x.py > \"\""), .missingTarget)
        XCTAssertEqual(unsupported("python3 x.py > | wc"), .missingTarget)
    }

    func testRefusedFormsInsideQuotesAreText() throws {
        XCTAssertEqual(try parts("git commit -m \"a < b\"").command, "git commit -m \"a < b\"")
        XCTAssertEqual(try parts("git commit -m 'x |& y'").command, "git commit -m 'x |& y'")
        XCTAssertEqual(try parts("git commit -m \"2>/dev/null\"").command, "git commit -m \"2>/dev/null\"")
        XCTAssertEqual(try parts("echo \\> f").command, "echo \\> f")
    }

    func testFailureIsDistinguishable() {
        guard case .failure(let reason) = ShimPlumbing.split("git log < f") else {
            return XCTFail("expected a refusal")
        }
        XCTAssertEqual(reason, .input)
        XCTAssertNotEqual(ShimPlumbing.Unsupported.input, ShimPlumbing.Unsupported.errorOutput)
    }
}
