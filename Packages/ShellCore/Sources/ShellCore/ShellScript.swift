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

// MARK: - Pipes and redirects for the shims

/// How a `git`, `python3` or `pip` command combines with a pipe and output redirects.
///
/// The shims return what a command printed as one text, so the shell does the plumbing
/// itself: everything left of the first `|` runs through the shim and the right side reads
/// its output as standard input; `> file` and `>> file` write it into a file. `2>&1` is
/// accepted and changes nothing, since a shim's error output is already in that text.
/// Every other form is refused (`Unsupported`), so that nothing is silently dropped.
public enum ShimPlumbing {
    /// `> file` (created or truncated) or `>> file` (appended to); the name as written.
    public enum OutputRedirect: Equatable, Sendable {
        case create(String)
        case append(String)
    }

    public struct Parts: Equatable, Sendable {
        /// The command without its pipe and output redirects, trimmed.
        public var command: String
        /// What follows the first `|`, trimmed; `nil` without a pipe.
        public var pipeTo: String?
        /// Where the output goes; `nil` when it goes to the caller.
        public var output: OutputRedirect?
    }

    /// A form this shell does not implement for a shim.
    public enum Unsupported: Error, Equatable, Sendable {
        /// `< file`, `<<EOF`, `<&N`: standard input.
        case input
        /// `2> file`, `2>> file`: standard error on its own.
        case errorOutput
        /// `>&2`, `1>&2`, `3>&1`: a descriptor duplication other than `2>&1`.
        case duplication
        /// `|&`: a pipe that also carries standard error.
        case pipeAndErrors
        /// `&> file`, `&>> file`: output and errors into one file.
        case combined
        /// `>` with no file name.
        case missingTarget
    }

    /// Splits `text` (quotes and escapes honoured) into what the shim runs and where its
    /// output goes, or names the form that is not implemented.
    public static func split(_ text: String) -> Result<Parts, Unsupported> {
        let scalars = Array(text.unicodeScalars)

        // The pipe comes first: everything after it is the reader's, left as written.
        var quote: Unicode.Scalar? = nil
        var pipe: Int? = nil
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            if let active = quote {
                if c == "\\", active == "\"", i + 1 < scalars.count {
                    i += 2
                    continue
                }
                if c == active { quote = nil }
                i += 1
                continue
            }
            if c == "'" || c == "\"" {
                quote = c
            } else if c == "\\" {
                i += 2
                continue
            } else if c == "|" {
                if i + 1 < scalars.count, scalars[i + 1] == "&" { return .failure(.pipeAndErrors) }
                pipe = i
                break
            }
            i += 1
        }
        let leftEnd = pipe ?? scalars.count
        let right = pipe.map { stringFromScalars(scalars[($0 + 1)...]) } ?? ""

        // The output redirects of the left side.
        var command: [Unicode.Scalar] = []
        var output: OutputRedirect? = nil
        quote = nil
        i = 0
        while i < leftEnd {
            let c = scalars[i]
            if let active = quote {
                command.append(c)
                if c == "\\", active == "\"", i + 1 < leftEnd {
                    command.append(scalars[i + 1])
                    i += 2
                    continue
                }
                if c == active { quote = nil }
                i += 1
                continue
            }
            switch c {
            case "'", "\"":
                quote = c
                command.append(c)
                i += 1
            case "\\":
                command.append(c)
                if i + 1 < leftEnd { command.append(scalars[i + 1]) }
                i += (i + 1 < leftEnd) ? 2 : 1
            case "<":
                return .failure(.input)
            case "&":
                return .failure(.combined)
            case "1", "2":
                // A descriptor in front of `>`: at the start of the command or after whitespace.
                guard i + 1 < leftEnd, scalars[i + 1] == ">", i == 0 || isShellSpace(scalars[i - 1]) else {
                    command.append(c)
                    i += 1
                    continue
                }
                if i + 3 < leftEnd, scalars[i + 2] == "&", scalars[i + 3] == "1" {
                    // `2>&1` (and `1>&1`): nothing to do, a shim's text already holds both streams.
                    i += 4
                } else if c == "2" {
                    return .failure(.errorOutput)
                } else if i + 2 < leftEnd, scalars[i + 2] == "&" {
                    return .failure(.duplication)
                } else {
                    // `1>` is `>`: the digit is dropped, the next round reads the operator.
                    i += 1
                }
            case ">" where i + 1 < leftEnd && scalars[i + 1] == "=":
                // `>=` is a version requirement (`pip install a>=1`), not a redirect.
                command.append(c)
                i += 1
            case ">" where i + 1 < leftEnd && scalars[i + 1] == "&":
                return .failure(.duplication)
            case ">":
                let appending = i + 1 < leftEnd && scalars[i + 1] == ">"
                i += appending ? 2 : 1
                while i < leftEnd, scalars[i] == " " || scalars[i] == "\t" { i += 1 }
                guard let target = word(scalars, at: i, limit: leftEnd),
                      let name = WordSplitter.literal(target.text).first, !name.isEmpty else {
                    return .failure(.missingTarget)
                }
                output = appending ? .append(name) : .create(name)
                i = target.end
            default:
                command.append(c)
                i += 1
            }
        }
        let reader = right.trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(Parts(command: stringFromScalars(command[...]).trimmingCharacters(in: .whitespacesAndNewlines),
                              pipeTo: reader.isEmpty ? nil : reader,
                              output: output))
    }

    /// The word at `index`, up to whitespace or an operator, quotes and escapes honoured;
    /// `nil` when there is none before `limit`.
    private static func word(_ scalars: [Unicode.Scalar], at index: Int,
                             limit: Int) -> (text: String, end: Int)? {
        var i = index
        var quote: Unicode.Scalar? = nil
        var raw: [Unicode.Scalar] = []
        while i < limit {
            let c = scalars[i]
            if let active = quote {
                raw.append(c)
                if c == "\\", active == "\"", i + 1 < limit {
                    raw.append(scalars[i + 1])
                    i += 2
                    continue
                }
                if c == active { quote = nil }
                i += 1
                continue
            }
            if isShellSpace(c) || "<>&|;".unicodeScalars.contains(c) { break }
            if c == "\\", i + 1 < limit {
                raw.append(c)
                raw.append(scalars[i + 1])
                i += 2
                continue
            }
            if c == "'" || c == "\"" { quote = c }
            raw.append(c)
            i += 1
        }
        guard !raw.isEmpty else { return nil }
        return (stringFromScalars(raw[...]), i)
    }
}
