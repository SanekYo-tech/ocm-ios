import Foundation

// Character classes and small text helpers shared by the lexer and the parser.

extension Unicode.Scalar {
    /// A blank: a space or a tab. Only these two separate words.
    var isShellBlank: Bool { self == " " || self == "\t" }

    /// A metacharacter: `| & ; ( ) < >`, blank or newline. Unquoted, it separates words.
    var isShellMetacharacter: Bool {
        switch self {
        case "|", "&", ";", "(", ")", "<", ">", " ", "\t", "\n": return true
        default: return false
        }
    }

    /// A control operator: `| & ; ( )` or a newline.
    var isShellControlCharacter: Bool {
        switch self {
        case "|", "&", ";", "(", ")", "\n": return true
        default: return false
        }
    }

    var isASCIILetter: Bool { ("a"..."z").contains(self) || ("A"..."Z").contains(self) }
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
    var isASCIIHexDigit: Bool { isASCIIDigit || ("a"..."f").contains(self) || ("A"..."F").contains(self) }
    var isASCIIOctalDigit: Bool { ("0"..."7").contains(self) }

    /// The first character of a name: a letter or an underscore.
    var isNameStarter: Bool { isASCIILetter || self == "_" }

    /// A character of a name: a letter, a digit or an underscore.
    var isNameCharacter: Bool { isASCIILetter || isASCIIDigit || self == "_" }

    /// The character before the parenthesis of an extended pattern: `*(…)`, `?(…)`,
    /// `+(…)`, `@(…)`, `!(…)`, when the `extglob` option is on.
    var isExtendedPatternOperator: Bool {
        switch self {
        case "*", "?", "+", "@", "!": return true
        default: return false
        }
    }

    /// The character after `$` that makes a special parameter: `* @ # ? - $ !`.
    var isSpecialParameterCharacter: Bool {
        switch self {
        case "*", "@", "#", "?", "-", "$", "!": return true
        default: return false
        }
    }
}

enum BashText {
    static func scalars(of text: String) -> [Unicode.Scalar] {
        Array(text.unicodeScalars)
    }

    static func string(from scalars: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// The text with blanks and newlines removed at both ends. The source text of an
    /// arithmetic expression is kept this way.
    static func trimmed(_ text: String) -> String {
        var scalars = Array(text.unicodeScalars)
        while let last = scalars.last, last == " " || last == "\t" || last == "\n" { scalars.removeLast() }
        var start = 0
        while start < scalars.count, scalars[start] == " " || scalars[start] == "\t" || scalars[start] == "\n" { start += 1 }
        return string(from: scalars[start...])
    }

    /// A name: letters, digits and underscores, beginning with a letter or an underscore.
    static func isName(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.first, first.isNameStarter else { return false }
        return scalars.dropFirst().allSatisfy { $0.isNameCharacter }
    }

    /// The text before `=` in an assignment: a name, or a name with an array subscript
    /// (`a[1]`), or either followed by `+` for `+=`. The subscript may nest brackets but
    /// may not contain blanks.
    static func isAssignmentName(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        var end = scalars.count
        if end > 0, scalars[end - 1] == "+" { end -= 1 }
        if isName(string(from: scalars[0..<end])) { return true }
        guard end >= 3, scalars[end - 1] == "]" else { return false }
        var open = -1
        var depth = 0
        for position in stride(from: end - 2, through: 0, by: -1) {
            let scalar = scalars[position]
            if scalar == "]" { depth += 1 }
            if scalar == "[" {
                if depth == 0 { open = position; break }
                depth -= 1
            }
            if scalar.isShellBlank || scalar == "\n" { return false }
        }
        guard open > 0, isName(string(from: scalars[0..<open])) else { return false }
        return open + 1 < end - 1
    }
}

extension BashWordPart {
    /// The text of the part after quote removal, as well as it can be reconstructed.
    /// Here-document delimiters and function names are used before any expansion, so
    /// this is what the shell compares them with.
    var plainText: String {
        switch self {
        case .literal(let text):
            // The parser keeps a backslash only where it quotes the next character.
            var scalars = Array(text.unicodeScalars)
            var index = 0
            while index < scalars.count {
                if scalars[index] == "\\", index + 1 < scalars.count { scalars.remove(at: index) }
                index += 1
            }
            return BashText.string(from: ArraySlice(scalars))
        case .singleQuoted(let text), .ansiCQuoted(let text):
            return text
        case .doubleQuoted(let inner):
            return inner.map { $0.plainText }.joined()
        case .tilde(let user):
            return "~" + user
        case .parameter(let parameter):
            return parameter.sourceText
        case .commandSubstitution:
            return "$(...)"
        case .backtickSubstitution(let raw):
            return "`" + raw + "`"
        case .arithmetic(let source):
            return "$((" + source + "))"
        case .processSubstitution(_, let output):
            return output ? ">(...)" : "<(...)"
        }
    }
}

extension BashWord {
    /// The text after quote removal, as well as it can be reconstructed.
    var plainText: String {
        parts.map { $0.plainText }.joined()
    }
}

extension BashParameter {
    /// The expansion as written, as well as it can be reconstructed.
    var sourceText: String {
        guard let index = index else { return "$" + name }
        return "${" + name + "[" + index + "]}"
    }

    /// Whether `@` or `*` is the subscript, after quote removal.
    var hasWholeArraySubscript: Bool {
        guard let index = index else { return false }
        let plain = index.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\\", with: "")
        return plain == "@" || plain == "*"
    }
}
