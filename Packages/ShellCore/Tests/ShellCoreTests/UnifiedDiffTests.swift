import Foundation
import XCTest
@testable import ShellCore

final class UnifiedDiffTests: XCTestCase {
    private let path = "f.txt"

    private func diff(_ old: String, _ new: String, context: Int = 3, maxHunks: Int = 200) -> String? {
        UnifiedDiff.make(old: old, new: new, path: path, context: context, maxHunks: maxHunks)
    }

    /// `count` numbered lines, each unique, so that a diff of them is unambiguous.
    private func numbered(_ count: Int) -> String {
        guard count > 0 else { return "" }
        return numbered(1...count)
    }

    private func numbered(_ range: ClosedRange<Int>) -> String {
        range.map { "line \($0)\n" }.joined()
    }

    /// A text made of its lines, every one ending with a newline, as a diff ends its lines.
    private func text(_ lines: String...) -> String {
        joined(lines)
    }

    private func joined(_ lines: [String]) -> String {
        lines.joined(separator: "\n") + "\n"
    }

    /// How many `@@` lines a diff has.
    private func hunks(in diff: String) -> Int {
        diff.components(separatedBy: "\n@@ ").count - 1
    }

    // MARK: equality

    func testEqualTextsHaveNoDiff() {
        for (old, new) in [("", ""), ("a\nb\n", "a\nb\n"), ("a\nb", "a\nb"), ("\n", "\n")] {
            XCTAssertNil(diff(old, new), old)
        }
        XCTAssertNil(diff(numbered(50), numbered(50)))
        // The trailing newline alone is a change, and it is never an empty diff.
        XCTAssertNotEqual(diff("a\nb\n", "a\nb"), "")
        XCTAssertNotEqual(diff("a", "b"), "")
    }

    // MARK: hunks

    func testHunks() {
        let ten = numbered(10)
        let far = ten.replacingOccurrences(of: "line 2\n", with: "LINE 2\n")
            .replacingOccurrences(of: "line 10\n", with: "LINE 10\n")
        let close = ten.replacingOccurrences(of: "line 3\n", with: "LINE 3\n")
            .replacingOccurrences(of: "line 7\n", with: "LINE 7\n")
        let adjacent = ten.replacingOccurrences(of: "line 5\n", with: "LINE 5\n")
            .replacingOccurrences(of: "line 6\n", with: "LINE 6\n")
        let cases: [(name: String, old: String, new: String, expected: String)] = [
            ("one changed line keeps three lines of context", ten,
             ten.replacingOccurrences(of: "line 5\n", with: "line five\n"),
             text("--- a/f.txt", "+++ b/f.txt", "@@ -2,7 +2,7 @@",
                  " line 2", " line 3", " line 4", "-line 5", "+line five", " line 6", " line 7", " line 8")),
            ("insertion at the top has no leading context", ten, "line 0\n" + ten,
             text("--- a/f.txt", "+++ b/f.txt", "@@ -1,3 +1,4 @@", "+line 0", " line 1", " line 2", " line 3")),
            ("deletion at the end", ten, numbered(9),
             text("--- a/f.txt", "+++ b/f.txt", "@@ -7,4 +7,3 @@", " line 7", " line 8", " line 9", "-line 10")),
            ("deletion at the top", ten, numbered(2...10),
             text("--- a/f.txt", "+++ b/f.txt", "@@ -1,4 +1,3 @@", "-line 1", " line 2", " line 3", " line 4")),
            ("two far-apart changes give two hunks", ten, far,
             text("--- a/f.txt", "+++ b/f.txt",
                  "@@ -1,5 +1,5 @@", " line 1", "-line 2", "+LINE 2", " line 3", " line 4", " line 5",
                  "@@ -7,4 +7,4 @@", " line 7", " line 8", " line 9", "-line 10", "+LINE 10")),
            ("two close changes give one hunk", ten, close,
             text("--- a/f.txt", "+++ b/f.txt", "@@ -1,10 +1,10 @@",
                  " line 1", " line 2", "-line 3", "+LINE 3", " line 4", " line 5", " line 6",
                  "-line 7", "+LINE 7", " line 8", " line 9", " line 10")),
            ("changed lines next to each other", ten, adjacent,
             text("--- a/f.txt", "+++ b/f.txt", "@@ -2,8 +2,8 @@",
                  " line 2", " line 3", " line 4", "-line 5", "-line 6", "+LINE 5", "+LINE 6",
                  " line 7", " line 8", " line 9")),
            ("a single line has no count", "a\n", "b\n",
             text("--- a/f.txt", "+++ b/f.txt", "@@ -1 +1 @@", "-a", "+b")),
            ("a new file", "", "a\nb\nc\n",
             text("--- a/f.txt", "+++ b/f.txt", "@@ -0,0 +1,3 @@", "+a", "+b", "+c")),
            ("a deleted file", "a\nb\n", "",
             text("--- a/f.txt", "+++ b/f.txt", "@@ -1,2 +0,0 @@", "-a", "-b")),
            ("a new line after an unterminated last line", "a\nb", "a\nb\nc\n",
             text("--- a/f.txt", "+++ b/f.txt", "@@ -1,2 +1,3 @@",
                  " a", "-b", "\\ No newline at end of file", "+b", "+c"))
        ]
        for item in cases {
            XCTAssertEqual(diff(item.old, item.new), item.expected, item.name)
        }
    }

    func testHunksMergeWhenTheirContextTouches() {
        // Git joins two changes when at most 2 * context unchanged lines lie between them:
        // six untouched lines make one hunk, seven make two.
        let six = numbered(9).replacingOccurrences(of: "line 2\n", with: "A\n")
            .replacingOccurrences(of: "line 9\n", with: "B\n")
        let merged = diff(numbered(9), six)!
        XCTAssertEqual(hunks(in: merged), 1)
        XCTAssertTrue(merged.contains("@@ -1,9 +1,9 @@"))
        let seven = numbered(10).replacingOccurrences(of: "line 2\n", with: "A\n")
            .replacingOccurrences(of: "line 10\n", with: "B\n")
        let split = diff(numbered(10), seven)!
        XCTAssertEqual(hunks(in: split), 2)
        // Line 6 is left out between the two hunks.
        XCTAssertEqual(split, text("--- a/f.txt", "+++ b/f.txt",
                                   "@@ -1,5 +1,5 @@", " line 1", "-line 2", "+A", " line 3", " line 4", " line 5",
                                   "@@ -7,4 +7,4 @@", " line 7", " line 8", " line 9", "-line 10", "+B"))
    }

    func testAnEmptyLineIsALine() {
        // An empty text has no lines at all; one newline is one empty line.
        let grown = diff("\n", "\n\n")!
        let header = "--- a/f.txt\n+++ b/f.txt\n@@ -1 +1,2 @@\n"
        // Either empty line may be the added one: the two texts read the same.
        XCTAssertTrue(grown == header + " \n+\n" || grown == header + "+\n \n", grown)
        XCTAssertEqual(diff("a\n\nb\n", "a\nb\n"), text("--- a/f.txt", "+++ b/f.txt",
                                                         "@@ -1,3 +1,2 @@", " a", "-", " b"))
        XCTAssertEqual(UnifiedDiff.stats(old: "", new: "\n\n\n"), .init(additions: 3, deletions: 0))
    }

    func testContextSizesTheSurroundings() {
        let old = numbered(10)
        let new = old.replacingOccurrences(of: "line 5\n", with: "line five\n")
        XCTAssertEqual(diff(old, new, context: 1),
                       text("--- a/f.txt", "+++ b/f.txt", "@@ -4,3 +4,3 @@",
                            " line 4", "-line 5", "+line five", " line 6"))
        XCTAssertEqual(diff(old, new, context: 0),
                       text("--- a/f.txt", "+++ b/f.txt", "@@ -5 +5 @@", "-line 5", "+line five"))
        XCTAssertEqual(diff(old, new, context: 100),
                       text("--- a/f.txt", "+++ b/f.txt", "@@ -1,10 +1,10 @@",
                            " line 1", " line 2", " line 3", " line 4", "-line 5", "+line five",
                            " line 6", " line 7", " line 8", " line 9", " line 10"))
    }

    // MARK: trailing newline

    func testMissingTrailingNewlineIsMarked() {
        let cases: [(old: String, new: String, expected: [String])] = [
            ("a\nb\n", "a\nB", [" a", "-b", "+B", "\\ No newline at end of file"]),
            ("a\nB", "a\nb\n", [" a", "-B", "\\ No newline at end of file", "+b"]),
            ("a\nb", "a\nB", [" a", "-b", "\\ No newline at end of file",
                               "+B", "\\ No newline at end of file"]),
            ("a\nb", "a\nb\n", [" a", "-b", "\\ No newline at end of file", "+b"]),
            ("a\nb\n", "a\nb", [" a", "-b", "+b", "\\ No newline at end of file"])
        ]
        for item in cases {
            let expected = joined(["--- a/f.txt", "+++ b/f.txt", "@@ -1,2 +1,2 @@"] + item.expected)
            XCTAssertEqual(diff(item.old, item.new), expected, "\(item.old) to \(item.new)")
        }
        // A line that only gains its newline is still a changed line.
        XCTAssertEqual(diff("a", "a\nx\n"), text("--- a/f.txt", "+++ b/f.txt", "@@ -1 +1,2 @@",
                                                 "-a", "\\ No newline at end of file", "+a", "+x"))
        XCTAssertEqual(diff("", "a"), text("--- a/f.txt", "+++ b/f.txt", "@@ -0,0 +1 @@",
                                           "+a", "\\ No newline at end of file"))
    }

    // MARK: bounds

    func testMaxHunksLeavesOutTheRestWithANote() {
        var new = numbered(40)
        for line in [2, 12, 22, 32] {
            new = new.replacingOccurrences(of: "line \(line)\n", with: "changed\n")
        }
        XCTAssertEqual(hunks(in: diff(numbered(40), new)!), 4)
        let limited = diff(numbered(40), new, maxHunks: 2)!
        XCTAssertEqual(hunks(in: limited), 2)
        XCTAssertEqual(limited, text("--- a/f.txt", "+++ b/f.txt",
                                    "@@ -1,5 +1,5 @@", " line 1", "-line 2", "+changed",
                                    " line 3", " line 4", " line 5",
                                    "@@ -9,7 +9,7 @@", " line 9", " line 10", " line 11",
                                    "-line 12", "+changed", " line 13", " line 14", " line 15",
                                    "…[diff обрезан: показаны первые 2 блоков из 4]"))
    }

    func testOnlyTheFirstTwentyThousandLinesAreCompared() {
        let limit = UnifiedDiff.maxLines
        XCTAssertEqual(limit, 20_000)
        let old = numbered(limit + 1)
        let both = old.replacingOccurrences(of: "line 1\n", with: "changed\n")
            .replacingOccurrences(of: "line \(limit + 1)\n", with: "changed too\n")
        // The change beyond the limit is not in the diff, and the note is its last line.
        XCTAssertEqual(diff(old, both), text("--- a/f.txt", "+++ b/f.txt", "@@ -1,4 +1,4 @@",
                                            "-line 1", "+changed", " line 2", " line 3", " line 4",
                                            "…[файл слишком велик: сравнены первые \(limit) строк]"))
        XCTAssertEqual(UnifiedDiff.stats(old: old, new: both), .init(additions: 1, deletions: 1))
        // The last line that is still compared does show up.
        let last = old.replacingOccurrences(of: "line \(limit)\n", with: "changed\n")
        XCTAssertEqual(diff(old, last), text("--- a/f.txt", "+++ b/f.txt", "@@ -19997,4 +19997,4 @@",
                                            " line 19997", " line 19998", " line 19999",
                                            "-line 20000", "+changed",
                                            "…[файл слишком велик: сравнены первые \(limit) строк]"))
        // One long text is enough; the counts stop at the limit too.
        let note = "…[файл слишком велик: сравнены первые \(limit) строк]\n"
        XCTAssertTrue(diff(old, "short\n")?.hasSuffix(note) == true)
        XCTAssertNotNil(diff("", numbered(limit + 1)))
        XCTAssertEqual(UnifiedDiff.stats(old: "", new: numbered(limit + 1)), .init(additions: limit, deletions: 0))
    }

    // MARK: text and paths

    func testCyrillicAndEmojiSurviveByteForByte() {
        let old = "func привет() {\n    print(\"🌍\")\n}\n"
        let new = "func привет() {\n    print(\"🌍🌍\")\n}\n"
        let diff = UnifiedDiff.make(old: old, new: new, path: "Папка/Источник.swift")!
        let expected = text("--- a/Папка/Источник.swift", "+++ b/Папка/Источник.swift", "@@ -1,3 +1,3 @@",
                            " func привет() {", "-    print(\"🌍\")", "+    print(\"🌍🌍\")", " }")
        XCTAssertEqual(diff, expected)
        XCTAssertEqual(Array(diff.utf8), Array(expected.utf8))
    }

    func testLinesCompareByBytes() {
        // The same grapheme spelled two ways differs in the file, so it is a change.
        XCTAssertEqual(UnifiedDiff.stats(old: "cafe\u{301}\n", new: "caf\u{E9}\n"), .init(additions: 1, deletions: 1))
        // Built at run time: the compiler may normalise a literal to NFC.
        let decomposed = "a" + "\u{301}"
        XCTAssertEqual(Array(decomposed.utf8), [97, 204, 129])
        let diff = UnifiedDiff.make(old: decomposed + "\n", new: "\u{E9}\n", path: "x")!
        XCTAssertEqual(diff, "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-\(decomposed)\n+\u{E9}\n")
        XCTAssertEqual(Array(Array(diff.utf8).suffix(10)), [45, 97, 204, 129, 10, 43, 195, 169, 10])
    }

    func testPathIsUsedAsGiven() {
        let diff = UnifiedDiff.make(old: "", new: "a\n", path: "space in name/файл.txt")!
        XCTAssertEqual(diff, text("--- a/space in name/файл.txt", "+++ b/space in name/файл.txt",
                                  "@@ -0,0 +1 @@", "+a"))
    }

    // MARK: capping

    func testCappedCutsWithANoteAndStaysPut() {
        XCTAssertEqual(UnifiedDiff.capped("short", limit: 100), "short")
        let diff = UnifiedDiff.make(old: "", new: String(repeating: "строка\n", count: 1_000), path: "b.txt")!
        // Two headers of 12 characters, a 19-character `@@` line, then lines of 8.
        XCTAssertTrue(String(diff.prefix(123)).hasSuffix("\n"))
        XCTAssertEqual(UnifiedDiff.capped(diff, limit: 123),
                       String(diff.prefix(123)) + "…[diff обрезан: показаны первые 123 символов]\n")
        // A cut in the middle of a line still ends the line before the note.
        let cut = UnifiedDiff.capped(diff, limit: 1_000)
        XCTAssertEqual(cut, String(diff.prefix(1_000)) + "\n…[diff обрезан: показаны первые 1000 символов]\n")
        XCTAssertEqual(UnifiedDiff.capped(cut, limit: 1_000), cut)
    }

    // MARK: stats

    func testStats() {
        let cases: [(old: String, new: String, additions: Int, deletions: Int)] = [
            ("", "", 0, 0),
            ("a\nb\nc\n", "a\nb\nc\n", 0, 0),
            ("a\nb\nc\n", "a\nB\nc\nd\n", 2, 1),
            ("", "a\nb\n", 2, 0),
            ("a\nb\n", "", 0, 2),
            ("a\nb\nc\n", "a\nc\n", 0, 1),
            ("a\nb\nc\n", "a\nb\nc\nd\ne\n", 2, 0),
            ("a\nb\nc\n", "a\nB\nC\nd\n", 3, 2),
            // The last line that gains or loses its newline counts as changed, as in git.
            ("a\nb", "a\nb\n", 1, 1),
            ("a\nb\n", "a\nb", 1, 1),
            ("a\nb", "a\nB", 1, 1)
        ]
        for item in cases {
            let stats = UnifiedDiff.stats(old: item.old, new: item.new)
            XCTAssertEqual(stats, .init(additions: item.additions, deletions: item.deletions),
                           "\(item.old) to \(item.new)")
        }
    }

    func testStatsMatchTheRenderedDiff() {
        // Whatever the script looks like, the counts are the `+` and `-` lines of the diff.
        let old = (1...300).map { "value = \($0 % 7)\n" }.joined()
        let new = (1...300).map { "value = \($0 % 5)\n" }.joined()
        let stats = UnifiedDiff.stats(old: old, new: new)
        let diff = UnifiedDiff.make(old: old, new: new, path: "p", maxHunks: 1_000)!
        let added = diff.split(separator: "\n").dropFirst(2).filter { $0.hasPrefix("+") }.count
        let removed = diff.split(separator: "\n").dropFirst(2).filter { $0.hasPrefix("-") }.count
        XCTAssertEqual(stats.additions, added)
        XCTAssertEqual(stats.deletions, removed)
        XCTAssertNotEqual(stats, .init(additions: 0, deletions: 0))
    }
}
