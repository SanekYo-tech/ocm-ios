import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Stage 4: the shell builtins. This file holds the registry, control flow, echo,
// eval/exec, set/shopt, aliases, hashing and command lookup builtins.

let builtinNameList: [String] = [
    ".", ":", "[", "alias", "bg", "bind", "break", "builtin", "caller", "cd", "command", "compgen",
    "complete", "compopt", "continue", "declare", "dirs", "disown", "echo", "enable", "eval", "exec",
    "exit", "export", "false", "fc", "fg", "getopts", "hash", "help", "history", "jobs", "kill", "let",
    "local", "logout", "mapfile", "popd", "printf", "pushd", "pwd", "read", "readarray", "readonly",
    "return", "set", "shift", "shopt", "source", "suspend", "test", "times", "trap", "true", "type",
    "typeset", "ulimit", "umask", "unalias", "unset", "wait",
]

let builtinNames: Set<String> = Set(builtinNameList)

let shellKeywords: Set<String> = [
    "if", "then", "else", "elif", "fi", "case", "esac", "for", "select", "while", "until", "do", "done",
    "in", "function", "time", "coproc", "!", "[[", "]]", "{", "}", "=",
]

extension BashInterpreter {

    // MARK: - Output helpers

    func writeChecked(_ text: String, to fd: Int32, builtin: String) -> Bool {
        guard let descriptor = descriptors[fd], !descriptor.isClosed else {
            reportBuiltinError(builtin, "write error: Bad file descriptor")
            return false
        }
        do {
            try descriptor.write(rawBytes(of: text))
            return true
        } catch {
            if case BashDescriptorError.brokenPipe = error {
                // A builtin writing into a closed pipe dies from SIGPIPE in bash,
                // silently and with status 141.
                brokenPipeExit = true
                return false
            }
            reportBuiltinError(builtin, "write error: Bad file descriptor")
            return false
        }
    }

    /// Print a usage line the way bash does (no shell name or line prefix).
    func reportUsage(_ text: String) {
        writeError(text + "\n")
    }

    // MARK: - Builtin dispatch

    func runBuiltin(name: String, arguments: [String]) throws -> Int32 {
        switch name {
        case ":": return 0
        case "true": return 0
        case "false": return 1
        case "echo": return builtinEcho(arguments)
        case "printf": return try builtinPrintf(arguments)
        case "read": return try builtinRead(arguments)
        case "mapfile", "readarray": return try builtinMapfile(arguments)
        case "eval": return try builtinEval(arguments)
        case "exec": return try builtinExec(arguments)
        case "exit": return try builtinExit(arguments)
        case "return": return try builtinReturn(arguments)
        case "break": return try builtinBreakContinue(arguments, isBreak: true)
        case "continue": return try builtinBreakContinue(arguments, isBreak: false)
        case "shift": return builtinShift(arguments)
        case "set": return try builtinSet(arguments)
        case "shopt": return builtinShopt(arguments)
        case "alias": return builtinAlias(arguments)
        case "unalias": return builtinUnalias(arguments)
        case "hash": return builtinHash(arguments)
        case "type": return builtinType(arguments)
        case "command": return try builtinCommand(arguments)
        case "builtin": return try builtinBuiltin(arguments)
        case "enable": return builtinEnable(arguments)
        case "let": return try builtinLet(arguments)
        case "test", "[": return builtinTest(arguments, bracket: name == "[")
        case "declare", "typeset": return try builtinDeclare(arguments)
        case "local": return try builtinLocal(arguments)
        case "export": return try builtinExport(arguments)
        case "readonly": return try builtinReadonly(arguments)
        case "unset": return try builtinUnset(arguments)
        case "cd": return try builtinCd(arguments)
        case "pwd": return builtinPwd(arguments)
        case "pushd": return try builtinPushd(arguments)
        case "popd": return try builtinPopd(arguments)
        case "dirs": return builtinDirs(arguments)
        case "umask": return builtinUmask(arguments)
        case "times": return builtinTimes(arguments)
        case "ulimit": return builtinUlimit(arguments)
        case "getopts": return try builtinGetopts(arguments)
        case "trap": return try builtinTrap(arguments)
        case "kill": return try builtinKill(arguments)
        case "jobs": return builtinJobs(arguments)
        case "wait": return builtinWait(arguments)
        case "disown": return builtinDisown(arguments)
        case "fg": reportBuiltinError("fg", "no job control"); return 1
        case "bg": reportBuiltinError("bg", "no job control"); return 1
        case "history": return builtinHistory(arguments)
        case "fc": return builtinFc(arguments)
        case "caller": return builtinCaller(arguments)
        case "compgen": return try builtinCompgen(arguments)
        case "complete", "compopt": return 0
        case "help": return builtinHelp(arguments)
        case "bind":
            if arguments.contains("-p") { writeError("bind: not supported\n"); return 1 }
            return 0
        case "logout":
            reportBuiltinError("logout", "not login shell: use `exit'")
            return 1
        case "suspend":
            reportBuiltinError("suspend", "cannot suspend: no job control")
            return 1
        case "source", ".":
            guard let path = arguments.first else {
                reportBuiltinError(name, "filename argument required")
                reportUsage("\(name): usage: \(name) filename [arguments]")
                return 2
            }
            return try sourceInternal(path, arguments: Array(arguments.dropFirst()))
        default:
            reportBuiltinError(name, "not a shell builtin")
            return 1
        }
    }

    // MARK: - Control flow builtins

    func builtinBreakContinue(_ arguments: [String], isBreak: Bool) throws -> Int32 {
        let name = isBreak ? "break" : "continue"
        var levels = 1
        if let first = arguments.first {
            guard let parsed = Int(first) else {
                reportBuiltinError(name, "\(first): numeric argument required")
                return 1
            }
            levels = parsed
        }
        if levels <= 0 {
            reportBuiltinError(name, "\(arguments.first ?? "0"): loop count out of range")
            return 1
        }
        if loopDepth == 0 {
            reportBuiltinError(name, "only meaningful in a `for', `while', or `until' loop")
            return 0
        }
        throw isBreak ? BashExit.break(levels) : BashExit.continue(levels)
    }

    func builtinReturn(_ arguments: [String]) throws -> Int32 {
        var code = Int(state.lastStatus)
        if let first = arguments.first {
            guard let parsed = Int(first) else {
                reportBuiltinError("return", "\(first): numeric argument required")
                return 2
            }
            code = parsed
        } else if arguments.count > 1 {
            reportBuiltinError("return", "too many arguments")
            return 1
        }
        if arguments.count > 1 {
            reportBuiltinError("return", "too many arguments")
            return 1
        }
        if functionDepth == 0 && state.sourceStack.count <= 1 {
            reportBuiltinError("return", "can only `return' from a function or sourced script")
            return 2
        }
        throw BashExit.return(Int32(code & 0xFF))
    }

    func builtinExit(_ arguments: [String]) throws -> Int32 {
        var code = Int(state.lastStatus) & 0xFF
        if let first = arguments.first {
            guard let parsed = Int(first) else {
                if arguments.count > 1 {
                    reportBuiltinError("exit", "\(first): numeric argument required")
                    throw BashExit.exit(2)
                }
                reportBuiltinError("exit", "\(first): numeric argument required")
                throw BashExit.exit(2)
            }
            if arguments.count > 1 {
                reportBuiltinError("exit", "too many arguments")
                throw BashExit.exit(1)
            }
            code = parsed & 0xFF
        }
        throw BashExit.exit(Int32(code))
    }

    func builtinShift(_ arguments: [String]) -> Int32 {
        var count = 1
        if let first = arguments.first {
            guard let parsed = Int(first) else {
                reportBuiltinError("shift", "\(first): numeric argument required")
                return 1
            }
            count = parsed
        }
        if count < 0 {
            reportBuiltinError("shift", "\(arguments.first ?? ""): shift count out of range")
            return 1
        }
        if count > state.positionals.count { return 1 }
        state.positionals.removeFirst(count)
        return 0
    }

    // MARK: - let

    func builtinLet(_ arguments: [String]) throws -> Int32 {
        if arguments.isEmpty {
            reportBuiltinError("let", "expression expected")
            return 1
        }
        var last: Int64 = 0
        for expression in arguments {
            do {
                last = try evaluateArithmetic(expression)
            } catch let failure as BashArithmeticFailure {
                reportBuiltinError("let", "\(expression): \(failure.message) (error token is \"\(failure.token)\")")
                return 1
            } catch let variableError as BashVariableError {
                reportError(variableError.text)
                return 1
            }
        }
        return last != 0 ? 0 : 1
    }

    // MARK: - eval

    func builtinEval(_ arguments: [String]) throws -> Int32 {
        if arguments.isEmpty { return 0 }
        let text = arguments.joined(separator: " ")
        let program: BashProgram
        do {
            program = try BashParser.parse(preprocessCompoundAssignmentsForParser(text), options: BashParserOptions(extendedGlobbing: state.options.extglob))
        } catch let error as BashSyntaxError {
            var line = error.position.line
            if error.message == "syntax error: unexpected end of file" { line += 1 }
            writeError("\(state.scriptName): eval: line \(line): \(error.message)\n")
            return 2
        } catch {
            return 2
        }
        parserGeneration += 1
        let savedLine = state.lineNumber
        do {
            try executeProgram(program, topLevel: false)
            state.lineNumber = savedLine
            return state.lastStatus
        } catch let exit as BashExit {
            state.lineNumber = savedLine
            switch exit {
            case .exit:
                throw exit
            case .return(let code):
                return code
            case .break, .continue:
                throw exit
            }
        } catch let error as BashRuntimeError {
            state.lineNumber = savedLine
            switch error {
            case .fatal(let code):
                throw BashExit.exit(code)
            case .status(let code, _):
                return code
            }
        } catch {
            state.lineNumber = savedLine
            return 1
        }
    }

    // MARK: - exec

    func builtinExec(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var clearEnvironment = false
        var loginShell = false
        var argv0: String?
        while let first = args.first, first.hasPrefix("-"), first != "-", first != "--" {
            let flags = Array(first.dropFirst())
            args.removeFirst()
            var consumedName = false
            for (index, flag) in flags.enumerated() {
                switch flag {
                case "c": clearEnvironment = true
                case "l": loginShell = true
                case "a":
                    if index + 1 < flags.count {
                        argv0 = String(flags[(index + 1)...])
                    } else if let next = args.first {
                        argv0 = next
                        args.removeFirst()
                    }
                    consumedName = true
                default:
                    reportBuiltinError("exec", "-\(flag): invalid option")
                    return 2
                }
                if consumedName { break }
            }
        }
        if args.first == "--" { args.removeFirst() }
        if args.isEmpty { return 0 }
        let name = args[0]
        let rest = Array(args.dropFirst())
        _ = loginShell
        let resolution = resolveExternalCommand(name, useHash: false)
        switch resolution {
        case .notFound, .noSuchFile:
            reportBuiltinError("exec", "\(name): not found")
            if state.shopts["execfail"] ?? false { return 127 }
            throw BashExit.exit(127)
        case .permissionDenied:
            reportBuiltinError("exec", "\(name): cannot execute: Permission denied")
            if state.shopts["execfail"] ?? false { return 126 }
            throw BashExit.exit(126)
        case .tooManyFiles:
            reportBuiltinError("exec", "\(name): cannot execute")
            if state.shopts["execfail"] ?? false { return 126 }
            throw BashExit.exit(126)
        case .found(let path):
            let prepared = try prepareDescriptorsForSpawn()
            defer { prepared.cleanup() }
            var environment = clearEnvironment ? [] : exportedEnvironment()
            if clearEnvironment { environment = [] }
            let argv = [argv0 ?? name] + rest
            let request = BashCommandRequest(executable: path, arguments: argv, environment: environment,
                                             directory: normalString(state.directory),
                                             standardInput: prepared.stdin, standardOutput: prepared.stdout,
                                             standardError: prepared.stderr)
            do {
                let raw = try runForegroundExternal(request)
                prepared.finish()
                let status = decodeWaitStatus(raw)
                throw BashExit.exit(status)
            } catch let exit as BashExit {
                throw exit
            } catch let error as BashSpawnError {
                reportBuiltinError("exec", "\(name): \(error)")
                if state.shopts["execfail"] ?? false { return 126 }
                throw BashExit.exit(126)
            } catch {
                throw BashExit.exit(126)
            }
        }
    }

    // MARK: - echo

    func builtinEcho(_ arguments: [String]) -> Int32 {
        var newline = true
        var interpretEscapes = state.shopts["xpg_echo"] ?? false
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            guard arg.hasPrefix("-"), arg.count > 1 else { break }
            let flags = Array(arg.dropFirst())
            guard flags.allSatisfy({ $0 == "n" || $0 == "e" || $0 == "E" }) else { break }
            for flag in flags {
                switch flag {
                case "n": newline = false
                case "e": interpretEscapes = true
                case "E": interpretEscapes = false
                default: break
                }
            }
            index += 1
        }
        var stopped = false
        var output = ""
        var first = true
        for arg in arguments[index...] {
            if !first { output += " " }
            first = false
            if interpretEscapes {
                output += interpretEscapesInText(arg, stop: &stopped, echoMode: true)
                if stopped { break }
            } else {
                output += arg
            }
        }
        if stopped { newline = false }
        if newline { output += "\n" }
        return writeChecked(output, to: 1, builtin: "echo") ? 0 : 1
    }

    /// Process backslash escapes. In echo mode octal needs a leading `0`; in printf
    /// format mode `\nnn` starts with any octal digit.
    func interpretEscapesInText(_ text: String, stop: inout Bool, echoMode: Bool, printfMode: Bool = false) -> String {
        let scalars = Array(text.unicodeScalars)
        var bytes: [UInt8] = []
        var index = 0
        func appendScalar(_ scalar: Unicode.Scalar) {
            bytes.append(contentsOf: rawBytes(of: String(scalar)))
        }
        func appendCodePoint(_ value: UInt32) {
            if let scalar = Unicode.Scalar(value) {
                let utf8 = Array(String(scalar).utf8)
                bytes.append(contentsOf: utf8)
            }
        }
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar != "\\" {
                appendScalar(scalar)
                index += 1
                continue
            }
            index += 1
            if index >= scalars.count {
                bytes.append(0x5C)
                break
            }
            let escape = scalars[index]
            index += 1
            switch escape {
            case "a": bytes.append(0x07)
            case "b": bytes.append(0x08)
            case "c":
                stop = true
                return stringFromBytes(bytes, utf8: state.utf8Locale)
            case "e", "E": bytes.append(0x1B)
            case "f": bytes.append(0x0C)
            case "n": bytes.append(0x0A)
            case "r": bytes.append(0x0D)
            case "t": bytes.append(0x09)
            case "v": bytes.append(0x0B)
            case "\\": bytes.append(0x5C)
            case "0":
                if echoMode {
                    var value: UInt32 = 0
                    var digits = 0
                    while digits < 3, index < scalars.count, scalars[index].isASCIIOctalDigit {
                        value = value * 8 + (scalars[index].value - 48)
                        index += 1
                        digits += 1
                    }
                    bytes.append(UInt8(truncatingIfNeeded: value))
                } else if printfMode {
                    // handled as part of the octal digits below
                    var value: UInt32 = 0
                    var digits = 0
                    while digits < 3, index < scalars.count, scalars[index].isASCIIOctalDigit {
                        value = value * 8 + (scalars[index].value - 48)
                        index += 1
                        digits += 1
                    }
                    bytes.append(UInt8(truncatingIfNeeded: value))
                } else {
                    bytes.append(0x5C)
                    appendScalar("0")
                }
            case "1", "2", "3", "4", "5", "6", "7":
                if printfMode {
                    var value: UInt32 = escape.value - 48
                    var digits = 1
                    while digits < 3, index < scalars.count, scalars[index].isASCIIOctalDigit {
                        value = value * 8 + (scalars[index].value - 48)
                        index += 1
                        digits += 1
                    }
                    bytes.append(UInt8(truncatingIfNeeded: value))
                } else {
                    bytes.append(0x5C)
                    appendScalar(escape)
                }
            case "x":
                var value: UInt32 = 0
                var digits = 0
                while digits < 2, index < scalars.count, scalars[index].isASCIIHexDigit {
                    value = value * 16 + hexValue(scalars[index])
                    index += 1
                    digits += 1
                }
                if digits > 0 {
                    bytes.append(UInt8(truncatingIfNeeded: value))
                } else {
                    bytes.append(0x5C)
                    appendScalar("x")
                }
            case "u", "U":
                if !state.utf8Locale {
                    bytes.append(0x5C)
                    appendScalar(escape)
                    continue
                }
                let maxDigits = escape == "u" ? 4 : 8
                var value: UInt32 = 0
                var digits = 0
                while digits < maxDigits, index < scalars.count, scalars[index].isASCIIHexDigit {
                    value = value * 16 + hexValue(scalars[index])
                    index += 1
                    digits += 1
                }
                if digits > 0 {
                    appendCodePoint(value)
                } else {
                    bytes.append(0x5C)
                    appendScalar(escape)
                }
            default:
                bytes.append(0x5C)
                appendScalar(escape)
            }
        }
        return stringFromBytes(bytes, utf8: state.utf8Locale)
    }

    func hexValue(_ scalar: Unicode.Scalar) -> UInt32 {
        let v = scalar.value
        if v >= 48 && v <= 57 { return v - 48 }
        if v >= 65 && v <= 70 { return v - 55 }
        if v >= 97 && v <= 102 { return v - 87 }
        return 0
    }

    // MARK: - set

    func setOption(_ name: String, to value: Bool) -> Bool {
        switch name {
        case "allexport": state.options.allexport = value
        case "braceexpand": state.options.braceexpand = value
        case "errexit": state.options.errexit = value
        case "errtrace": state.errtrace = value; state.shopts["errtrace"] = value
        case "functrace": state.functrace = value; state.shopts["functrace"] = value
        case "hashall": state.hashall = value
        case "noclobber": state.options.noclobber = value
        case "noexec": state.shopts["noexec"] = value
        case "noglob": state.options.noglob = value
        case "notify": state.notify = value
        case "nounset": state.options.nounset = value
        case "onecmd": state.onecmd = value
        case "physical": state.options.physical = value
        case "pipefail": state.options.pipefail = value
        case "posix": state.posix = value
        case "privileged": state.privileged = value
        case "verbose": state.verbose = value
        case "xtrace": state.options.xtrace = value
        case "monitor": state.monitor = value
        case "keyword": state.keywordMode = value
        case "histexpand", "history", "ignoreeof", "interactive-comments", "nolog", "vi", "emacs":
            state.shopts["setopt.\(name)"] = value
        default:
            return false
        }
        return true
    }

    func setOptionValue(_ name: String) -> Bool? {
        switch name {
        case "allexport": return state.options.allexport
        case "braceexpand": return state.options.braceexpand
        case "errexit": return state.options.errexit
        case "errtrace": return state.errtrace
        case "functrace": return state.functrace
        case "hashall": return state.hashall
        case "noclobber": return state.options.noclobber
        case "noexec": return state.shopts["noexec"] ?? false
        case "noglob": return state.options.noglob
        case "notify": return state.notify
        case "nounset": return state.options.nounset
        case "onecmd": return state.onecmd
        case "physical": return state.options.physical
        case "pipefail": return state.options.pipefail
        case "posix": return state.posix
        case "privileged": return state.privileged
        case "verbose": return state.verbose
        case "xtrace": return state.options.xtrace
        case "monitor": return state.monitor
        case "keyword": return state.keywordMode
        case "histexpand", "history", "ignoreeof", "interactive-comments", "nolog", "vi", "emacs":
            return state.shopts["setopt.\(name)"] ?? false
        default: return nil
        }
    }

    var setOptionNames: [String] {
        return ["allexport", "braceexpand", "emacs", "errexit", "errtrace", "functrace", "hashall", "histexpand",
                "history", "ignoreeof", "interactive-comments", "keyword", "monitor", "noclobber", "noexec", "noglob",
                "nolog", "notify", "nounset", "onecmd", "physical", "pipefail", "posix", "privileged", "verbose", "vi", "xtrace"]
    }

    var shortOptionMap: [Character: String] {
        return ["a": "allexport", "B": "braceexpand", "e": "errexit", "E": "errtrace", "T": "functrace",
                "h": "hashall", "H": "histexpand", "k": "keyword", "m": "monitor", "C": "noclobber",
                "n": "noexec", "f": "noglob", "b": "notify", "u": "nounset", "t": "onecmd", "P": "physical",
                "p": "privileged", "v": "verbose", "x": "xtrace"]
    }

    func builtinSet(_ arguments: [String]) throws -> Int32 {
        if arguments.isEmpty {
            // Print all shell variables.
            for (name, variable) in state.variables.sorted(by: { $0.key < $1.key }) {
                guard let value = scalarString(variable) else { continue }
                let attributes = variable.attributes
                if attributes.contains(.exported) || attributes.contains(.readonly) || attributes.isEmpty {
                    if value.isEmpty && !attributes.contains(.exported) && !attributes.contains(.readonly) {
                        continue
                    }
                }
                let suffix = variable.attributes.contains(.exported) ? " export" : ""
                _ = suffix
                write("\(name)=\(value)\n", to: 1)
            }
            return 0
        }
        var index = 0
        var positionals: [String]? = nil
        var sawDoubleDash = false
        while index < arguments.count {
            let arg = arguments[index]
            if !sawDoubleDash && arg == "--" {
                sawDoubleDash = true
                index += 1
                positionals = Array(arguments[index...])
                break
            }
            if !sawDoubleDash && arg == "-" {
                state.options.xtrace = false
                state.verbose = false
                index += 1
                continue
            }
            if !sawDoubleDash && (arg.hasPrefix("-") || arg.hasPrefix("+")) && arg.count > 1 {
                let enable = arg.hasPrefix("-")
                let chars = Array(arg.dropFirst())
                index += 1
                var charIndex = 0
                while charIndex < chars.count {
                    let char = chars[charIndex]
                    if char == "o" {
                        if charIndex + 1 < chars.count {
                            let name = String(chars[(charIndex + 1)...])
                            charIndex = chars.count
                            if !setOption(name, to: enable) {
                                reportUsage("set: usage: set [-abefhkmnptuvxBCEHPT] [-o option-name] [--] [-] [arg ...]")
                                return 2
                            }
                        } else if index < arguments.count && !arguments[index].hasPrefix("-") && !arguments[index].hasPrefix("+") {
                            let name = arguments[index]
                            index += 1
                            if !setOption(name, to: enable) {
                                reportBuiltinError("set", "\(name): invalid option name")
                                return 2
                            }
                        } else {
                            // Listing.
                            if enable {
                                for name in setOptionNames {
                                    let value = setOptionValue(name) ?? false
                                    let padded = name + String(repeating: " ", count: max(0, 15 - name.count))
                                    write("\(padded)\t\(value ? "on" : "off")\n", to: 1)
                                }
                            } else {
                                for name in setOptionNames {
                                    let value = setOptionValue(name) ?? false
                                    write("set \(value ? "-o" : "+o") \(name)\n", to: 1)
                                }
                            }
                        }
                        charIndex += 1
                        continue
                    }
                    if let name = shortOptionMap[char] {
                        _ = setOption(name, to: enable)
                    } else {
                        if arg.hasPrefix("-") && arg.count == 2 {
                            reportBuiltinError("set", "-\(char): invalid option")
                        } else {
                            reportBuiltinError("set", "-\(char): invalid option")
                        }
                        reportUsage("set: usage: set [-abefhkmnptuvxBCEHPT] [-o option-name] [--] [-] [arg ...]")
                        return 2
                    }
                    charIndex += 1
                }
                continue
            }
            // First non-option argument begins the positional parameters.
            positionals = Array(arguments[index...])
            break
        }
        if let positionals = positionals {
            state.positionals = positionals
        }
        return 0
    }

    // MARK: - shopt

    var shoptDefaults: [String: Bool] { return [
        "autocd": false, "cdable_vars": false, "cdspell": false, "checkhash": false, "checkjobs": false,
        "checkwinsize": true, "cmdhist": true, "compat31": false, "compat32": false, "compat40": false,
        "compat41": false, "compat42": false, "compat43": false, "compat44": false, "complete_fullquote": true,
        "direxpand": false, "dirspell": false, "dotglob": false, "execfail": false, "expand_aliases": false,
        "extdebug": false, "extglob": false, "extquote": true, "failglob": false, "force_fignore": true,
        "globasciiranges": true, "globskipdots": true, "globstar": false, "gnu_errfmt": false, "histappend": false,
        "histreedit": false, "histverify": false, "hostcomplete": true, "huponexit": false, "inherit_errexit": false,
        "interactive_comments": true, "lastpipe": false, "lithist": false, "localvar_inherit": false,
        "localvar_unset": false, "login_shell": false, "mailwarn": false, "no_empty_cmd_completion": false,
        "nocaseglob": false, "nocasematch": false, "noexpand_translation": false, "nullglob": false,
        "patsub_replacement": true, "progcomp": true, "progcomp_alias": false, "promptvars": true,
        "restricted_shell": false, "shift_verbose": false, "sourcepath": true, "varredir_close": false,
        "xpg_echo": false, "errtrace": false, "functrace": false,
    ] }

    func shoptNames() -> [String] {
        return shoptDefaults.keys.sorted()
    }

    func shoptValue(_ name: String) -> Bool? {
        switch name {
        case "extglob": return state.options.extglob
        case "globstar": return state.options.globstar
        case "nullglob": return state.options.nullglob
        case "failglob": return state.options.failglob
        case "lastpipe": return state.options.lastpipe
        case "nocasematch": return state.options.nocasematch
        case "expand_aliases": return state.options.expandAliases
        case "errtrace": return state.errtrace
        case "functrace": return state.functrace
        default:
            if let value = state.shopts[name] { return value }
            return shoptDefaults[name]
        }
    }

    @discardableResult
    func setShopt(_ name: String, to value: Bool) -> Bool {
        switch name {
        case "extglob": state.options.extglob = value
        case "globstar": state.options.globstar = value
        case "nullglob": state.options.nullglob = value
        case "failglob": state.options.failglob = value
        case "lastpipe": state.options.lastpipe = value
        case "nocasematch": state.options.nocasematch = value
        case "expand_aliases": state.options.expandAliases = value
        case "errtrace": state.errtrace = value
        case "functrace": state.functrace = value
        default:
            if shoptDefaults[name] == nil { return false }
        }
        state.shopts[name] = value
        return true
    }

    func builtinShopt(_ arguments: [String]) -> Int32 {
        var setMode = false
        var unsetMode = false
        var printMode = false
        var quietMode = false
        var setOptionMode = false
        var names: [String] = []
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            if arg == "--" { index += 1; names.append(contentsOf: arguments[index...]); break }
            if arg.hasPrefix("-") && arg.count > 1 {
                for char in arg.dropFirst() {
                    switch char {
                    case "s": setMode = true
                    case "u": unsetMode = true
                    case "p": printMode = true
                    case "q": quietMode = true
                    case "o": setOptionMode = true
                    default:
                        reportBuiltinError("shopt", "-\(char): invalid option")
                        return 2
                    }
                }
                index += 1
                continue
            }
            names.append(arg)
            index += 1
        }
        if setOptionMode {
            // Operate on `set -o` options.
            if names.isEmpty {
                for name in setOptionNames {
                    let value = setOptionValue(name) ?? false
                    write("set \(value ? "-o" : "+o") \(name)\n", to: 1)
                }
                return 0
            }
            var allSet = true
            for name in names {
                guard let value = setOptionValue(name) else {
                    reportBuiltinError("shopt", "\(name): invalid shell option name")
                    return 1
                }
                if setMode { _ = setOption(name, to: true) }
                if unsetMode { _ = setOption(name, to: false) }
                let current = setOptionValue(name) ?? value
                if !current { allSet = false }
                if printMode { write("set \(current ? "-o" : "+o") \(name)\n", to: 1) }
            }
            return allSet ? 0 : 1
        }
        if names.isEmpty {
            if setMode || unsetMode || quietMode { return 0 }
            for name in shoptNames() {
                let value = shoptValue(name) ?? false
                if printMode {
                    write("shopt \(value ? "-s" : "-u") \(name)\n", to: 1)
                } else {
                    write("\(name)\t\(value ? "on" : "off")\n", to: 1)
                }
            }
            return 0
        }
        var allSet = true
        var anyInvalid = false
        for name in names {
            guard let value = shoptValue(name) else {
                reportBuiltinError("shopt", "\(name): invalid shell option name")
                anyInvalid = true
                continue
            }
            if setMode {
                setShopt(name, to: true)
                _ = value
            } else if unsetMode {
                setShopt(name, to: false)
            } else {
                let current = shoptValue(name) ?? value
                if !current { allSet = false }
                if printMode {
                    write("shopt \(current ? "-s" : "-u") \(name)\n", to: 1)
                } else if !quietMode {
                    write("\(name)\t\(current ? "on" : "off")\n", to: 1)
                }
            }
        }
        if anyInvalid { return 1 }
        if setMode || unsetMode { return 0 }
        return allSet ? 0 : 1
    }

    // MARK: - alias / unalias

    func aliasValueText(_ name: String) -> String? {
        return aliasesText[name]
    }

    func aliasDefinitionText(_ name: String, _ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "alias \(name)='\(escaped)'"
    }

    func builtinAlias(_ arguments: [String]) -> Int32 {
        var args = arguments
        var printMode = false
        if let first = args.first, first == "-p" { printMode = true; args.removeFirst() }
        if args.first == "--" { args.removeFirst() }
        if args.isEmpty {
            for name in aliasesText.keys.sorted() {
                write(aliasDefinitionText(name, aliasesText[name]!) + "\n", to: 1)
            }
            return 0
        }
        var status: Int32 = 0
        for arg in args {
            if let equals = arg.firstIndex(of: "=") {
                let name = String(arg[..<equals])
                let value = String(arg[arg.index(after: equals)...])
                if !isValidAliasName(name) {
                    reportBuiltinError("alias", "`\(arg)': invalid alias name")
                    status = 1
                    continue
                }
                state.aliases[name] = BashWord(literal: value)
                aliasesText[name] = value
                state.aliasDefinitionLine[name] = state.lineNumber
                state.aliasGeneration[name] = parserGeneration
            } else {
                if let value = aliasesText[arg] {
                    write(aliasDefinitionText(arg, value) + "\n", to: 1)
                } else if printMode {
                    // `alias -p name` silently ignores missing
                    status = 1
                } else {
                    reportBuiltinError("alias", "\(arg): not found")
                    status = 1
                }
            }
        }
        return status
    }

    func isValidAliasName(_ name: String) -> Bool {
        if name.isEmpty { return false }
        for scalar in name.unicodeScalars {
            if scalar == "/" || scalar == "$" || scalar == "`" || scalar == "=" || scalar == "'" || scalar == "\"" { return false }
        }
        return true
    }

    func builtinUnalias(_ arguments: [String]) -> Int32 {
        var args = arguments
        var all = false
        if args.first == "-a" { all = true; args.removeFirst() }
        if args.first == "--" { args.removeFirst() }
        if all {
            state.aliases.removeAll()
            aliasesText.removeAll()
            state.aliasDefinitionLine.removeAll()
            state.aliasGeneration.removeAll()
        }
        if args.isEmpty && !all { return 0 }
        var status: Int32 = 0
        for name in args {
            if aliasesText.removeValue(forKey: name) == nil {
                reportBuiltinError("unalias", "\(name): not found")
                status = 1
            } else {
                state.aliases.removeValue(forKey: name)
                state.aliasDefinitionLine.removeValue(forKey: name)
                state.aliasGeneration.removeValue(forKey: name)
            }
        }
        return status
    }

    // MARK: - hash

    func recordCommandHashHit(_ name: String) {
        if state.hashHits[name] != nil {
            state.hashHits[name]! += 1
        }
    }

    func builtinHash(_ arguments: [String]) -> Int32 {
        var args = arguments
        var clearAll = false
        var printMode = false
        var listMode = false
        var deleteMode = false
        var pathToAdd: String?
        var index = 0
        var names: [String] = []
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; names.append(contentsOf: args[index...]); break }
            if arg.hasPrefix("-") && arg.count > 1 {
                let flags = Array(arg.dropFirst())
                var charIndex = 0
                while charIndex < flags.count {
                    let flag = flags[charIndex]
                    switch flag {
                    case "r": clearAll = true
                    case "l": listMode = true
                    case "t": printMode = true
                    case "d": deleteMode = true
                    case "p":
                        if charIndex + 1 < flags.count {
                            pathToAdd = String(flags[(charIndex + 1)...])
                            charIndex = flags.count
                        } else if index + 1 < args.count {
                            pathToAdd = args[index + 1]
                            index += 1
                        }
                    default:
                        reportBuiltinError("hash", "-\(flag): invalid option")
                        return 2
                    }
                    charIndex += 1
                }
                index += 1
                continue
            }
            names.append(arg)
            index += 1
        }
        if clearAll {
            state.hashTable.removeAll()
            state.hashHits.removeAll()
            if names.isEmpty, pathToAdd == nil, !printMode, !listMode, !deleteMode { return 0 }
        }
        if let path = pathToAdd, let name = names.first {
            state.hashTable[name] = path
            if state.hashHits[name] == nil { state.hashHits[name] = 0 }
            return 0
        }
        if printMode {
            var status: Int32 = 0
            for name in names {
                if let path = state.hashTable[name] {
                    write(path + "\n", to: 1)
                } else {
                    reportBuiltinError("hash", "\(name): not found")
                    status = 1
                }
            }
            return status
        }
        if deleteMode {
            for name in names { state.hashTable.removeValue(forKey: name); state.hashHits.removeValue(forKey: name) }
            return 0
        }
        if !names.isEmpty {
            var status: Int32 = 0
            for name in names {
                if let hashed = state.hashTable[name] {
                    _ = hashed
                    continue
                }
                switch resolveExternalCommand(name, useHash: false) {
                case .found(let path):
                    if !name.contains("/") {
                        state.hashTable[name] = path
                        if state.hashHits[name] == nil { state.hashHits[name] = 0 }
                    }
                default:
                    reportBuiltinError("hash", "\(name): not found")
                    status = 1
                }
            }
            return status
        }
        if state.hashTable.isEmpty {
            write("hash: hash table empty\n", to: 1)
            return 0
        }
        if listMode {
            for name in state.hashTable.keys.sorted() {
                write("builtin hash -p \(state.hashTable[name]!) \(name)\n", to: 1)
            }
            return 0
        }
        write("hits\tcommand\n", to: 1)
        let sorted = state.hashTable.keys.sorted()
        for name in sorted {
            let hits = state.hashHits[name] ?? 0
            write(String(format: "%4d\t%@\n", hits, state.hashTable[name]! as NSString), to: 1)
        }
        return 0
    }

    // MARK: - type

    func findExternalMatches(_ name: String, path: String? = nil) -> [String] {
        if name.contains("/") {
            var info = stat()
            let fsPath = normalString(resolveShellPath(name))
            if stat(fsPath, &info) == 0, (info.st_mode & S_IFMT) != S_IFDIR, access(fsPath, X_OK) == 0 {
                return [name]
            }
            return []
        }
        guard let pathValue = path ?? currentPATH() else { return [] }
        var matches: [String] = []
        for component in pathValue.split(separator: ":", omittingEmptySubsequences: false) {
            let directory = component.isEmpty ? "." : String(component)
            let candidate = directory.hasSuffix("/") ? directory + name : directory + "/" + name
            let fsCandidate = normalString(resolveShellPath(candidate))
            var info = stat()
            if stat(fsCandidate, &info) == 0, (info.st_mode & S_IFMT) != S_IFDIR,
               access(fsCandidate, X_OK) == 0 {
                matches.append(directory == "." ? name : candidate)
                continue
            }
            if let platform = filesystem.commandPath(name, inDirectory: directory) {
                matches.append(platform)
                break
            }
        }
        return matches
    }

    func builtinType(_ arguments: [String]) -> Int32 {
        var args = arguments
        var typeOnly = false
        var pathOnly = false
        var forcePath = false
        var all = false
        var suppressFunctions = false
        var names: [String] = []
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; names.append(contentsOf: args[index...]); break }
            if arg.hasPrefix("-") && arg.count > 1 {
                for char in arg.dropFirst() {
                    switch char {
                    case "t": typeOnly = true
                    case "p": pathOnly = true
                    case "P": forcePath = true; pathOnly = true
                    case "a": all = true
                    case "f": suppressFunctions = true
                    case "F": forcePath = true
                    default:
                        reportBuiltinError("type", "-\(char): invalid option")
                        return 2
                    }
                }
                index += 1
                continue
            }
            names.append(arg)
            index += 1
        }
        _ = args
        var status: Int32 = 0
        for name in names {
            var found = false
            if !forcePath {
                if let aliasValue = aliasesText[name] {
                    found = true
                    if typeOnly {
                        write("alias\n", to: 1)
                    } else if pathOnly {
                        // nothing
                    } else {
                        write("\(name) is aliased to `\(aliasValue)'\n", to: 1)
                    }
                    if !all { continue }
                }
                if shellKeywords.contains(name) && !all {
                    found = true
                    if typeOnly { write("keyword\n", to: 1) }
                    else if !pathOnly { write("\(name) is a shell keyword\n", to: 1) }
                    continue
                }
                if !suppressFunctions, let definition = state.functions[name] {
                    found = true
                    if typeOnly { write("function\n", to: 1) }
                    else if !pathOnly {
                        write("\(name) is a function\n", to: 1)
                        write(functionDefinitionText(definition) + "\n", to: 1)
                    }
                    if !all { continue }
                }
                if builtinNames.contains(name) && !state.disabledBuiltins.contains(name) {
                    found = true
                    if typeOnly { write("builtin\n", to: 1) }
                    else if !pathOnly { write("\(name) is a shell builtin\n", to: 1) }
                    if !all { continue }
                }
            }
            let matches = findExternalMatches(name)
            if pathOnly {
                if let first = matches.first {
                    found = true
                    write(first + "\n", to: 1)
                }
            } else if all {
                for match in matches {
                    found = true
                    if typeOnly {
                        write("file\n", to: 1)
                    } else {
                        write("\(name) is \(match)\n", to: 1)
                    }
                }
            } else if let first = matches.first {
                found = true
                if typeOnly {
                    write("file\n", to: 1)
                } else if all {
                    // handled above
                } else if !suppressFunctions || !builtinNames.contains(name), !forcePath,
                          let hashed = state.hashTable[name], !name.contains("/") {
                    write("\(name) is hashed (\(hashed))\n", to: 1)
                } else {
                    write("\(name) is \(first)\n", to: 1)
                }
            }
            if !found {
                status = 1
                if !typeOnly && !pathOnly {
                    reportBuiltinError("type", "\(name): not found")
                }
            }
        }
        return status
    }

    // MARK: - command / builtin / enable

    func builtinCommand(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var verbose = false
        var veryVerbose = false
        var defaultPath = false
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; break }
            if arg.hasPrefix("-") && arg.count > 1 {
                for char in arg.dropFirst() {
                    switch char {
                    case "v": verbose = true
                    case "V": veryVerbose = true
                    case "p": defaultPath = true
                    default:
                        reportBuiltinError("command", "-\(char): invalid option")
                        return 2
                    }
                }
                index += 1
                continue
            }
            break
        }
        let rest = Array(args[index...])
        if rest.isEmpty { return 0 }
        let name = rest[0]
        let commandArgs = Array(rest.dropFirst())
        if defaultPath && !verbose && !veryVerbose {
            return try dispatchCommand(name: name, arguments: commandArgs, skipFunctions: true, tempEnv: [:],
                                       builtinOnly: false, functionOverrideAllowed: false)
        }
        let lookupPath: String? = defaultPath ? "/bin:/usr/bin" : nil
        if verbose || veryVerbose {
            var anyFound = false
            for target in rest {
                let found = commandLookup(target, verbose: veryVerbose, path: lookupPath)
                if found { anyFound = true }
                if rest.count == 1 {
                    return found ? 0 : 1
                }
            }
            return anyFound || rest.isEmpty ? 0 : 1
        }
        return try dispatchCommand(name: name, arguments: commandArgs, skipFunctions: true, tempEnv: [:],
                                   builtinOnly: false, functionOverrideAllowed: false)
    }

    func commandExists(_ name: String, path: String?) -> Bool {
        if aliasesText[name] != nil || shellKeywords.contains(name) { return true }
        if state.functions[name] != nil { return true }
        if builtinNames.contains(name) && !state.disabledBuiltins.contains(name) { return true }
        return !findExternalMatches(name, path: path).isEmpty
    }

    @discardableResult
    func commandLookup(_ name: String, verbose: Bool, path: String?) -> Bool {
        if let aliasValue = aliasesText[name] {
            if verbose {
                write("\(name) is aliased to `\(aliasValue)'\n", to: 1)
            } else {
                write("alias \(name)='\(aliasValue)'\n", to: 1)
            }
            return true
        }
        if shellKeywords.contains(name) {
            if verbose {
                write("\(name) is a shell keyword\n", to: 1)
            } else {
                write("\(name)\n", to: 1)
            }
            return true
        }
        if let definition = state.functions[name] {
            if verbose {
                write("\(name) is a function\n", to: 1)
                write(functionDefinitionText(definition) + "\n", to: 1)
            } else {
                write("\(name)\n", to: 1)
            }
            return true
        }
        if builtinNames.contains(name) && !state.disabledBuiltins.contains(name) {
            if verbose {
                write("\(name) is a shell builtin\n", to: 1)
            } else {
                write("\(name)\n", to: 1)
            }
            return true
        }
        let matches = findExternalMatches(name, path: path)
        if let first = matches.first {
            if verbose {
                write("\(name) is \(first)\n", to: 1)
            } else {
                write(first + "\n", to: 1)
            }
            return true
        }
        if verbose {
            reportBuiltinError("command", "\(name): not found")
        }
        return false
    }

    func builtinBuiltin(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        if args.first == "--" { args.removeFirst() }
        guard let name = args.first else { return 0 }
        let rest = Array(args.dropFirst())
        guard builtinNames.contains(name) else {
            reportBuiltinError("builtin", "\(name): not a shell builtin")
            return 1
        }
        return try runBuiltin(name: name, arguments: rest)
    }

    func builtinEnable(_ arguments: [String]) -> Int32 {
        var args = arguments
        var listAll = false
        var disable = false
        var specialOnly = false
        var printMode = false
        var names: [String] = []
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; names.append(contentsOf: args[index...]); break }
            if arg.hasPrefix("-") && arg.count > 1 {
                for char in arg.dropFirst() {
                    switch char {
                    case "a": listAll = true
                    case "n": disable = true
                    case "s": specialOnly = true
                    case "p": printMode = true
                    case "f": break
                    default:
                        reportBuiltinError("enable", "-\(char): invalid option")
                        return 2
                    }
                }
                index += 1
                continue
            }
            names.append(arg)
            index += 1
        }
        _ = printMode
        if names.isEmpty {
            if disable && !listAll && !specialOnly {
                for name in state.disabledBuiltins.sorted() {
                    write("enable -n \(name)\n", to: 1)
                }
                return 0
            }
            let pool: [String]
            if specialOnly {
                pool = builtinNameList.filter { isSpecialBuiltin($0) || $0 == "source" || $0 == "." || $0 == ":" }
            } else {
                pool = builtinNameList
            }
            for name in pool.sorted() {
                let disabled = state.disabledBuiltins.contains(name)
                if disable {
                    if disabled { write("enable -n \(name)\n", to: 1) }
                } else {
                    write("enable \(disabled ? "-n " : "")\(name)\n", to: 1)
                }
            }
            return 0
        }
        var status: Int32 = 0
        for name in names {
            guard builtinNames.contains(name) else {
                reportBuiltinError("enable", "\(name): not a shell builtin")
                status = 1
                continue
            }
            if disable {
                state.disabledBuiltins.insert(name)
            } else {
                state.disabledBuiltins.remove(name)
            }
        }
        return status
    }
}
