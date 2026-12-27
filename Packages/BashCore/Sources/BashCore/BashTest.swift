import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// `test` / `[` and `[[ … ]]`: the conditional expression language and file tests.

extension BashInterpreter {

    // MARK: - test / [

    func builtinTest(_ arguments: [String], bracket: Bool) -> Int32 {
        var args = arguments
        let name = bracket ? "[" : "test"
        if bracket {
            guard args.last == "]" else {
                reportBuiltinError(name, "missing `]'")
                return 2
            }
            args.removeLast()
        }
        let outcome = evaluateTestArguments(args, name: name)
        if let errorStatus = outcome.errorStatus {
            return errorStatus
        }
        return outcome.value ? 0 : 1
    }

    struct TestOutcome {
        var value: Bool
        var errorStatus: Int32?
    }

    var testUnaryOperators: Set<String> {
        return ["-a", "-b", "-c", "-d", "-e", "-f", "-g", "-h", "-k", "-n", "-o", "-p", "-r", "-s", "-t", "-u",
                "-v", "-w", "-x", "-z", "-G", "-L", "-N", "-O", "-R", "-S"]
    }

    var testBinaryOperators: Set<String> {
        return ["=", "==", "!=", "<", ">", "-eq", "-ne", "-lt", "-le", "-gt", "-ge", "-nt", "-ot", "-ef"]
    }

    func evaluateTestArguments(_ args: [String], name: String) -> TestOutcome {
        let count = args.count
        if count == 0 { return TestOutcome(value: false, errorStatus: nil) }
        if count == 1 { return TestOutcome(value: !args[0].isEmpty, errorStatus: nil) }
        if count == 2 {
            if args[0] == "!" {
                let inner = evaluateTestArguments([args[1]], name: name)
                return TestOutcome(value: !inner.value, errorStatus: inner.errorStatus)
            }
            if testUnaryOperators.contains(args[0]) {
                return evaluateTestUnary(args[0], args[1], name: name)
            }
            reportBuiltinError(name, "\(args[0]): unary operator expected")
            return TestOutcome(value: false, errorStatus: 2)
        }
        if count == 3 {
            if testBinaryOperators.contains(args[1]) {
                return evaluateTestBinary(args[0], args[1], args[2], name: name)
            }
            if args[0] == "!" {
                let inner = evaluateTestArguments([args[1], args[2]], name: name)
                return TestOutcome(value: !inner.value, errorStatus: inner.errorStatus)
            }
            if args[0] == "(" && args[2] == ")" {
                return evaluateTestArguments([args[1]], name: name)
            }
            if args[1] == "-a" {
                let left = evaluateTestArguments([args[0]], name: name)
                if left.errorStatus != nil { return left }
                let right = evaluateTestArguments([args[2]], name: name)
                if let error = right.errorStatus { return TestOutcome(value: false, errorStatus: error) }
                return TestOutcome(value: left.value && right.value, errorStatus: nil)
            }
            if args[1] == "-o" {
                let left = evaluateTestArguments([args[0]], name: name)
                if left.errorStatus != nil { return left }
                let right = evaluateTestArguments([args[2]], name: name)
                if let error = right.errorStatus { return TestOutcome(value: false, errorStatus: error) }
                return TestOutcome(value: left.value || right.value, errorStatus: nil)
            }
            reportBuiltinError(name, "\(args[1]): binary operator expected")
            return TestOutcome(value: false, errorStatus: 2)
        }
        if count == 4 {
            if args[0] == "!" {
                return evaluateTestArguments(Array(args[1...]), name: name).inverted()
            }
            if args[0] == "(" && args[3] == ")" {
                return evaluateTestArguments(Array(args[1..<3]), name: name)
            }
        }
        // General expression parser for 4 or more arguments.
        var parser = TestExpressionParser(interpreter: self, args: args, name: name)
        return parser.parse()
    }

    struct TestExpressionParser {
        let interpreter: BashInterpreter
        let args: [String]
        let name: String
        var index = 0
        var error: TestOutcome?

        init(interpreter: BashInterpreter, args: [String], name: String) {
            self.interpreter = interpreter
            self.args = args
            self.name = name
        }

        mutating func parse() -> TestOutcome {
            guard let value = parseOr() else {
                if let error = error { return error }
                return TestOutcome(value: false, errorStatus: 2)
            }
            if index < args.count {
                if error != nil { return error! }
                interpreter.reportBuiltinError(name, "too many arguments")
                return TestOutcome(value: false, errorStatus: 2)
            }
            return TestOutcome(value: value, errorStatus: nil)
        }

        mutating func parseOr() -> Bool? {
            guard var left = parseAnd() else { return nil }
            while index < args.count, args[index] == "-o" {
                index += 1
                guard let right = parseAnd() else { return nil }
                left = left || right
            }
            return left
        }

        mutating func parseAnd() -> Bool? {
            guard var left = parseTerm() else { return nil }
            while index < args.count, args[index] == "-a" {
                index += 1
                guard let right = parseTerm() else { return nil }
                left = left && right
            }
            return left
        }

        mutating func parseTerm() -> Bool? {
            guard index < args.count else {
                interpreter.reportBuiltinError(name, "argument expected")
                error = TestOutcome(value: false, errorStatus: 2)
                return nil
            }
            if args[index] == "!" {
                index += 1
                guard let inner = parseTerm() else { return nil }
                return !inner
            }
            if args[index] == "(" {
                index += 1
                guard let inner = parseOr() else { return nil }
                guard index < args.count, args[index] == ")" else {
                    interpreter.reportBuiltinError(name, "`)' expected")
                    error = TestOutcome(value: false, errorStatus: 2)
                    return nil
                }
                index += 1
                return inner
            }
            // Binary operator with operands on both sides.
            if index + 2 < args.count, interpreter.testBinaryOperators.contains(args[index + 1]) {
                let left = args[index]
                let op = args[index + 1]
                let right = args[index + 2]
                index += 3
                let outcome = interpreter.evaluateTestBinary(left, op, right, name: name)
                if let status = outcome.errorStatus {
                    error = TestOutcome(value: false, errorStatus: status)
                    return nil
                }
                return outcome.value
            }
            if index + 1 < args.count, interpreter.testUnaryOperators.contains(args[index]) {
                let op = args[index]
                let operand = args[index + 1]
                index += 2
                let outcome = interpreter.evaluateTestUnary(op, operand, name: name)
                if let status = outcome.errorStatus {
                    error = TestOutcome(value: false, errorStatus: status)
                    return nil
                }
                return outcome.value
            }
            let value = !args[index].isEmpty
            index += 1
            return value
        }
    }

    func parseTestInteger(_ text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        var scalars = Array(trimmed.unicodeScalars)
        var negative = false
        var index = 0
        if scalars[0] == "-" { negative = true; index = 1 }
        else if scalars[0] == "+" { index = 1 }
        guard index < scalars.count else { return nil }
        let rest = Array(scalars[index...])
        var value: UInt64 = 0
        if rest.count >= 2, rest[0] == "0", rest[1] == "x" || rest[1] == "X" {
            for scalar in rest[2...] {
                guard scalar.isASCIIHexDigit else { return nil }
                value = value &* 16 &+ UInt64(hexValue(scalar))
            }
        } else if rest.count >= 2, rest[0] == "0" {
            for scalar in rest {
                guard scalar.isASCIIOctalDigit else { return nil }
                value = value &* 8 &+ UInt64(scalar.value - 48)
            }
        } else {
            for scalar in rest {
                guard scalar.isASCIIDigit else { return nil }
                value = value &* 10 &+ UInt64(scalar.value - 48)
            }
        }
        let signed = Int64(bitPattern: value)
        return negative ? 0 &- signed : signed
    }

    func evaluateTestUnary(_ op: String, _ operand: String, name: String) -> TestOutcome {
        switch op {
        case "-n": return TestOutcome(value: !operand.isEmpty, errorStatus: nil)
        case "-z": return TestOutcome(value: operand.isEmpty, errorStatus: nil)
        case "-v":
            if operand.count >= 1, operand.allSatisfy({ $0.isNumber }) {
                let number = Int(operand) ?? 0
                if number == 0 { return TestOutcome(value: true, errorStatus: nil) }
                return TestOutcome(value: number <= state.positionals.count, errorStatus: nil)
            }
            if ["@", "*", "#", "?", "-", "$"].contains(operand) {
                return TestOutcome(value: true, errorStatus: nil)
            }
            if operand == "!" {
                return TestOutcome(value: state.lastBackgroundIdentifier != 0, errorStatus: nil)
            }
            guard let parsed = parseNameWithSubscript(operand), BashText.isName(parsed.name) else {
                return TestOutcome(value: false, errorStatus: nil)
            }
            if let subscriptText = parsed.index {
                if let variable = readVariableValue(parsed.name) {
                    switch variable.value {
                    case .indexed(let elements):
                        let index = Int((try? evaluateArithmetic(subscriptText)) ?? Int64(Int32.max))
                        var real = index
                        if real < 0 { real = (elements.keys.max() ?? -1) + 1 + real }
                        return TestOutcome(value: elements[real] != nil, errorStatus: nil)
                    case .associative(let map):
                        let key = (try? expandAssociativeSubscript(subscriptText)) ?? subscriptText
                        return TestOutcome(value: map[key] != nil, errorStatus: nil)
                    case .scalar:
                        return TestOutcome(value: (try? evaluateArithmetic(subscriptText)) == 0, errorStatus: nil)
                    }
                }
                return TestOutcome(value: false, errorStatus: nil)
            }
            return TestOutcome(value: variableIsSet(parsed.name), errorStatus: nil)
        case "-R":
            guard let parsed = parseNameWithSubscript(operand), BashText.isName(parsed.name) else {
                return TestOutcome(value: false, errorStatus: nil)
            }
            if let variable = rawVariable(parsed.name) {
                return TestOutcome(value: variable.attributes.contains(.nameref), errorStatus: nil)
            }
            return TestOutcome(value: hasLocalBinding(parsed.name), errorStatus: nil)
        case "-o":
            return TestOutcome(value: setOptionValue(operand) ?? false, errorStatus: nil)
        case "-t":
            guard let fd = Int32(operand) else {
                return TestOutcome(value: false, errorStatus: nil)
            }
            return TestOutcome(value: isTerminalDescriptor(fd), errorStatus: nil)
        case "-a", "-e":
            var info = stat()
            return TestOutcome(value: stat(normalString(resolveShellPath(operand)), &info) == 0, errorStatus: nil)
        case "-f": return TestOutcome(value: isRegularFile(operand), errorStatus: nil)
        case "-d": return TestOutcome(value: filesystem.isDirectory(normalString(resolveShellPath(operand))), errorStatus: nil)
        case "-L", "-h": return TestOutcome(value: filesystem.isSymbolicLink(normalString(resolveShellPath(operand))), errorStatus: nil)
        case "-r": return TestOutcome(value: filesystem.isReadable(normalString(resolveShellPath(operand))), errorStatus: nil)
        case "-w": return TestOutcome(value: filesystem.isWritable(normalString(resolveShellPath(operand))), errorStatus: nil)
        case "-x": return TestOutcome(value: filesystem.isExecutable(normalString(resolveShellPath(operand))), errorStatus: nil)
        case "-b": return TestOutcome(value: fileModeTest(operand) { ($0 & S_IFMT) == S_IFBLK }, errorStatus: nil)
        case "-c": return TestOutcome(value: fileModeTest(operand) { ($0 & S_IFMT) == S_IFCHR }, errorStatus: nil)
        case "-p": return TestOutcome(value: fileModeTest(operand) { ($0 & S_IFMT) == S_IFIFO }, errorStatus: nil)
        case "-S": return TestOutcome(value: fileModeTest(operand) { ($0 & S_IFMT) == S_IFSOCK }, errorStatus: nil)
        case "-s": return TestOutcome(value: fileSize(operand) > 0, errorStatus: nil)
        case "-k": return TestOutcome(value: fileModeTest(operand) { ($0 & S_ISVTX) != 0 }, errorStatus: nil)
        case "-g": return TestOutcome(value: fileModeTest(operand) { ($0 & S_ISGID) != 0 }, errorStatus: nil)
        case "-u": return TestOutcome(value: fileModeTest(operand) { ($0 & S_ISUID) != 0 }, errorStatus: nil)
        case "-O": return TestOutcome(value: fileOwnership(operand) == geteuid(), errorStatus: nil)
        case "-G": return TestOutcome(value: fileGroup(operand) == getegid(), errorStatus: nil)
        case "-N": return TestOutcome(value: fileModifiedSinceAccess(operand), errorStatus: nil)
        default:
            return TestOutcome(value: !operand.isEmpty, errorStatus: nil)
        }
    }

    func variableIsSet(_ name: String) -> Bool {
        if name == "RANDOM" || name == "SECONDS" || name == "LINENO" || name == "BASH_SUBSHELL" {
            return state.variables[name] != nil || name != "RANDOM" || true
        }
        if let dynamic = dynamicArrayValue(name) {
            return !dynamic.isEmpty || state.variables[name] != nil
        }
        if hasLocalBinding(name) {
            // A declared-but-unset local shadows the global and is not set.
            return rawVariable(name) != nil
        }
        return rawVariable(name) != nil
    }

    func isTerminalDescriptor(_ fd: Int32) -> Bool {
        if let descriptor = descriptors[fd], !descriptor.isClosed {
            if descriptor.isTerminal { return true }
            if let kernel = descriptor.kernelFD {
                return isatty(kernel) != 0
            }
            return false
        }
        return false
    }

    func isRegularFile(_ path: String) -> Bool {
        return fileModeTest(path) { ($0 & S_IFMT) == S_IFREG }
    }

    func fileModeTest(_ path: String, _ predicate: (mode_t) -> Bool) -> Bool {
        var info = stat()
        let fsPath = normalString(resolveShellPath(path))
        if stat(fsPath, &info) != 0 { return false }
        return predicate(info.st_mode)
    }

    func fileSize(_ path: String) -> off_t {
        var info = stat()
        let fsPath = normalString(resolveShellPath(path))
        if stat(fsPath, &info) != 0 { return 0 }
        return info.st_size
    }

    func fileOwnership(_ path: String) -> uid_t? {
        var info = stat()
        if stat(normalString(resolveShellPath(path)), &info) != 0 { return nil }
        return info.st_uid
    }

    func fileGroup(_ path: String) -> gid_t? {
        var info = stat()
        if stat(normalString(resolveShellPath(path)), &info) != 0 { return nil }
        return info.st_gid
    }

    func fileModifiedSinceAccess(_ path: String) -> Bool {
        var info = stat()
        if stat(normalString(resolveShellPath(path)), &info) != 0 { return false }
        #if canImport(Glibc)
        let modification = info.st_mtim
        let access = info.st_atim
        #else
        let modification = info.st_mtimespec
        let access = info.st_atimespec
        #endif
        if modification.tv_sec != access.tv_sec { return modification.tv_sec > access.tv_sec }
        return modification.tv_nsec > access.tv_nsec
    }

    func evaluateTestBinary(_ left: String, _ op: String, _ right: String, name: String) -> TestOutcome {
        switch op {
        case "=", "==":
            return TestOutcome(value: left == right, errorStatus: nil)
        case "!=":
            return TestOutcome(value: left != right, errorStatus: nil)
        case "<":
            return TestOutcome(value: rawBytes(of: left).lexicographicallyPrecedes(rawBytes(of: right)), errorStatus: nil)
        case ">":
            return TestOutcome(value: rawBytes(of: right).lexicographicallyPrecedes(rawBytes(of: left)), errorStatus: nil)
        case "-eq", "-ne", "-lt", "-le", "-gt", "-ge":
            guard let l = parseTestInteger(left) else {
                reportBuiltinError(name, "\(left): integer expression expected")
                return TestOutcome(value: false, errorStatus: 2)
            }
            guard let r = parseTestInteger(right) else {
                reportBuiltinError(name, "\(right): integer expression expected")
                return TestOutcome(value: false, errorStatus: 2)
            }
            let result: Bool
            switch op {
            case "-eq": result = l == r
            case "-ne": result = l != r
            case "-lt": result = l < r
            case "-le": result = l <= r
            case "-gt": result = l > r
            default: result = l >= r
            }
            return TestOutcome(value: result, errorStatus: nil)
        case "-nt":
            return TestOutcome(value: fileIsNewer(left, than: right), errorStatus: nil)
        case "-ot":
            return TestOutcome(value: fileIsNewer(right, than: left), errorStatus: nil)
        case "-ef":
            var info1 = stat()
            var info2 = stat()
            let p1 = normalString(resolveShellPath(left))
            let p2 = normalString(resolveShellPath(right))
            if stat(p1, &info1) != 0 || stat(p2, &info2) != 0 { return TestOutcome(value: false, errorStatus: nil) }
            return TestOutcome(value: info1.st_dev == info2.st_dev && info1.st_ino == info2.st_ino, errorStatus: nil)
        default:
            return TestOutcome(value: false, errorStatus: nil)
        }
    }

    func fileIsNewer(_ first: String, than second: String) -> Bool {
        var info1 = stat()
        var info2 = stat()
        let exists1 = stat(normalString(resolveShellPath(first)), &info1) == 0
        let exists2 = stat(normalString(resolveShellPath(second)), &info2) == 0
        if !exists1 { return false }
        if !exists2 { return true }
        #if canImport(Glibc)
        let m1 = info1.st_mtim
        let m2 = info2.st_mtim
        #else
        let m1 = info1.st_mtimespec
        let m2 = info2.st_mtimespec
        #endif
        if m1.tv_sec != m2.tv_sec { return m1.tv_sec > m2.tv_sec }
        return m1.tv_nsec > m2.tv_nsec
    }

    // MARK: - [[ … ]]

    public func test(_ expression: BashConditionalExpression) -> Bool {
        return evaluateConditional(expression) == 0
    }

    func evaluateConditionalCommand(_ expression: BashConditionalExpression) -> Int32 {
        let status = evaluateConditional(expression)
        state.lastStatus = status
        return status
    }

    func evaluateConditional(_ expression: BashConditionalExpression) -> Int32 {
        do {
            let result = try evaluateConditionalExpression(expression)
            return result ? 0 : 1
        } catch let error as ConditionalError {
            switch error {
            case .status(let code, let message):
                if let message = message { reportError(message) }
                return code
            }
        } catch let failure as BashArithmeticFailure {
            reportError(failure.formatted(expression: ""))
            return 1
        } catch let variableError as BashVariableError {
            reportError(variableError.text)
            return 1
        } catch {
            return 1
        }
    }

    enum ConditionalError: Error {
        case status(Int32, String?)
    }

    func evaluateConditionalExpression(_ expression: BashConditionalExpression) throws -> Bool {
        switch expression {
        case .not(let inner):
            return try !evaluateConditionalExpression(inner)
        case .and(let left, let right):
            if try !evaluateConditionalExpression(left) { return false }
            return try evaluateConditionalExpression(right)
        case .or(let left, let right):
            if try evaluateConditionalExpression(left) { return true }
            return try evaluateConditionalExpression(right)
        case .group(let inner):
            return try evaluateConditionalExpression(inner)
        case .word(let word):
            let value = try evaluateWord(word)
            return !value.isEmpty
        case .unary(let op, let operand):
            let value = try evaluateWord(operand)
            if op == "-v" || op == "-R" {
                let outcome = evaluateTestUnary(op, value, name: "[[")
                return outcome.value
            }
            if op == "-o" {
                return setOptionValue(value) ?? false
            }
            if op == "-t" {
                let outcome = evaluateTestUnary(op, value, name: "[[")
                return outcome.value
            }
            let outcome = evaluateTestUnary(op, value, name: "[[")
            return outcome.value
        case .binary(let op, let leftWord, let rightWord):
            switch op {
            case "==", "=", "!=":
                let left = try evaluateWord(leftWord)
                let pattern = try compileConditionalPattern(rightWord)
                let matched = pattern.matchString(left, utf8: state.utf8Locale)
                return op == "!=" ? !matched : matched
            case "<", ">":
                let left = try evaluateWord(leftWord)
                let right = try evaluateWord(rightWord)
                let leftBytes = rawBytes(of: left)
                let rightBytes = rawBytes(of: right)
                if op == "<" {
                    return leftBytes.lexicographicallyPrecedes(rightBytes)
                }
                return rightBytes.lexicographicallyPrecedes(leftBytes)
            case "=~":
                let left = try evaluateWord(leftWord)
                let pattern = try conditionalRegexString(rightWord)
                let status = try evaluateRegex(pattern, against: left)
                if status == 0 { return true }
                if status == 1 { return false }
                throw ConditionalError.status(status, nil)
            case "-eq", "-ne", "-lt", "-le", "-gt", "-ge":
                let left = try evaluateWord(leftWord)
                let right = try evaluateWord(rightWord)
                let l: Int64
                let r: Int64
                do {
                    l = try evaluateArithmetic(left)
                } catch let failure as BashArithmeticFailure {
                    reportBuiltinLineError("[[", failure.formatted(expression: left))
                    throw ConditionalError.status(1, nil)
                }
                do {
                    r = try evaluateArithmetic(right)
                } catch let failure as BashArithmeticFailure {
                    reportBuiltinLineError("[[", failure.formatted(expression: right))
                    throw ConditionalError.status(1, nil)
                }
                switch op {
                case "-eq": return l == r
                case "-ne": return l != r
                case "-lt": return l < r
                case "-le": return l <= r
                case "-gt": return l > r
                default: return l >= r
                }
            case "-nt", "-ot", "-ef":
                let left = try evaluateWord(leftWord)
                let right = try evaluateWord(rightWord)
                switch op {
                case "-nt": return fileIsNewer(left, than: right)
                case "-ot": return fileIsNewer(right, than: left)
                default:
                    var info1 = stat()
                    var info2 = stat()
                    if stat(normalString(resolveShellPath(left)), &info1) != 0 || stat(normalString(resolveShellPath(right)), &info2) != 0 { return false }
                    return info1.st_dev == info2.st_dev && info1.st_ino == info2.st_ino
                }
            default:
                return false
            }
        }
    }

    /// Build the ERE text for the right side of `=~`: quoted parts become literal
    /// (metacharacters backslash-escaped), unquoted parts keep their regex meaning.
    func conditionalRegexString(_ word: BashWord) throws -> String {
        let raw = try expandPartsRaw(word.parts, inQuotes: false)
        var elems: [ExpandedElem] = []
        for field in raw.fields { elems.append(contentsOf: field.elems) }
        var result = String.UnicodeScalarView()
        let regexSpecials: Set<Unicode.Scalar> = [".", "[", "]", "\\", "(", ")", "*", "+", "?", "{", "|", "^", "$"]
        var activeIntervalDepth = 0
        for elem in elems {
            if elem.active, elem.scalar == "{" {
                activeIntervalDepth += 1
                result.append(elem.scalar)
                continue
            }
            if elem.active, elem.scalar == "}" {
                if activeIntervalDepth > 0 {
                    activeIntervalDepth -= 1
                    result.append(elem.scalar)
                } else {
                    result.append("\\")
                    result.append(elem.scalar)
                }
                continue
            }
            if (!elem.active && regexSpecials.contains(elem.scalar)) || (elem.active && elem.scalar == "}") {
                result.append("\\")
                result.append(elem.scalar)
            } else {
                result.append(elem.scalar)
            }
        }
        return String(result)
    }

    func evaluateRegex(_ pattern: String, against text: String) throws -> Int32 {
        if pattern.isEmpty {
            // An empty regex matches the whole (possibly empty) string.
            setBashRematch(full: text, groups: [])
            return 0
        }
        if state.utf8Locale {
            // glibc rejects multibyte ranges such as [А-Я] in the C.UTF-8 locale.
            if hasMultibyteBracketRange(pattern) {
                return 2
            }
        }
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern, options: [])
        } catch {
            return 2
        }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else {
            removeRawVariable("BASH_REMATCH")
            return 1
        }
        var groups: [String] = []
        if match.numberOfRanges > 1 {
            for index in 1..<match.numberOfRanges {
                let groupRange = match.range(at: index)
                if groupRange.location == NSNotFound {
                    groups.append("")
                } else if let swiftRange = Range(groupRange, in: text) {
                    groups.append(String(text[swiftRange]))
                } else {
                    groups.append("")
                }
            }
        }
        let fullRange = match.range(at: 0)
        let full: String
        if let swiftRange = Range(fullRange, in: text) {
            full = String(text[swiftRange])
        } else {
            full = ""
        }
        setBashRematch(full: full, groups: groups)
        return 0
    }

    func hasMultibyteBracketRange(_ pattern: String) -> Bool {
        let scalars = Array(pattern.unicodeScalars)
        var index = 0
        var inBracket = false
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\\" {
                index += 2
                continue
            }
            if scalar == "[" && !inBracket {
                inBracket = true
                index += 1
                if index < scalars.count, scalars[index] == "^" { index += 1 }
                if index < scalars.count, scalars[index] == "]" { index += 1 }
                continue
            }
            if scalar == "]" && inBracket {
                inBracket = false
                index += 1
                continue
            }
            if inBracket && scalar == "-" && index > 0 && index + 1 < scalars.count {
                if scalars[index - 1].value > 127 || scalars[index + 1].value > 127 {
                    return true
                }
            }
            index += 1
        }
        return false
    }

    func setBashRematch(full: String, groups: [String]) {
        var elements: [Int: String] = [0: full]
        for (offset, group) in groups.enumerated() {
            elements[offset + 1] = group
        }
        var variable = rawVariable("BASH_REMATCH") ?? BashVariable(value: .indexed([:]))
        variable.value = .indexed(elements)
        writeRawVariable("BASH_REMATCH", variable)
    }
}

extension BashInterpreter.TestOutcome {
    func inverted() -> BashInterpreter.TestOutcome {
        return BashInterpreter.TestOutcome(value: !value, errorStatus: errorStatus)
    }
}
