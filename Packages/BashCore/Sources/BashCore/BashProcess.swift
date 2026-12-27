import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Command substitution, process substitution and background thread processes.

/// The spawner-side hook for process substitution: returns the path a command should
/// open to read from or write to the substituted program's stream.
public enum BashProcessSubstitution {
    public static func make(_ program: BashProgram, in interpreter: BashInterpreter, output: Bool = false) throws -> String {
        return try interpreter.makeProcessSubstitution(program, output: output)
    }
}

func namedPipeRead(_ fd: Int32, _ buffer: inout [UInt8]) -> Int {
    while true {
        let count = buffer.withUnsafeMutableBytes { raw -> Int in
            #if canImport(Glibc)
            return Glibc.read(fd, raw.baseAddress, raw.count)
            #elseif canImport(Darwin)
            return Darwin.read(fd, raw.baseAddress, raw.count)
            #endif
        }
        if count < 0 && errno == EINTR { continue }
        return count
    }
}

func namedPipeWrite(_ fd: Int32, _ buffer: [UInt8], _ count: Int) -> Bool {
    var offset = 0
    while offset < count {
        let written = buffer.withUnsafeBytes { raw -> Int in
            #if canImport(Glibc)
            return Glibc.write(fd, raw.baseAddress! + offset, count - offset)
            #elseif canImport(Darwin)
            return Darwin.write(fd, raw.baseAddress! + offset, count - offset)
            #endif
        }
        if written < 0 {
            if errno == EINTR { continue }
            return false
        }
        if written == 0 { return false }
        offset += written
    }
    return true
}

extension BashInterpreter {

    // MARK: - Command substitution

    public func commandSubstitution(_ program: BashProgram) -> (text: String, status: Int32) {
        // Bash's `$(< file)` shortcut: a command that consists only of an input
        // redirection reads the file directly.
        if program.commands.count == 1, let complete = program.commands.first,
           !complete.background, complete.redirections.isEmpty, complete.list.rest.isEmpty,
           !complete.list.first.negated, complete.list.first.commands.count == 1,
           case .simple(let simple) = complete.list.first.commands[0],
           simple.words.isEmpty, simple.assignments.isEmpty, simple.redirections.count == 1,
           case .input = simple.redirections[0].kind {
            state.lineNumber = simple.position.line
            let target: String
            do {
                target = try evaluateWord(simple.redirections[0].target)
            } catch {
                handleExpansionError(error)
                return ("", state.lastStatus)
            }
            guard let bytes = readFileBytes(target) else {
                reportError("\(target): No such file or directory")
                return ("", 1)
            }
            var trimmed = bytes
            while let last = trimmed.last, last == 0x0A { trimmed.removeLast() }
            return (stringFromBytes(trimmed, utf8: state.utf8Locale), 0)
        }
        let child = makeSubshell()
        if !(state.shopts["inherit_errexit"] ?? false) && !state.posix {
            child.state.options.errexit = false
        }
        let buffer = BashBuffer()
        child.descriptors[1]?.close()
        child.descriptors[1] = BashDescriptor(buffer: buffer)
        var status: Int32 = 0
        do {
            try child.executeProgram(program, topLevel: false)
            status = child.state.lastStatus
        } catch let exit as BashExit {
            switch exit {
            case .exit(let code): status = code & 0xFF
            case .return(let code): status = code & 0xFF
            default: status = child.state.lastStatus
            }
        } catch let error as BashRuntimeError {
            switch error {
            case .fatal(let code), .status(let code, _): status = code
            }
        } catch {
            status = 1
        }
        if child.state.traps[.exit] != nil {
            status = child.runExitTrap(status)
        }
        child.closeAllDescriptors()
        var bytes = buffer.readToEnd()
        while let last = bytes.last, last == 0x0A {
            bytes.removeLast()
        }
        let text = stringFromBytes(bytes, utf8: state.utf8Locale)
        return (text, status)
    }

    // MARK: - Process substitution

    func makeProcessSubstitution(_ program: BashProgram, output: Bool) throws -> String {
        if runtime.namedPipeProcessSubstitution {
            return try makeNamedPipeProcessSubstitution(program, output: output)
        }
        guard let pipe = makeKernelPipe() else {
            throw BashRuntimeError.fatal(1)
        }
        let child = makeSubshell()
        let pathFD: Int32
        if output {
            // `>(…)`: the command writes to the pipe; the program reads it as stdin.
            child.descriptors[0]?.close()
            child.descriptors[0] = BashDescriptor(fd: pipe.read)
            pathFD = pipe.write
            deferredProcessSubstitutionFDs.append(pipe.write)
        } else {
            // `<(…)`: the program writes to the pipe; the command reads /dev/fd/pathFD.
            child.descriptors[1]?.close()
            child.descriptors[1] = BashDescriptor(fd: pipe.write)
            pathFD = pipe.read
            deferredProcessSubstitutionFDs.append(pipe.read)
        }
        // The descriptor named by /dev/fd/N is made inheritable only around the
        // spawn of a command (see runForegroundExternal), so other children never
        // inherit a stray pipe end and keep it from reaching EOF.
        runtime.lock.lock()
        runtime.activePathFDs.insert(pathFD)
        runtime.lock.unlock()
        let process = BashBackgroundProcess(identifier: runtime.nextPID())
        runtime.register(process)
        state.lastBackgroundIdentifier = process.identifier
        backgroundProcesses[process.identifier] = process
        child.currentBackgroundProcess = process
        Thread.detachNewThread {
            var status: Int32 = 0
            do {
                try child.executeProgram(program, topLevel: false)
                status = child.state.lastStatus
            } catch let exit as BashExit {
                switch exit {
                case .exit(let code): status = code & 0xFF
                case .return(let code): status = code & 0xFF
                default: status = child.state.lastStatus
                }
            } catch let error as BashRuntimeError {
                switch error {
                case .fatal(let code), .status(let code, _): status = code
                }
            } catch {
                status = 1
            }
            if child.state.traps[.exit] != nil {
                status = child.runExitTrap(status)
            }
            child.closeAllDescriptors()
            process.finish(status: status)
        }
        return "/dev/fd/\(pathFD)"
    }

    /// Process substitution for platforms without `/dev/fd`.
    ///
    /// `<(…)` runs the program and fills a temporary file the command reads by its path;
    /// a regular file needs no writer on the other end, so a reader that opens it late (or
    /// not at all) neither blocks nor loses the output. `>(…)` is a named pipe in the
    /// runtime's temporary directory: the command writes to it, a pump thread passes the
    /// bytes to the program's standard input, and the program reads until the writer closes.
    private func makeNamedPipeProcessSubstitution(_ program: BashProgram, output: Bool) throws -> String {
        let path = makeTemporaryFile(prefix: "ps")
        if !output {
            let (fileFD, _) = openFileDescriptor(path: path, flags: O_RDWR | O_CREAT | O_TRUNC, mode: 0o600)
            guard fileFD >= 0 else { throw BashRuntimeError.fatal(1) }
            let child = makeSubshell()
            child.descriptors[1]?.close()
            child.descriptors[1] = BashDescriptor(fd: fileFD)
            let process = BashBackgroundProcess(identifier: runtime.nextPID())
            runtime.register(process)
            state.lastBackgroundIdentifier = process.identifier
            backgroundProcesses[process.identifier] = process
            child.currentBackgroundProcess = process
            var status: Int32 = 0
            do {
                try child.executeProgram(program, topLevel: false)
                status = child.state.lastStatus
            } catch let exit as BashExit {
                switch exit {
                case .exit(let code): status = code & 0xFF
                case .return(let code): status = code & 0xFF
                default: status = child.state.lastStatus
                }
            } catch let error as BashRuntimeError {
                switch error {
                case .fatal(let code), .status(let code, _): status = code
                }
            } catch {
                status = 1
            }
            if child.state.traps[.exit] != nil {
                status = child.runExitTrap(status)
            }
            child.closeAllDescriptors()
            process.finish(status: status)
            return path
        }

        guard let pipe = makeKernelPipe() else {
            throw BashRuntimeError.fatal(1)
        }
        if mkfifo(path, 0o600) != 0 {
            systemClose(pipe.read)
            systemClose(pipe.write)
            throw BashRuntimeError.fatal(1)
        }
        let child = makeSubshell()
        // `>(…)`: the command writes to the named pipe; the program reads its stdin.
        child.descriptors[0]?.close()
        child.descriptors[0] = BashDescriptor(fd: pipe.read)
        let process = BashBackgroundProcess(identifier: runtime.nextPID())
        runtime.register(process)
        state.lastBackgroundIdentifier = process.identifier
        backgroundProcesses[process.identifier] = process
        child.currentBackgroundProcess = process
        Thread.detachNewThread { [path] in
            var buffer = [UInt8](repeating: 0, count: 16_384)
            // Blocks until the command opens the named pipe for writing.
            let fifo = path.withCString { open($0, O_RDONLY) }
            if fifo >= 0 {
                while true {
                    let count = namedPipeRead(fifo, &buffer)
                    if count <= 0 { break }
                    if !namedPipeWrite(pipe.write, buffer, count) { break }
                }
                systemClose(fifo)
            }
            systemClose(pipe.write)
        }
        Thread.detachNewThread {
            var status: Int32 = 0
            do {
                try child.executeProgram(program, topLevel: false)
                status = child.state.lastStatus
            } catch let exit as BashExit {
                switch exit {
                case .exit(let code): status = code & 0xFF
                case .return(let code): status = code & 0xFF
                default: status = child.state.lastStatus
                }
            } catch let error as BashRuntimeError {
                switch error {
                case .fatal(let code), .status(let code, _): status = code
                }
            } catch {
                status = 1
            }
            if child.state.traps[.exit] != nil {
                status = child.runExitTrap(status)
            }
            child.closeAllDescriptors()
            process.finish(status: status)
        }
        return path
    }

    /// Close the parent copies of pipes handed to process substitutions. Called after
    /// the command whose expansions created them has finished, so writers see EOF.
    func closeDeferredProcessSubstitutionFDs() {
        guard !deferredProcessSubstitutionFDs.isEmpty else { return }
        let fds = deferredProcessSubstitutionFDs
        deferredProcessSubstitutionFDs.removeAll()
        runtime.lock.lock()
        for fd in fds { runtime.activePathFDs.remove(fd) }
        runtime.lock.unlock()
        for fd in fds {
            systemClose(fd)
        }
    }

    // MARK: - Background processes

    /// Start a background subshell on its own thread, presented as a BashProcess.
    func launchBackgroundProcess(commandText: String, body: @escaping (BashInterpreter) -> Int32) -> BashBackgroundProcess {
        let child = makeSubshell()
        let process = BashBackgroundProcess(identifier: runtime.nextPID())
        runtime.register(process)
        state.lastBackgroundIdentifier = process.identifier
        state.jobs.append(BashJob(identifier: process.identifier, command: commandText, state: .running))
        backgroundProcesses[process.identifier] = process
        child.currentBackgroundProcess = process
        Thread.detachNewThread {
            let status = body(child)
            if child.state.traps[.exit] != nil {
                _ = child.runExitTrap(status)
            }
            child.closeAllDescriptors()
            process.finish(status: status)
        }
        return process
    }

    /// Execute a foreground external process (attaching it to the runtime so that
    /// interrupt() can terminate it), returning its raw wait status.
    func runForegroundExternal(_ request: BashCommandRequest) throws -> Int32 {
        // Process-substitution path descriptors are inheritable only while a child
        // is being spawned, and spawns are serialized so no unrelated child can
        // inherit a pipe end.
        runtime.spawnLock.lock()
        runtime.lock.lock()
        let active = Array(runtime.activePathFDs)
        runtime.lock.unlock()
        let pathFDs = active.filter { fd in
            let marker = "/dev/fd/\(fd)"
            return request.arguments.contains { $0.contains(marker) }
        }
        for fd in pathFDs { setCloseOnExec(fd, false) }
        let process: BashProcess
        do {
            process = try spawner.start(request)
        } catch {
            for fd in pathFDs { setCloseOnExec(fd, true) }
            runtime.spawnLock.unlock()
            throw error
        }
        for fd in pathFDs { setCloseOnExec(fd, true) }
        runtime.spawnLock.unlock()
        currentBackgroundProcess?.attach(process)
        runtime.lock.lock()
        runtime.foregroundProcess = process
        runtime.lock.unlock()
        defer {
            runtime.lock.lock()
            if runtime.foregroundProcess === process { runtime.foregroundProcess = nil }
            runtime.lock.unlock()
        }
        return process.wait()
    }
}
