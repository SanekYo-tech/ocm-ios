import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Redirections: opening files, descriptor duplication and closing, here-documents,
// here-strings, and `{var}` descriptor variables.

struct RedirectionScope {
    var saved: [Int32: BashDescriptor?] = [:]
    var savedKeys = Set<Int32>()
    var fdVariables: [(name: String, indexText: String?)] = []
}

extension BashDescriptor {
    /// Like read(_:) but reports the errno of a failed kernel read (for `read < dir`).
    func readWithError(_ count: Int) -> (bytes: [UInt8], error: Int32?) {
        if isClosed || count <= 0 { return ([], nil) }
        if let buffer = channel.buffer {
            return (buffer.read(count), nil)
        }
        guard let fd = channel.kernelFD else { return ([], EBADF) }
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
                return ([], errno)
            }
            if n == 0 { return ([], nil) }
            return (Array(storage[0..<n]), nil)
        }
    }
}

extension BashInterpreter {

    func errnoDescription(_ code: Int32) -> String {
        if let text = strerror(code) {
            return String(cString: text)
        }
        return "Unknown error"
    }

    func findFreeDescriptor(startingAt start: Int32 = 10) -> Int32 {
        var fd = start
        while fd < 1024 {
            if descriptors[fd] == nil { return fd }
            fd += 1
        }
        return start
    }

    /// Expand the target word of a redirection. Returns nil after printing the error.
    func expandRedirectionTarget(_ redirection: BashRedirection) throws -> String? {
        let expanded: [String]
        do {
            expanded = try expandWord(redirection.target)
        } catch let error as BashRuntimeError {
            throw error
        } catch let error as BashVariableError {
            reportError(error.text)
            throw BashRuntimeError.fatal(1)
        }
        if expanded.count == 1 {
            return expanded[0]
        }
        // Empty expansion or multiple fields: ambiguous.
        let original = redirection.target.plainText
        reportError("\(original): ambiguous redirect")
        return nil
    }

    func replaceDescriptor(fd: Int32, with newDescriptor: BashDescriptor?, scope: inout RedirectionScope, persistent: Bool) {
        if persistent {
            let old = descriptors[fd]
            if let newDescriptor = newDescriptor {
                descriptors[fd] = newDescriptor
            } else {
                descriptors.removeValue(forKey: fd)
            }
            old?.close()
        } else {
            if !scope.savedKeys.contains(fd) {
                scope.savedKeys.insert(fd)
                scope.saved[fd] = descriptors[fd]
            }
            if let newDescriptor = newDescriptor {
                descriptors[fd] = newDescriptor
            } else {
                descriptors.removeValue(forKey: fd)
            }
        }
    }

    func restoreRedirections(_ scope: RedirectionScope) {
        for fd in scope.savedKeys {
            let old = scope.saved[fd] ?? nil
            descriptors[fd]?.close()
            if let old = old {
                descriptors[fd] = old
            } else {
                descriptors.removeValue(forKey: fd)
            }
        }
    }

    func openFileDescriptor(path: String, flags: Int32, mode: mode_t = 0o666) -> (fd: Int32, error: Int32) {
        let fsPath = normalString(resolveShellPath(path))
        while true {
            let fd = fsPath.withCString { open($0, flags, mode) }
            if fd < 0 {
                if errno == EINTR { continue }
                return (-1, errno)
            }
            setCloseOnExec(fd, true)
            return (fd, 0)
        }
    }

    /// Special paths that name the shell's own standard descriptors (in an in-process
    /// shell the test process's fd 1 is not the shell's).
    func standardStreamDescriptor(for path: String) -> BashDescriptor? {
        // Opening /dev/stdin on a regular file gives a fresh file description
        // positioned at the start, as the kernel does for /proc/self/fd/N.
        if path == "/dev/stdin", let descriptor = descriptors[0], !descriptor.isClosed,
           let kernel = descriptor.kernelFD {
            var info = stat()
            if fstat(kernel, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG {
                let (newFD, _) = openFileDescriptor(path: "/proc/self/fd/\(kernel)", flags: O_RDONLY)
                if newFD >= 0 { return BashDescriptor(fd: newFD) }
            }
        }
        switch path {
        case "/dev/stdin": return descriptors[0]?.duplicate()
        case "/dev/stdout": return descriptors[1]?.duplicate()
        case "/dev/stderr": return descriptors[2]?.duplicate()
        default:
            if path.hasPrefix("/dev/fd/"), let number = Int32(path.dropFirst(8)) {
                if let existing = descriptors[number], !existing.isClosed {
                    return existing.duplicate()
                }
            }
            return nil
        }
    }

    /// Apply a list of redirections. Returns the scope to restore (temporary) and whether
    /// all of them succeeded. On failure the caller restores the scope and skips the command.
    func applyRedirections(_ list: [BashRedirection], persistent: Bool) throws -> (scope: RedirectionScope, ok: Bool) {
        var scope = RedirectionScope()
        for redirection in list {
            let ok = try applyOneRedirection(redirection, scope: &scope, persistent: persistent)
            if !ok { return (scope, false) }
        }
        return (scope, true)
    }

    func expandHereDocument(_ redirection: BashRedirection) throws -> String {
        let delimiterWord = redirection.target
        let delimiter = delimiterWord.plainText
        let quoted = wordHasQuoting(delimiterWord)
        var body = redirection.body ?? ""
        if case .hereDocument(_, let stripTabs) = redirection.kind, stripTabs {
            body = stripLeadingTabs(body)
        }
        if quoted { return body }
        return try expandHereDocumentText(body)
    }

    func stripLeadingTabs(_ text: String) -> String {
        var lines: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var scalars = Array(line.unicodeScalars)
            while let first = scalars.first, first == "\t" { scalars.removeFirst() }
            lines.append(String(String.UnicodeScalarView(scalars)))
        }
        return lines.joined(separator: "\n")
    }

    func wordHasQuoting(_ word: BashWord) -> Bool {
        for part in word.parts {
            switch part {
            case .literal(let text):
                if text.unicodeScalars.contains("\\") { return true }
            case .singleQuoted, .doubleQuoted, .ansiCQuoted:
                return true
            default:
                break
            }
        }
        return false
    }

    /// Expand a here-document body like a double-quoted word, except that quotes are
    /// ordinary characters and backslash only escapes `$`, `` ` ``, `\` and newline.
    func expandHereDocumentText(_ body: String) throws -> String {
        let scalars = Array(body.unicodeScalars)
        var result: [ExpandedElem] = []
        var index = 0
        func appendPlain(_ text: String) {
            for scalar in expansionElements(text) {
                result.append(ExpandedElem(scalar: scalar, active: false, split: false))
            }
        }
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\\" {
                if index + 1 < scalars.count {
                    let next = scalars[index + 1]
                    if next == "$" || next == "`" || next == "\\" {
                        appendPlain(String(next))
                        index += 2
                        continue
                    }
                    if next == "\n" {
                        index += 2
                        continue
                    }
                }
                appendPlain("\\")
                index += 1
                continue
            }
            if scalar == "$" || scalar == "`" {
                let rest = Array(scalars[index...])
                let lexer = BashLexer(scalars: rest, extendedGlobbing: state.options.extglob)
                do {
                    if scalar == "$" {
                        if let part = try lexer.readDollarPart(inDoubleQuotes: true) {
                            let raw = try expandPartsRaw([part], inQuotes: true)
                            for field in raw.fields {
                                result.append(contentsOf: field.elems)
                            }
                            index += lexer.index
                            continue
                        }
                    } else {
                        let raw = try lexer.readBackticks()
                        index += lexer.index
                        let program = try BashParser.parse(unescapeBackticks(raw),
                                                           options: BashParserOptions(extendedGlobbing: state.options.extglob))
                        let (output, status) = commandSubstitution(program)
                        state.lastStatus = status
                        lastCommandSubstitutionStatus = status
                        appendPlain(output)
                        continue
                    }
                } catch let error as BashSyntaxError {
                    writeError("\(state.scriptName): -c: line \(error.position.line): \(error.message)\n")
                    throw BashRuntimeError.fatal(2)
                } catch let failure as BashArithmeticFailure {
                    reportError(failure.formatted(expression: restText(rest)))
                    throw BashRuntimeError.fatal(1)
                } catch let variableError as BashVariableError {
                    reportError(variableError.text)
                    throw BashRuntimeError.fatal(1)
                }
                appendPlain(String(scalar))
                index += 1
                continue
            }
            appendPlain(String(scalar))
            index += 1
        }
        return expansionString(result.map { $0.scalar })
    }

    private func restText(_ scalars: [Unicode.Scalar]) -> String {
        return String(String.UnicodeScalarView(scalars))
    }

    private func applyOneRedirection(_ redirection: BashRedirection, scope: inout RedirectionScope,
                                     persistent: Bool) throws -> Bool {
        var fd = redirection.effectiveFD
        var fdVariable: (name: String, indexText: String?)?

        if let variableText = redirection.fdVariable {
            let parsed = parseNameWithSubscript(variableText)
            let baseName = parsed?.name ?? variableText
            let indexText = parsed?.index
            // Closing via a variable: `{fd}>&-` / `{arr[1]}>&-` names an existing fd.
            if case .duplicate = redirection.kind, redirection.target.plainText == "-" {
                let value = try lookupFDVariable(name: baseName, indexText: indexText)
                guard let number = value else {
                    reportError("\(variableText): Bad file descriptor")
                    return false
                }
                fd = number
                closeDescriptorForRedirection(fd: fd, scope: &scope, persistent: persistent)
                unsetFDVariable(name: baseName, indexText: indexText)
                return true
            }
            // Allocate a new descriptor.
            fd = findFreeDescriptor()
            fdVariable = (baseName, indexText)
        }

        switch redirection.kind {
        case .input:
            guard let target = try expandRedirectionTarget(redirection) else { return false }
            if let special = standardStreamDescriptor(for: target) {
                replaceDescriptor(fd: fd, with: special, scope: &scope, persistent: persistent)
                break
            }
            let (newFD, error) = openFileDescriptor(path: target, flags: O_RDONLY)
            if newFD < 0 {
                reportError("\(target): \(errnoDescription(error))")
                return false
            }
            replaceDescriptor(fd: fd, with: BashDescriptor(fd: newFD, isTerminal: isatty(newFD) != 0), scope: &scope, persistent: persistent)

        case .output(let append, let force):
            guard let target = try expandRedirectionTarget(redirection) else { return false }
            if let special = standardStreamDescriptor(for: target) {
                replaceDescriptor(fd: fd, with: special, scope: &scope, persistent: persistent)
                break
            }
            if state.options.noclobber && !force && !append {
                var info = stat()
                let fsPath = normalString(resolveShellPath(target))
                let exists = fsPath.withCString { lstat($0, &info) } == 0
                if exists && (info.st_mode & S_IFMT) == S_IFREG {
                    reportError("\(target): cannot overwrite existing file")
                    return false
                }
                if !exists {
                    let flags: Int32 = O_WRONLY | O_CREAT | O_EXCL | (append ? O_APPEND : 0)
                    let (newFD, error) = openFileDescriptor(path: target, flags: flags, mode: 0o666 & ~mode_t(state.umaskValue))
                    if newFD < 0 {
                        reportError("\(target): \(errnoDescription(error))")
                        return false
                    }
                    replaceDescriptor(fd: fd, with: BashDescriptor(fd: newFD), scope: &scope, persistent: persistent)
                    break
                }
            }
            var flags: Int32 = O_WRONLY | O_CREAT
            if append { flags |= O_APPEND } else { flags |= O_TRUNC }
            let (newFD, error) = openFileDescriptor(path: target, flags: flags, mode: 0o666 & ~mode_t(state.umaskValue))
            if newFD < 0 {
                reportError("\(target): \(errnoDescription(error))")
                return false
            }
            replaceDescriptor(fd: fd, with: BashDescriptor(fd: newFD), scope: &scope, persistent: persistent)

        case .inputOutput:
            guard let target = try expandRedirectionTarget(redirection) else { return false }
            if let special = standardStreamDescriptor(for: target) {
                replaceDescriptor(fd: fd, with: special, scope: &scope, persistent: persistent)
                break
            }
            let flags: Int32 = O_RDWR | O_CREAT
            let (newFD, error) = openFileDescriptor(path: target, flags: flags, mode: 0o666 & ~mode_t(state.umaskValue))
            if newFD < 0 {
                reportError("\(target): \(errnoDescription(error))")
                return false
            }
            replaceDescriptor(fd: fd, with: BashDescriptor(fd: newFD), scope: &scope, persistent: persistent)

        case .outputAndError(let append):
            guard let target = try expandRedirectionTarget(redirection) else { return false }
            if let special = standardStreamDescriptor(for: target) {
                replaceDescriptor(fd: 1, with: special, scope: &scope, persistent: persistent)
                replaceDescriptor(fd: 2, with: special.duplicate(), scope: &scope, persistent: persistent)
                break
            }
            var flags: Int32 = O_WRONLY | O_CREAT
            if append { flags |= O_APPEND } else { flags |= O_TRUNC }
            let (newFD, error) = openFileDescriptor(path: target, flags: flags, mode: 0o666 & ~mode_t(state.umaskValue))
            if newFD < 0 {
                reportError("\(target): \(errnoDescription(error))")
                return false
            }
            let descriptor = BashDescriptor(fd: newFD)
            replaceDescriptor(fd: 1, with: descriptor, scope: &scope, persistent: persistent)
            replaceDescriptor(fd: 2, with: descriptor.duplicate(), scope: &scope, persistent: persistent)
            fd = 1

        case .duplicate(let output):
            // Expand without word splitting: the target is one word (a number, `-`,
            // a variable name, or a file name for `>&file`).
            let expanded: String
            do {
                expanded = try evaluateWord(redirection.target)
            } catch let error as BashRuntimeError {
                throw error
            } catch let error as BashVariableError {
                reportError(error.text)
                throw BashRuntimeError.fatal(1)
            }
            if expanded == "-" {
                closeDescriptorForRedirection(fd: fd, scope: &scope, persistent: persistent)
                // Closing stdout/stderr permanently via exec removes it; fine.
                break
            }
            if let number = Int32(expanded), String(number) == expanded {
                guard let source = descriptors[number], !source.isClosed else {
                    reportError("\(number): Bad file descriptor")
                    return false
                }
                replaceDescriptor(fd: fd, with: source.duplicate(), scope: &scope, persistent: persistent)
                break
            }
            if output && fd == 1 && !expanded.isEmpty {
                // `>&file` and `1>&file` behave as `&>file` in bash.
                if let special = standardStreamDescriptor(for: expanded) {
                    replaceDescriptor(fd: 1, with: special, scope: &scope, persistent: persistent)
                    replaceDescriptor(fd: 2, with: special.duplicate(), scope: &scope, persistent: persistent)
                    break
                }
                let flags: Int32 = O_WRONLY | O_CREAT | O_TRUNC
                let (newFD, error) = openFileDescriptor(path: expanded, flags: flags, mode: 0o666 & ~mode_t(state.umaskValue))
                if newFD < 0 {
                    reportError("\(expanded): \(errnoDescription(error))")
                    return false
                }
                let descriptor = BashDescriptor(fd: newFD)
                replaceDescriptor(fd: 1, with: descriptor, scope: &scope, persistent: persistent)
                replaceDescriptor(fd: 2, with: descriptor.duplicate(), scope: &scope, persistent: persistent)
                break
            }
            reportError("\(redirection.target.plainText): ambiguous redirect")
            return false

        case .hereDocument:
            let body = try expandHereDocument(redirection)
            let buffer = BashBuffer(rawBytes(of: body), closed: true)
            replaceDescriptor(fd: fd, with: BashDescriptor(buffer: buffer), scope: &scope, persistent: persistent)

        case .hereString:
            let text: String
            do {
                text = try evaluateWord(redirection.target)
            } catch let error as BashRuntimeError {
                throw error
            } catch let error as BashVariableError {
                reportError(error.text)
                throw BashRuntimeError.fatal(1)
            }
            let buffer = BashBuffer(rawBytes(of: text + "\n"), closed: true)
            replaceDescriptor(fd: fd, with: BashDescriptor(buffer: buffer), scope: &scope, persistent: persistent)
        }

        if let variable = fdVariable {
            try assignFDVariable(name: variable.name, indexText: variable.indexText, value: fd)
        }
        return true
    }

    func closeDescriptorForRedirection(fd: Int32, scope: inout RedirectionScope, persistent: Bool) {
        replaceDescriptor(fd: fd, with: nil, scope: &scope, persistent: persistent)
    }

    func lookupFDVariable(name: String, indexText: String?) throws -> Int32? {
        if let subscriptText = indexText {
            let resolved = try resolveNameref(name)
            guard let variable = resolved.variable, case .indexed(let elements) = variable.value else { return nil }
            let index = Int((try? evaluateArithmetic(subscriptText)) ?? 0)
            guard let text = elements[index] else { return nil }
            return Int32(text)
        }
        return Int32(scalarString(rawVariable(name)) ?? "")
    }

    func assignFDVariable(name: String, indexText: String?, value: Int32) throws {
        if let subscriptText = indexText {
            try assignElementInternal(name, subscriptText: subscriptText, value: String(value), append: false, local: false, global: false)
        } else {
            try assignScalar(name, String(value))
        }
    }

    func unsetFDVariable(name: String, indexText: String?) {
        if let subscriptText = indexText {
            let resolved = try? resolveNameref(name)
            if let resolved = resolved, var variable = rawVariable(resolved.name), case .indexed(var elements) = variable.value {
                let index = Int((try? evaluateArithmetic(subscriptText)) ?? 0)
                elements.removeValue(forKey: index)
                variable.value = .indexed(elements)
                writeRawVariable(resolved.name, variable)
            }
        } else {
            removeRawVariable(name)
        }
    }
}
