import Foundation

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// I/O builtins: printf, read, mapfile, getopts; plus history/fc/caller/compgen.

extension BashInterpreter {

    // MARK: - printf

    func builtinPrintf(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var targetVariable: String?
        while let first = args.first {
            if first == "--" { args.removeFirst(); break }
            if first == "-v" {
                args.removeFirst()
                guard let name = args.first else {
                    reportUsage("printf: usage: printf [-v var] format [arguments]")
                    return 2
                }
                args.removeFirst()
                targetVariable = name
                continue
            }
            if first.hasPrefix("-v") && first.count > 2 {
                args.removeFirst()
                targetVariable = String(first.dropFirst(2))
                continue
            }
            break
        }
        guard let format = args.first else {
            reportUsage("printf: usage: printf [-v var] format [arguments]")
            return 2
        }
        if let variable = targetVariable {
            guard let parsed = parseNameWithSubscript(variable), BashText.isName(parsed.name) else {
                reportBuiltinError("printf", "`\(variable)': not a valid identifier")
                return 2
            }
            if let variableValue = rawVariable(parsed.name), variableValue.attributes.contains(.readonly) {
                reportError("\(parsed.name): readonly variable")
                return 1
            }
        }
        let formatArgs = Array(args.dropFirst())
        let result = formatPrintf(format: format, arguments: formatArgs)
        var status = result.status
        if let variable = targetVariable, let parsed = parseNameWithSubscript(variable) {
            do {
                try assignScalar(parsed.name, result.output, sub: parsed.index)
            } catch let error as BashVariableError {
                reportError(error.text)
                return 1
            } catch {
                return 1
            }
        } else if !result.output.isEmpty {
            if !writeChecked(result.output, to: 1, builtin: "printf") { status = 1 }
        }
        return status
    }

    struct PrintfResult {
        var output: String
        var status: Int32
    }

    func formatPrintf(format: String, arguments: [String]) -> PrintfResult {
        var output = ""
        var status: Int32 = 0
        var argIndex = 0
        let fmt = Array(format.unicodeScalars)

        func appendBytes(_ bytes: [UInt8]) {
            output += stringFromBytes(bytes, utf8: state.utf8Locale)
        }

        func padString(_ value: String, width: Int?, left: Bool, zero: Bool = false) -> String {
            guard let width = width, width > 0 else { return value }
            let length = rawBytes(of: value).count
            if length >= width { return value }
            let padCount = width - length
            if left {
                return value + String(repeating: " ", count: padCount)
            }
            if zero {
                return String(repeating: "0", count: padCount) + value
            }
            return String(repeating: " ", count: padCount) + value
        }

        repeat {
            let startArgIndex = argIndex
            var passConsumed = false
            var stopEverything = false
            var i = 0
            while i < fmt.count {
                let scalar = fmt[i]
                if scalar == "\\" {
                    // Format backslash escapes.
                    i += 1
                    guard i < fmt.count else {
                        output += "\\"
                        break
                    }
                    let escape = fmt[i]
                    i += 1
                    switch escape {
                    case "a": appendBytes([0x07])
                    case "b": appendBytes([0x08])
                    case "e", "E": appendBytes([0x1B])
                    case "f": appendBytes([0x0C])
                    case "n": appendBytes([0x0A])
                    case "r": appendBytes([0x0D])
                    case "t": appendBytes([0x09])
                    case "v": appendBytes([0x0B])
                    case "\\": appendBytes([0x5C])
                    case "\"": appendBytes([0x22])
                    case "x":
                        var value: UInt32 = 0
                        var digits = 0
                        while digits < 2, i < fmt.count, fmt[i].isASCIIHexDigit {
                            value = value * 16 + hexValue(fmt[i]); i += 1; digits += 1
                        }
                        if digits > 0 { appendBytes([UInt8(truncatingIfNeeded: value)]) }
                        else { output += "\\x" }
                    case "u", "U":
                        if !state.utf8Locale {
                            output += "\\" + String(escape)
                            continue
                        }
                        let maxDigits = escape == "u" ? 4 : 8
                        var value: UInt32 = 0
                        var digits = 0
                        while digits < maxDigits, i < fmt.count, fmt[i].isASCIIHexDigit {
                            value = value * 16 + hexValue(fmt[i]); i += 1; digits += 1
                        }
                        if digits > 0, let s = Unicode.Scalar(value) {
                            output += String(s)
                        } else {
                            output += "\\" + String(escape)
                        }
                    case "0", "1", "2", "3", "4", "5", "6", "7":
                        var value: UInt32 = escape.value - 48
                        var digits = 1
                        while digits < 3, i < fmt.count, fmt[i].isASCIIOctalDigit {
                            value = value * 8 + (fmt[i].value - 48); i += 1; digits += 1
                        }
                        appendBytes([UInt8(truncatingIfNeeded: value)])
                    default:
                        output += "\\" + String(escape)
                    }
                    continue
                }
                if scalar != "%" {
                    output.unicodeScalars.append(scalar)
                    i += 1
                    continue
                }
                // A conversion specification.
                let specStart = i
                i += 1
                if i >= fmt.count {
                    reportBuiltinError("printf", "`%': missing format character")
                    return PrintfResult(output: output, status: 1)
                }
                if fmt[i] == "%" {
                    output += "%"
                    i += 1
                    continue
                }
                var flags = ""
                while i < fmt.count, "-+ #0'".unicodeScalars.contains(fmt[i]) {
                    flags.unicodeScalars.append(fmt[i]); i += 1
                }
                var width: Int?
                if i < fmt.count, fmt[i] == "*" {
                    i += 1
                    let value = argIndex < arguments.count ? (Int(arguments[argIndex]) ?? 0) : 0
                    if argIndex < arguments.count { argIndex += 1; passConsumed = true }
                    if value < 0 {
                        flags += "-"
                        width = -value
                    } else {
                        width = value
                    }
                } else {
                    var digits = ""
                    while i < fmt.count, fmt[i].isASCIIDigit { digits.unicodeScalars.append(fmt[i]); i += 1 }
                    if !digits.isEmpty { width = Int(digits) }
                }
                var precision: Int?
                if i < fmt.count, fmt[i] == "." {
                    i += 1
                    if i < fmt.count, fmt[i] == "*" {
                        i += 1
                        let value = argIndex < arguments.count ? (Int(arguments[argIndex]) ?? 0) : 0
                        if argIndex < arguments.count { argIndex += 1; passConsumed = true }
                        precision = value >= 0 ? value : nil
                    } else {
                        var digits = ""
                        while i < fmt.count, fmt[i].isASCIIDigit { digits.unicodeScalars.append(fmt[i]); i += 1 }
                        precision = Int(digits) ?? 0
                    }
                }
                while i < fmt.count, "hljztL".unicodeScalars.contains(fmt[i]) { i += 1 }
                guard i < fmt.count else {
                    let token = String(String.UnicodeScalarView(fmt[specStart...]))
                    reportBuiltinError("printf", "`\(token)': missing format character")
                    return PrintfResult(output: output, status: 1)
                }
                let conversion = fmt[i]
                i += 1
                let leftJustify = flags.contains("-")
                let zeroPad = flags.contains("0") && !leftJustify

                func nextArgument(defaultValue: String) -> String {
                    if argIndex < arguments.count {
                        let value = arguments[argIndex]
                        argIndex += 1
                        passConsumed = true
                        return value
                    }
                    return defaultValue
                }

                switch conversion {
                case "s":
                    let value = nextArgument(defaultValue: "")
                    var text = value
                    if let precision = precision {
                        let bytes = rawBytes(of: text)
                        text = stringFromBytes(Array(bytes.prefix(precision)), utf8: state.utf8Locale)
                    }
                    output += padString(text, width: width, left: leftJustify)
                case "b":
                    let value = nextArgument(defaultValue: "")
                    var stop = false
                    var text = interpretEscapesInText(value, stop: &stop, echoMode: false, printfMode: true)
                    if stop {
                        // \c terminates output entirely.
                        output += padString(text, width: width, left: leftJustify)
                        stopEverything = true
                    } else {
                        if let precision = precision {
                            let bytes = rawBytes(of: text)
                            text = stringFromBytes(Array(bytes.prefix(precision)), utf8: state.utf8Locale)
                        }
                        output += padString(text, width: width, left: leftJustify)
                    }
                case "q":
                    let value = nextArgument(defaultValue: "")
                    let quoted = printfQuote(value)
                    output += padString(quoted, width: width, left: leftJustify)
                case "c":
                    let value = nextArgument(defaultValue: "")
                    var text: String
                    if let first = value.unicodeScalars.first {
                        text = String(first)
                    } else {
                        text = "\u{0}"
                    }
                    output += padString(text, width: width, left: leftJustify)
                case "d", "i", "u", "o", "x", "X":
                    let raw = nextArgument(defaultValue: "0")
                    let parsed = parsePrintfInteger(raw)
                    if let error = parsed.error {
                        reportBuiltinError("printf", "\(raw): \(error)")
                        status = 1
                    }
                    output += formatPrintfInteger(parsed.value, conversion: Character(String(conversion)), flags: flags, width: width,
                                                  precision: precision)
                case "f", "F", "e", "E", "g", "G", "a", "A":
                    let raw = nextArgument(defaultValue: "0")
                    let parsedDouble = parsePrintfFloat(raw)
                    if let error = parsedDouble.error {
                        reportBuiltinError("printf", "\(raw): \(error)")
                        status = 1
                    }
                    output += formatPrintfFloat(parsedDouble.value, conversion: Character(String(conversion)), flags: flags,
                                                width: width, precision: precision)
                default:
                    reportBuiltinError("printf", "`\(conversion)': invalid format character")
                    return PrintfResult(output: output, status: 1)
                }
                if stopEverything { break }
            }
            if stopEverything { break }
            if argIndex >= arguments.count { break }
            if !passConsumed || argIndex == startArgIndex { break }
        } while true
        return PrintfResult(output: output, status: status)
    }

    func parsePrintfInteger(_ text: String) -> (value: Int64, error: String?) {
        var scalars = Array(text.unicodeScalars)
        while let first = scalars.first, first == " " || first == "\t" || first == "\n" { scalars.removeFirst() }
        while let last = scalars.last, last == " " || last == "\t" || last == "\n" { scalars.removeLast() }
        if scalars.isEmpty { return (0, nil) }
        if scalars[0] == "'" || scalars[0] == "\"" {
            if scalars.count >= 2 {
                return (Int64(scalars[1].value), nil)
            }
            return (0, nil)
        }
        var negative = false
        var index = 0
        if scalars[0] == "-" { negative = true; index = 1 }
        else if scalars[0] == "+" { index = 1 }
        guard index < scalars.count else { return (0, "invalid number") }
        let rest = Array(scalars[index...])
        var value: UInt64 = 0
        var error: String?
        if rest.count >= 2, rest[0] == "0", rest[1] == "x" || rest[1] == "X" {
            var cursor = 2
            var digits = 0
            while cursor < rest.count, rest[cursor].isASCIIHexDigit {
                value = value &* 16 &+ UInt64(hexValue(rest[cursor]))
                cursor += 1
                digits += 1
            }
            if digits == 0 || cursor != rest.count { error = "invalid number" }
        } else if rest.count >= 2, rest[0] == "0" {
            var cursor = 0
            while cursor < rest.count {
                let scalar = rest[cursor]
                if scalar.isASCIIOctalDigit {
                    value = value &* 8 &+ UInt64(scalar.value - 48)
                    cursor += 1
                } else {
                    if scalar.isASCIIDigit {
                        error = "invalid octal number"
                    } else {
                        error = "invalid number"
                    }
                    break
                }
            }
        } else {
            var cursor = 0
            while cursor < rest.count, rest[cursor].isASCIIDigit {
                value = value &* 10 &+ UInt64(rest[cursor].value - 48)
                cursor += 1
            }
            if cursor != rest.count { error = "invalid number" }
        }
        let signed = Int64(bitPattern: value)
        return (negative ? 0 &- signed : signed, error)
    }

    func parsePrintfFloat(_ text: String) -> (value: Double, error: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return (0, nil) }
        if let value = Double(trimmed) { return (value, nil) }
        return (0, "invalid number")
    }

    func formatPrintfInteger(_ value: Int64, conversion: Character, flags: String, width: Int?,
                             precision: Int?) -> String {
        let signed = conversion == "d" || conversion == "i"
        let negative = signed && value < 0
        let magnitude: UInt64
        if signed {
            magnitude = negative ? UInt64(bitPattern: 0 &- value) : UInt64(bitPattern: value)
        } else {
            magnitude = UInt64(bitPattern: value)
        }
        let base: UInt64
        switch conversion {
        case "o": base = 8
        case "x", "X": base = 16
        default: base = 10
        }
        let digits: String
        if magnitude == 0 && precision == 0 {
            digits = ""
        } else {
            digits = String(magnitude, radix: Int(base), uppercase: conversion == "X")
        }
        var paddedDigits = digits
        if let precision = precision, precision > digits.count {
            paddedDigits = String(repeating: "0", count: precision - digits.count) + digits
        }
        var prefix = ""
        if negative {
            prefix = "-"
        } else if signed {
            if flags.contains("+") { prefix = "+" }
            else if flags.contains(" ") { prefix = " " }
        }
        if flags.contains("#") {
            if conversion == "o" {
                if !paddedDigits.hasPrefix("0") { paddedDigits = "0" + paddedDigits }
            } else if conversion == "x" && magnitude != 0 {
                prefix += "0x"
            } else if conversion == "X" && magnitude != 0 {
                prefix += "0X"
            }
        }
        var result = prefix + paddedDigits
        if let width = width, width > result.count {
            let padCount = width - result.count
            if flags.contains("-") {
                result += String(repeating: " ", count: padCount)
            } else if flags.contains("0") && precision == nil {
                result = prefix + String(repeating: "0", count: padCount) + paddedDigits
            } else {
                result = String(repeating: " ", count: padCount) + result
            }
        }
        return result
    }

    func formatPrintfFloat(_ value: Double, conversion: Character, flags: String, width: Int?,
                           precision: Int?) -> String {
        var spec = "%"
        for flag in flags where flag != "'" { spec.append(flag) }
        if let width = width { spec += String(width) }
        if let precision = precision { spec += "." + String(precision) }
        spec.append(conversion)
        var buffer = [CChar](repeating: 0, count: 512)
        let result = spec.withCString { formatPointer -> String in
            let written = withVaList([value]) { args in
                vsnprintf(&buffer, buffer.count, formatPointer, args)
            }
            _ = written
            return String(cString: buffer)
        }
        return result
    }

    /// `printf %q` quoting: backslash escapes for ordinary strings, `$'…'` when the
    /// value contains control characters.
    func printfQuote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        let scalars = Array(value.unicodeScalars)
        var needsAnsiC = false
        for scalar in scalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { needsAnsiC = true; break }
            if !state.utf8Locale && (scalar.value >= 0x80 || isByteMarker(scalar)) { needsAnsiC = true; break }
        }
        if needsAnsiC {
            var result = "$'"
            let bytes = rawBytes(of: value)
            for (index, byte) in bytes.enumerated() {
                switch byte {
                case 0x07: result += "\\a"
                case 0x08: result += "\\b"
                case 0x09: result += "\\t"
                case 0x0A: result += "\\n"
                case 0x0B: result += "\\v"
                case 0x0C: result += "\\f"
                case 0x0D: result += "\\r"
                case 0x1B: result += "\\E"
                case 0x5C: result += "\\\\"
                case 0x27: result += "\\'"
                default:
                    if byte < 0x20 || byte == 0x7F || byte >= 0x80 {
                        result += String(format: "\\%03o", byte)
                    } else {
                        result.append(Character(Unicode.Scalar(byte)))
                    }
                }
                _ = index
            }
            result += "'"
            return result
        }
        var result = ""
        var atStart = true
        let alwaysEscape: Set<UInt8> = [0x20, 0x09, 0x0A, 0x22, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x3B, 0x3C, 0x3E,
                                        0x3F, 0x5B, 0x5C, 0x5D, 0x5E, 0x60, 0x7B, 0x7C, 0x7D, 0x21, 0x24]
        for scalar in scalars {
            if isByteMarker(scalar) {
                result += String(format: "\\%03o", UInt8(scalar.value - 0xF0000 + 0x80))
                atStart = false
                continue
            }
            if scalar.value < 128 {
                let byte = UInt8(scalar.value)
                if alwaysEscape.contains(byte) {
                    result += "\\" + String(scalar)
                } else if atStart && (byte == 0x7E || byte == 0x23) {
                    result += "\\" + String(scalar)
                } else {
                    result.append(String(scalar))
                }
            } else {
                result.append(String(scalar))
            }
            atStart = false
        }
        return result
    }

    // MARK: - read

    func builtinRead(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var raw = false
        var silent = false
        var prompt: String?
        var arrayName: String?
        var explicitFD = false
        var delimiter: Unicode.Scalar = "\n"
        var nchars: Int?
        var Nchars: Int?
        var timeout: Double?
        var fd: Int32 = 0
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; break }
            guard arg.hasPrefix("-"), arg.count > 1, arg != "-" else { break }
            let flags = Array(arg.dropFirst())
            index += 1
            var flagIndex = 0
            func takeValue(_ flag: Character) -> String? {
                if flagIndex + 1 < flags.count {
                    let value = String(flags[(flagIndex + 1)...])
                    flagIndex = flags.count
                    return value
                }
                if index < args.count {
                    let value = args[index]
                    index += 1
                    return value
                }
                return nil
            }
            while flagIndex < flags.count {
                let flag = flags[flagIndex]
                flagIndex += 1
                switch flag {
                case "r": raw = true
                case "s": silent = true
                case "e": break
                case "p":
                    prompt = takeValue(flag)
                case "a":
                    arrayName = takeValue(flag)
                case "d":
                    let value = takeValue(flag) ?? ""
                    if value.isEmpty {
                        delimiter = "\u{0}"
                    } else {
                        delimiter = value.unicodeScalars.first ?? "\n"
                    }
                case "n":
                    let value = takeValue(flag) ?? ""
                    guard let number = Int(value) else {
                        reportBuiltinError("read", "\(value): invalid number")
                        return 1
                    }
                    nchars = number
                case "N":
                    let value = takeValue(flag) ?? ""
                    guard let number = Int(value) else {
                        reportBuiltinError("read", "\(value): invalid number")
                        return 1
                    }
                    Nchars = number
                case "t":
                    let value = takeValue(flag) ?? ""
                    timeout = Double(value)
                case "u":
                    let value = takeValue(flag) ?? ""
                    guard let number = Int32(value) else {
                        reportBuiltinError("read", "\(value): invalid file descriptor specification")
                        return 1
                    }
                    fd = number
                    explicitFD = true
                case "i":
                    _ = takeValue(flag)
                default:
                    reportBuiltinError("read", "-\(flag): invalid option")
                    return 2
                }
            }
        }
        let names = Array(args[index...])
        let targetNames = names.isEmpty && arrayName == nil ? ["REPLY"] : names
        if let arrayName = arrayName {
            if !BashText.isName(arrayName) {
                reportBuiltinError("read", "`\(arrayName)': not a valid identifier")
                return 1
            }
            if let variable = rawVariable(arrayName), variable.attributes.contains(.readonly) {
                reportError("\(arrayName): readonly variable")
                return 1
            }
        }
        for name in targetNames {
            if !BashText.isName(name) {
                reportBuiltinError("read", "`\(name)': not a valid identifier")
                return 1
            }
            if let variable = rawVariable(name), variable.attributes.contains(.readonly) {
                reportError("\(name): readonly variable")
                return 1
            }
        }

        guard let descriptor = descriptors[fd], !descriptor.isClosed else {
            if explicitFD {
                reportBuiltinError("read", "\(fd): invalid file descriptor: Bad file descriptor")
            } else {
                reportBuiltinError("read", "read error: \(fd): Bad file descriptor")
            }
            return 1
        }
        if let prompt = prompt, descriptor.isTerminal || (descriptor.kernelFD.map { isatty($0) != 0 } ?? false) {
            _ = writeChecked(prompt, to: 2, builtin: "read")
        }
        _ = silent
        if let timeout = timeout, let kernel = descriptor.kernelFD {
            var pollFD = pollfd(fd: kernel, events: Int16(POLLIN), revents: 0)
            let millis = Int32(max(0, timeout * 1000))
            let ready = poll(&pollFD, 1, millis)
            if ready == 0 {
                return 142
            }
        }

        // Reader for one locale character.
        func readScalar() -> (scalar: Unicode.Scalar?, error: Int32?) {
            let (firstBytes, error) = descriptor.readWithError(1)
            if let error = error { return (nil, error) }
            guard let first = firstBytes.first else { return (nil, nil) }
            if !state.utf8Locale || first < 0x80 {
                if state.utf8Locale || first < 0x80 {
                    return (Unicode.Scalar(first), nil)
                }
                return (Unicode.Scalar(first), nil)
            }
            var length = 1
            if first >= 0xF0 { length = 4 }
            else if first >= 0xE0 { length = 3 }
            else if first >= 0xC0 { length = 2 }
            var bytes: [UInt8] = [first]
            for _ in 1..<length {
                let (extra, error) = descriptor.readWithError(1)
                if let error = error { return (nil, error) }
                guard let b = extra.first else { break }
                bytes.append(b)
            }
            let text = String(decoding: bytes, as: UTF8.self)
            return (text.unicodeScalars.first ?? Unicode.Scalar(first), nil)
        }

        var characters: [(scalar: Unicode.Scalar, escaped: Bool)] = []
        var hitDelimiter = false
        var eof = false
        var errorCode: Int32?

        if let count = Nchars {
            // -N: read exactly count characters, ignoring the delimiter.
            var remaining = count
            while remaining > 0 {
                let (scalar, error) = readScalar()
                if let error = error { errorCode = error; break }
                guard let scalar = scalar else { eof = true; break }
                if !raw && scalar == "\\" {
                    let (next, nextError) = readScalar()
                    if let nextError = nextError { errorCode = nextError; break }
                    if let next = next {
                        characters.append((next, true))
                        remaining -= 1
                    } else {
                        eof = true
                        characters.append(("\\", true))
                        remaining -= 1
                    }
                    continue
                }
                characters.append((scalar, false))
                remaining -= 1
            }
        } else if let count = nchars {
            var remaining = count
            while remaining > 0 {
                let (scalar, error) = readScalar()
                if let error = error { errorCode = error; break }
                guard let scalar = scalar else { eof = true; break }
                if scalar == delimiter {
                    hitDelimiter = true
                    break
                }
                if !raw && scalar == "\\" {
                    let (next, nextError) = readScalar()
                    if let nextError = nextError { errorCode = nextError; break }
                    if let next = next {
                        if next == "\n" { continue }
                        characters.append((next, true))
                        remaining -= 1
                    } else {
                        eof = true
                        characters.append(("\\", true))
                        remaining -= 1
                    }
                    continue
                }
                characters.append((scalar, false))
                remaining -= 1
            }
        } else {
            while true {
                let (scalar, error) = readScalar()
                if let error = error { errorCode = error; break }
                guard let scalar = scalar else { eof = true; break }
                if scalar == delimiter {
                    hitDelimiter = true
                    break
                }
                if !raw && scalar == "\\" {
                    let (next, nextError) = readScalar()
                    if let nextError = nextError { errorCode = nextError; break }
                    if let next = next {
                        if next == "\n" { continue }
                        characters.append((next, true))
                    } else {
                        eof = true
                        characters.append(("\\", false))
                    }
                    continue
                }
                characters.append((scalar, false))
            }
            if eof && !hitDelimiter, let last = characters.last, last.scalar == "\n" {
                characters.removeLast()
            }
        }

        if let error = errorCode {
            reportBuiltinError("read", "read error: \(fd): \(errnoDescription(error))")
            return 1
        }

        // A completely empty read at EOF clears the variables and fails.
        if characters.isEmpty && eof && !hitDelimiter {
            if let arrayName = arrayName {
                var variable = rawVariable(arrayName) ?? BashVariable(value: .indexed([:]))
                variable.value = .indexed([:])
                writeRawVariable(arrayName, variable)
            } else {
                for name in targetNames {
                    do {
                        try assignScalar(name, "")
                    } catch let error as BashVariableError {
                        reportError(error.text)
                        return 1
                    }
                }
            }
            return 1
        }

        let lineString = expansionString(characters.map { $0.scalar })

        if Nchars != nil && nchars == nil {
            let targetName = names.isEmpty ? "REPLY" : names[0]
            do {
                try assignScalar(targetName, lineString)
            } catch let error as BashVariableError {
                reportError(error.text)
                return 1
            }
            for extraName in names.dropFirst() {
                try? assignScalar(extraName, "")
            }
            if let count = Nchars, characters.count < count { return 1 }
            return 0
        }

        if let arrayName = arrayName {
            let elems = characters.map { ExpandedElem(scalar: $0.scalar, active: false, split: !$0.escaped) }
            let rawField = ExpandedWord(fields: [ExpandedField(elems, protected: false)])
            let split = splitExpandedWord(rawField)
            var elements: [Int: String] = [:]
            for (offset, field) in split.enumerated() {
                elements[offset] = expansionString(field.map { $0.scalar })
            }
            var variable = rawVariable(arrayName) ?? BashVariable(value: .indexed([:]))
            variable.value = .indexed(elements)
            writeRawVariable(arrayName, variable)
        } else if names.isEmpty {
            do {
                try assignScalar("REPLY", lineString)
            } catch let error as BashVariableError {
                reportError(error.text)
                return 1
            }
        } else {
            let ifsText = ifsValue()
            let ifsElements = expansionElements(ifsText)
            let ifsIsEmpty = ifsText.isEmpty
            func isIFS(_ scalar: Unicode.Scalar) -> Bool { ifsElements.contains(scalar) }
            func isIFSWhitespace(_ scalar: Unicode.Scalar) -> Bool {
                (scalar == " " || scalar == "\t" || scalar == "\n") && isIFS(scalar)
            }
            let chars = characters
            var position = 0
            let total = chars.count
            var assignments: [String] = []
            let fieldCount = names.count
            if ifsIsEmpty {
                assignments.append(lineString)
                for _ in 1..<fieldCount { assignments.append("") }
            } else {
                for (fieldIndex, _) in names.enumerated() {
                    let isLast = fieldIndex == fieldCount - 1
                    while position < total, !chars[position].escaped, isIFSWhitespace(chars[position].scalar) {
                        position += 1
                    }
                    if isLast {
                        var fieldChars: [(Unicode.Scalar, Bool)] = []
                        while position < total {
                            fieldChars.append((chars[position].scalar, chars[position].escaped))
                            position += 1
                        }
                        while let last = fieldChars.last, !last.1, isIFSWhitespace(last.0) {
                            fieldChars.removeLast()
                        }
                        assignments.append(expansionString(fieldChars.map { $0.0 }))
                        break
                    }
                    var fieldChars: [Unicode.Scalar] = []
                    var sawDelimiter = false
                    while position < total {
                        let entry = chars[position]
                        if !entry.escaped, isIFS(entry.scalar) {
                            sawDelimiter = true
                            if isIFSWhitespace(entry.scalar) {
                                while position < total, !chars[position].escaped, isIFSWhitespace(chars[position].scalar) {
                                    position += 1
                                }
                                if position < total, !chars[position].escaped,
                                   isIFS(chars[position].scalar), !isIFSWhitespace(chars[position].scalar) {
                                    position += 1
                                }
                            } else {
                                position += 1
                            }
                            break
                        }
                        fieldChars.append(entry.scalar)
                        position += 1
                    }
                    assignments.append(expansionString(fieldChars))
                    if !sawDelimiter && position >= total {
                        for _ in (fieldIndex + 1)..<fieldCount { assignments.append("") }
                        break
                    }
                }
            }
            while assignments.count < fieldCount { assignments.append("") }
            for (name, value) in zip(names, assignments) {
                do {
                    try assignScalar(name, value)
                } catch let error as BashVariableError {
                    reportError(error.text)
                    return 1
                }
            }
        }
        if let count = nchars {
            if eof && !hitDelimiter && characters.count < count { return 1 }
            return 0
        }
        if Nchars != nil {
            if let count = Nchars, characters.count < count { return 1 }
            return 0
        }
        if charsEmptyCheck(eof: eof, hitDelimiter: hitDelimiter) { return 1 }
        return 0
    }

    private func charsEmptyCheck(eof: Bool, hitDelimiter: Bool) -> Bool {
        return eof && !hitDelimiter
    }

    // MARK: - mapfile

    func builtinMapfile(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var delimiter: UInt8 = 0x0A
        var maxCount = 0
        var origin = 0
        var skip = 0
        var stripDelimiter = false
        var fd: Int32 = 0
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; break }
            guard arg.hasPrefix("-"), arg.count > 1, arg != "-" else { break }
            let flags = Array(arg.dropFirst())
            index += 1
            var flagIndex = 0
            func takeValue() -> String? {
                if flagIndex + 1 < flags.count {
                    let value = String(flags[(flagIndex + 1)...])
                    flagIndex = flags.count
                    return value
                }
                if index < args.count {
                    let value = args[index]
                    index += 1
                    return value
                }
                return nil
            }
            while flagIndex < flags.count {
                let flag = flags[flagIndex]
                flagIndex += 1
                switch flag {
                case "t": stripDelimiter = true
                case "d":
                    let value = takeValue() ?? ""
                    if value.isEmpty { delimiter = 0 } else {
                        let bytes = rawBytes(of: value)
                        delimiter = bytes.first ?? 0x0A
                    }
                case "n":
                    let value = takeValue() ?? ""
                    guard let number = Int(value) else {
                        reportBuiltinError("mapfile", "\(value): invalid number")
                        return 1
                    }
                    maxCount = number
                case "O":
                    let value = takeValue() ?? ""
                    guard let number = Int(value) else {
                        reportBuiltinError("mapfile", "\(value): invalid number")
                        return 1
                    }
                    origin = number
                case "s":
                    let value = takeValue() ?? ""
                    guard let number = Int(value) else {
                        reportBuiltinError("mapfile", "\(value): invalid number")
                        return 1
                    }
                    skip = number
                case "u":
                    let value = takeValue() ?? ""
                    guard let number = Int32(value) else {
                        reportBuiltinError("mapfile", "\(value): invalid file descriptor specification")
                        return 1
                    }
                    fd = number
                case "C", "c":
                    _ = takeValue()
                default:
                    reportBuiltinError("mapfile", "-\(flag): invalid option")
                    return 2
                }
            }
        }
        let arrayName = index < args.count ? args[index] : "MAPFILE"
        guard BashText.isName(arrayName) else {
            reportBuiltinError("mapfile", "`\(arrayName)': not a valid identifier")
            return 1
        }
        if let variable = rawVariable(arrayName), variable.attributes.contains(.readonly) {
            reportError("\(arrayName): readonly variable")
            return 1
        }
        guard let descriptor = descriptors[fd], !descriptor.isClosed else {
            reportBuiltinError("mapfile", "\(fd): invalid file descriptor: Bad file descriptor")
            return 1
        }
        var bytes: [UInt8] = []
        while true {
            let (chunk, error) = descriptor.readWithError(4096)
            if let error = error {
                reportBuiltinError("mapfile", "read error: \(fd): \(errnoDescription(error))")
                return 1
            }
            if chunk.isEmpty { break }
            bytes.append(contentsOf: chunk)
        }
        var records: [String] = []
        var current: [UInt8] = []
        var linesSeen = 0
        var skipped = 0
        for byte in bytes {
            current.append(byte)
            if byte == delimiter {
                if skipped < skip {
                    skipped += 1
                    current.removeAll()
                    continue
                }
                var content = current
                current.removeAll()
                if stripDelimiter { content.removeLast() }
                records.append(stringFromBytes(content, utf8: state.utf8Locale))
                linesSeen += 1
                if maxCount > 0 && linesSeen >= maxCount { break }
            }
        }
        if !current.isEmpty && (maxCount == 0 || linesSeen < maxCount) {
            if skipped < skip {
                skipped += 1
            } else {
                var content = current
                if stripDelimiter, let last = content.last, last == delimiter { content.removeLast() }
                records.append(stringFromBytes(content, utf8: state.utf8Locale))
            }
        }
        var elements: [Int: String] = [:]
        for (offset, record) in records.enumerated() {
            elements[origin + offset] = record
        }
        var variable = rawVariable(arrayName) ?? BashVariable(value: .indexed([:]))
        variable.value = .indexed(elements)
        writeRawVariable(arrayName, variable)
        return 0
    }

    // MARK: - getopts

    func builtinGetopts(_ arguments: [String]) throws -> Int32 {
        guard arguments.count >= 2 else {
            reportUsage("getopts: usage: getopts optstring name [arg ...]")
            return 2
        }
        let optstring = arguments[0]
        let name = arguments[1]
        guard BashText.isName(name) else {
            reportBuiltinError("getopts", "`\(name)': not a valid identifier")
            return 2
        }
        let explicitArgs: [String]? = arguments.count > 2 ? Array(arguments[2...]) : nil
        let silent = optstring.hasPrefix(":")
        let options = Array(optstring.dropFirst(silent ? 1 : 0))

        var optind = Int(scalarString(rawVariable("OPTIND")) ?? "1") ?? 1
        if optind < 1 { optind = 1 }
        if optind != state.optind {
            state.getoptsOffset = nil
            state.optind = optind
        }
        if state.getoptsArgs != explicitArgs {
            // Explicit argument list changed: start over.
            state.getoptsArgs = explicitArgs
            state.getoptsOffset = nil
        }
        let argv = explicitArgs ?? state.positionals

        func finishWithoutOption() {
            clearOptarg()
            try? assignScalar(name, "?")
        }
        func writeOptind(_ value: Int) {
            optind = value
            state.optind = value
            try? assignScalar("OPTIND", String(value))
        }
        func clearOptarg() {
            removeRawVariable("OPTARG")
        }

        if optind > argv.count || optind < 1 {
            finishWithoutOption()
            return 1
        }
        let currentArg = argv[optind - 1]
        if currentArg == "--" {
            writeOptind(optind + 1)
            finishWithoutOption()
            return 1
        }
        if !currentArg.hasPrefix("-") || currentArg == "-" {
            finishWithoutOption()
            return 1
        }
        var offset = state.getoptsOffset ?? 1
        let chars = Array(currentArg)
        if offset >= chars.count {
            writeOptind(optind + 1)
            state.getoptsOffset = nil
            finishWithoutOption()
            return 1
        }
        let optionChar = chars[offset]
        // Find the option in the optstring.
        var specIndex: Int?
        var scan = 0
        while scan < options.count {
            if options[scan] == ":" { scan += 1; continue }
            if options[scan] == optionChar { specIndex = scan; break }
            scan += 1
        }
        if let found = specIndex {
            let takesArgument = found + 1 < options.count && options[found + 1] == ":"
            if takesArgument {
                let rest = String(chars[(offset + 1)...])
                if !rest.isEmpty {
                    try? assignScalar(name, String(optionChar))
                    try? assignScalar("OPTARG", rest)
                    writeOptind(optind + 1)
                    state.getoptsOffset = nil
                } else if optind < argv.count {
                    try? assignScalar(name, String(optionChar))
                    try? assignScalar("OPTARG", argv[optind])
                    writeOptind(optind + 2)
                    state.getoptsOffset = nil
                } else {
                    // Missing argument.
                    if silent {
                        try? assignScalar(name, ":")
                        try? assignScalar("OPTARG", String(optionChar))
                    } else {
                        try? assignScalar(name, "?")
                        clearOptarg()
                        writeError("\(state.scriptName): option requires an argument -- \(optionChar)\n")
                    }
                    writeOptind(optind + 1)
                    state.getoptsOffset = nil
                }
                return 0
            }
            // No argument.
            clearOptarg()
            try? assignScalar(name, String(optionChar))
            offset += 1
            if offset >= chars.count {
                writeOptind(optind + 1)
                state.getoptsOffset = nil
            } else {
                state.getoptsOffset = offset
                // Keep OPTIND as is.
            }
            return 0
        }
        // Unknown option.
        if silent {
            try? assignScalar(name, "?")
            try? assignScalar("OPTARG", String(optionChar))
        } else {
            try? assignScalar(name, "?")
            clearOptarg()
            writeError("\(state.scriptName): illegal option -- \(optionChar)\n")
        }
        offset += 1
        if offset >= chars.count {
            writeOptind(optind + 1)
            state.getoptsOffset = nil
        } else {
            state.getoptsOffset = offset
        }
        return 0
    }

    // MARK: - history / fc / caller

    func builtinHistory(_ arguments: [String]) -> Int32 {
        var args = arguments
        if args.first == "--" { args.removeFirst() }
        if args.isEmpty {
            for (index, entry) in state.history.enumerated() {
                write(String(format: "%5d  %@\n", index + 1, entry as NSString), to: 1)
            }
            return 0
        }
        let first = args[0]
        switch first {
        case "-c":
            state.history.removeAll()
            return 0
        case "-s":
            let entry = args.dropFirst().joined(separator: " ")
            state.history.append(entry)
            return 0
        case "-d":
            guard args.count >= 2, let offset = Int(args[1]) else { return 1 }
            if offset < 1 || offset > state.history.count {
                reportBuiltinLineError("history", "\(offset): history position out of range")
                return 1
            }
            state.history.remove(at: offset - 1)
            return 0
        case "-w":
            guard args.count >= 2 else { return 1 }
            let content = state.history.map { $0 + "\n" }.joined()
            if !writeFileBytes(args[1], bytes: rawBytes(of: content), append: false) {
                reportBuiltinError("history", "\(args[1]): cannot create: Permission denied")
                return 1
            }
            return 0
        case "-r":
            guard args.count >= 2, let bytes = readFileBytes(args[1]) else { return 1 }
            let text = String(decoding: bytes, as: UTF8.self)
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                state.history.append(String(line))
            }
            return 0
        case "-p":
            for arg in args.dropFirst() {
                write(historyExpand(arg) + "\n", to: 1)
            }
            return 0
        default:
            if let count = Int(first) {
                let start = max(0, state.history.count - abs(count))
                let desc = count < 0
                if desc {
                    for (index, entry) in state.history.enumerated() {
                        write(String(format: "%5d  %@\n", index + 1, entry as NSString), to: 1)
                    }
                } else {
                    for index in start..<state.history.count {
                        write(String(format: "%5d  %@\n", index + 1, state.history[start == index ? index : index] as NSString), to: 1)
                    }
                }
                return 0
            }
            reportBuiltinError("history", "\(first): invalid option")
            return 1
        }
    }

    func historyExpand(_ text: String) -> String {
        var result = text
        if result.contains("!!") {
            let last = state.history.last ?? ""
            result = result.replacingOccurrences(of: "!!", with: last)
        }
        return result
    }

    func builtinFc(_ arguments: [String]) -> Int32 {
        var args = arguments
        var listMode = false
        while let first = args.first, first.hasPrefix("-") {
            if first == "-l" { listMode = true; args.removeFirst() }
            else if first == "-n" { args.removeFirst() }
            else if first == "-r" { args.removeFirst() }
            else { break }
        }
        if listMode {
            var entries = state.history.enumerated().map { (index: $0.offset + 1, text: $0.element) }
            if let first = args.first, let start = Int(first) {
                entries = entries.filter { $0.index >= start }
            }
            for entry in entries {
                write("\(entry.index)\t \(entry.text)\n", to: 1)
            }
            return 0
        }
        return 0
    }

    func builtinCaller(_ arguments: [String]) -> Int32 {
        guard !state.functionStack.isEmpty else { return 1 }
        let file = state.sourceStack.last ?? "environment"
        if let first = arguments.first {
            guard let frame = Int(first) else {
                reportBuiltinError("caller", "\(first): invalid number")
                return 1
            }
            if frame < 0 { return 1 }
            guard frame + 1 < state.functionStack.count else { return 1 }
            let functionName = state.functionStack[frame + 1]
            let line = frame < state.callLines.count ? state.callLines[frame] : state.lineNumber
            write("\(line) \(functionName) \(file)\n", to: 1)
            return 0
        }
        let line = state.callLines.first ?? state.lineNumber
        write("\(line) \(file)\n", to: 1)
        return 0
    }

    // MARK: - compgen

    func builtinCompgen(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var wordlist: String?
        var action: String?
        var glob: String?
        var prefix = ""
        var suffix = ""
        var directActions: [Character] = []
        var prefixFilter: String?
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" {
                index += 1
                if index < args.count { prefixFilter = args[index] }
                break
            }
            if arg.hasPrefix("-") && arg.count > 1 {
                let flags = Array(arg.dropFirst())
                index += 1
                var flagIndex = 0
                while flagIndex < flags.count {
                    let flag = flags[flagIndex]
                    flagIndex += 1
                    func takeValue() -> String? {
                        if flagIndex < flags.count {
                            let value = String(flags[flagIndex...])
                            flagIndex = flags.count
                            return value
                        }
                        if index < args.count {
                            let value = args[index]
                            index += 1
                            return value
                        }
                        return nil
                    }
                    switch flag {
                    case "W": wordlist = takeValue()
                    case "A": action = takeValue()
                    case "G": glob = takeValue()
                    case "P": prefix = takeValue() ?? ""
                    case "S": suffix = takeValue() ?? ""
                    case "X": _ = takeValue()
                    case "o": _ = takeValue()
                    case "b", "c", "d", "f", "v", "a", "k", "e", "j", "s", "u", "g", "r":
                        directActions.append(flag)
                    default:
                        break
                    }
                }
                continue
            }
            if prefixFilter == nil { prefixFilter = arg }
            index += 1
        }
        let filter = prefixFilter ?? ""
        var candidates: [String] = []

        if let wordlist = wordlist {
            let elems = expansionElements(wordlist)
            let field = ExpandedWord(fields: [ExpandedField(elems.map { ExpandedElem(scalar: $0, active: false, split: true) }, protected: false)])
            let split = splitExpandedWord(field)
            for words in split {
                candidates.append(expansionString(words.map { $0.scalar }))
            }
        }
        if let action = action {
            switch action {
            case "builtin":
                candidates.append(contentsOf: builtinNameList.filter { !state.disabledBuiltins.contains($0) })
            case "function":
                candidates.append(contentsOf: state.functions.keys.sorted())
            case "variable", "arrayvar":
                var names = Set(state.variables.keys)
                for scope in state.localScopes {
                    for (name, value) in scope where value != nil { names.insert(name) }
                }
                candidates.append(contentsOf: names.sorted())
            case "alias":
                candidates.append(contentsOf: aliasesText.keys.sorted())
            case "keyword":
                candidates.append(contentsOf: shellKeywords.sorted())
            case "export":
                for (name, variable) in state.variables where variable.attributes.contains(.exported) {
                    candidates.append(name)
                }
                candidates.sort()
            case "setopt":
                candidates.append(contentsOf: setOptionNames)
            case "shopt":
                candidates.append(contentsOf: shoptNames())
            case "file", "directory":
                let entries = filesystem.entries(normalString(state.directory)).sorted()
                for entry in entries {
                    let path = state.directory + "/" + entry
                    if action == "directory" && !filesystem.isDirectory(path) { continue }
                    candidates.append(entry)
                }
            default:
                break
            }
        }
        if !directActions.isEmpty {
            for flag in directActions {
                switch flag {
                case "b": candidates.append(contentsOf: builtinNameList.filter { !state.disabledBuiltins.contains($0) })
                case "a": candidates.append(contentsOf: aliasesText.keys)
                case "v": candidates.append(contentsOf: state.variables.keys)
                case "k": candidates.append(contentsOf: shellKeywords)
                case "e":
                    for (name, variable) in state.variables where variable.attributes.contains(.exported) { candidates.append(name) }
                case "f", "d":
                    let entries = filesystem.entries(normalString(state.directory)).sorted()
                    for entry in entries {
                        if flag == "d" {
                            if filesystem.isDirectory(state.directory + "/" + entry) { candidates.append(entry) }
                        } else {
                            candidates.append(entry)
                        }
                    }
                case "c":
                    let path = currentPATH() ?? ""
                    for dir in path.split(separator: ":") {
                        let directory = dir.isEmpty ? "." : String(dir)
                        for entry in filesystem.entries(normalString(directory)) {
                            let full = directory + "/" + entry
                            if filesystem.isExecutable(full) { candidates.append(entry) }
                        }
                    }
                default: break
                }
            }
        }
        if let glob = glob {
            let elems = expansionElements(glob).map { ExpandedElem(scalar: $0, active: true, split: false) }
            var matches = try expandPathname(elems, original: glob)
            if matches.count == 1, matches[0] == glob,
               glob.unicodeScalars.contains(where: { $0 == "*" || $0 == "?" || $0 == "[" }),
               !filesystem.exists(normalString(resolveShellPath(glob))) {
                matches = []
            }
            candidates.append(contentsOf: matches)
        }
        var seen = Set<String>()
        var results: [String] = []
        for candidate in candidates {
            let text = prefix + candidate + suffix
            if !filter.isEmpty && !text.hasPrefix(filter) { continue }
            if !seen.contains(text) {
                seen.insert(text)
                results.append(text)
            }
        }
        results.sort { rawBytes(of: $0).lexicographicallyPrecedes(rawBytes(of: $1)) }
        if results.isEmpty { return 1 }
        for result in results {
            write(result + "\n", to: 1)
        }
        return 0
    }

    func builtinHelp(_ arguments: [String]) -> Int32 {
        // A compact implementation: -d prints short descriptions, -s usage lines.
        let args = arguments.filter { $0 != "-d" && $0 != "-m" && $0 != "-s" }
        let names = args.isEmpty ? builtinNameList : args
        for name in names {
            guard builtinNames.contains(name) else {
                reportBuiltinError("help", "\(name): no help topic")
                continue
            }
            write("\(name): \(name) [arguments]\n", to: 1)
        }
        return 0
    }
}
