import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// The runtime value types of the shell: what a running script keeps in its state,
// what a builtin returns for control flow, and the platform seams (processes, files,
// host facts, descriptors).

/// Control flow inside a running script: thrown by builtins and caught by the executor.
public enum BashExit: Error, Equatable {
    case exit(Int32)
    case `return`(Int32)
    case `break`(Int)
    case `continue`(Int)
}

/// One external command to start.
public struct BashCommandRequest: Sendable {
    /// As written by the user (PATH search is the spawner's job too: it receives PATH).
    public var executable: String
    /// argv[0] included.
    public var arguments: [String]
    /// "NAME=value", exported variables only.
    public var environment: [String]
    public var directory: String
    /// Descriptors the spawner dups; the shell closes its own after start returns.
    public var standardInput: Int32
    public var standardOutput: Int32
    public var standardError: Int32

    public init(executable: String, arguments: [String], environment: [String], directory: String,
                standardInput: Int32, standardOutput: Int32, standardError: Int32) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.directory = directory
        self.standardInput = standardInput
        self.standardOutput = standardOutput
        self.standardError = standardError
    }
}

public enum BashSpawnError: Error, Equatable {
    case notFound(String)
    case permission(String)
    case tooManyFiles
    case failed(String)
}

public protocol BashProcess: AnyObject, Sendable {
    /// For `$!`, `jobs`, `kill`.
    var identifier: Int32 { get }
    /// wait(2) encoding: exit code << 8 | signal.
    func wait() -> Int32
    func terminate()
    func kill()
    var hasEnded: Bool { get }
}

public protocol BashProcessSpawner: AnyObject, Sendable {
    func start(_ request: BashCommandRequest) throws -> BashProcess
}

public protocol BashFileSystem: Sendable {
    func exists(_ path: String) -> Bool
    func isDirectory(_ path: String) -> Bool
    func isExecutable(_ path: String) -> Bool
    func isReadable(_ path: String) -> Bool
    func isWritable(_ path: String) -> Bool
    func isSymbolicLink(_ path: String) -> Bool
    func symlinkTarget(_ path: String) -> String?
    func realPath(_ path: String) -> String?
    func entries(_ path: String) -> [String]
    func homeDirectory(ofUser user: String?) -> String?
    /// Resolve a command this platform provides without a file on PATH (ios_system
    /// commands): `name` looked up in the PATH entry `directory`. `nil` if unknown.
    func commandPath(_ name: String, inDirectory directory: String) -> String?
}

extension BashFileSystem {
    /// Platforms with commands that are not files (iOS/ios_system) override this.
    public func commandPath(_ name: String, inDirectory directory: String) -> String? { return nil }
}

public protocol BashHostFacts: Sendable {
    var environment: [(String, String)] { get }
    var homeDirectory: String { get }
    var userName: String { get }
    var hostName: String { get }
    var processIdentifier: Int32 { get }
    func terminalSize() -> (columns: Int, rows: Int)?
}

// MARK: - Values

public enum BashValue: Equatable, Sendable {
    case scalar(String)
    case indexed([Int: String])
    case associative([String: String])
}

public struct BashVariable: Equatable, Sendable {
    public struct Attribute: OptionSet, Sendable, Hashable {
        public let rawValue: UInt16
        public init(rawValue: UInt16) { self.rawValue = rawValue }
        public static let exported = Attribute(rawValue: 1 << 0)
        public static let readonly = Attribute(rawValue: 1 << 1)
        public static let integer = Attribute(rawValue: 1 << 2)
        public static let lowercase = Attribute(rawValue: 1 << 3)
        public static let uppercase = Attribute(rawValue: 1 << 4)
        public static let nameref = Attribute(rawValue: 1 << 5)
        public static let trace = Attribute(rawValue: 1 << 6)
        public static let invisible = Attribute(rawValue: 1 << 7)
    }

    public var value: BashValue
    public var attributes: Attribute

    public init(value: BashValue, attributes: Attribute = []) {
        self.value = value
        self.attributes = attributes
    }
}

public struct BashOptions: Equatable, Sendable {
    public var errexit = false
    public var nounset = false
    public var xtrace = false
    public var pipefail = false
    public var noclobber = false
    public var noglob = false
    public var nullglob = false
    public var failglob = false
    public var allexport = false
    public var braceexpand = true
    public var extglob = false
    public var globstar = false
    public var lastpipe = false
    public var physical = false
    public var nocasematch = false
    public var expandAliases = false
    public var historicExpansion = false

    public init() {}
}

public struct BashJob: Equatable, Sendable {
    public var identifier: Int32
    public var status: Int32
    public var command: String
    public var state: BashJobState

    public init(identifier: Int32, status: Int32 = 0, command: String, state: BashJobState = .running) {
        self.identifier = identifier
        self.status = status
        self.command = command
        self.state = state
    }
}

public enum BashJobState: Equatable, Sendable {
    case running, done, stopped
}

/// A trap key: the pseudo-traps and real signals.
public enum BashTrap: Hashable, Sendable {
    case exit
    case debug
    case `return`
    case err
    case signal(Int32)
}

/// A variable reference with an optional subscript, used where the shell needs to
/// name the variable an operation applies to.
public struct BashReference: Equatable, Sendable {
    public var name: String
    public var indexText: String?

    public init(name: String, subscriptText: String? = nil) {
        self.name = name
        self.indexText = subscriptText
    }
}

/// A value-type seeded random generator for `$RANDOM`.
public struct BashRandom: Equatable, Sendable {
    private var state: UInt64

    public init(seed: UInt64 = 0x853C49E6748FEA9B) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    public mutating func nextRandom() -> Int {
        Int(next() & 0x7FFF)
    }
}

// MARK: - State

public struct BashState: Sendable {
    public var variables: [String: BashVariable] = [:]
    public var functions: [String: BashFunctionDefinition] = [:]
    public var aliases: [String: BashWord] = [:]
    public var options: BashOptions = BashOptions()
    public var positionals: [String] = []
    public var lastStatus: Int32 = 0
    public var pipeStatus: [Int32] = []
    public var lastBackgroundIdentifier: Int32 = 0
    public var directory: String = "/"
    public var previousDirectory: String?
    public var directoryStack: [String] = []
    public var traps: [BashTrap: BashProgram] = [:]
    public var jobs: [BashJob] = []
    public var scriptName: String = "bash"
    public var functionStack: [String] = []
    public var lineNumber: Int = 1
    public var shellName: String = "/bin/bash"
    public var subshellLevel: Int = 1
    public var random: BashRandom = BashRandom()
    public var secondsStart: Date = Date()
    public var optind: Int = 1
    public var optarg: String = ""
    public var globIgnore: [String] = []

    // Implementation additions: state that bash keeps in the shell as well and
    // that a subshell copy carries along.
    public var shopts: [String: Bool] = [:]
    public var localScopes: [[String: BashVariable?]] = []
    public var hashTable: [String: String] = [:]
    public var hashHits: [String: Int] = [:]
    public var history: [String] = []
    public var posix: Bool = false
    public var verbose: Bool = false
    public var monitor: Bool = false
    public var hashall: Bool = true
    public var keywordMode: Bool = false
    public var onecmd: Bool = false
    public var notify: Bool = false
    public var privileged: Bool = false
    public var errtrace: Bool = false
    public var functrace: Bool = false
    public var utf8Locale: Bool = true
    public var disabledBuiltins: Set<String> = []
    public var exportedFunctions: Set<String> = []
    public var getoptsOffset: Int?
    public var getoptsArgs: [String]?
    public var umaskValue: Int = 0o022
    public var callLines: [Int] = []
    public var sourceStack: [String] = []
    public var aliasDefinitionLine: [String: Int] = [:]
    public var aliasGeneration: [String: Int] = [:]
    public var shellFlagsExtra: Set<Character> = ["c"]
    public var inFunction: Bool { !localScopes.isEmpty }
    public var argv0Override: String?

    public init() {}
}

// MARK: - Descriptor plumbing

/// An in-memory byte stream with blocking-read/EOF semantics. Used for command
/// substitution capture and for here-strings and here-documents.
final class BashBuffer {
    private let condition = NSCondition()
    private var bytes: [UInt8] = []
    private var position = 0
    private var closed = false

    init(_ initial: [UInt8] = [], closed: Bool = false) {
        bytes = initial
        self.closed = closed
    }

    func write(_ data: [UInt8]) {
        guard !data.isEmpty else { return }
        condition.lock()
        if !closed { bytes.append(contentsOf: data) }
        condition.broadcast()
        condition.unlock()
    }

    func read(_ count: Int) -> [UInt8] {
        condition.lock()
        defer { condition.unlock() }
        while position >= bytes.count && !closed {
            condition.wait()
        }
        if position >= bytes.count { return [] }
        let end = min(bytes.count, position + max(count, 0))
        let result = Array(bytes[position..<end])
        position = end
        return result
    }

    /// Read everything that is present without waiting (after the producer ended).
    func allBytes() -> [UInt8] {
        condition.lock()
        defer { condition.unlock() }
        if position < bytes.count {
            let result = Array(bytes[position...])
            position = bytes.count
            return result
        }
        return []
    }

    /// Read everything, waiting until the stream is closed.
    func readToEnd() -> [UInt8] {
        condition.lock()
        defer { condition.unlock() }
        while !closed { condition.wait() }
        let result = Array(bytes[position...])
        position = bytes.count
        return result
    }

    func close() {
        condition.lock()
        closed = true
        condition.broadcast()
        condition.unlock()
    }

    func markClosedForReading() {
        condition.lock()
        closed = true
        condition.broadcast()
        condition.unlock()
    }
}

/// The shared underlying open file: either a kernel descriptor or an in-memory
/// buffer. Reference counted, so duplicate descriptors and subshell copies can
/// share it and the kernel fd is closed when the last reference goes away.
final class BashChannel {
    enum Backing {
        case kernel(Int32)
        case buffer(BashBuffer)
    }

    let backing: Backing
    private let lock = NSLock()
    private var references = 1
    private var closed = false

    init(fd: Int32) {
        backing = .kernel(fd)
    }

    init(buffer: BashBuffer) {
        backing = .buffer(buffer)
    }

    var kernelFD: Int32? {
        lock.lock()
        defer { lock.unlock() }
        if closed { return nil }
        if case .kernel(let fd) = backing { return fd }
        return nil
    }

    var buffer: BashBuffer? {
        if case .buffer(let buf) = backing { return buf }
        return nil
    }

    func retain() {
        lock.lock()
        references += 1
        lock.unlock()
    }

    func release() {
        lock.lock()
        references -= 1
        let shouldClose = references <= 0 && !closed
        if shouldClose { closed = true }
        lock.unlock()
        guard shouldClose else { return }
        switch backing {
        case .kernel(let fd):
            _ = systemClose(fd)
        case .buffer(let buf):
            buf.close()
        }
    }
}

func posixKill(_ pid: Int32, _ signal: Int32) -> Int32 {
    #if canImport(Glibc)
    return Glibc.kill(pid, signal)
    #elseif canImport(Darwin)
    return Darwin.kill(pid, signal)
    #endif
}

func systemClose(_ fd: Int32) {
    #if canImport(Glibc)
    _ = Glibc.close(fd)
    #elseif canImport(Darwin)
    _ = Darwin.close(fd)
    #endif
}

enum BashDescriptorError: Error {
    case brokenPipe
    case closed
    case ioError(Int32)
}

public final class BashDescriptor: @unchecked Sendable {
    let channel: BashChannel
    private let lock = NSLock()
    private var closed = false
    public var isTerminal: Bool

    /// -1 when closed or when the descriptor is an in-memory buffer.
    public var fd: Int32 {
        lock.lock()
        let isClosed = closed
        lock.unlock()
        if isClosed { return -1 }
        return channel.kernelFD ?? -1
    }

    init(channel: BashChannel, isTerminal: Bool = false) {
        self.channel = channel
        self.isTerminal = isTerminal
    }

    public convenience init(fd: Int32, isTerminal: Bool = false) {
        self.init(channel: BashChannel(fd: fd), isTerminal: isTerminal)
    }

    convenience init(buffer: BashBuffer, isTerminal: Bool = false) {
        self.init(channel: BashChannel(buffer: buffer), isTerminal: isTerminal)
    }

    /// A new descriptor for the same open file (dup).
    func duplicate() -> BashDescriptor {
        channel.retain()
        return BashDescriptor(channel: channel, isTerminal: isTerminal)
    }

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    var kernelFD: Int32? {
        if isClosed { return nil }
        return channel.kernelFD
    }

    var buffer: BashBuffer? {
        if isClosed { return nil }
        return channel.buffer
    }

    public func read(_ count: Int) -> [UInt8] {
        if isClosed || count <= 0 { return [] }
        if let buffer = channel.buffer {
            return buffer.read(count)
        }
        guard let fd = channel.kernelFD else { return [] }
        var storage = [UInt8](repeating: 0, count: count)
        while true {
            let n = storage.withUnsafeMutableBytes { raw -> Int in
                #if canImport(Glibc)
                return Glibc.read(fd, raw.baseAddress, raw.count)
                #elseif canImport(Darwin)
                return Darwin.read(fd, raw.baseAddress, raw.count)
                #endif
            }
            if n < 0 {
                if errno == EINTR { continue }
                return []
            }
            if n == 0 { return [] }
            return Array(storage[0..<n])
        }
    }

    public func write(_ bytes: [UInt8]) throws {
        if isClosed { throw BashDescriptorError.closed }
        guard !bytes.isEmpty else { return }
        if let buffer = channel.buffer {
            buffer.write(bytes)
            return
        }
        guard let fd = channel.kernelFD else { throw BashDescriptorError.closed }
        var offset = 0
        while offset < bytes.count {
            let remaining = Array(bytes[offset...])
            let result: Int = {
                #if canImport(Glibc)
                // Block SIGPIPE on this thread while writing, and consume the
                // signal if the write fails with EPIPE: the Swift process must
                // not die from a reader closing the pipe.
                var set = sigset_t()
                sigemptyset(&set)
                sigaddset(&set, SIGPIPE)
                var old = sigset_t()
                pthread_sigmask(SIG_BLOCK, &set, &old)
                let n = remaining.withUnsafeBytes { raw -> Int in
                    Glibc.write(fd, raw.baseAddress, raw.count)
                }
                if n < 0 && errno == EPIPE {
                    var info = siginfo_t()
                    var timeout = timespec(tv_sec: 0, tv_nsec: 0)
                    _ = sigtimedwait(&set, &info, &timeout)
                }
                pthread_sigmask(SIG_SETMASK, &old, nil)
                return n
                #elseif canImport(Darwin)
                return remaining.withUnsafeBytes { raw -> Int in
                    Darwin.write(fd, raw.baseAddress, raw.count)
                }
                #endif
            }()
            if result < 0 {
                if errno == EINTR { continue }
                if errno == EPIPE { throw BashDescriptorError.brokenPipe }
                throw BashDescriptorError.ioError(errno)
            }
            offset += result
        }
    }

    public func close() {
        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()
        channel.release()
    }

    deinit {
        if !closed {
            closed = true
            channel.release()
        }
    }
}

func setCloseOnExec(_ fd: Int32, _ enabled: Bool) {
    let current = fcntl(fd, F_GETFD)
    if current < 0 { return }
    let updated = enabled ? (current | FD_CLOEXEC) : (current & ~FD_CLOEXEC)
    _ = fcntl(fd, F_SETFD, updated)
}

/// Create an OS pipe; returns (read, write). Pipe descriptors are close-on-exec so
/// that spawned children only inherit the three standard descriptors the spawner
/// dups; process substitution explicitly clears the flag on the descriptor it
/// hands out as `/dev/fd/N`.
func makeKernelPipe() -> (read: Int32, write: Int32)? {
    var fds: [Int32] = [0, 0]
    #if canImport(Glibc)
    let result = pipe(&fds)
    #elseif canImport(Darwin)
    let result = pipe(&fds)
    #endif
    if result != 0 { return nil }
    setCloseOnExec(fds[0], true)
    setCloseOnExec(fds[1], true)
    return (fds[0], fds[1])
}

// MARK: - Traps / signals

enum BashSignals {
    /// Signal numbers and their bash names on Linux/x86_64. The `kill -l` table is
    /// printed from this exactly as bash prints it.
    static let table: [(Int32, String)] = [
        (1, "HUP"), (2, "INT"), (3, "QUIT"), (4, "ILL"), (5, "TRAP"),
        (6, "ABRT"), (7, "BUS"), (8, "FPE"), (9, "KILL"), (10, "USR1"),
        (11, "SEGV"), (12, "USR2"), (13, "PIPE"), (14, "ALRM"), (15, "TERM"),
        (16, "STKFLT"), (17, "CHLD"), (18, "CONT"), (19, "STOP"), (20, "TSTP"),
        (21, "TTIN"), (22, "TTOU"), (23, "URG"), (24, "XCPU"), (25, "XFSZ"),
        (26, "VTALRM"), (27, "PROF"), (28, "WINCH"), (29, "IO"), (30, "PWR"),
        (31, "SYS"),
        (34, "RTMIN"), (35, "RTMIN+1"), (36, "RTMIN+2"), (37, "RTMIN+3"), (38, "RTMIN+4"),
        (39, "RTMIN+5"), (40, "RTMIN+6"), (41, "RTMIN+7"), (42, "RTMIN+8"), (43, "RTMIN+9"),
        (44, "RTMIN+10"), (45, "RTMIN+11"), (46, "RTMIN+12"), (47, "RTMIN+13"), (48, "RTMIN+14"),
        (49, "RTMIN+15"), (50, "RTMAX-14"), (51, "RTMAX-13"), (52, "RTMAX-12"), (53, "RTMAX-11"),
        (54, "RTMAX-10"), (55, "RTMAX-9"), (56, "RTMAX-8"), (57, "RTMAX-7"), (58, "RTMAX-6"),
        (59, "RTMAX-5"), (60, "RTMAX-4"), (61, "RTMAX-3"), (62, "RTMAX-2"), (63, "RTMAX-1"),
        (64, "RTMAX"),
    ]

    static let namesByNumber: [Int32: String] = Dictionary(uniqueKeysWithValues: table.map { ($0.0, $0.1) })
    static let numbersByName: [String: Int32] = Dictionary(uniqueKeysWithValues: table.map { ($0.1, $0.0) })

    static func name(of number: Int32) -> String? {
        return namesByNumber[number]
    }

    /// Parse a signal specification (`INT`, `SIGINT`, `15`, pseudo names).
    static func number(of spec: String) -> Int32? {
        let upper = spec.uppercased()
        if let direct = numbersByName[upper] { return direct }
        if upper.hasPrefix("SIG") {
            let stripped = String(upper.dropFirst(3))
            if let number = numbersByName[stripped] { return number }
        }
        if let number = Int32(spec) { return number }
        return nil
    }

    static let maxNumber: Int32 = 64

    static func listText() -> String {
        var lines: [String] = []
        var current = ""
        var column = 0
        for (number, name) in table {
            current += String(format: "%2d) SIG%@", number, name)
            column += 1
            if column == 5 {
                lines.append(current)
                current = ""
                column = 0
            } else {
                current += "\t"
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - Local filesystem and host facts

/// The real local file system, shared by Linux tests and the app.
public struct BashLocalFileSystem: BashFileSystem {
    public init() {}

    public func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    public func isDirectory(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    public func isExecutable(_ path: String) -> Bool {
        #if canImport(Glibc)
        return Glibc.access(path, X_OK) == 0
        #elseif canImport(Darwin)
        return Darwin.access(path, X_OK) == 0
        #endif
    }

    public func isReadable(_ path: String) -> Bool {
        #if canImport(Glibc)
        return Glibc.access(path, R_OK) == 0
        #elseif canImport(Darwin)
        return Darwin.access(path, R_OK) == 0
        #endif
    }

    public func isWritable(_ path: String) -> Bool {
        #if canImport(Glibc)
        return Glibc.access(path, W_OK) == 0
        #elseif canImport(Darwin)
        return Darwin.access(path, W_OK) == 0
        #endif
    }

    public func isSymbolicLink(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    public func symlinkTarget(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = readlink(path, &buffer, Int(PATH_MAX))
        guard count >= 0 else { return nil }
        return String(cString: Array(buffer[0..<count]) + [0])
    }

    public func realPath(_ path: String) -> String? {
        guard let resolved = path.withCString({ realpath($0, nil) }) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    public func entries(_ path: String) -> [String] {
        return (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    }

    public func homeDirectory(ofUser user: String?) -> String? {
        guard let user = user, !user.isEmpty else {
            return ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        }
        #if canImport(Glibc)
        guard let entry = getpwnam(user) else { return nil }
        return String(cString: entry.pointee.pw_dir)
        #else
        return nil
        #endif
    }
}

/// Host facts read from the current process environment.
public struct BashLocalHostFacts: BashHostFacts {
    public init() {}

    public var environment: [(String, String)] {
        return ProcessInfo.processInfo.environment.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
    }

    public var homeDirectory: String {
        return ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
    }

    public var userName: String {
        return ProcessInfo.processInfo.environment["USER"] ?? NSUserName()
    }

    public var hostName: String {
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, buffer.count) == 0 { return String(cString: buffer) }
        return ProcessInfo.processInfo.hostName
    }

    public var processIdentifier: Int32 {
        return getpid()
    }

    public func terminalSize() -> (columns: Int, rows: Int)? {
        return nil
    }
}
