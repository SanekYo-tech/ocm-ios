import Foundation

/// A link reference definition: `[label]: destination "title"`.
///
/// `destination` and `title` have their backslash escapes resolved; entity references
/// are left as written (stage 2 decodes them together with the rest of the inline text).
public struct MarkdownReference: Equatable, Sendable {
    public var destination: String
    public var title: String?

    public init(destination: String, title: String? = nil) {
        self.destination = destination
        self.title = title
    }

    /// The key a label is stored under: case folded, with runs of whitespace collapsed
    /// to one space and the ends trimmed, so that `[FOO]` and `[foo]` are the same label.
    static func normalizeLabel(_ bytes: [UInt8]) -> String? {
        var kept: [UInt8] = []
        var pendingSpace = false
        var seenWord = false
        for byte in bytes {
            if MarkdownBytes.isWhitespace(byte) {
                if seenWord { pendingSpace = true }
                continue
            }
            if pendingSpace {
                kept.append(0x20)
                pendingSpace = false
            }
            kept.append(byte)
            seenWord = true
        }
        guard !kept.isEmpty else { return nil }
        return MarkdownBytes.decode(kept).folding(options: .caseInsensitive, locale: nil)
    }
}
