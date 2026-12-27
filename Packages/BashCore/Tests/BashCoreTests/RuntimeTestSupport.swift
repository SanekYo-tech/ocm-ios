import XCTest
import Foundation
@testable import BashCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A real child process started with posix_spawn (so that extra descriptors, in
/// particular process-substitution pipes, survive exec).
final class TestSpawnedProcess: BashProcess, @unchecked Sendable {
    let identifier: Int32
    private let lock = NSLock()
    private var cachedStatus: Int32?
    private var ended = false

    init(pid: Int32) {
        identifier = pid
    }

    func wait() -> Int32 {
        lock.lock()
        if let status = cachedStatus {
            lock.unlock()
            return status
        }
        lock.unlock()
        var status: Int32 = 0
        while true {
            let result = waitpid(identifier, &status, 0)
            if result == identifier {
                lock.lock()
                cachedStatus = status
                ended = true
                lock.unlock()
                return status
            }
            if result < 0 {
                if errno == EINTR { continue }
                lock.lock()
                if let cached = cachedStatus {
                    lock.unlock()
                    return cached
                }
                cachedStatus = 0
                ended = true
                lock.unlock()
                return 0
            }
        }
    }

    var hasEnded: Bool {
        lock.lock()
        if ended {
            lock.unlock()
            return true
        }
        lock.unlock()
        var status: Int32 = 0
        let result = waitpid(identifier, &status, WNOHANG)
        if result == identifier {
            lock.lock()
            cachedStatus = status
            ended = true
            lock.unlock()
            return true
        }
        if result < 0 && errno == ECHILD {
            lock.lock()
            ended = true
            lock.unlock()
            return true
        }
        return false
    }

    func terminate() {
        _ = Glibc.kill(identifier, SIGTERM)
    }

    func kill() {
        _ = Glibc.kill(identifier, SIGKILL)
    }
}

final class TestPosixSpawner: BashProcessSpawner, @unchecked Sendable {
    func start(_ request: BashCommandRequest) throws -> BashProcess {
        // Locate the executable.
        func absolute(_ path: String) -> String {
            if path.hasPrefix("/") { return path }
            if request.directory.isEmpty { return path }
            if request.directory == "/" { return "/" + path }
            return request.directory + "/" + path
        }
        let executablePath: String
        if request.executable.contains("/") {
            let path = request.executable
            let full = absolute(path)
            var info = stat()
            if stat(full, &info) != 0 {
                if errno == EACCES { throw BashSpawnError.permission(path) }
                throw BashSpawnError.notFound(request.executable)
            }
            if (info.st_mode & S_IFMT) == S_IFDIR {
                throw BashSpawnError.permission(path)
            }
            if access(full, X_OK) != 0 {
                throw BashSpawnError.permission(path)
            }
            executablePath = full
        } else {
            let pathValue = request.environment.first(where: { $0.hasPrefix("PATH=") }).map { String($0.dropFirst(5)) } ?? "/usr/local/bin:/usr/bin:/bin"
            var found: String?
            var sawPermission = false
            for component in pathValue.split(separator: ":", omittingEmptySubsequences: false) {
                let directory = component.isEmpty ? "." : String(component)
                let candidate = directory.hasSuffix("/") ? directory + request.executable : directory + "/" + request.executable
                let full = absolute(candidate)
                var info = stat()
                if stat(full, &info) != 0 { continue }
                if (info.st_mode & S_IFMT) == S_IFDIR { continue }
                if access(full, X_OK) == 0 {
                    found = full
                    break
                }
                sawPermission = true
            }
            if let found = found {
                executablePath = found
            } else if sawPermission {
                throw BashSpawnError.permission(request.executable)
            } else {
                throw BashSpawnError.notFound(request.executable)
            }
        }

        // Build argv and envp as C strings (decoding C-locale byte markers).
        func cString(_ text: String) -> UnsafeMutablePointer<CChar>? {
            let bytes = rawBytes(of: text)
            var buffer = [CChar](repeating: 0, count: bytes.count + 1)
            for (index, byte) in bytes.enumerated() {
                buffer[index] = CChar(bitPattern: byte)
            }
            return strdup(buffer)
        }
        var allocated: [UnsafeMutablePointer<CChar>?] = []
        defer { for pointer in allocated { free(pointer) } }
        var argv: [UnsafeMutablePointer<CChar>?] = []
        for argument in request.arguments {
            let pointer = cString(argument)
            allocated.append(pointer)
            argv.append(pointer)
        }
        argv.append(nil)
        var envp: [UnsafeMutablePointer<CChar>?] = []
        for entry in request.environment {
            let pointer = cString(entry)
            allocated.append(pointer)
            envp.append(pointer)
        }
        envp.append(nil)

        var actions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        let standard = [request.standardInput, request.standardOutput, request.standardError]
        for (target, source) in standard.enumerated() {
            if source < 0 {
                posix_spawn_file_actions_addclose(&actions, Int32(target))
            } else if source != Int32(target) {
                posix_spawn_file_actions_adddup2(&actions, source, Int32(target))
            }
        }
        if !request.directory.isEmpty {
            // chdir in the child; the shell never changes its own working directory.
            _ = request.directory.withCString { directoryPointer in
                posix_spawn_file_actions_addchdir_np(&actions, directoryPointer)
            }
        }

        var pid: pid_t = 0
        let pathBytes = rawBytes(of: executablePath)
        var pathBuffer = [CChar](repeating: 0, count: pathBytes.count + 1)
        for (index, byte) in pathBytes.enumerated() { pathBuffer[index] = CChar(bitPattern: byte) }
        let code = pathBuffer.withUnsafeBufferPointer { pathPointer -> Int32 in
            posix_spawn(&pid, pathPointer.baseAddress!, &actions, nil, argv, envp)
        }
        if code == ENOEXEC {
            // An executable text file without a shebang runs as a shell script.
            var shellArgv: [UnsafeMutablePointer<CChar>?] = []
            let shellPointer = cString("/bin/sh")
            allocated.append(shellPointer)
            shellArgv.append(shellPointer)
            let scriptPointer = cString(request.arguments.first ?? executablePath)
            allocated.append(scriptPointer)
            shellArgv.append(scriptPointer)
            for argument in request.arguments.dropFirst() {
                let pointer = cString(argument)
                allocated.append(pointer)
                shellArgv.append(pointer)
            }
            shellArgv.append(nil)
            let retry: Int32 = "/bin/sh".withCString { shellPath in
                posix_spawn(&pid, shellPath, &actions, nil, shellArgv, envp)
            }
            if retry == 0 {
                return TestSpawnedProcess(pid: pid)
            }
        }
        if code != 0 {
            switch code {
            case ENOENT: throw BashSpawnError.notFound(request.executable)
            case EACCES: throw BashSpawnError.permission(request.executable)
            case EMFILE, ENFILE: throw BashSpawnError.tooManyFiles
            default: throw BashSpawnError.failed(String(cString: strerror(code)))
            }
        }
        return TestSpawnedProcess(pid: pid)
    }
}

struct TestHostFacts: BashHostFacts {
    let environment: [(String, String)]
    let homeDirectory: String
    let userName: String
    let hostName: String
    let processIdentifier: Int32

    init(environment: [(String, String)], homeDirectory: String) {
        self.environment = environment
        self.homeDirectory = homeDirectory
        self.userName = "tester"
        self.hostName = "testhost"
        self.processIdentifier = getpid()
    }

    func terminalSize() -> (columns: Int, rows: Int)? { return nil }
}

enum RuntimeTestHarness {
    static let spawner = TestPosixSpawner()
    static let filesystem = BashLocalFileSystem()

    static func makeState(environment: [String: String], directory: String, scriptName: String,
                          positionals: [String]) -> BashState {
        var state = BashState()
        state.directory = directory
        state.scriptName = scriptName
        state.shellName = "/bin/bash"
        state.positionals = positionals
        for (name, value) in environment {
            state.variables[name] = BashVariable(value: .scalar(value), attributes: .exported)
        }
        state.variables["PWD"] = BashVariable(value: .scalar(directory), attributes: .exported)
        return state
    }

    /// Run one script in a fresh layout and return (stdout bytes, stderr bytes, status).
    static func run(script: String,
                    environment: [String: String],
                    directory: String,
                    homeDirectory: String,
                    stdinBytes: [UInt8],
                    positionals: [String],
                    shopts: [String],
                    scriptName: String = "bashcorpus",
                    store: (BashInterpreter) -> Void = { _ in }) -> (stdout: [UInt8], stderr: [UInt8], status: Int32) {
        let facts = TestHostFacts(environment: environment.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 },
                                  homeDirectory: homeDirectory)
        let state = makeState(environment: environment, directory: directory, scriptName: scriptName,
                              positionals: positionals)
        let interpreter = BashInterpreter(state: state, spawner: spawner, filesystem: filesystem, facts: facts)
        interpreter.ensureDefaultVariables()
        for option in shopts {
            _ = interpreter.setShopt(option, to: true)
        }
        store(interpreter)

        // Standard descriptors: stdin is a real regular file (/dev/null when empty),
        // matching how the corpus was captured.
        let inputFD: Int32
        if stdinBytes.isEmpty {
            inputFD = open("/dev/null", O_RDONLY)
        } else {
            let stdinPath = homeDirectory + "/.case-stdin-\(getpid())-\(UInt32.random(in: 0..<UInt32.max))"
            inputFD = open(stdinPath, O_RDWR | O_CREAT | O_TRUNC, 0o600)
            if inputFD >= 0 {
                _ = stdinBytes.withUnsafeBytes { Glibc.write(inputFD, $0.baseAddress, stdinBytes.count) }
                _ = lseek(inputFD, 0, SEEK_SET)
            }
            unlink(stdinPath)
        }
        if inputFD >= 0 {
            interpreter.descriptors[0]?.close()
            interpreter.descriptors[0] = BashDescriptor(fd: inputFD)
        }
        let outputBuffer = BashBuffer()
        let errorBuffer = BashBuffer()
        interpreter.descriptors[1]?.close()
        interpreter.descriptors[1] = BashDescriptor(buffer: outputBuffer)
        interpreter.descriptors[2]?.close()
        interpreter.descriptors[2] = BashDescriptor(buffer: errorBuffer)

        let status = interpreter.run(text: script)
        let stdoutBytes = outputBuffer.allBytes()
        let stderrBytes = errorBuffer.allBytes()
        interpreter.closeAllDescriptors()
        interpreter.runtime.cleanUpTemporaryFiles()
        return (stdoutBytes, stderrBytes, status)
    }
}
