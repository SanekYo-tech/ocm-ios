import Foundation

/// Turns raw process output into something safe and bounded to show.
public enum OutputPolicy {
    /// Inserted by `cap` between the kept head and tail.
    public static let truncationMarker = "…[вывод обрезан: показаны начало и конец]"
    public static let defaultHead = 50_000
    public static let defaultTail = 550_000
    public static let binarySniffLimit = 8192

    /// Lossy UTF-8 decoding: invalid bytes become U+FFFD, never Latin-1.
    public static func decode(_ bytes: [UInt8]) -> String {
        String(decoding: bytes, as: UTF8.self)
    }

    /// The first `limit` bytes of `bytes`, cut on a UTF-8 character boundary so
    /// that no multi-byte character is split.
    public static func trimToScalarBoundary(_ bytes: [UInt8], limit: Int) -> [UInt8] {
        guard limit >= 0 else { return [] }
        guard limit < bytes.count else { return bytes }
        var cut = limit
        // Walk back over continuation bytes so the kept part does not end in
        // the middle of a sequence.
        while cut > 0, bytes[cut] & 0xC0 == 0x80 {
            cut -= 1
        }
        return Array(bytes[0..<cut])
    }

    /// Keeps the first `head` and the last `tail` characters when `text` is
    /// longer than their sum, separated by exactly one `truncationMarker`. The
    /// tail starts at a line boundary when possible.
    public static func cap(_ text: String, head: Int = defaultHead, tail: Int = defaultTail) -> String {
        let headLength = max(head, 0)
        let tailLength = max(tail, 0)
        guard text.count > headLength + tailLength else { return text }
        let tailStart = text.index(text.endIndex, offsetBy: -tailLength)
        var headText = String(text.prefix(headLength))
        var tailText = String(text.suffix(tailLength))
        // Only when the tail begins in the middle of a line, start it at the next line.
        if tailStart > text.startIndex,
           text[text.index(before: tailStart)] != "\n",
           let newline = tailText.firstIndex(of: "\n") {
            tailText = String(tailText[tailText.index(after: newline)...])
        }
        if !headText.hasSuffix("\n") {
            headText += "\n"
        }
        return headText + truncationMarker + "\n" + tailText
    }

    /// A NUL byte in the first `binarySniffLimit` bytes means binary output.
    public static func isBinary(_ bytes: [UInt8]) -> Bool {
        bytes.prefix(binarySniffLimit).contains(0)
    }

    public static func binaryNotice(count: Int) -> String {
        "[бинарный вывод: \(count) байт]"
    }

    /// Exactly one trailing newline for non-empty output; empty output stays empty.
    public static func normalize(_ text: String) -> String {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n")
        var end = unified.endIndex
        while end > unified.startIndex, unified[unified.index(before: end)] == "\n" {
            end = unified.index(before: end)
        }
        guard end > unified.startIndex else { return "" }
        return String(unified[..<end]) + "\n"
    }

    public static func timeoutNotice() -> String {
        "[команда остановлена по таймауту]"
    }

    public static func killedNotice() -> String {
        "[команда прервана]"
    }

    /// A command that ignored the stop for the whole grace period. It was left running on
    /// its own, cut off from the terminal, and the console moved on; its output is no longer
    /// shown. Said in place of the killed and timeout notices, which would promise a stop
    /// that did not happen.
    public static func abandonedNotice() -> String {
        "[команда не остановилась и продолжает работать в фоне, её вывод больше не показывается]"
    }

    /// Shortens `text` to at most `limit` characters by dropping its middle and
    /// inserting `marker` there. Nothing changes when it already fits.
    public static func truncateMiddle(_ text: String, limit: Int, marker: String) -> String {
        guard limit >= 0 else { return "" }
        guard text.count > limit else { return text }
        let keep = limit - marker.count
        guard keep > 0 else { return String(text.prefix(limit)) }
        let headCount = keep / 2
        let tailCount = keep - headCount
        return String(text.prefix(headCount)) + marker + String(text.suffix(tailCount))
    }

    /// stdout then stderr, each normalized, in that order.
    public static func combine(stdout: String, stderr: String) -> String {
        normalize(stdout) + normalize(stderr)
    }
}
