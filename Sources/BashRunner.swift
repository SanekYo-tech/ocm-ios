import Foundation
import BashCore
import ShellCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// The iOS platform seams of BashCore: the spawner (app commands first, ios_system for the
// rest), the file system confined to the app workspace and the host facts.

// MARK: - POSIX helpers

enum AppPOSIX {
    static func close(_ fd: Int32) {
        guard fd >= 0 else { return }
        #if canImport(Darwin)
        _ = Darwin.close(fd)
        #elseif canImport(Glibc)
        _ = Glibc.close(fd)
        #endif
    }

    static func readSome(_ fd: Int32, _ buffer: inout [UInt8], _ count: Int) -> Int {
        buffer.withUnsafeMutableBytes { raw -> Int in
            #if canImport(Darwin)
            return Darwin.read(fd, raw.baseAddress, count)
            #elseif canImport(Glibc)
            return Glibc.read(fd, raw.baseAddress, count)
            #endif
        }
    }

    static func write(_ fd: Int32, _ bytes: [UInt8], offset: Int, count: Int) -> Int {
        bytes.withUnsafeBytes { raw -> Int in
            #if canImport(Darwin)
            return Darwin.write(fd, raw.baseAddress!.advanced(by: offset), count)
            #elseif canImport(Glibc)
            return Glibc.write(fd, raw.baseAddress!.advanced(by: offset), count)
            #endif
        }
    }

    static func open(_ path: String, _ flags: Int32, _ mode: mode_t = 0) -> Int32 {
        path.withCString { pointer -> Int32 in
            #if canImport(Darwin)
            return Darwin.open(pointer, flags, mode)
            #elseif canImport(Glibc)
            return Glibc.open(pointer, flags, mode)
            #endif
        }
    }

    static func makePipe() -> (read: Int32, write: Int32)? {
        var fds: [Int32] = [0, 0]
        let result: Int32
        #if canImport(Darwin)
        result = pipe(&fds)
        #elseif canImport(Glibc)
        result = pipe(&fds)
        #endif
        guard result == 0 else { return nil }
        return (fds[0], fds[1])
    }

    /// Reads until EOF (or error); used for a non-interactive standard input.
    static func readAll(_ fd: Int32) -> [UInt8] {
        guard fd >= 0 else { return [] }
        var result: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = readSome(fd, &buffer, buffer.count)
            if count > 0 {
                result.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                break
            } else if errno != EINTR {
                break
            }
        }
        return result
    }
}

@discardableResult
func appWriteAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
    guard fd >= 0 else { return false }
    var offset = 0
    while offset < bytes.count {
        let written = AppPOSIX.write(fd, bytes, offset: offset, count: bytes.count - offset)
        if written < 0 {
            if errno == EINTR { continue }
            return false
        }
        if written == 0 { return false }
        offset += written
    }
    return true
}

func appWriteString(_ fd: Int32, _ text: String) {
    _ = appWriteAll(fd, Array(text.utf8))
}

func appDupOrNull(_ fd: Int32, read: Bool) -> Int32 {
    if fd >= 0 {
        let copy = dup(fd)
        if copy >= 0 { return copy }
    }
    return AppPOSIX.open("/dev/null", read ? O_RDONLY : O_WRONLY, mode_t(0o600))
}

/// A single-quoted word the git and python shims split back into the exact argument.
func shimQuote(_ argument: String) -> String {
    return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

// MARK: - Commands owned by the app

enum BashAppCommands {
    static let python: Set<String> = ["python", "python3", "python3.13"]
    static let pip: Set<String> = ["pip", "pip3"]
    static let shells: Set<String> = ["sh", "bash", "dash", "zsh"]
    /// `nc`, `sleep`, `which`, `tail -f` and the shells run here; plain `tail` goes to ios_system.
    static let owned: Set<String> = ["tail", "nc", "sleep", "which"]

    static func isPython(_ name: String) -> Bool {
        if python.contains(name) { return true }
        guard name.hasPrefix("python3."), name.count > "python3.".count else { return false }
        return name.dropFirst("python3.".count).allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func isAppCommand(_ name: String) -> Bool {
        return isPython(name) || pip.contains(name) || shells.contains(name)
            || owned.contains(name) || name == "git"
    }
}

// MARK: - Host facts

struct BashAppHostFacts: BashHostFacts {
    let environment: [(String, String)]
    let homeDirectory: String
    let userName: String
    let hostName: String
    let processIdentifier: Int32

    init(environment: [(String, String)], homeDirectory: String) {
        self.environment = environment
        self.homeDirectory = homeDirectory
        self.userName = ProcessInfo.processInfo.environment["USER"] ?? "mobile"
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, buffer.count) == 0 {
            self.hostName = String(cString: buffer)
        } else {
            self.hostName = "localhost"
        }
        self.processIdentifier = getpid()
    }

    func terminalSize() -> (columns: Int, rows: Int)? { return nil }

    /// The environment external commands see: ios_system's table without its synthetic
    /// ROWS/RANDOM/COLUMNS/LINES entries, with HOME and PWD set for this job.
    static func current(startDirectory: String) -> BashAppHostFacts {
        var variables = OCMShellEnvironment()
        for key in ["ROWS", "RANDOM", "COLUMNS", "LINES"] {
            variables.removeValue(forKey: key)
        }
        let workspace = AgentPaths.workspace.path
        variables["HOME"] = workspace
        variables["PWD"] = startDirectory
        let sorted = variables.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
        return BashAppHostFacts(environment: sorted, homeDirectory: workspace)
    }

    /// Facts for a nested shell (`bash -c`): its exported environment is the request's.
    static func from(environment: [String], startDirectory: String) -> BashAppHostFacts {
        var variables: [String: String] = [:]
        for entry in environment {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            let name = String(entry[..<equals])
            guard !name.isEmpty else { continue }
            variables[name] = String(entry[entry.index(after: equals)...])
        }
        let workspace = AgentPaths.workspace.path
        if variables["HOME"] == nil { variables["HOME"] = workspace }
        variables["PWD"] = startDirectory
        let sorted = variables.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
        return BashAppHostFacts(environment: sorted, homeDirectory: workspace)
    }
}

// MARK: - File system

/// The app workspace as the shell sees it. Everything inside the workspace behaves like the
/// local file system; paths outside it (or resolving outside through `..` or a symlink) do
/// not exist. Commands ios_system provides are resolved through `commandPath`.
struct BashAppFileSystem: BashFileSystem, Sendable {
    let root: String

    init(root: String = AgentPaths.workspace.path) {
        self.root = root
    }

    /// The real path for a shell path confined to the workspace, or nil.
    private func confined(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let standard = URL(fileURLWithPath: path).standardizedFileURL.path
        let workspace = URL(fileURLWithPath: root).standardizedFileURL.path
        var spellings = [workspace]
        if workspace.hasPrefix("/private/") {
            spellings.append(String(workspace.dropFirst("/private".count)))
        } else {
            spellings.append("/private" + workspace)
        }
        let inside = spellings.contains { standard == $0 || standard.hasPrefix($0 + "/") }
        guard inside else { return nil }
        guard let url = AgentPaths.resolve(path) else { return nil }
        return url.path
    }

    func exists(_ path: String) -> Bool {
        guard let fsPath = confined(path) else { return false }
        var info = stat()
        return lstat(fsPath, &info) == 0
    }

    func isDirectory(_ path: String) -> Bool {
        guard let fsPath = confined(path) else { return false }
        var info = stat()
        return stat(fsPath, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    func isExecutable(_ path: String) -> Bool {
        guard let fsPath = confined(path) else { return false }
        return access(fsPath, X_OK) == 0
    }

    func isReadable(_ path: String) -> Bool {
        guard let fsPath = confined(path) else { return false }
        return access(fsPath, R_OK) == 0
    }

    func isWritable(_ path: String) -> Bool {
        guard let fsPath = confined(path) else { return false }
        return access(fsPath, W_OK) == 0
    }

    func isSymbolicLink(_ path: String) -> Bool {
        guard let fsPath = confined(path) else { return false }
        var info = stat()
        return lstat(fsPath, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    func symlinkTarget(_ path: String) -> String? {
        guard let fsPath = confined(path) else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = readlink(fsPath, &buffer, Int(PATH_MAX))
        guard count >= 0 else { return nil }
        return String(cString: Array(buffer[0..<count]) + [0])
    }

    func realPath(_ path: String) -> String? {
        guard let fsPath = confined(path) else { return nil }
        guard let resolved = fsPath.withCString({ realpath($0, nil) }) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    func entries(_ path: String) -> [String] {
        guard let fsPath = confined(path) else { return [] }
        return (try? FileManager.default.contentsOfDirectory(atPath: fsPath)) ?? []
    }

    func homeDirectory(ofUser user: String?) -> String? {
        if let user = user, !user.isEmpty, user != NSUserName() { return nil }
        return root
    }

    /// ios_system commands (plists + embedded frameworks + bundled `.wasm3` files) and the
    /// app's own commands (`python3`, `git`, `bash`, `nc`, ...) are not files on PATH.
    func commandPath(_ name: String, inDirectory directory: String) -> String? {
        if BashAppCommands.isAppCommand(name) { return name }
        if OCMShellHasCommand(name) == .available { return name }
        return nil
    }
}

// MARK: - Process bookkeeping

protocol BashAppTracked: BashProcess {
    var onFinished: (@Sendable () -> Void)? { get set }
    var onAbandoned: (@Sendable () -> Void)? { get set }
}

struct AppProcessDescriptors {
    let input: Int32
    let output: Int32
    let error: Int32

    static func dup(input: Int32, output: Int32, error: Int32) -> AppProcessDescriptors {
        return AppProcessDescriptors(input: appDupOrNull(input, read: true),
                                     output: appDupOrNull(output, read: false),
                                     error: appDupOrNull(error, read: false))
    }

    func close() {
        AppPOSIX.close(input)
        AppPOSIX.close(output)
        AppPOSIX.close(error)
    }
}

/// Base class for the commands the app runs on its own thread.
class BashAppProcess: BashAppTracked, @unchecked Sendable {
    private static let idLock = NSLock()
    private static var nextIdentifier: Int32 = 1_000_000

    static func newIdentifier() -> Int32 {
        idLock.lock()
        defer { idLock.unlock() }
        nextIdentifier += 1
        return nextIdentifier
    }

    let identifier: Int32
    let descriptors: AppProcessDescriptors
    private let lock = NSLock()
    private let condition = NSCondition()
    private var ended = false
    private var abandoned = false
    private var rawStatus: Int32 = 0
    private var stopSignal: Int32 = 0
    private var stopStarted: Date?
    var onFinished: (@Sendable () -> Void)?
    var onAbandoned: (@Sendable () -> Void)?

    init(descriptors: AppProcessDescriptors) {
        self.identifier = BashAppProcess.newIdentifier()
        self.descriptors = descriptors
    }

    /// Subclasses run the command on their own thread and return its exit code.
    func run() -> Int32 {
        return 1
    }

    /// Called from any thread once a stop is requested.
    func stopHook() {}

    func start() {
        Thread.detachNewThread { [self] in
            let status = self.run()
            self.complete(exitCode: status)
        }
    }

    var isStopRequested: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopSignal != 0
    }

    func requestStop(_ signal: Int32) {
        lock.lock()
        if stopSignal != SIGKILL && (stopSignal == 0 || signal == SIGKILL) {
            if stopSignal == 0 { stopStarted = Date() }
            stopSignal = signal
        }
        lock.unlock()
        stopHook()
    }

    func terminate() {
        requestStop(SIGTERM)
    }

    func kill() {
        requestStop(SIGKILL)
    }

    private func complete(exitCode: Int32) {
        lock.lock()
        if ended {
            lock.unlock()
            return
        }
        ended = true
        let signal = stopSignal
        rawStatus = signal != 0 ? (signal & 0x7F) : ((exitCode & 0xFF) << 8)
        lock.unlock()
        condition.lock()
        condition.broadcast()
        condition.unlock()
        NSLog("[fd] app process %d: closing %d %d %d", identifier, descriptors.input, descriptors.output, descriptors.error)
        descriptors.close()
        onFinished?()
    }

    func wait() -> Int32 {
        while true {
            lock.lock()
            if ended {
                let status = rawStatus
                lock.unlock()
                return status
            }
            if stopSignal != 0, let started = stopStarted, Date().timeIntervalSince(started) > 10 {
                ended = true
                abandoned = true
                rawStatus = stopSignal & 0x7F
                let status = rawStatus
                lock.unlock()
                onAbandoned?()
                return status
            }
            lock.unlock()
            condition.lock()
            _ = condition.wait(until: Date(timeIntervalSinceNow: 0.05))
            condition.unlock()
        }
    }

    var hasEnded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ended
    }
}

// MARK: - Python, pip, git

final class PythonAppProcess: BashAppProcess, @unchecked Sendable {
    private static let runLock = NSLock()
    let arguments: [String]
    let isPip: Bool
    let directory: String

    init(arguments: [String], isPip: Bool, directory: String, descriptors: AppProcessDescriptors) {
        self.arguments = arguments
        self.isPip = isPip
        self.directory = directory
        super.init(descriptors: descriptors)
    }

    override func stopHook() {
        OCMPythonCancel()
    }

    override func run() -> Int32 {
        NSLog("[fd] python process %d: fds in=%d out=%d err=%d", identifier, descriptors.input, descriptors.output, descriptors.error)
        let inputBytes = AppPOSIX.readAll(descriptors.input)
        if isStopRequested { return 130 }
        let words = isPip ? ["python3", "-m", "pip"] + Array(arguments.dropFirst()) : arguments
        let command = words.map(shimQuote).joined(separator: " ")
        PythonAppProcess.runLock.lock()
        defer { PythonAppProcess.runLock.unlock() }
        let text: String
        if inputBytes.isEmpty {
            text = OCMPythonRun(command, directory)
        } else {
            text = OCMPythonRunWithInput(command, directory, String(decoding: inputBytes, as: UTF8.self))
        }
        let status = Int32(OCMPythonLastExit())
        if !text.isEmpty { appWriteString(descriptors.output, text) }
        return status
    }
}

final class GitAppProcess: BashAppProcess, @unchecked Sendable {
    private static let runLock = NSLock()
    let arguments: [String]
    let directory: String

    init(arguments: [String], directory: String, descriptors: AppProcessDescriptors) {
        self.arguments = arguments
        self.directory = directory
        super.init(descriptors: descriptors)
    }

    override func stopHook() {
        OCMGitCancel()
    }

    override func run() -> Int32 {
        if isStopRequested { return 130 }
        let command = arguments.map(shimQuote).joined(separator: " ")
        GitAppProcess.runLock.lock()
        defer { GitAppProcess.runLock.unlock() }
        let text = OCMGitRun(command, directory)
        let status = Int32(OCMGitLastExit())
        if !text.isEmpty { appWriteString(descriptors.output, text) }
        return status
    }
}

// MARK: - sleep, which

final class SleepAppProcess: BashAppProcess, @unchecked Sendable {
    let arguments: [String]

    init(arguments: [String], descriptors: AppProcessDescriptors) {
        self.arguments = arguments
        super.init(descriptors: descriptors)
    }

    override func run() -> Int32 {
        let operands = Array(arguments.dropFirst())
        guard !operands.isEmpty else {
            appWriteString(descriptors.error, "usage: sleep number_of_seconds\n")
            return 2
        }
        var total = 0.0
        for operand in operands {
            guard let seconds = Double(operand), seconds.isFinite, seconds >= 0 else {
                appWriteString(descriptors.error, "sleep: invalid time interval '\(operand)'\n")
                return 1
            }
            total += seconds
        }
        let end = Date(timeIntervalSinceNow: min(total, 86_400))
        while true {
            if isStopRequested { return 130 }
            let remaining = end.timeIntervalSinceNow
            if remaining <= 0 { break }
            Thread.sleep(forTimeInterval: min(0.02, remaining))
        }
        return 0
    }
}

final class WhichAppProcess: BashAppProcess, @unchecked Sendable {
    let arguments: [String]

    init(arguments: [String], descriptors: AppProcessDescriptors) {
        self.arguments = arguments
        super.init(descriptors: descriptors)
    }

    override func run() -> Int32 {
        let names = Array(arguments.dropFirst())
        guard !names.isEmpty else {
            appWriteString(descriptors.output, "usage: which name...\n")
            return 2
        }
        var missing = 0
        for name in names {
            if BashAppProcessSpawner.canRun(name) {
                appWriteString(descriptors.output, name + "\n")
            } else {
                missing += 1
            }
        }
        return missing == 0 ? 0 : 1
    }
}

// MARK: - nc

final class NetcatAppProcess: BashAppProcess, @unchecked Sendable {
    let arguments: [String]

    init(arguments: [String], descriptors: AppProcessDescriptors) {
        self.arguments = arguments
        super.init(descriptors: descriptors)
    }

    override func run() -> Int32 {
        let input = AppPOSIX.readAll(descriptors.input)
        if isStopRequested { return 130 }
        let status = NetcatBuiltin.run(arguments,
                                       input: input,
                                       isCancelled: { [weak self] in self?.isStopRequested ?? true },
                                       output: { [descriptors] text in
                                           if !text.isEmpty { appWriteString(descriptors.output, text) }
                                       })
        return status
    }
}

// MARK: - tail -f

final class TailFollowAppProcess: BashAppProcess, @unchecked Sendable {
    let follow: TailFollow
    let directory: String

    init(follow: TailFollow, directory: String, descriptors: AppProcessDescriptors) {
        self.follow = follow
        self.directory = directory
        super.init(descriptors: descriptors)
    }

    override func run() -> Int32 {
        let spelled = follow.file.hasPrefix("/") ? follow.file : directory + "/" + follow.file
        guard let url = AgentPaths.resolve(spelled) else {
            appWriteString(descriptors.error, "tail: \(follow.file): No such file or directory\n")
            return 127
        }
        let path = url.path
        var descriptor = AppPOSIX.open(path, O_RDONLY)
        if descriptor < 0 {
            appWriteString(descriptors.error, "tail: \(follow.file): \(String(cString: strerror(errno)))\n")
            return 1
        }
        defer { AppPOSIX.close(descriptor) }

        var offset: off_t = 0
        if let data = FileManager.default.contents(atPath: path) {
            var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
            let endsWithNewline = data.last == 0x0A
            if endsWithNewline, let last = lines.last, last.isEmpty { lines.removeLast() }
            if lines.count > follow.lines { lines.removeFirst(lines.count - follow.lines) }
            if !lines.isEmpty {
                var shown: [UInt8] = []
                for (position, line) in lines.enumerated() {
                    shown.append(contentsOf: line)
                    if endsWithNewline || position < lines.count - 1 { shown.append(0x0A) }
                }
                appWriteString(descriptors.output, OutputPolicy.decode(shown))
            }
            offset = off_t(data.count)
        }

        var pending: [UInt8] = []
        while true {
            if isStopRequested { return 130 }
            if descriptor < 0 {
                descriptor = AppPOSIX.open(path, O_RDONLY)
                offset = 0
                if descriptor < 0 {
                    Thread.sleep(forTimeInterval: 0.05)
                    continue
                }
            }
            var opened = stat()
            var current = stat()
            if fstat(descriptor, &opened) == 0, stat(path, &current) == 0,
               opened.st_ino != current.st_ino || current.st_size < offset {
                AppPOSIX.close(descriptor)
                descriptor = -1
                continue
            }
            let size = lseek(descriptor, 0, SEEK_END)
            if size > offset {
                _ = lseek(descriptor, offset, SEEK_SET)
                let capacity = Int(min(size - offset, 256 * 1024))
                var buffer = [UInt8](repeating: 0, count: capacity)
                let count = AppPOSIX.readSome(descriptor, &buffer, capacity)
                if count > 0 {
                    offset += off_t(count)
                    pending.append(contentsOf: buffer[0..<count])
                    if let last = pending.lastIndex(of: 0x0A) {
                        appWriteString(descriptors.output, OutputPolicy.decode(Array(pending[...last])))
                        pending.removeSubrange(...last)
                    }
                } else if count < 0, errno != EINTR {
                    break
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if !pending.isEmpty { appWriteString(descriptors.output, OutputPolicy.decode(pending) + "\n") }
        return 1
    }
}

// MARK: - sh, bash, dash, zsh

enum ShellInvocation {
    case inline(script: String, name: String?, arguments: [String])
    case file(path: String, arguments: [String])
    case stdin(arguments: [String])
    case interactive
    case missingScript
}

final class ShellAppProcess: BashAppProcess, @unchecked Sendable {
    let arguments: [String]
    let directory: String
    let environment: [String]
    let spawner: BashAppProcessSpawner
    private let childLock = NSLock()
    private var child: BashInterpreter?

    init(arguments: [String], directory: String, environment: [String],
         descriptors: AppProcessDescriptors, spawner: BashAppProcessSpawner) {
        self.arguments = arguments
        self.directory = directory
        self.environment = environment
        self.spawner = spawner
        super.init(descriptors: descriptors)
    }

    static func parse(_ argv: [String]) -> ShellInvocation {
        var index = 1
        var stdinFlag = false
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
            let flags = Array(word.dropFirst())
            if flags == ["o"] {
                index += 2
                continue
            }
            if flags.contains("c") {
                guard index + 1 < argv.count else { return .missingScript }
                let script = argv[index + 1]
                let rest = Array(argv.dropFirst(index + 2))
                if let name = rest.first {
                    return .inline(script: script, name: name, arguments: Array(rest.dropFirst()))
                }
                return .inline(script: script, name: nil, arguments: [])
            }
            if flags.contains("s") {
                stdinFlag = true
                index += 1
                continue
            }
            index += 1
        }
        if stdinFlag {
            return .stdin(arguments: index < argv.count ? Array(argv[index...]) : [])
        }
        if index < argv.count {
            return .file(path: argv[index], arguments: Array(argv.dropFirst(index + 1)))
        }
        return .interactive
    }

    override func stopHook() {
        childLock.lock()
        let current = child
        childLock.unlock()
        current?.interrupt()
    }

    override func run() -> Int32 {
        let shell = arguments.first ?? "bash"
        let scriptText: String
        var scriptName = shell
        var positionals: [String] = []
        switch ShellAppProcess.parse(arguments) {
        case .inline(let script, let name, let rest):
            scriptText = script
            scriptName = name ?? "bash"
            positionals = rest
        case .file(let path, let rest):
            let spelled = path.hasPrefix("/") ? path : directory + "/" + path
            guard let url = AgentPaths.resolve(spelled),
                  let data = FileManager.default.contents(atPath: url.path),
                  let text = String(data: data, encoding: .utf8) else {
                appWriteString(descriptors.error, "\(shell): \(path): No such file or cannot be read\n")
                return 127
            }
            scriptText = text
            scriptName = path
            positionals = rest
        case .stdin(let rest):
            let bytes = AppPOSIX.readAll(descriptors.input)
            scriptText = String(decoding: bytes, as: UTF8.self)
            scriptName = shell
            positionals = rest
        case .interactive:
            let bytes = AppPOSIX.readAll(descriptors.input)
            if bytes.isEmpty {
                appWriteString(descriptors.error,
                               "shell: \(shell): an interactive shell is not supported; give it a script file or -c \"…\"\n")
                return 2
            }
            scriptText = String(decoding: bytes, as: UTF8.self)
            scriptName = shell
        case .missingScript:
            appWriteString(descriptors.error, "shell: \(shell): -c needs a script\n")
            return 2
        }
        if isStopRequested { return 130 }

        let facts = BashAppHostFacts.from(environment: environment, startDirectory: directory)
        var state = BashState()
        state.directory = directory
        state.scriptName = scriptName
        state.shellName = "/bin/bash"
        state.positionals = positionals
        let interpreter = BashInterpreter(state: state, spawner: spawner,
                                          filesystem: BashAppFileSystem(), facts: facts)
        interpreter.enableNamedPipeProcessSubstitution()
        let childIn = appDupOrNull(descriptors.input, read: true)
        let childOut = appDupOrNull(descriptors.output, read: false)
        let childErr = appDupOrNull(descriptors.error, read: false)
        interpreter.descriptors[0]?.close()
        interpreter.descriptors[0] = BashDescriptor(fd: childIn)
        interpreter.descriptors[1]?.close()
        interpreter.descriptors[1] = BashDescriptor(fd: childOut)
        interpreter.descriptors[2]?.close()
        interpreter.descriptors[2] = BashDescriptor(fd: childErr)

        childLock.lock()
        child = interpreter
        let stopped = isStopRequested
        childLock.unlock()
        if stopped { interpreter.interrupt() }
        let status = interpreter.run(text: scriptText)
        interpreter.closeAllDescriptors()
        interpreter.cleanUpTemporaryFiles()
        childLock.lock()
        child = nil
        childLock.unlock()
        return status
    }
}

// MARK: - ios_system commands

final class IOSSystemProcess: BashAppTracked, @unchecked Sendable {
    let identifier: Int32 = BashAppProcess.newIdentifier()
    private let raw: OCMBashSystemProcess
    private let lock = NSLock()
    private var reported = false
    var onFinished: (@Sendable () -> Void)?
    var onAbandoned: (@Sendable () -> Void)?

    init(raw: OCMBashSystemProcess) {
        self.raw = raw
    }

    var hasEnded: Bool {
        return raw.hasEnded
    }

    func wait() -> Int32 {
        let status = raw.wait()
        lock.lock()
        let first = !reported
        reported = true
        lock.unlock()
        if first {
            if raw.abandoned { onAbandoned?() }
            onFinished?()
        }
        return status
    }

    func terminate() {
        raw.terminate()
    }

    func kill() {
        raw.kill()
    }
}

// MARK: - Spawner

/// App commands first, ios_system for the rest. Every command runs with the three
/// descriptors of the request: app commands read and write them from their own thread,
/// ios_system commands get duplicated FILE streams and their own ios_system session.
final class BashAppProcessSpawner: BashProcessSpawner, @unchecked Sendable {
    static let shared = BashAppProcessSpawner()

    private let activeLock = NSLock()
    private var active: [ObjectIdentifier: BashAppTracked] = [:]
    private var abandoned = false

    init() {}

    /// Whether the shell can run `name` (builtin, app command or an available ios_system one).
    static func canRun(_ name: String) -> Bool {
        if name.isEmpty { return false }
        if BashInterpreter.isBuiltinName(name) { return true }
        if BashAppCommands.isAppCommand(name) { return true }
        return OCMShellHasCommand(name) == .available
    }

    var hadAbandoned: Bool {
        activeLock.lock()
        defer { activeLock.unlock() }
        return abandoned
    }

    /// Resets the per-job bookkeeping before a script starts.
    func beginJob() {
        activeLock.lock()
        abandoned = false
        active.removeAll()
        activeLock.unlock()
    }

    /// Stops every command of the current job (deadline or cancellation).
    func terminateAll() {
        activeLock.lock()
        let processes = Array(active.values)
        activeLock.unlock()
        for process in processes {
            process.terminate()
        }
    }

    private func track(_ process: BashAppTracked) {
        let key = ObjectIdentifier(process)
        process.onFinished = { [weak self] in self?.untrack(key) }
        process.onAbandoned = { [weak self] in self?.noteAbandoned(key) }
        activeLock.lock()
        active[key] = process
        activeLock.unlock()
    }

    private func untrack(_ key: ObjectIdentifier) {
        activeLock.lock()
        active.removeValue(forKey: key)
        activeLock.unlock()
    }

    private func noteAbandoned(_ key: ObjectIdentifier) {
        activeLock.lock()
        abandoned = true
        active.removeValue(forKey: key)
        activeLock.unlock()
    }

    func start(_ request: BashCommandRequest) throws -> BashProcess {
        let args = request.arguments
        let written = args.first ?? request.executable
        let base = (written as NSString).lastPathComponent
        // Only a bare command name is dispatched to an app command; a path (`./git`,
        // `/path/script`) belongs to ios_system's own file handling.
        let direct = !written.contains("/")
        let process: BashAppTracked
        if direct, BashAppCommands.isPython(base) || BashAppCommands.pip.contains(base) {
            let pip = BashAppCommands.pip.contains(base)
            let descriptors = AppProcessDescriptors.dup(input: request.standardInput,
                                                        output: request.standardOutput,
                                                        error: request.standardError)
            process = PythonAppProcess(arguments: args, isPip: pip, directory: request.directory,
                                       descriptors: descriptors)
        } else if direct, base == "git" {
            let descriptors = AppProcessDescriptors.dup(input: request.standardInput,
                                                        output: request.standardOutput,
                                                        error: request.standardError)
            process = GitAppProcess(arguments: args, directory: request.directory, descriptors: descriptors)
        } else if direct, base == "tail", let follow = TailFollow.parse(args) {
            let descriptors = AppProcessDescriptors.dup(input: request.standardInput,
                                                        output: request.standardOutput,
                                                        error: request.standardError)
            process = TailFollowAppProcess(follow: follow, directory: request.directory, descriptors: descriptors)
        } else if direct, base == "nc" {
            let descriptors = AppProcessDescriptors.dup(input: request.standardInput,
                                                        output: request.standardOutput,
                                                        error: request.standardError)
            process = NetcatAppProcess(arguments: args, descriptors: descriptors)
        } else if direct, base == "sleep" {
            let descriptors = AppProcessDescriptors.dup(input: request.standardInput,
                                                        output: request.standardOutput,
                                                        error: request.standardError)
            process = SleepAppProcess(arguments: args, descriptors: descriptors)
        } else if direct, base == "which" {
            let descriptors = AppProcessDescriptors.dup(input: request.standardInput,
                                                        output: request.standardOutput,
                                                        error: request.standardError)
            process = WhichAppProcess(arguments: args, descriptors: descriptors)
        } else if direct, BashAppCommands.shells.contains(base) {
            let descriptors = AppProcessDescriptors.dup(input: request.standardInput,
                                                        output: request.standardOutput,
                                                        error: request.standardError)
            process = ShellAppProcess(arguments: args, directory: request.directory,
                                      environment: request.environment, descriptors: descriptors,
                                      spawner: self)
        } else {
            // OCMBashSpawn duplicates the request's descriptors itself before returning.
            guard let raw = OCMBashSpawn(args, request.environment, request.directory,
                                         request.standardInput, request.standardOutput,
                                         request.standardError) else {
                throw BashSpawnError.failed("cannot start the command")
            }
            process = IOSSystemProcess(raw: raw)
        }
        track(process)
        if let app = process as? BashAppProcess {
            app.start()
        }
        return process
    }
}
