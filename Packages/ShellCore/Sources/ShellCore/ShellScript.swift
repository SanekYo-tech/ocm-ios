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
}
