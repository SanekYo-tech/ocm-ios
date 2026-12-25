import Foundation

/// Outcome of a builtin command.
public struct BuiltinResult: Sendable, Equatable {
    public var status: Int32
    /// Text to show, with its trailing newline.
    public var output: String
    /// `true` when `output` is standard output; `false` when it is an error message (stderr).
    public var stdoutOnly: Bool
    /// The runner must stop the script after this command (`exit`).
    public var shouldExit: Bool

    public init(status: Int32,
                output: String = "",
                stdoutOnly: Bool = true,
                shouldExit: Bool = false) {
        self.status = status
        self.output = output
        self.stdoutOnly = stdoutOnly
        self.shouldExit = shouldExit
    }

    /// Successful output on stdout.
    public static func stdout(_ text: String) -> BuiltinResult {
        BuiltinResult(status: ExitStatus.ok, output: text)
    }

    /// An error message on stderr.
    public static func stderr(_ text: String, status: Int32 = ExitStatus.general) -> BuiltinResult {
        BuiltinResult(status: status, output: text, stdoutOnly: false)
    }

    /// A request to stop the script with `status`.
    public static func exiting(_ status: Int32) -> BuiltinResult {
        BuiltinResult(status: status, shouldExit: true)
    }
}

/// One builtin command: its name and its implementation.
public struct Builtin {
    public let name: String
    private let handler: ([String], inout ShellContext) -> BuiltinResult

    public init(name: String, handler: @escaping ([String], inout ShellContext) -> BuiltinResult) {
        self.name = name
        self.handler = handler
    }

    /// Runs the builtin. `argv[0]` is the command name. Afterwards
    /// `context.environment.lastStatus` holds `result.status`, so `$?` works
    /// whether or not the caller records statuses itself.
    public func run(_ argv: [String], context: inout ShellContext) -> BuiltinResult {
        let result = handler(argv, &context)
        context.environment.lastStatus = result.status
        return result
    }
}

/// Dispatcher for the commands implemented in Swift.
public enum Builtins {
    /// Every builtin, including `ls`'s siblings that only exist here.
    public static let all: [Builtin] = [
        Builtin(name: "cd", handler: Builtins.runCd),
        Builtin(name: "pwd", handler: Builtins.runPwd),
        Builtin(name: "echo", handler: Builtins.runEcho),
        Builtin(name: "uname", handler: Builtins.runUname),
        Builtin(name: "id", handler: Builtins.runId),
        Builtin(name: "true", handler: Builtins.runTrue),
        Builtin(name: "false", handler: Builtins.runFalse),
        Builtin(name: "exit", handler: Builtins.runExit),
        Builtin(name: ":", handler: Builtins.runTrue),
    ]

    private static let byName = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

    /// The builtin called `name`, or `nil`. `ls` is not here: see `LsBuiltin`.
    public static func lookup(name: String) -> Builtin? {
        byName[name]
    }

    /// `true` when the runner should execute `command` as a builtin.
    ///
    /// A pipe or redirect means the external executor must handle the command,
    /// even for `echo`, `pwd`, `uname` and `id`: `echo x > f` has to write the
    /// file, which the builtin cannot do.
    public static func canHandle(_ command: ShellCommand) -> Bool {
        if command.hasPipe || command.hasRedirect { return false }
        if command.name.isEmpty {
            // `FOO=bar` on its own is an export, handled by `run`.
            return !command.assignments.isEmpty
        }
        return lookup(name: command.name) != nil
    }

    /// Runs `command` as a builtin with its arguments split and expanded
    /// against `context`. `nil` when the command name is not a builtin.
    ///
    /// Leading `NAME=value` words are not arguments: they set variables for
    /// this command only, and persist when the command consists of them alone
    /// (`FOO=bar`), as in a shell.
    public static func run(_ command: ShellCommand, context: inout ShellContext) -> BuiltinResult? {
        let assignments = command.assignments
        if command.name.isEmpty {
            guard !assignments.isEmpty else { return nil }
            for assignment in assignments {
                let value = WordSplitter.argv(assignment.value, environment: context.environment).first ?? ""
                context.environment[assignment.name] = value
            }
            context.environment.lastStatus = ExitStatus.ok
            return BuiltinResult(status: ExitStatus.ok)
        }
        guard let builtin = lookup(name: command.name) else { return nil }
        if assignments.isEmpty {
            let argv = context.arguments(command.textWithoutAssignments)
            return builtin.run(argv, context: &context)
        }
        var previous: [String: String] = [:]
        var added: Set<String> = []
        for assignment in assignments {
            let value = WordSplitter.argv(assignment.value, environment: context.environment).first ?? ""
            if let existing = context.environment.variables[assignment.name] {
                previous[assignment.name] = existing
            } else {
                added.insert(assignment.name)
            }
            context.environment[assignment.name] = value
        }
        // Arguments are expanded with the assignments in effect (`echo $FOO`).
        let argv = context.arguments(command.textWithoutAssignments)
        let result = builtin.run(argv, context: &context)
        for (name, value) in previous {
            context.environment.variables[name] = value
        }
        for name in added {
            context.environment.variables[name] = nil
        }
        return result
    }

    // MARK: cd

    private static func runCd(_ argv: [String], _ context: inout ShellContext) -> BuiltinResult {
        let args = Array(argv.dropFirst())
        if args.count > 1 {
            return .stderr("cd: too many arguments\n")
        }
        guard let argument = args.first else {
            let workspace = PathResolver.normalize(context.workspace.path)
            return changeDirectory(to: workspace, context: &context)
        }
        if argument == "-" {
            guard let previous = context.previousCwd else {
                return .stderr("cd: OLDPWD not set\n")
            }
            let current = context.cwd
            context.previousCwd = current
            context.cwd = previous
            return .stdout(PathResolver.normalize(previous.path) + "\n")
        }
        // `~` is normally expanded by the caller; accept it unexpanded too.
        let home = context.environment.home.isEmpty
            ? PathResolver.normalize(context.workspace.path)
            : context.environment.home
        let target = expandingTilde(argument, home: home)
        if target.isEmpty {
            return .stdout("") // `cd ""` is a no-op
        }
        return changeDirectory(to: target, context: &context)
    }

    private static func changeDirectory(to target: String, context: inout ShellContext) -> BuiltinResult {
        let fs = context.fs
        let workspace = context.workspace
        let cwd = context.cwd
        guard let resolved = PathResolver.resolve(target, root: workspace, base: cwd, fs: fs) else {
            return .stderr("cd: outside workspace\n")
        }
        if !fs.isDirectory(resolved) {
            if fs.exists(resolved) {
                return .stderr("cd: not a directory\n")
            }
            return .stderr("cd: no such directory\n")
        }
        // Keep the logical path (`cd link` leaves `$PWD` ending in `link`);
        // fall back to the physical path when it would leave the workspace.
        let logical = PathResolver.logicalURL(target, root: workspace, base: cwd)
        context.previousCwd = cwd
        context.cwd = PathResolver.isLexicallyInside(logical, root: workspace) ? logical : resolved
        return .stdout("")
    }

    /// `~` and `~/x` become `home` and `home/x`; anything else is returned as is.
    static func expandingTilde(_ raw: String, home: String) -> String {
        if raw == "~" { return home }
        guard raw.hasPrefix("~/") else { return raw }
        var base = home
        while base.count > 1, base.hasSuffix("/") {
            base.removeLast()
        }
        return base + "/" + String(raw.dropFirst(2))
    }

    // MARK: pwd

    private static func runPwd(_ argv: [String], _ context: inout ShellContext) -> BuiltinResult {
        var physical = false
        for argument in argv.dropFirst() {
            switch argument {
            case "-P":
                physical = true
            case "-L":
                physical = false
            case "--":
                break
            default:
                if argument.hasPrefix("-"), argument.count > 1 {
                    return .stderr("pwd: invalid option -- '\(argument.dropFirst())'\n")
                }
            }
        }
        let url = physical ? PathResolver.resolvingSymlinks(context.cwd, fs: context.fs) : context.cwd
        return .stdout(PathResolver.normalize(url.path) + "\n")
    }

    // MARK: echo

    private static func runEcho(_ argv: [String], _ context: inout ShellContext) -> BuiltinResult {
        var newline = true
        var interpret = false
        var endOfOptions = false
        var words: [String] = []
        for argument in argv.dropFirst() {
            if endOfOptions {
                words.append(argument)
                continue
            }
            if argument == "--" {
                endOfOptions = true
                continue
            }
            if isEchoOption(argument) {
                for flag in argument.dropFirst() {
                    if flag == "n" { newline = false }
                    if flag == "e" { interpret = true }
                    if flag == "E" { interpret = false }
                }
                continue
            }
            // Options end at the first ordinary word, as in bash.
            words.append(argument)
            endOfOptions = true
        }
        var text = words.joined(separator: " ")
        if interpret {
            text = interpretEscapes(text)
        }
        return .stdout(text + (newline ? "\n" : ""))
    }

    /// `-n`, `-e`, `-E` in any combination (`-ne`); `-x` is an ordinary word.
    private static func isEchoOption(_ argument: String) -> Bool {
        guard argument.hasPrefix("-"), argument.count > 1 else { return false }
        return argument.dropFirst().allSatisfy { $0 == "n" || $0 == "e" || $0 == "E" }
    }

    /// `echo -e` escapes: `\n \t \r \\ \a \b \f \v \e \0NNN \xHH \uHHHH`.
    /// An unknown escape is left as written.
    private static func interpretEscapes(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            guard c == "\\", i + 1 < scalars.count else {
                output.append(c)
                i += 1
                continue
            }
            let e = scalars[i + 1]
            switch e {
            case "n":
                output.append("\n")
                i += 2
            case "t":
                output.append("\t")
                i += 2
            case "r":
                output.append("\r")
                i += 2
            case "\\":
                output.append("\\")
                i += 2
            case "a":
                output.append("\u{07}")
                i += 2
            case "b":
                output.append("\u{08}")
                i += 2
            case "f":
                output.append("\u{0C}")
                i += 2
            case "v":
                output.append("\u{0B}")
                i += 2
            case "e":
                output.append("\u{1B}")
                i += 2
            case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9":
                // `\NNN` / `\0NNN`: one to three octal digits.
                var value: UInt32 = 0
                var digits = 0
                var next = i + 1
                while next < scalars.count, digits < 3, let digit = digitValue(scalars[next], radix: 8) {
                    value = value * 8 + digit
                    digits += 1
                    next += 1
                }
                if let scalar = Unicode.Scalar(value) {
                    output.append(scalar)
                    i = next
                } else {
                    output.append(c)
                    i += 1
                }
            case "x", "u":
                if let escape = numericEscape(scalars, at: i, radix: 16, maxLength: e == "x" ? 2 : 4) {
                    output.append(escape.scalar)
                    i = escape.next
                } else {
                    output.append(c)
                    i += 1
                }
            default:
                output.append(c)
                i += 1
            }
        }
        return String(output)
    }

    /// `\xHH` and `\uHHHH`; the digits start right after the two-character marker.
    private static func numericEscape(_ scalars: [Unicode.Scalar], at start: Int, radix: UInt32, maxLength: Int) -> (scalar: Unicode.Scalar, next: Int)? {
        var value: UInt32 = 0
        var digits = 0
        var i = start + 2
        while i < scalars.count, digits < maxLength, let digit = digitValue(scalars[i], radix: radix) {
            value = value * radix + digit
            digits += 1
            i += 1
        }
        guard digits > 0, let scalar = Unicode.Scalar(value) else { return nil }
        return (scalar, i)
    }

    private static func digitValue(_ scalar: Unicode.Scalar, radix: UInt32) -> UInt32? {
        let value = scalar.value
        if value >= 0x30, value <= 0x39 {
            return value - 0x30
        }
        guard radix == 16 else { return nil }
        if value >= 0x61, value <= 0x66 {
            return value - 0x61 + 10
        }
        if value >= 0x41, value <= 0x46 {
            return value - 0x41 + 10
        }
        return nil
    }

    // MARK: uname

    private static func runUname(_ argv: [String], _ context: inout ShellContext) -> BuiltinResult {
        var flags = Set<Character>()
        for argument in argv.dropFirst() {
            if argument == "--" { break }
            guard argument.hasPrefix("-"), argument.count > 1 else { continue }
            for flag in argument.dropFirst() {
                guard "snrvmpa".contains(flag) else {
                    return .stderr("uname: invalid option -- '\(flag)'\n")
                }
                flags.insert(flag)
            }
        }
        let system = context.system
        if flags.contains("a") {
            return .stdout("Darwin \(system.nodeName) \(system.kernelRelease) \(system.kernelVersion) \(system.machine) \(system.osVersion)\n")
        }
        if flags.isEmpty {
            return .stdout("Darwin\n")
        }
        var parts: [String] = []
        if flags.contains("s") { parts.append("Darwin") }
        if flags.contains("n") { parts.append(system.nodeName) }
        if flags.contains("r") { parts.append(system.kernelRelease) }
        if flags.contains("v") { parts.append(system.kernelVersion) }
        if flags.contains("m") || flags.contains("p") { parts.append(system.machine) }
        return .stdout(parts.joined(separator: " ") + "\n")
    }

    // MARK: id

    private static func runId(_ argv: [String], _ context: inout ShellContext) -> BuiltinResult {
        var wantUser = false
        var wantGroup = false
        var names = false
        for argument in argv.dropFirst() {
            if argument == "--" { break }
            guard argument.hasPrefix("-"), argument.count > 1 else { continue }
            for flag in argument.dropFirst() {
                switch flag {
                case "u":
                    wantUser = true
                case "g":
                    wantGroup = true
                case "n":
                    names = true
                default:
                    return .stderr("id: invalid option -- '\(flag)'\n")
                }
            }
        }
        let system = context.system
        if wantUser {
            return .stdout((names ? system.userName : String(system.uid)) + "\n")
        }
        if wantGroup {
            return .stdout((names ? system.groupName : String(system.gid)) + "\n")
        }
        return .stdout("uid=\(system.uid)(\(system.userName)) gid=\(system.gid)(\(system.groupName))\n")
    }

    // MARK: true / false / exit / :

    private static func runTrue(_ argv: [String], _ context: inout ShellContext) -> BuiltinResult {
        .stdout("")
    }

    private static func runFalse(_ argv: [String], _ context: inout ShellContext) -> BuiltinResult {
        BuiltinResult(status: ExitStatus.general)
    }

    private static func runExit(_ argv: [String], _ context: inout ShellContext) -> BuiltinResult {
        guard let argument = argv.dropFirst().first else {
            return .exiting(context.environment.lastStatus)
        }
        guard let value = Int32(argument.trimmingCharacters(in: .whitespaces)) else {
            return BuiltinResult(status: ExitStatus.usage,
                                 output: "exit: \(argument): numeric argument required\n",
                                 stdoutOnly: false,
                                 shouldExit: true)
        }
        return .exiting((value % 256 + 256) % 256)
    }
}
