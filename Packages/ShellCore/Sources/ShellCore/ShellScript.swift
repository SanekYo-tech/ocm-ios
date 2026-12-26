/// What an invocation of `sh`, `bash`, `dash` or `zsh` asks to run.
public enum ShellScript: Equatable, Sendable {
    /// `-c "…"`: the text of the script.
    case inline(String)
    /// A script file, spelled as it was on the command line.
    case file(String)
    /// No script at all: an interactive shell.
    case interactive
    /// `-c` with nothing after it.
    case missingScript

    /// The shells whose scripts run on this shell rather than on a separate program.
    public static let names: Set<String> = ["sh", "bash", "dash", "zsh"]

    /// Reads `argv`, whose first word is the shell's own name.
    ///
    /// Options that only change how a script behaves (`-e`, `-x`, `-u`, `-l`, alone or bundled)
    /// are accepted and otherwise ignored: this shell has one behaviour. A `c` among the flags
    /// of one word means `-c`, and the word after it is the script. `-o` and `--rcfile` take
    /// an argument, which is skipped. The first word that is not an option names the file.
    public static func parse(_ argv: [String]) -> ShellScript {
        var index = 1
        while index < argv.count {
            let word = argv[index]
            if word == "--" {
                index += 1
                break
            }
            guard word.hasPrefix("-"), word.count > 1 else { break }
            if word.hasPrefix("--") {
                index += word == "--rcfile" ? 2 : 1
                continue
            }
            let flags = word.dropFirst()
            if flags == "o" {
                index += 2
                continue
            }
            if flags.contains("c") {
                guard index + 1 < argv.count else { return .missingScript }
                return .inline(argv[index + 1])
            }
            index += 1
        }
        return index < argv.count ? .file(argv[index]) : .interactive
    }

    /// The shell a pipeline ends with (`… | sh`, `… | bash -s`), or nil. Quotes and escapes
    /// are honoured, and `||` is not a pipe.
    public static func atPipeEnd(of text: String) -> String? {
        let characters = Array(text)
        var inSingle = false
        var inDouble = false
        var lastPipe: Int?
        var position = 0
        while position < characters.count {
            let character = characters[position]
            switch character {
            case "\\" where !inSingle:
                position += 2
                continue
            case "'" where !inDouble:
                inSingle.toggle()
            case "\"" where !inSingle:
                inDouble.toggle()
            case "|" where !inSingle && !inDouble:
                if position + 1 < characters.count, characters[position + 1] == "|" {
                    position += 1
                } else {
                    lastPipe = position
                }
            default:
                break
            }
            position += 1
        }
        guard let pipe = lastPipe else { return nil }
        func isSpace(_ character: Character) -> Bool {
            character == " " || character == "\t" || character == "\n"
        }
        let rest = characters[(pipe + 1)...].drop { isSpace($0) }.prefix { !isSpace($0) }
        let word = String(rest)
        return names.contains(word) ? word : nil
    }
}
