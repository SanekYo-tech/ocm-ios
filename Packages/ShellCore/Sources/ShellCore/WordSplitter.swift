/// Splits a command into words, removing quotes and applying `$…` expansion
/// in a single pass (POSIX-style, no word splitting after expansion).
///
/// A `$(…)`, `` `…` `` or `$((…))` that is still in the text is kept as written:
/// the runner expands it before the text gets here.
public enum WordSplitter {
    /// Splits `text` into words. `wasQuoted` is `true` when any character of
    /// the word came from quotes or a backslash escape, which is how a caller
    /// tells `*.txt` (to be globbed) from `"*.txt"` (literal).
    public static func split(_ text: String,
                             environment: ShellEnvironment,
                             expandTilde: Bool = false) -> [(value: String, wasQuoted: Bool)] {
        scan(text, environment: environment, expandTilde: expandTilde)
    }

    /// The argument vector of `text` (command name included).
    ///
    /// `expandTilde` turns a leading `~` / `~/…` into `environment.home`;
    /// enable it for path arguments of `cd` and `ls`.
    public static func argv(_ text: String,
                            environment: ShellEnvironment,
                            expandTilde: Bool = false) -> [String] {
        scan(text, environment: environment, expandTilde: expandTilde).map { $0.value }
    }

    /// Splits without expansion (`$` and `~` stay literal); used for command names.
    static func literal(_ text: String) -> [String] {
        scan(text, environment: nil, expandTilde: false).map { $0.value }
    }

    private static func scan(_ text: String,
                             environment: ShellEnvironment?,
                             expandTilde: Bool) -> [(value: String, wasQuoted: Bool)] {
        let scalars = Array(text.unicodeScalars)
        var words: [(value: String, wasQuoted: Bool)] = []
        var value: [Unicode.Scalar] = []
        var quoted = false

        func flush() {
            // An unquoted word that expanded to nothing (`$UNSET`) disappears;
            // an empty quoted word (`""`) is kept.
            if quoted || !value.isEmpty {
                words.append((stringFromScalars(value[...]), quoted))
            }
            value = []
            quoted = false
        }

        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            if isShellSpace(c) {
                flush()
                i += 1
                continue
            }
            if c == "'" {
                quoted = true
                i += 1
                while i < scalars.count, scalars[i] != "'" {
                    value.append(scalars[i])
                    i += 1
                }
                if i < scalars.count { i += 1 }
                continue
            }
            if c == "\"" {
                quoted = true
                i += 1
                while i < scalars.count {
                    let d = scalars[i]
                    if d == "\"" {
                        i += 1
                        break
                    }
                    if d == "\\" {
                        if i + 1 < scalars.count {
                            let e = scalars[i + 1]
                            if e == "$" || e == "`" || e == "\"" || e == "\\" {
                                value.append(e)
                                i += 2
                                continue
                            }
                            if e == "\n" {
                                i += 2
                                continue
                            }
                        }
                        // Any other backslash stays.
                        value.append(d)
                        i += 1
                        continue
                    }
                    // `$(…)` and `` `…` `` inside double quotes are kept as a whole.
                    if let end = Substitution.spanEnd(scalars, at: i) {
                        value.append(contentsOf: scalars[i..<end])
                        i = end
                        continue
                    }
                    if d == "$", let env = environment,
                       expand(scalars, at: &i, into: &value, environment: env) {
                        continue
                    }
                    value.append(d)
                    i += 1
                }
                continue
            }
            if c == "\\" {
                quoted = true
                if i + 1 < scalars.count {
                    if scalars[i + 1] != "\n" {
                        value.append(scalars[i + 1])
                    }
                    i += 2
                } else {
                    value.append(c)
                    i += 1
                }
                continue
            }
            if let end = Substitution.spanEnd(scalars, at: i) {
                value.append(contentsOf: scalars[i..<end])
                i = end
                continue
            }
            if c == "$" {
                if let env = environment, expand(scalars, at: &i, into: &value, environment: env) {
                    continue
                }
                value.append(c)
                i += 1
                continue
            }
            if c == "~", expandTilde, value.isEmpty, !quoted, let env = environment {
                var j = i + 1
                while j < scalars.count,
                      scalars[j] != "/",
                      !isShellSpace(scalars[j]),
                      scalars[j] != "\"",
                      scalars[j] != "'",
                      scalars[j] != "\\",
                      scalars[j] != "$" {
                    j += 1
                }
                if j == i + 1 {
                    // Bare `~` (optionally followed by `/…`). `~user` is not
                    // supported and stays literal.
                    var home = env.home
                    while home.count > 1, home.hasSuffix("/") {
                        home.removeLast()
                    }
                    value.append(contentsOf: home.unicodeScalars)
                    i = j
                    continue
                }
            }
            value.append(c)
            i += 1
        }
        flush()
        return words
    }

    /// Expands the `$…` sequence that starts at `scalars[index] == "$"`.
    /// Returns `false` and leaves `index` alone when the `$` is literal.
    private static func expand(_ scalars: [Unicode.Scalar],
                               at index: inout Int,
                               into value: inout [Unicode.Scalar],
                               environment: ShellEnvironment) -> Bool {
        guard index + 1 < scalars.count else { return false }
        let c = scalars[index + 1]
        var name = ""
        var next = index + 2
        if c == "{" {
            var end = index + 2
            while end < scalars.count, scalars[end] != "}" {
                end += 1
            }
            // An unterminated `${` stays literal.
            guard end < scalars.count else { return false }
            name = stringFromScalars(scalars[(index + 2)..<end])
            next = end + 1
        } else if c == "?" {
            name = "?"
        } else if c == "$" {
            name = "$"
        } else if isASCIIDigit(c) {
            name = String(c)
        } else if isNameStart(c) {
            var end = index + 1
            while end < scalars.count, isNameChar(scalars[end]) {
                end += 1
            }
            name = stringFromScalars(scalars[(index + 1)..<end])
            next = end
        } else {
            return false
        }
        value.append(contentsOf: environment.expand(name).unicodeScalars)
        index = next
        return true
    }
}
