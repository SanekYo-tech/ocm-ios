import XCTest
@testable import ShellCore

final class OutputPolicyTests: XCTestCase {
    private let marker = OutputPolicy.truncationMarker

    // MARK: decoding

    func testDecodeIsLossyUTF8() {
        XCTAssertEqual(OutputPolicy.decode(Array("Привет".utf8)), "Привет")
        XCTAssertEqual(OutputPolicy.decode([]), "")
        XCTAssertEqual(OutputPolicy.decode(Array("A".utf8)), "A")
    }

    func testInvalidBytesBecomeReplacementCharacter() {
        XCTAssertEqual(OutputPolicy.decode([0xFF]), "\u{FFFD}")
        XCTAssertEqual(OutputPolicy.decode([0x41, 0xFF, 0x42]), "A\u{FFFD}B")
        XCTAssertEqual(OutputPolicy.decode([0xF0, 0x9F]), "\u{FFFD}")
        // Never Latin-1.
        XCTAssertNotEqual(OutputPolicy.decode([0xFF]), "ÿ")
        XCTAssertNotEqual(OutputPolicy.decode([0xD0]), "\u{D0}")
    }

    // MARK: boundary trimming

    func testTrimKeepsWholeInputWhenItFits() {
        let bytes = Array("Привет".utf8)
        XCTAssertEqual(OutputPolicy.trimToScalarBoundary(bytes, limit: bytes.count), bytes)
        XCTAssertEqual(OutputPolicy.trimToScalarBoundary(bytes, limit: bytes.count + 5), bytes)
    }

    func testTrimOfEmptyAndZero() {
        XCTAssertEqual(OutputPolicy.trimToScalarBoundary([], limit: 10), [])
        XCTAssertEqual(OutputPolicy.trimToScalarBoundary([0x41, 0x42], limit: 0), [])
        XCTAssertEqual(OutputPolicy.trimToScalarBoundary([0x41, 0x42], limit: -1), [])
    }

    func testTrimNeverSplitsMultiByteCharacters() {
        XCTAssertEqual(OutputPolicy.trimToScalarBoundary([0xF0, 0x9F, 0x8C, 0x8D], limit: 3), [])
        XCTAssertEqual(OutputPolicy.trimToScalarBoundary([0xF0, 0x9F, 0x8C, 0x8D], limit: 1), [])
        XCTAssertEqual(OutputPolicy.trimToScalarBoundary([0x41, 0xF0, 0x9F, 0x8C, 0x8D], limit: 3), [0x41])
        XCTAssertEqual(OutputPolicy.trimToScalarBoundary([0x41, 0xF0, 0x9F, 0x8C, 0x8D], limit: 5), [0x41, 0xF0, 0x9F, 0x8C, 0x8D])
        XCTAssertEqual(OutputPolicy.trimToScalarBoundary([0x41, 0xF0, 0x9F, 0x8C, 0x8D, 0x42], limit: 5), [0x41, 0xF0, 0x9F, 0x8C, 0x8D])
        XCTAssertEqual(OutputPolicy.trimToScalarBoundary([0xD0, 0x9F, 0xD1, 0x80], limit: 3), [0xD0, 0x9F])
    }

    func testCyrillicCutAtArbitraryLimitDecodesCleanly() {
        let text = String(repeating: "Привет", count: 60_000)
        let bytes = Array(text.utf8)
        XCTAssertEqual(bytes.count, 720_000)
        let limits = [1, 2, 3, 123_457, 600 * 1024 - 7, 600 * 1024, bytes.count - 1]
        for limit in limits {
            let trimmed = OutputPolicy.trimToScalarBoundary(bytes, limit: limit)
            XCTAssertLessThanOrEqual(trimmed.count, limit)
            XCTAssertEqual(trimmed.count % 2, 0, "cut \(limit)")
            let decoded = OutputPolicy.decode(trimmed)
            XCTAssertFalse(decoded.contains("\u{FFFD}"), "cut \(limit)")
            XCTAssertEqual(decoded, String(text.prefix(trimmed.count / 2)))
        }
    }

    // MARK: capping

    func testShortTextIsUntouched() {
        XCTAssertEqual(OutputPolicy.cap("hello"), "hello")
        XCTAssertEqual(OutputPolicy.cap("", head: 10, tail: 10), "")
        XCTAssertEqual(OutputPolicy.cap("abcdefghij", head: 5, tail: 5), "abcdefghij")
    }

    func testCapKeepsHeadAndTailWithExactMarker() {
        let lines = (0..<10_000).map { index -> String in
            let prefix = "line \(index) "
            return prefix + String(repeating: "x", count: 100 - prefix.count) + "\n"
        }
        let input = lines.joined()
        XCTAssertEqual(input.count, 1_000_000)
        let capped = OutputPolicy.cap(input)
        XCTAssertEqual(capped.hasPrefix(String(input.prefix(50_000))), true)
        XCTAssertEqual(capped.components(separatedBy: marker).count, 2)
        // The tail starts at a line boundary.
        let markerRange = capped.range(of: marker)!
        let tailStart = capped.index(markerRange.upperBound, offsetBy: 1)
        XCTAssertTrue(capped[tailStart...].hasPrefix("line "))
        // Last line intact.
        XCTAssertTrue(capped.hasSuffix(lines[9_999]))
        XCTAssertLessThanOrEqual(capped.count, 50_000 + 1 + marker.count + 1 + 550_000)
    }

    func testCapWithSmallLimits() {
        XCTAssertEqual(OutputPolicy.cap("abcdefghij", head: 2, tail: 3), "ab\n" + marker + "\n" + "hij")
        XCTAssertEqual(OutputPolicy.cap("ab\ncdefgh", head: 3, tail: 2), "ab\n" + marker + "\n" + "gh")
        // Fits in head + tail: untouched.
        XCTAssertEqual(OutputPolicy.cap("a\nb\n", head: 4, tail: 1), "a\nb\n")
    }

    // MARK: binary detection

    func testIsBinary() {
        XCTAssertFalse(OutputPolicy.isBinary([]))
        XCTAssertFalse(OutputPolicy.isBinary(Array("text\n".utf8)))
        XCTAssertTrue(OutputPolicy.isBinary([0x00]))
        let padding = Array(String(repeating: "a", count: 8_192).utf8)
        let withinLimit = Array(padding[0..<8_191]) + [0]
        XCTAssertTrue(OutputPolicy.isBinary(withinLimit))
        // A NUL at index 8192 is beyond the sniffed prefix.
        XCTAssertFalse(OutputPolicy.isBinary(padding + [0]))
        XCTAssertTrue(OutputPolicy.isBinary(Array("привет".utf8) + [0]))
    }

    func testBinaryNotice() {
        XCTAssertEqual(OutputPolicy.binaryNotice(count: 2048), "[бинарный вывод: 2048 байт]")
        XCTAssertEqual(OutputPolicy.binaryNotice(count: 0), "[бинарный вывод: 0 байт]")
    }

    func testTimeoutAndKilledNotices() {
        XCTAssertEqual(OutputPolicy.timeoutNotice(), "[команда остановлена по таймауту]")
        XCTAssertEqual(OutputPolicy.killedNotice(), "[команда прервана]")
    }

    // MARK: normalisation

    func testNormalize() {
        XCTAssertEqual(OutputPolicy.normalize(""), "")
        XCTAssertEqual(OutputPolicy.normalize("a"), "a\n")
        XCTAssertEqual(OutputPolicy.normalize("a\n"), "a\n")
        XCTAssertEqual(OutputPolicy.normalize("a\n\n\n"), "a\n")
        XCTAssertEqual(OutputPolicy.normalize("a\r\nb\r\n"), "a\nb\n")
        XCTAssertEqual(OutputPolicy.normalize("\n"), "")
        XCTAssertEqual(OutputPolicy.normalize("  \n"), "  \n")
    }

    // MARK: middle truncation

    func testTruncateMiddle() {
        XCTAssertEqual(OutputPolicy.truncateMiddle("abcdef", limit: 10, marker: "…"), "abcdef")
        XCTAssertEqual(OutputPolicy.truncateMiddle("abcdef", limit: 6, marker: "…"), "abcdef")
        XCTAssertEqual(OutputPolicy.truncateMiddle("abcdef", limit: 5, marker: "…"), "ab…ef")
        XCTAssertEqual(OutputPolicy.truncateMiddle("abcdef", limit: 0, marker: "…"), "")
        XCTAssertEqual(OutputPolicy.truncateMiddle("abcdef", limit: 1, marker: "..."), "a")
        XCTAssertEqual(OutputPolicy.truncateMiddle("abcdefgh", limit: 7, marker: ".."), "ab..fgh")
        XCTAssertEqual(OutputPolicy.truncateMiddle("Привет", limit: 5, marker: "…"), "Пр…ет")
    }

    // MARK: combining

    func testCombine() {
        XCTAssertEqual(OutputPolicy.combine(stdout: "out", stderr: "err"), "out\nerr\n")
        XCTAssertEqual(OutputPolicy.combine(stdout: "out\n\n", stderr: ""), "out\n")
        XCTAssertEqual(OutputPolicy.combine(stdout: "", stderr: "err\n"), "err\n")
        XCTAssertEqual(OutputPolicy.combine(stdout: "", stderr: ""), "")
    }
}
