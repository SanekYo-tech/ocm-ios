import Foundation

// The shell's pattern language: `*`, `?`, `[...]` and the extended patterns
// `@(…)`, `?(…)`, `*(…)`, `+(…)`, `!(…)`. One engine serves `case`, `[[ … ]]`,
// parameter prefix/suffix/substitution patterns and pathname expansion.

struct BashPatternChar: Equatable {
    var value: Unicode.Scalar
    var active: Bool
}

struct BashBracket {
    var negated = false
    var singles: [Unicode.Scalar] = []
    var ranges: [(Unicode.Scalar, Unicode.Scalar)] = []
    var classes: [String] = []

    func matches(_ scalar: Unicode.Scalar, nocase: Bool) -> Bool {
        let target = nocase ? BashPattern.fold(scalar) : scalar
        var found = false
        for single in singles {
            let value = nocase ? BashPattern.fold(single) : single
            if value == target { found = true; break }
        }
        if !found {
            for (low, high) in ranges {
                var lo = nocase ? BashPattern.fold(low) : low
                var hi = nocase ? BashPattern.fold(high) : high
                if lo.value > hi.value { swap(&lo, &hi) }
                if target.value >= lo.value && target.value <= hi.value { found = true; break }
            }
        }
        if !found {
            for name in classes where BashPattern.matchesClass(name, target, nocase: nocase) {
                found = true
                break
            }
        }
        return negated ? !found : found
    }
}

enum BashExtKind {
    case at, question, star, plus, not
}

struct BashPattern {
    indirect enum Token {
        case literal(Unicode.Scalar)
        case anyChar
        case star
        case bracket(BashBracket)
        case ext(BashExtKind, [[Token]])
    }

    let tokens: [Token]
    let extglob: Bool
    let nocase: Bool
    let hasMagic: Bool
    /// The complete pattern as characters (for pathname expansion's literal check).
    let count: Int

    static func isPrintableScalar(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        if value < 0x20 || value == 0x7F { return false }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .unassigned, .privateUse, .surrogate:
            return false
        default:
            return true
        }
    }

    static func fold(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        if scalar.value < 128 {
            if scalar.value >= 65 && scalar.value <= 90 { return Unicode.Scalar(scalar.value + 32)! }
            return scalar
        }
        let lowered = String(scalar).lowercased()
        return lowered.unicodeScalars.first ?? scalar
    }

    static func matchesClass(_ name: String, _ scalar: Unicode.Scalar, nocase: Bool) -> Bool {
        let value = scalar.value
        switch name {
        case "alnum": return scalar.properties.isAlphabetic || (value >= 48 && value <= 57)
        case "alpha":
            if scalar.properties.isAlphabetic { return true }
            if nocase { return fold(scalar).properties.isAlphabetic }
            return false
        case "ascii": return value < 128
        case "blank": return scalar == " " || scalar == "\t"
        case "cntrl": return value < 32 || value == 127
        case "digit": return value >= 48 && value <= 57
        case "graph": return isPrintableScalar(scalar) && scalar != " " && !scalar.properties.isWhitespace
        case "lower":
            if scalar.properties.isLowercase { return true }
            return nocase && scalar.properties.isUppercase
        case "print": return isPrintableScalar(scalar)
        case "punct":
            if value < 128 {
                return (value >= 33 && value <= 47) || (value >= 58 && value <= 64)
                    || (value >= 91 && value <= 96) || (value >= 123 && value <= 126)
            }
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil { return false }
            if scalar.properties.isWhitespace { return false }
            return isPrintableScalar(scalar)
        case "space":
            if value == 32 || (value >= 9 && value <= 13) { return true }
            return scalar.properties.isWhitespace
        case "upper":
            if scalar.properties.isUppercase { return true }
            return nocase && scalar.properties.isLowercase
        case "word": return matchesClass("alnum", scalar, nocase: nocase) || scalar == "_"
        case "xdigit":
            return (value >= 48 && value <= 57) || (value >= 65 && value <= 70) || (value >= 97 && value <= 102)
        default: return false
        }
    }

    init(chars: [BashPatternChar], extglob: Bool, nocase: Bool) {
        self.extglob = extglob
        self.nocase = nocase
        self.count = chars.count
        var index = 0
        let parsed = BashPattern.parseSequence(chars, &index, stopAt: nil, extglob: extglob)
        self.tokens = parsed.tokens
        self.hasMagic = parsed.magic
    }

    /// Compile directly from a single-quoted/literal string with all characters active.
    init(literalActive text: String, extglob: Bool, nocase: Bool, utf8: Bool) {
        let chars = BashPattern.characters(of: text, active: true, utf8: utf8)
        self.init(chars: chars, extglob: extglob, nocase: nocase)
    }

    /// Convert a string into pattern characters. In UTF-8 mode characters are
    /// scalars; in C mode each byte is one element (the byte value as a scalar).
    static func characters(of text: String, active: Bool, utf8: Bool) -> [BashPatternChar] {
        if utf8 {
            return text.unicodeScalars.map { BashPatternChar(value: $0, active: active) }
        }
        return rawBytes(of: text).map { BashPatternChar(value: Unicode.Scalar($0), active: active) }
    }

    static func characters(of pieces: [(text: String, active: Bool)], utf8: Bool) -> [BashPatternChar] {
        var result: [BashPatternChar] = []
        for piece in pieces {
            if utf8 {
                for scalar in piece.text.unicodeScalars {
                    let isWild = piece.active && (scalar == "*" || scalar == "?" || scalar == "[" || scalar == ")" || scalar == "(" || scalar == "|" || scalar == "@" || scalar == "+" || scalar == "!")
                    result.append(BashPatternChar(value: scalar, active: isWild))
                }
            } else {
                for byte in rawBytes(of: piece.text) {
                    let wild: Bool
                    if piece.active && byte < 128 {
                        let scalar = Unicode.Scalar(byte)
                        wild = scalar == "*" || scalar == "?" || scalar == "[" || scalar == ")" || scalar == "(" || scalar == "|" || scalar == "@" || scalar == "+" || scalar == "!"
                    } else {
                        wild = false
                    }
                    result.append(BashPatternChar(value: Unicode.Scalar(byte), active: wild))
                }
            }
        }
        return result
    }

    private static func parseSequence(_ chars: [BashPatternChar], _ index: inout Int, stopAt: Unicode.Scalar?,
                                      extglob: Bool) -> (tokens: [Token], magic: Bool) {
        var tokens: [Token] = []
        var magic = false
        let count = chars.count
        func isActive(_ position: Int, _ scalar: Unicode.Scalar) -> Bool {
            position < count && chars[position].active && chars[position].value == scalar
        }
        while index < count {
            let current = chars[index]
            if let stop = stopAt, current.active, current.value == stop { break }
            if stopAt == "|", current.active, current.value == ")" { break }
            let scalar = current.value
            if current.active {
                if extglob, "@?*+!".unicodeScalars.contains(scalar), index + 1 < count,
                   chars[index + 1].active, chars[index + 1].value == "(" {
                    let kind: BashExtKind
                    switch scalar {
                    case "@": kind = .at
                    case "?": kind = .question
                    case "*": kind = .star
                    case "+": kind = .plus
                    default: kind = .not
                    }
                    index += 2
                    var alternatives: [[Token]] = []
                    while true {
                        let inner = parseSequence(chars, &index, stopAt: "|", extglob: extglob)
                        alternatives.append(inner.tokens)
                        if index < count, chars[index].active, chars[index].value == "|" {
                            index += 1
                            continue
                        }
                        break
                    }
                    if index < count, chars[index].value == ")" { index += 1 }
                    magic = true
                    tokens.append(.ext(kind, alternatives))
                    continue
                }
                switch scalar {
                case "*":
                    magic = true
                    index += 1
                    // Collapse consecutive stars.
                    if index < count && chars[index].active && chars[index].value == "*" {
                        while index < count && chars[index].active && chars[index].value == "*" { index += 1 }
                    }
                    tokens.append(.star)
                    continue
                case "?":
                    magic = true
                    index += 1
                    tokens.append(.anyChar)
                    continue
                case "[":
                    if let (bracket, next) = parseBracket(chars, index, extglob: extglob) {
                        magic = true
                        tokens.append(.bracket(bracket))
                        index = next
                        continue
                    }
                    index += 1
                    tokens.append(.literal(scalar))
                    continue
                case "@", "?", "*", "+", "!":
                    if extglob && index + 1 < count && chars[index + 1].active && chars[index + 1].value == "(" {
                        let kind: BashExtKind
                        switch scalar {
                        case "@": kind = .at
                        case "?": kind = .question
                        case "*": kind = .star
                        case "+": kind = .plus
                        default: kind = .not
                        }
                        index += 2
                        var alternatives: [[Token]] = []
                        var anyMagic = false
                        while true {
                            let inner = parseSequence(chars, &index, stopAt: "|", extglob: extglob)
                            if inner.magic { anyMagic = true }
                            alternatives.append(inner.tokens)
                            if index < count, chars[index].active, chars[index].value == "|" {
                                index += 1
                                continue
                            }
                            break
                        }
                        if index < count, chars[index].value == ")" {
                            index += 1
                        }
                        magic = true
                        if anyMagic { /* magic already true */ }
                        tokens.append(.ext(kind, alternatives))
                        continue
                    }
                    if scalar == "!" && extglob {
                        // A lone `!` in a pattern is literal.
                    }
                    index += 1
                    tokens.append(.literal(scalar))
                    continue
                default:
                    break
                }
            }
            index += 1
            tokens.append(.literal(scalar))
        }
        return (tokens, magic)
    }

    private static func parseBracket(_ chars: [BashPatternChar], _ start: Int,
                                     extglob: Bool) -> (BashBracket, Int)? {
        var index = start + 1
        let count = chars.count
        guard index < count else { return nil }
        var bracket = BashBracket()
        if index < count, chars[index].active, chars[index].value == "!" || chars[index].value == "^" {
            bracket.negated = true
            index += 1
        }
        var first = true
        var previous: Unicode.Scalar?
        while index < count {
            let current = chars[index]
            if current.value == "]" && !first {
                return (bracket, index + 1)
            }
            first = false
            // POSIX class [:name:]
            if current.active, current.value == "[" , index + 1 < count, chars[index + 1].value == ":" {
                var j = index + 2
                var name = String.UnicodeScalarView()
                while j + 1 < count && !(chars[j].value == ":" && chars[j + 1].value == "]") {
                    name.append(chars[j].value)
                    j += 1
                }
                if j + 1 < count {
                    bracket.classes.append(String(name))
                    index = j + 2
                    previous = nil
                    continue
                }
            }
            if current.active, current.value == "[", index + 1 < count,
               chars[index + 1].value == "." || chars[index + 1].value == "=" {
                let marker = chars[index + 1].value
                var j = index + 2
                var collected = String.UnicodeScalarView()
                while j + 1 < count && !(chars[j].value == marker && chars[j + 1].value == "]") {
                    collected.append(chars[j].value)
                    j += 1
                }
                if j + 1 < count {
                    if let scalar = collected.first, marker == "." {
                        bracket.singles.append(scalar)
                        previous = scalar
                    } else if marker == "=", let scalar = collected.first {
                        bracket.singles.append(scalar)
                        previous = scalar
                    }
                    index = j + 2
                    continue
                }
            }
            if current.active, current.value == "-", let low = previous, index + 1 < count,
               !(chars[index + 1].value == "]" && chars[index + 1].active) {
                // A range low-high.
                let highChar = chars[index + 1]
                // Remove the low single we added as a plain character.
                if let last = bracket.singles.last, last == low {
                    bracket.singles.removeLast()
                }
                bracket.ranges.append((low, highChar.value))
                previous = nil
                index += 2
                continue
            }
            bracket.singles.append(current.value)
            previous = current.value
            index += 1
        }
        return nil
    }

    // MARK: Matching

    func matches(_ input: [Unicode.Scalar]) -> Bool {
        return matchSequence(tokens, 0, input, 0)
    }

    private func scalarEqual(_ a: Unicode.Scalar, _ b: Unicode.Scalar) -> Bool {
        if a == b { return true }
        if nocase { return BashPattern.fold(a) == BashPattern.fold(b) }
        return false
    }

    private func matchSequence(_ sequence: [Token], _ tokenIndex: Int, _ input: [Unicode.Scalar], _ inputIndex: Int) -> Bool {
        var index = tokenIndex
        var position = inputIndex
        while index < sequence.count {
            let token = sequence[index]
            switch token {
            case .literal(let scalar):
                guard position < input.count, scalarEqual(scalar, input[position]) else { return false }
                position += 1
                index += 1
            case .anyChar:
                guard position < input.count else { return false }
                position += 1
                index += 1
            case .bracket(let bracket):
                guard position < input.count, bracket.matches(input[position], nocase: nocase) else { return false }
                position += 1
                index += 1
            case .star:
                if index + 1 == sequence.count { return true }
                var end = input.count
                while end >= position {
                    if matchSequence(sequence, index + 1, input, end) { return true }
                    end -= 1
                }
                return false
            case .ext(let kind, let alternatives):
                let rest = Array(sequence[(index + 1)...])
                return matchExt(kind, alternatives, rest: rest, input: input, position: position)
            }
        }
        return position == input.count
    }

    private func matchTokensAnchored(_ tokens: [Token], _ input: [Unicode.Scalar]) -> Bool {
        return matchSequence(tokens, 0, input, 0)
    }

    private func matchExt(_ kind: BashExtKind, _ alternatives: [[Token]], rest: [Token],
                          input: [Unicode.Scalar], position: Int) -> Bool {
        switch kind {
        case .at:
            for alternative in alternatives {
                if matchSequence(alternative + rest, 0, input, position) { return true }
            }
            return false
        case .question:
            if matchSequence(rest, 0, input, position) { return true }
            for alternative in alternatives {
                if matchSequence(alternative + rest, 0, input, position) { return true }
            }
            return false
        case .star, .plus:
            // Match zero (star) or one (plus) repetitions, then more.
            func repeatMatch(_ start: Int) -> Bool {
                if matchSequence(rest, 0, input, start) { return true }
                for alternative in alternatives {
                    // Find all ends the alternative can reach from start, then recurse.
                    let ends = alternativeEnds(alternative, input: input, start: start)
                    for end in ends where end > start {
                        if repeatMatch(end) { return true }
                    }
                }
                return false
            }
            if kind == .star { return repeatMatch(position) }
            for alternative in alternatives {
                let ends = alternativeEnds(alternative, input: input, start: position)
                for end in ends where end > position || !rest.isEmpty {
                    if matchSequence(altPlusRest(alternative, rest), 0, input, position) { return true }
                    _ = end
                }
            }
            // General repetition with at least one match.
            for alternative in alternatives {
                let ends = alternativeEnds(alternative, input: input, start: position)
                for end in ends {
                    if end == position { continue }
                    if repeatFrom(end, alternatives: alternatives, rest: rest, input: input) { return true }
                }
            }
            return false
        case .not:
            for end in stride(from: input.count, through: position, by: -1) {
                let piece = Array(input[position..<end])
                let excluded = alternatives.contains { matchTokensAnchored($0, piece) }
                if !excluded && matchSequence(rest, 0, input, end) { return true }
            }
            return false
        }
    }

    private func altPlusRest(_ alternative: [Token], _ rest: [Token]) -> [Token] {
        return alternative + rest
    }

    private func repeatFrom(_ start: Int, alternatives: [[Token]], rest: [Token], input: [Unicode.Scalar]) -> Bool {
        if matchSequence(rest, 0, input, start) { return true }
        for alternative in alternatives {
            let ends = alternativeEnds(alternative, input: input, start: start)
            for end in ends where end > start {
                if repeatFrom(end, alternatives: alternatives, rest: rest, input: input) { return true }
            }
        }
        return false
    }

    /// All end positions reachable by matching a token sequence against a prefix of
    /// input starting at `start` (the sequence need not consume the whole input).
    private func alternativeEnds(_ tokens: [Token], input: [Unicode.Scalar], start: Int) -> [Int] {
        var positions: [Int] = [start]
        for token in tokens {
            var next: [Int] = []
            var seen = Set<Int>()
            for position in positions {
                for end in tokenEnds(token, input, position) where !seen.contains(end) {
                    seen.insert(end)
                    next.append(end)
                }
            }
            positions = next
            if positions.isEmpty { break }
        }
        return positions
    }

    private func tokenEnds(_ token: Token, _ input: [Unicode.Scalar], _ position: Int) -> [Int] {
        switch token {
        case .literal(let scalar):
            guard position < input.count, scalarEqual(scalar, input[position]) else { return [] }
            return [position + 1]
        case .anyChar:
            guard position < input.count else { return [] }
            return [position + 1]
        case .bracket(let bracket):
            guard position < input.count, bracket.matches(input[position], nocase: nocase) else { return [] }
            return [position + 1]
        case .star:
            return Array(position...input.count)
        case .ext(let kind, let alternatives):
            return matchExtEnds(kind, alternatives, input: input, position: position)
        }
    }

    private func matchExtEnds(_ kind: BashExtKind, _ alternatives: [[Token]], input: [Unicode.Scalar],
                              position: Int) -> [Int] {
        func altEnds() -> Set<Int> {
            var result = Set<Int>()
            for alternative in alternatives {
                for end in alternativeEnds(alternative, input: input, start: position) {
                    result.insert(end)
                }
            }
            return result
        }
        switch kind {
        case .at:
            return Array(altEnds())
        case .question:
            var result = altEnds()
            result.insert(position)
            return Array(result)
        case .star, .plus:
            var reached = Set<Int>()
            var queue: [Int] = []
            if kind == .star {
                reached.insert(position)
                queue.append(position)
            } else {
                for end in altEnds() where !reached.contains(end) {
                    reached.insert(end)
                    queue.append(end)
                }
            }
            var head = 0
            while head < queue.count {
                let current = queue[head]
                head += 1
                for alternative in alternatives {
                    for end in alternativeEnds(alternative, input: input, start: current) where !reached.contains(end) {
                        reached.insert(end)
                        queue.append(end)
                    }
                }
            }
            return Array(reached)
        case .not:
            var result: [Int] = []
            for end in position...input.count {
                let piece = Array(input[position..<end])
                if !alternatives.contains(where: { matchTokensAnchored($0, piece) }) {
                    result.append(end)
                }
            }
            return result
        }
    }
}

extension BashPattern {
    /// Compile a pattern from expanded pieces (text + whether it is unquoted/active).
    static func compile(pieces: [(text: String, active: Bool)], extglob: Bool, nocase: Bool, utf8: Bool) -> BashPattern {
        let chars = characters(of: pieces, utf8: utf8)
        return BashPattern(chars: chars, extglob: extglob, nocase: nocase)
    }

    static func compileWord(_ word: String, extglob: Bool, nocase: Bool, utf8: Bool) -> BashPattern {
        let chars = characters(of: word, active: true, utf8: utf8)
        return BashPattern(chars: chars, extglob: extglob, nocase: nocase)
    }

    func matchString(_ text: String, utf8: Bool) -> Bool {
        let scalars: [Unicode.Scalar]
        if utf8 {
            scalars = Array(text.unicodeScalars)
        } else {
            scalars = rawBytes(of: text).map { Unicode.Scalar($0) }
        }
        return matches(scalars)
    }

    /// All lengths (in input elements) of prefixes of `text` that the pattern matches,
    /// shortest first. Used for `${x#pat}` and `${x%pat}`.
    func matchingPrefixLengths(_ scalars: [Unicode.Scalar]) -> [Int] {
        var result: [Int] = []
        for length in 0...scalars.count {
            if matches(Array(scalars[0..<length])) { result.append(length) }
        }
        return result
    }

    /// All start offsets at which the pattern matches some substring of `scalars`;
    /// returns (start, length) pairs, preferring the longest match at the earliest start.
    func firstMatch(in scalars: [Unicode.Scalar]) -> (start: Int, length: Int)? {
        for start in 0...scalars.count {
            var best: Int?
            for length in stride(from: scalars.count - start, through: 0, by: -1) {
                if matches(Array(scalars[start..<(start + length)])) {
                    best = length
                    break
                }
            }
            if let best = best { return (start, best) }
        }
        return nil
    }
}

// MARK: - Byte-preserving string helpers

/// Marker scalars (plane 15 private use) that carry raw bytes >= 0x80 in C-locale
/// strings: a byte b maps to U+F0000 + (b - 0x80).
func isByteMarker(_ scalar: Unicode.Scalar) -> Bool {
    return scalar.value >= 0xF0000 && scalar.value <= 0xF007F
}

/// The raw bytes a string stands for. Normal Unicode strings become UTF-8; byte
/// markers from C-locale truncation become their single original byte.
func rawBytes(of text: String) -> [UInt8] {
    var result: [UInt8] = []
    result.reserveCapacity(text.utf8.count)
    for scalar in text.unicodeScalars {
        if isByteMarker(scalar) {
            result.append(UInt8(scalar.value - 0xF0000 + 0x80))
        } else {
            result.append(contentsOf: String(scalar).utf8)
        }
    }
    return result
}

/// Build a string from raw bytes. In UTF-8 locales the bytes are decoded as UTF-8;
/// in C locales bytes >= 0x80 are kept losslessly as byte markers.
func stringFromBytes(_ bytes: [UInt8], utf8: Bool) -> String {
    if utf8 {
        return String(decoding: bytes, as: UTF8.self)
    }
    var view = String.UnicodeScalarView()
    for byte in bytes {
        if byte < 0x80 {
            view.append(Unicode.Scalar(byte))
        } else {
            view.append(Unicode.Scalar(0xF0000 + Int(byte - 0x80))!)
        }
    }
    return String(view)
}

func stringFromScalars(_ scalars: [Unicode.Scalar]) -> String {
    var view = String.UnicodeScalarView()
    view.append(contentsOf: scalars)
    return String(view)
}
