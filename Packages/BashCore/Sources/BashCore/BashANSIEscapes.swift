import Foundation

// The escape sequences of `$'…'` quoting, decoded by the parser. The manual (ANSI-C
// Quoting) lists them: `\a \b \e \E \f \n \r \t \v \\ \' \" \?`, `\nnn` (one to three
// octal digits), `\xHH` (one or two), `\uHHHH` (one to four), `\UHHHHHHHH` (one to
// eight) and `\cX`. Anything else keeps its backslash, as in bash.
enum BashANSIEscapes {
    static func decode(_ source: String) -> String {
        let scalars = Array(source.unicodeScalars)
        var output = String.UnicodeScalarView()
        var position = 0
        while position < scalars.count {
            let scalar = scalars[position]
            position += 1
            guard scalar == "\\", position < scalars.count else {
                output.append(scalar)
                continue
            }
            let escape = scalars[position]
            position += 1
            switch escape {
            case "a": output.append("\u{07}")
            case "b": output.append("\u{08}")
            case "e", "E": output.append("\u{1B}")
            case "f": output.append("\u{0C}")
            case "n": output.append("\n")
            case "r": output.append("\r")
            case "t": output.append("\t")
            case "v": output.append("\u{0B}")
            case "\\": output.append("\\")
            case "'": output.append("'")
            case "\"": output.append("\"")
            case "?": output.append("?")
            case "0", "1", "2", "3", "4", "5", "6", "7":
                if let value = readNumber(scalars, &position, totalDigits: 3, isDigit: { $0.isASCIIOctalDigit }, radix: 8,
                                          first: digitValue(escape)) {
                    output.append(Unicode.Scalar(UInt8(truncatingIfNeeded: value)))
                }
            case "x":
                if let value = readNumber(scalars, &position, totalDigits: 2, isDigit: { $0.isASCIIHexDigit }, radix: 16) {
                    output.append(Unicode.Scalar(UInt8(truncatingIfNeeded: value)))
                } else {
                    output.append("\\")
                    output.append("x")
                }
            case "u", "U":
                let digits = escape == "u" ? 4 : 8
                let digitsStart = position
                if let value = readNumber(scalars, &position, totalDigits: digits, isDigit: { $0.isASCIIHexDigit }, radix: 16),
                   let character = Unicode.Scalar(value) {
                    output.append(character)
                } else {
                    // Not a code point (a surrogate, out of range, or no digit at all):
                    // bash leaves the escape as written, digits included.
                    output.append("\\")
                    output.append(escape)
                    for scalar in scalars[digitsStart..<position] { output.append(scalar) }
                }
            case "c":
                if position < scalars.count {
                    let controlled = scalars[position]
                    position += 1
                    output.append(Unicode.Scalar(controlCharacter(controlled)))
                } else {
                    output.append("\\")
                    output.append("c")
                }
            default:
                output.append("\\")
                output.append(escape)
            }
        }
        return String(output)
    }

    /// The number that follows a backslash and its letter, up to `totalDigits` digits in
    /// all (`first` being one already read); nil when there is no digit at all.
    private static func readNumber(_ scalars: [Unicode.Scalar], _ position: inout Int, totalDigits: Int,
                                   isDigit: (Unicode.Scalar) -> Bool, radix: UInt32, first: UInt32? = nil) -> UInt32? {
        var value: UInt32 = 0
        var count = 0
        if let first = first {
            value = first
            count = 1
        }
        while count < totalDigits, position < scalars.count {
            let scalar = scalars[position]
            guard isDigit(scalar) else { break }
            value = value * radix + digitValue(scalar)
            count += 1
            position += 1
        }
        return count == 0 ? nil : value
    }

    private static func digitValue(_ scalar: Unicode.Scalar) -> UInt32 {
        if scalar.isASCIIDigit { return scalar.value - 48 }
        if ("a"..."f").contains(scalar) { return scalar.value - 87 }
        return scalar.value - 55
    }

    /// `\cX`: control-X. Letters are upper-cased first; `?` is DEL.
    private static func controlCharacter(_ scalar: Unicode.Scalar) -> UInt8 {
        if scalar == "?" { return 0x7F }
        let upper = ("a"..."z").contains(scalar) ? scalar.value - 32 : scalar.value
        return UInt8(truncatingIfNeeded: upper & 0x1F)
    }
}
