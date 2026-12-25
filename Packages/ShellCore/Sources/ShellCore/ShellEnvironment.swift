import Foundation

/// Shell variables and process facts exposed through `$…` expansion.
///
/// A plain value type: nothing here talks to the operating system. The caller
/// injects the pid, the home directory and whatever else the shell should know.
/// Mutating `variables` (or the subscript) is what `export` does.
public struct ShellEnvironment: Sendable, Equatable {
    /// Shell variables, keyed by name.
    public var variables: [String: String]
    /// Status of the most recently executed command (`$?`).
    public var lastStatus: Int32
    /// Process id of the shell (`$$`).
    public var pid: Int32
    /// Positional parameters (`$0`…`$9`), empty by default.
    public var positional: [String]
    /// Home directory: backs `$HOME` when `variables["HOME"]` is unset, and `~`.
    public var home: String

    public init(variables: [String: String] = [:],
                lastStatus: Int32 = ExitStatus.ok,
                pid: Int32 = 0,
                positional: [String] = [],
                home: String = "") {
        self.variables = variables
        self.lastStatus = lastStatus
        self.pid = pid
        self.positional = positional
        self.home = home
    }

    /// Variable lookup. `HOME` falls back to `home` when it is not set explicitly.
    public subscript(name: String) -> String? {
        get {
            if let value = variables[name] { return value }
            return name == "HOME" ? home : nil
        }
        set {
            variables[name] = newValue
        }
    }

    /// Expands a `$name` reference: `?` (last status), `$` (pid), single digits
    /// (positional parameters) and plain variable names.
    public func expand(_ name: String) -> String {
        switch name {
        case "?":
            return String(lastStatus)
        case "$":
            return String(pid)
        default:
            if name.count == 1,
               let digit = name.unicodeScalars.first,
               isASCIIDigit(digit),
               let position = Int(name),
               position < positional.count {
                return positional[position]
            }
            return self[name] ?? ""
        }
    }

    /// `export name value`.
    public mutating func export(_ name: String, _ value: String) {
        variables[name] = value
    }
}

/// The facts `uname` and `id` report. Everything is injected: ShellCore never
/// calls `uname(2)`, `getuid(2)` or `ProcessInfo` itself.
public struct SystemInfo: Sendable, Equatable {
    public var userName: String
    public var groupName: String
    public var uid: Int32
    public var gid: Int32
    public var nodeName: String
    public var kernelRelease: String
    public var kernelVersion: String
    public var machine: String
    public var osVersion: String

    public init(userName: String,
                groupName: String,
                uid: Int32,
                gid: Int32,
                nodeName: String,
                kernelRelease: String,
                kernelVersion: String,
                machine: String,
                osVersion: String) {
        self.userName = userName
        self.groupName = groupName
        self.uid = uid
        self.gid = gid
        self.nodeName = nodeName
        self.kernelRelease = kernelRelease
        self.kernelVersion = kernelVersion
        self.machine = machine
        self.osVersion = osVersion
    }

    /// What a current iPhone reports. Use as-is or override the fields with
    /// live syscall data before building a `ShellContext`.
    public static let iPhone = SystemInfo(userName: "mobile",
                                          groupName: "mobile",
                                          uid: 501,
                                          gid: 501,
                                          nodeName: "iPhone",
                                          kernelRelease: "24.6.0",
                                          kernelVersion: "Darwin Kernel Version 24.6.0",
                                          machine: "arm64",
                                          osVersion: "iOS 18.6")
}

/// Everything a builtin needs to run: where the shell is, where it may go,
/// what it knows about the system and how it touches files.
///
/// `workspace` is the sandbox root. The caller should also use it as `$HOME`
/// (the default environment does), so `cd` with no argument lands there.
public struct ShellContext: Sendable {
    /// Current directory (logical path, symlinks not resolved).
    public var cwd: URL
    /// Directory `cd -` returns to.
    public var previousCwd: URL?
    /// Sandbox root.
    public let workspace: URL
    public var environment: ShellEnvironment
    public let system: SystemInfo
    /// File system access; swap for a fake in tests.
    public var fs: any ShellFileSystem

    public init(cwd: URL? = nil,
                workspace: URL,
                environment: ShellEnvironment? = nil,
                system: SystemInfo,
                fs: any ShellFileSystem = FileManagerFileSystem()) {
        self.workspace = workspace
        self.cwd = cwd ?? workspace
        self.previousCwd = nil
        self.environment = environment ?? ShellEnvironment(home: PathResolver.normalize(workspace.path))
        self.system = system
        self.fs = fs
    }

    /// The environment as seen by the command being run: `$PWD` and `$OLDPWD`
    /// track the shell's directories.
    public var expansionEnvironment: ShellEnvironment {
        var env = environment
        env.variables["PWD"] = PathResolver.normalize(cwd.path)
        if let previous = previousCwd {
            env.variables["OLDPWD"] = PathResolver.normalize(previous.path)
        }
        return env
    }

    /// Splits and expands a command's arguments against this context.
    public func arguments(_ text: String, expandTilde: Bool = false) -> [String] {
        WordSplitter.argv(text, environment: expansionEnvironment, expandTilde: expandTilde)
    }
}
