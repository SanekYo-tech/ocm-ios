import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// File-system and process builtins: cd/pwd/pushd/popd/dirs, umask, times, ulimit.

extension BashInterpreter {

    // MARK: - cd helpers

    func normalizeLexicalPath(_ path: String) -> String {
        let scalars = Array(path.unicodeScalars)
        guard scalars.first == "/" else {
            return normalizeLexicalPath(state.directory + "/" + path)
        }
        var components: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in scalars.dropFirst() {
            if scalar == "/" {
                let piece = String(current)
                current = String.UnicodeScalarView()
                if piece.isEmpty || piece == "." { continue }
                if piece == ".." {
                    if !components.isEmpty { components.removeLast() }
                } else {
                    components.append(piece)
                }
            } else {
                current.append(scalar)
            }
        }
        let piece = String(current)
        if !piece.isEmpty && piece != "." {
            if piece == ".." {
                if !components.isEmpty { components.removeLast() }
            } else {
                components.append(piece)
            }
        }
        return "/" + components.joined(separator: "/")
    }

    func resolveDirectory(_ target: String, physical: Bool) -> (path: String?, error: String?) {
        var candidate: String
        if target.hasPrefix("/") {
            candidate = target
        } else {
            candidate = state.directory.hasSuffix("/") ? state.directory + target : state.directory + "/" + target
        }
        if physical {
            if let real = filesystem.realPath(candidate) {
                var info = stat()
                if stat(normalString(real), &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR {
                    return (real, nil)
                }
                return (nil, "Not a directory")
            }
            let fsPath = normalString(candidate)
            var info = stat()
            if stat(fsPath, &info) != 0 {
                return (nil, errnoDescription(errno))
            }
            if (info.st_mode & S_IFMT) != S_IFDIR {
                return (nil, "Not a directory")
            }
            return (nil, "Permission denied")
        }
        let normalized = normalizeLexicalPath(candidate)
        let fsPath = normalString(normalized)
        var info = stat()
        if stat(fsPath, &info) != 0 {
            return (nil, errnoDescription(errno))
        }
        if (info.st_mode & S_IFMT) != S_IFDIR {
            return (nil, "Not a directory")
        }
        return (normalized, nil)
    }

    func setCurrentDirectory(_ path: String) {
        let old = state.directory
        state.previousDirectory = old
        state.directory = path
        if var pwd = state.variables["PWD"] {
            pwd.value = .scalar(path)
            state.variables["PWD"] = pwd
        } else {
            state.variables["PWD"] = BashVariable(value: .scalar(path), attributes: .exported)
        }
        if var oldpwd = state.variables["OLDPWD"] {
            oldpwd.value = .scalar(old)
            state.variables["OLDPWD"] = oldpwd
        } else {
            state.variables["OLDPWD"] = BashVariable(value: .scalar(old), attributes: .exported)
        }
    }

    func builtinCd(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var physical: Bool? = nil
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; break }
            if arg.hasPrefix("-") && arg != "-" && arg.count > 1 {
                var valid = true
                for char in arg.dropFirst() {
                    switch char {
                    case "L": physical = false
                    case "P": physical = true
                    case "e": break
                    case "@": break
                    default: valid = false
                    }
                }
                if valid { index += 1; continue }
            }
            break
        }
        let rest = Array(args[index...])
        if rest.count > 1 {
            reportBuiltinError("cd", "too many arguments")
            return 1
        }
        var printNewDirectory = false
        var target: String
        if let first = rest.first {
            if first == "-" {
                guard let previous = state.previousDirectory ?? (rawVariable("OLDPWD").flatMap { scalarString($0) }) else {
                    reportBuiltinError("cd", "OLDPWD not set")
                    return 1
                }
                target = previous
                printNewDirectory = true
            } else {
                target = first
            }
        } else {
            guard let home = scalarString(rawVariable("HOME")), !home.isEmpty else {
                reportBuiltinError("cd", "HOME not set")
                return 1
            }
            target = home
        }
        // CDPATH search for relative names that do not start with ./ or ../.
        var directoryDisplay: String?
        let searchable = !target.hasPrefix("/") && !target.hasPrefix("./") && !target.hasPrefix("../")
            && target != "." && target != ".."
        if searchable, let cdpathVariable = rawVariable("CDPATH"), let cdpath = scalarString(cdpathVariable) {
            for component in cdpath.split(separator: ":", omittingEmptySubsequences: false) {
                let entry = String(component)
                let candidate = entry.isEmpty ? target : (entry.hasSuffix("/") ? entry + target : entry + "/" + target)
                let checkPath = candidate.hasPrefix("/") ? candidate : (state.directory.hasSuffix("/") ? state.directory + candidate : state.directory + "/" + candidate)
                if filesystem.isDirectory(normalString(checkPath)) {
                    target = candidate
                    if entry != "." && !entry.isEmpty {
                        directoryDisplay = candidate
                        printNewDirectory = true
                    }
                    break
                }
            }
        }

        let isPhysical = physical ?? state.options.physical
        let resolved = resolveDirectory(target, physical: isPhysical)
        guard let newPath = resolved.path else {
            reportBuiltinError("cd", "\(rest.first ?? target): \(resolved.error ?? "No such file or directory")")
            return 1
        }
        setCurrentDirectory(newPath)
        if printNewDirectory {
            let display = directoryDisplay ?? newPath
            if !writeChecked(display + "\n", to: 1, builtin: "cd") { return 1 }
        }
        return 0
    }

    func builtinPwd(_ arguments: [String]) -> Int32 {
        var physical = false
        for arg in arguments {
            if arg == "--" { break }
            if arg.hasPrefix("-") && arg.count > 1 {
                for char in arg.dropFirst() {
                    switch char {
                    case "P": physical = true
                    case "L": physical = false
                    default: break
                    }
                }
            }
        }
        var path = state.directory
        if physical, let real = filesystem.realPath(state.directory) {
            path = real
        }
        return writeChecked(path + "\n", to: 1, builtin: "pwd") ? 0 : 1
    }

    // MARK: - Directory stack

    func directoryStackEntries() -> [String] {
        return [state.directory] + state.directoryStack
    }

    func applyDirectoryStack(_ entries: [String]) {
        guard let first = entries.first else { return }
        if first != state.directory {
            let old = state.directory
            state.previousDirectory = old
            state.directory = first
            if var pwd = state.variables["PWD"] {
                pwd.value = .scalar(first)
                state.variables["PWD"] = pwd
            } else {
                state.variables["PWD"] = BashVariable(value: .scalar(first), attributes: .exported)
            }
            if var oldpwd = state.variables["OLDPWD"] {
                oldpwd.value = .scalar(old)
                state.variables["OLDPWD"] = oldpwd
            } else {
                state.variables["OLDPWD"] = BashVariable(value: .scalar(old), attributes: .exported)
            }
        }
        state.directoryStack = Array(entries.dropFirst())
    }

    func printDirectoryStack() {
        let entries = directoryStackEntries()
        writeChecked(entries.joined(separator: " ") + "\n", to: 1, builtin: "dirs")
    }

    func builtinPushd(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var noDirectoryChange = false
        if args.first == "-n" { noDirectoryChange = true; args.removeFirst() }
        if args.first == "--" { args.removeFirst() }
        if args.isEmpty {
            let entries = directoryStackEntries()
            guard entries.count > 1 else {
                reportBuiltinError("pushd", "no other directory")
                return 1
            }
            let rotated = [entries[1], entries[0]] + entries.dropFirst(2)
            if !noDirectoryChange { applyDirectoryStack(rotated) }
            printDirectoryStack()
            return 0
        }
        let arg = args[0]
        if (arg.hasPrefix("+") || arg.hasPrefix("-")), let number = Int(arg.dropFirst()) {
            let entries = directoryStackEntries()
            let count = entries.count
            guard count > 1 else {
                reportBuiltinError("pushd", "no other directory")
                return 1
            }
            var index = arg.hasPrefix("+") ? number : count - number
            if arg.hasPrefix("-") && number == 0 { index = 0 }
            guard index >= 0 && index < count else {
                reportBuiltinError("pushd", "\(arg): directory stack index out of range")
                return 1
            }
            let rotated = Array(entries[index...]) + Array(entries[..<index])
            if !noDirectoryChange { applyDirectoryStack(rotated) }
            printDirectoryStack()
            return 0
        }
        let physical = state.options.physical
        let resolved = resolveDirectory(arg, physical: physical)
        guard let newPath = resolved.path else {
            reportBuiltinError("pushd", "\(arg): \(resolved.error ?? "No such file or directory")")
            return 1
        }
        let old = state.directory
        if !noDirectoryChange {
            state.directoryStack.insert(old, at: 0)
            let entries = directoryStackEntries()
            var applied = entries
            if applied.first != newPath {
                if var pwd = state.variables["PWD"] { pwd.value = .scalar(newPath); state.variables["PWD"] = pwd }
                else { state.variables["PWD"] = BashVariable(value: .scalar(newPath), attributes: .exported) }
                if var oldpwd = state.variables["OLDPWD"] { oldpwd.value = .scalar(old); state.variables["OLDPWD"] = oldpwd }
                else { state.variables["OLDPWD"] = BashVariable(value: .scalar(old), attributes: .exported) }
                applied[0] = newPath
                state.previousDirectory = old
                state.directory = newPath
            }
        }
        printDirectoryStack()
        return 0
    }

    func builtinPopd(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        if args.first == "-n" { args.removeFirst() }
        if args.first == "--" { args.removeFirst() }
        let entries = directoryStackEntries()
        if let arg = args.first, (arg.hasPrefix("+") || arg.hasPrefix("-")), let number = Int(arg.dropFirst()) {
            guard entries.count > 1 else {
                reportBuiltinError("popd", "directory stack empty")
                return 1
            }
            let realIndex: Int
            if arg.hasPrefix("+") {
                realIndex = number
            } else {
                realIndex = entries.count - 1 - number
            }
            guard realIndex >= 0 && realIndex < entries.count else {
                reportBuiltinError("popd", "directory stack empty")
                return 1
            }
            var remaining = entries
            remaining.remove(at: realIndex)
            applyDirectoryStack(remaining)
            printDirectoryStack()
            return 0
        }
        guard entries.count > 1 else {
            reportBuiltinError("popd", "directory stack empty")
            return 1
        }
        let remaining = Array(entries.dropFirst())
        applyDirectoryStack(remaining)
        printDirectoryStack()
        return 0
    }

    func builtinDirs(_ arguments: [String]) -> Int32 {
        var args = arguments
        var verbose = false
        var perLine = false
        var clear = false
        var selector: String?
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; continue }
            if arg.hasPrefix("-") && arg.count > 1 {
                var valid = true
                for char in arg.dropFirst() {
                    switch char {
                    case "v": verbose = true
                    case "p": perLine = true
                    case "l": break
                    case "c": clear = true
                    default: valid = false
                    }
                }
                if valid { index += 1; continue }
            }
            if arg.hasPrefix("+") || arg.hasPrefix("-") {
                selector = arg
                index += 1
                continue
            }
            index += 1
        }
        var entries = directoryStackEntries()
        if clear {
            state.directoryStack.removeAll()
            if selector == nil && !verbose && !perLine { return 0 }
            entries = directoryStackEntries()
        }
        if let selector = selector, let number = Int(selector.dropFirst()) {
            let chosen = selector.hasPrefix("+") ? number : entries.count - 1 - number
            guard chosen >= 0 && chosen < entries.count else {
                reportBuiltinError("dirs", "directory stack empty")
                return 1
            }
            writeChecked(entries[chosen] + "\n", to: 1, builtin: "dirs")
            return 0
        }
        if verbose {
            for (offset, entry) in entries.enumerated() {
                writeChecked(String(format: "%2d  %@", offset, entry as NSString) + "\n", to: 1, builtin: "dirs")
            }
            return 0
        }
        if perLine {
            for entry in entries {
                writeChecked(entry + "\n", to: 1, builtin: "dirs")
            }
            return 0
        }
        writeChecked(entries.joined(separator: " ") + "\n", to: 1, builtin: "dirs")
        return 0
    }

    // MARK: - umask

    func symbolicPermissions(_ allowed: Int, who: Character) -> String {
        let shift: Int
        switch who {
        case "u": shift = 6
        case "g": shift = 3
        default: shift = 0
        }
        let bits = (allowed >> shift) & 7
        var text = ""
        if bits & 4 != 0 { text += "r" }
        if bits & 2 != 0 { text += "w" }
        if bits & 1 != 0 { text += "x" }
        return text
    }

    func builtinUmask(_ arguments: [String]) -> Int32 {
        var args = arguments
        var symbolic = false
        var printMode = false
        while let first = args.first, first == "-S" || first == "-p" {
            if first == "-S" { symbolic = true }
            if first == "-p" { printMode = true }
            args.removeFirst()
        }
        if let mode = args.first {
            let scalars = Array(mode.unicodeScalars)
            if let first = scalars.first, first.isASCIIDigit {
                guard mode.unicodeScalars.allSatisfy({ $0.isASCIIOctalDigit }), let value = Int(mode, radix: 8), value <= 0o777 else {
                    reportBuiltinError("umask", "\(mode): octal number out of range")
                    return 1
                }
                state.umaskValue = value
                return 0
            }
            // Symbolic mode.
            var allowed = (~state.umaskValue) & 0o777
            for clause in mode.split(separator: ",", omittingEmptySubsequences: false) {
                let chars = Array(clause)
                var position = 0
                var whoMask = 0
                var explicitWho = false
                while position < chars.count {
                    switch chars[position] {
                    case "u": whoMask |= 0o700; explicitWho = true; position += 1
                    case "g": whoMask |= 0o070; explicitWho = true; position += 1
                    case "o": whoMask |= 0o007; explicitWho = true; position += 1
                    case "a": whoMask |= 0o777; explicitWho = true; position += 1
                    default: break
                    }
                    if position < chars.count, !"ugoarwxXst+-=".contains(chars[position]) { break }
                    if !explicitWho && !(position < chars.count && "ugoa".contains(chars[position])) { break }
                    if !explicitWho || (position < chars.count && !"ugoa".contains(chars[position])) { break }
                }
                if !explicitWho { whoMask = 0o777 }
                while position < chars.count {
                    let op = chars[position]
                    guard op == "+" || op == "-" || op == "=" else {
                        reportBuiltinError("umask", "`\(op)': invalid symbolic mode operator")
                        return 1
                    }
                    position += 1
                    var permissions = 0
                    while position < chars.count, chars[position] != "+", chars[position] != "-", chars[position] != "=" {
                        let permission = chars[position]
                        var bit = 0
                        switch permission {
                        case "r": bit = 4
                        case "w": bit = 2
                        case "x", "X": bit = 1
                        case "s", "t": bit = 0
                        default:
                            reportBuiltinError("umask", "`\(permission)': invalid symbolic mode character")
                            return 1
                        }
                        permissions |= bit
                        position += 1
                    }
                    var expanded = 0
                    if whoMask & 0o700 != 0 { expanded |= permissions << 6 }
                    if whoMask & 0o070 != 0 { expanded |= permissions << 3 }
                    if whoMask & 0o007 != 0 { expanded |= permissions }
                    switch op {
                    case "+": allowed |= expanded
                    case "-": allowed &= ~expanded
                    default:
                        allowed &= ~whoMask
                        allowed |= expanded
                    }
                }
            }
            state.umaskValue = (~allowed) & 0o777
            return 0
        }
        if symbolic {
            let allowed = (~state.umaskValue) & 0o777
            writeChecked("u=\(symbolicPermissions(allowed, who: "u")),g=\(symbolicPermissions(allowed, who: "g")),o=\(symbolicPermissions(allowed, who: "o"))\n",
                         to: 1, builtin: "umask")
        } else if printMode {
            writeChecked(String(format: "umask %04o\n", state.umaskValue & 0o777), to: 1, builtin: "umask")
        } else {
            writeChecked(String(format: "%04o\n", state.umaskValue & 0o777), to: 1, builtin: "umask")
        }
        return 0
    }

    // MARK: - times / ulimit

    func builtinTimes(_ arguments: [String]) -> Int32 {
        var selfUsage = rusage()
        var childUsage = rusage()
        getrusage(0, &selfUsage)
        getrusage(-1, &childUsage)
        func format(_ usage: rusage) -> String {
            let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000.0
            let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000.0
            func piece(_ value: Double) -> String {
                let minutes = Int(value) / 60
                let seconds = value - Double(minutes * 60)
                return String(format: "%dm%.3fs", minutes, seconds)
            }
            return piece(user) + " " + piece(system)
        }
        writeChecked(format(selfUsage) + "\n" + format(childUsage) + "\n", to: 1, builtin: "times")
        return 0
    }

    func builtinUlimit(_ arguments: [String]) -> Int32 {
        var args = arguments
        var resource = "f"
        var hard = false
        var all = false
        var printAll = false
        while let first = args.first, first.hasPrefix("-"), first.count > 1 {
            let flags = Array(first.dropFirst())
            args.removeFirst()
            if flags.count > 1 {
                for char in flags {
                    switch char {
                    case "a": all = true
                    case "H": hard = true
                    case "S": hard = false
                    case "n", "f", "t", "u", "v", "s", "c", "d", "l", "m", "p", "q", "e", "i", "x": resource = String(char)
                    case "p": printAll = true
                    default: break
                    }
                }
            } else {
                switch flags[0] {
                case "a": all = true
                case "H": hard = true
                case "S": hard = false
                case "p": printAll = true
                default: resource = String(flags[0])
                }
            }
        }
        func resourceID(_ key: String) -> Int32 {
            let raw: Int32
            switch key {
            case "n": raw = 7
            case "f": raw = 1
            case "t": raw = 0
            case "u": raw = 6
            case "s": raw = 3
            case "c": raw = 4
            case "d": raw = 2
            case "m": raw = 5
            case "v": raw = 9
            case "l": raw = 8
            case "e": raw = 13
            case "i": raw = 11
            default: raw = 1
            }
            return raw
        }
        func formatValue(_ key: String, _ value: rlim_t) -> String {
            if value == rlim_t.max { return "unlimited" }
            if key == "f" { return String(value / 1024) }
            return String(value)
        }
        if all {
            let resources: [(String, String)] = [
                ("-c", "core file size"), ("-d", "data seg size"), ("-e", "scheduling priority"),
                ("-f", "file size"), ("-i", "pending signals"), ("-l", "max locked memory"),
                ("-m", "max memory size"), ("-n", "open files"), ("-p", "pipe size"),
                ("-s", "stack size"), ("-t", "cpu time"), ("-u", "max user processes"),
                ("-v", "virtual memory"),
            ]
            for (flag, label) in resources {
                let key = String(flag.dropFirst())
                var limit = rlimit()
                getrlimit(resourceID(key), &limit)
                let value = hard ? limit.rlim_max : limit.rlim_cur
                write(String(format: "%-25@ %@\n", label as NSString, formatValue(key, value) as NSString), to: 1)
            }
            return 0
        }
        var limit = rlimit()
        if getrlimit(resourceID(resource), &limit) != 0 {
            reportBuiltinError("ulimit", "cannot get limit: \(errnoDescription(errno))")
            return 1
        }
        if let newValue = args.first {
            var updated = limit
            let isHard = hard
            if newValue == "unlimited" {
                if isHard { updated.rlim_max = rlim_t.max } else { updated.rlim_cur = rlim_t.max }
            } else if let number = UInt64(newValue) {
                var value = number
                if resource == "f" { value = number * 1024 }
                if isHard { updated.rlim_max = rlim_t(value) } else { updated.rlim_cur = rlim_t(value) }
            } else {
                reportBuiltinError("ulimit", "\(newValue): invalid number")
                return 1
            }
            if setrlimit(resourceID(resource), &updated) != 0 {
                reportBuiltinError("ulimit", "cannot modify limit: \(errnoDescription(errno))")
                return 1
            }
            return 0
        }
        let value = hard ? limit.rlim_max : limit.rlim_cur
        write(formatValue(resource, value) + "\n", to: 1)
        return 0
    }
}
