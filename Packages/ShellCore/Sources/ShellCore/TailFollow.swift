/// The `tail` this shell runs itself: `tail -f FILE` and `tail -F FILE`, with `-n N`.
///
/// A program that waits for a file to change cannot be stopped once it runs: its thread
/// waits in kevent(), which is neither a cancellation point nor moved by a signal. Followed
/// here instead, it looks at the job between short sleeps and ends the moment it is told to.
public struct TailFollow: Equatable, Sendable {
    public let file: String
    /// How many lines are shown before the following starts; 10, as in tail.
    public let lines: Int

    public init(file: String, lines: Int) {
        self.file = file
        self.lines = lines
    }

    /// `nil` for everything else: other options, several files, or no `-f` at all belong to
    /// the real `tail`. `argv[0]` is the command's name.
    public static func parse(_ argv: [String]) -> TailFollow? {
        guard argv.first == "tail" else { return nil }
        var follow = false
        var count: Int?
        var operands: [String] = []
        var optionsEnded = false
        var index = 1
        while index < argv.count {
            let word = argv[index]
            if optionsEnded || !word.hasPrefix("-") || word == "-" {
                operands.append(word)
            } else if word == "--" {
                optionsEnded = true
            } else if word == "-f" || word == "-F" || word == "--follow" || word == "--follow=name" {
                follow = true
            } else if word == "-n" || word == "--lines" {
                index += 1
                guard index < argv.count, let value = lineCount(argv[index]) else { return nil }
                count = value
            } else if word.hasPrefix("--lines=") {
                guard let value = lineCount(String(word.dropFirst("--lines=".count))) else { return nil }
                count = value
            } else if word.hasPrefix("-n") {
                guard let value = lineCount(String(word.dropFirst(2))) else { return nil }
                count = value
            } else if word.count > 1, word.dropFirst().allSatisfy({ $0 == "f" || $0 == "F" || $0 == "q" }) {
                // Bundled flags: `-fq`, `-Fq`. `-q` is accepted and means nothing for one file.
                follow = word.contains("f") || word.contains("F")
            } else {
                return nil
            }
            index += 1
        }
        guard follow, operands.count == 1, let file = operands.first, !file.isEmpty else { return nil }
        return TailFollow(file: file, lines: count ?? 10)
    }

    /// `-n 5` and `-n -5` both show the last five lines. `-n +5` (everything from the fifth
    /// line on) is left to the real tail.
    private static func lineCount(_ text: String) -> Int? {
        var digits = Substring(text)
        if digits.hasPrefix("-") { digits = digits.dropFirst() }
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }
}
