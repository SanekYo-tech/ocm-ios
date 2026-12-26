import Foundation

/// Unified diffs the way `git diff` prints them: two file headers, then `@@` hunks that
/// show changed lines with a few unchanged lines around them.
public enum UnifiedDiff {
    public struct Stats: Equatable {
        public var additions: Int
        public var deletions: Int

        public init(additions: Int, deletions: Int) {
            self.additions = additions
            self.deletions = deletions
        }
    }

    /// Texts with more lines than this are compared only this far; the diff ends with a note.
    public static let maxLines = 20_000

    /// The unified diff of `old` and `new`, with `context` unchanged lines around every
    /// change, or `nil` when the texts are equal. Never an empty string. `maxHunks` bounds
    /// the output: the last line then says how many hunks were left out.
    public static func make(old: String, new: String, path: String, context: Int = 3, maxHunks: Int = 200) -> String? {
        // Texts equal as graphemes can still differ in bytes (composed against decomposed);
        // only byte-equal texts have no diff.
        if old == new, old.utf8.elementsEqual(new.utf8) { return nil }
        let comparison = compare(old: old, new: new)
        let hunks = Self.hunks(in: comparison.records, context: max(context, 0))
        let shown = min(hunks.count, max(maxHunks, 0))
        var out: [String] = ["--- a/\(path)\n", "+++ b/\(path)\n"]
        for hunk in hunks.prefix(shown) {
            out.append(contentsOf: Self.render(hunk, in: comparison.records))
        }
        if hunks.count > shown {
            out.append("…[diff обрезан: показаны первые \(shown) блоков из \(hunks.count)]\n")
        }
        if comparison.truncated {
            out.append("…[файл слишком велик: сравнены первые \(maxLines) строк]\n")
        }
        return out.joined()
    }

    /// Lines added and removed between the two texts. Beyond `maxLines` nothing is counted.
    public static func stats(old: String, new: String) -> Stats {
        let comparison = compare(old: old, new: new)
        return Stats(additions: comparison.additions, deletions: comparison.deletions)
    }

    /// Cuts a finished diff to `limit` characters; the note that says so becomes its last
    /// line. Cutting the result again gives the same text.
    public static func capped(_ diff: String, limit: Int) -> String {
        guard diff.count > limit else { return diff }
        var kept = String(diff.prefix(limit))
        if !kept.hasSuffix("\n") { kept += "\n" }
        return kept + "…[diff обрезан: показаны первые \(limit) символов]\n"
    }

    // MARK: - lines

    /// One line of a text. Only the last line of a text without a final newline is
    /// unterminated, which makes it different from the same line with one, as in git.
    /// Lines compare by bytes, so a rewritten spelling of the same grapheme is a change.
    private struct Line: Hashable {
        var text: Substring
        var terminated: Bool

        static func == (lhs: Line, rhs: Line) -> Bool {
            lhs.terminated == rhs.terminated && lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }

        // Byte-equal lines are equal as substrings too, so their hashes agree.
        func hash(into hasher: inout Hasher) {
            hasher.combine(text)
            hasher.combine(terminated)
        }
    }

    /// A text split into lines.
    private struct Lines {
        var all: [Line]
        /// The text had more than `maxLines` lines and only the first ones were kept.
        var truncated: Bool
    }

    private static func lines(_ text: String) -> Lines {
        // `split` without omission keeps an empty part after a final newline, and makes one
        // for an empty text; git counts neither as a line.
        var parts: [Substring] = text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false)
        if text.hasSuffix("\n") { parts.removeLast() }
        let truncated = parts.count > maxLines
        let kept = truncated ? Array(parts.prefix(maxLines)) : parts
        var lines: [Line] = []
        lines.reserveCapacity(kept.count)
        for part in kept {
            lines.append(Line(text: part, terminated: true))
        }
        // A cut keeps whole lines only, so just one line can lack its terminator.
        if !lines.isEmpty, !truncated, !text.hasSuffix("\n") {
            lines[lines.count - 1].terminated = false
        }
        return Lines(all: lines, truncated: truncated)
    }

    // MARK: - edit script

    private enum Kind { case context, removed, added }

    /// One line of the diff, with its number in both texts.
    private struct Record {
        var kind: Kind
        /// The line's number in the old text; for an added line, how many old lines precede it.
        var oldIndex: Int
        /// The line's number in the new text; for a removed line, how many new lines precede it.
        var newIndex: Int
        var line: Line
    }

    private struct Comparison {
        /// Every line in diff order; within one change the removed lines come before the
        /// added ones.
        var records: [Record]
        var truncated: Bool
        var additions: Int
        var deletions: Int
    }

    private static func compare(old: String, new: String) -> Comparison {
        let a = lines(old)
        let b = lines(new)
        var removed = [Bool](repeating: false, count: a.all.count)
        var inserted = [Bool](repeating: false, count: b.all.count)
        var additions = 0
        var deletions = 0
        if a.all.isEmpty || b.all.isEmpty {
            // Everything is new, or everything is gone: nothing to search for.
            for index in 0..<b.all.count { inserted[index] = true }
            for index in 0..<a.all.count { removed[index] = true }
            additions = b.all.count
            deletions = a.all.count
        } else {
            for change in b.all.difference(from: a.all) {
                switch change {
                case .insert(let offset, _, _):
                    inserted[offset] = true
                    additions += 1
                case .remove(let offset, _, _):
                    removed[offset] = true
                    deletions += 1
                }
            }
        }
        // Two readers walk both texts: a removed line advances the old one, an added line
        // the new one, and a line neither side changed is the same line in both.
        var records: [Record] = []
        records.reserveCapacity(a.all.count + additions)
        var i = 0
        var j = 0
        while i < a.all.count || j < b.all.count {
            if i < a.all.count, removed[i] {
                records.append(Record(kind: .removed, oldIndex: i, newIndex: j, line: a.all[i]))
                i += 1
            } else if j < b.all.count, inserted[j] {
                records.append(Record(kind: .added, oldIndex: i, newIndex: j, line: b.all[j]))
                j += 1
            } else if i < a.all.count, j < b.all.count {
                records.append(Record(kind: .context, oldIndex: i, newIndex: j, line: a.all[i]))
                i += 1
                j += 1
            } else {
                break
            }
        }
        return Comparison(records: records,
                          truncated: a.truncated || b.truncated,
                          additions: additions,
                          deletions: deletions)
    }

    // MARK: - hunks

    /// Where the hunks are in `records`: from `context` lines before their first change to
    /// `context` lines after their last one. Windows that touch or overlap are one hunk,
    /// which is git's rule (at most `2 * context` unchanged lines between two changes).
    private static func hunks(in records: [Record], context: Int) -> [Range<Int>] {
        var hunks: [Range<Int>] = []
        var index = 0
        while index < records.count {
            guard records[index].kind != .context else { index += 1; continue }
            let start = max(0, index - context)
            var last = index
            var run = 0
            var cursor = index
            while cursor < records.count {
                if records[cursor].kind == .context {
                    run += 1
                    if run > context { break }
                } else {
                    run = 0
                    last = cursor
                }
                cursor += 1
            }
            let end = min(records.count, last + context + 1)
            if let previous = hunks.last, start <= previous.upperBound {
                hunks[hunks.count - 1] = previous.lowerBound..<end
            } else {
                hunks.append(start..<end)
            }
            index = last + 1
        }
        return hunks
    }

    /// The hunk as output lines: its `@@` line, then every line of the range.
    private static func render(_ hunk: Range<Int>, in records: [Record]) -> [String] {
        var oldCount = 0
        var newCount = 0
        var oldStart: Int?
        var newStart: Int?
        for record in records[hunk] {
            if record.kind != .added {
                if oldStart == nil { oldStart = record.oldIndex }
                oldCount += 1
            }
            if record.kind != .removed {
                if newStart == nil { newStart = record.newIndex }
                newCount += 1
            }
        }
        // A side without any line in the hunk is named by the line before it.
        let oldRange = numbers(oldStart ?? records[hunk.lowerBound].oldIndex, count: oldCount)
        let newRange = numbers(newStart ?? records[hunk.lowerBound].newIndex, count: newCount)
        var out: [String] = ["@@ -\(oldRange) +\(newRange) @@\n"]
        out.reserveCapacity(hunk.count + 1)
        for record in records[hunk] {
            let marker: Character
            switch record.kind {
            case .context: marker = " "
            case .removed: marker = "-"
            case .added: marker = "+"
            }
            out.append("\(marker)\(record.line.text)\n")
            if !record.line.terminated {
                out.append("\\ No newline at end of file\n")
            }
        }
        return out
    }

    /// git's `start,count`: counting starts at 1, an empty range is named by the line
    /// before it, and a single line is written without its count.
    private static func numbers(_ start: Int, count: Int) -> String {
        let first = count == 0 ? start : start + 1
        return count == 1 ? "\(first)" : "\(first),\(count)"
    }
}
