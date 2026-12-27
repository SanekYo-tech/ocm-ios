import Foundation

// `$(( … ))`, `(( … ))`, `let`, array subscripts and integer attributes: the C-like
// arithmetic language of bash, evaluated over 64-bit wrapping integers.

/// The parser trims the source text of arithmetic expressions, but bash's error
/// messages quote it as written (including a trailing space before the closing
/// parenthesis). The parser records the untrimmed text here for the runtime.
enum BashArithmeticSourceStore {
    private static let lock = NSLock()
    private static var rawByTrimmed: [String: String] = [:]

    static func record(_ raw: String) {
        let trimmed = BashText.trimmed(raw)
        lock.lock()
        rawByTrimmed[trimmed] = raw
        lock.unlock()
    }

    static func raw(for trimmed: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        return rawByTrimmed[trimmed] ?? trimmed
    }
}

struct BashArithmeticFailure: Error {
    var message: String
    var token: String

    func formatted(expression: String) -> String {
        let raw = BashArithmeticSourceStore.raw(for: expression)
        var display = raw
        while let first = display.unicodeScalars.first, first == " " || first == "\t" || first == "\n" {
            display.removeFirst()
        }
        var actualToken = token
        if let range = raw.range(of: expression, options: .backwards) {
            let suffix = String(raw[range.upperBound...])
            if !suffix.isEmpty {
                actualToken += suffix
            }
        }
        return "\(display): \(message) (error token is \"\(actualToken)\")"
    }
}

private enum ArithTokenKind: Equatable {
    case number(Int64)
    case identifier(String)
    case op(String)
    case unknown(Character)
    case end
}

private struct ArithToken {
    var kind: ArithTokenKind
    var start: Int
}

private struct ArithValue {
    var value: Int64
    var lvalue: ArithLValue?
}

private enum ArithLValue {
    case variable(String)
    case element(String, Int)
}

private final class ArithmeticEvaluator {
    let interpreter: BashInterpreter
    let source: String
    let scalars: [Unicode.Scalar]
    var tokens: [ArithToken] = []
    var index: Int = 0
    var recursionDepth: Int
    var lastStart: Int = 0

    init(interpreter: BashInterpreter, source: String, depth: Int) {
        self.interpreter = interpreter
        self.source = source
        self.scalars = Array(source.unicodeScalars)
        self.recursionDepth = depth
    }

    func fail(_ message: String, at position: Int) throws -> Never {
        let start = min(max(position, 0), scalars.count)
        let rest = String(String.UnicodeScalarView(scalars[start...]))
        throw BashArithmeticFailure(message: message, token: rest)
    }

    func fail(token message: String, at position: Int) throws -> Never {
        let start = min(max(position, 0), scalars.count)
        let rest = String(String.UnicodeScalarView(scalars[start...]))
        throw BashArithmeticFailure(message: message, token: rest)
    }

    // MARK: Tokenizer

    func tokenize() throws {
        var position = 0
        let count = scalars.count
        func isSpace(_ scalar: Unicode.Scalar) -> Bool {
            return scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
        }
        func digitValue(_ scalar: Unicode.Scalar, base: Int) -> Int? {
            let v = scalar.value
            if v >= 48 && v <= 57 { return Int(v - 48) }
            if v >= 97 && v <= 122 { return Int(v - 97) + 10 }
            if v >= 65 && v <= 90 {
                if base <= 36 { return Int(v - 65) + 10 }
                return Int(v - 65) + 36
            }
            if scalar == "@" { return 62 }
            if scalar == "_" { return 63 }
            return nil
        }
        while position < count {
            let scalar = scalars[position]
            if isSpace(scalar) { position += 1; continue }
            let start = position
            if scalar.isASCIIDigit {
                // A number: possibly base#digits, 0x hex, or octal/leading-zero decimal.
                var end = position
                while end < count, scalars[end].isASCIIDigit { end += 1 }
                if end < count, scalars[end] == "#" {
                    let baseText = String(String.UnicodeScalarView(scalars[position..<end]))
                    let base = Int(baseText) ?? 0
                    if base < 2 || base > 64 {
                        try fail("invalid arithmetic base", at: start)
                    }
                    var cursor = end + 1
                    var value: UInt64 = 0
                    var any = false
                    while cursor < count, let digit = digitValue(scalars[cursor], base: base) {
                        if digit >= base {
                            try fail("value too great for base", at: start)
                        }
                        any = true
                        value = value &* UInt64(base) &+ UInt64(digit)
                        cursor += 1
                    }
                    if !any {
                        try fail("value too great for base", at: start)
                    }
                    tokens.append(ArithToken(kind: .number(Int64(bitPattern: value)), start: start))
                    position = cursor
                    continue
                }
                var value: UInt64 = 0
                if scalars[position] == "0", position + 1 < count, scalars[position + 1] == "x" || scalars[position + 1] == "X" {
                    var cursor = position + 2
                    var any = false
                    while cursor < count {
                        let c = scalars[cursor]
                        let v = c.value
                        guard (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102) else { break }
                        let digit: UInt64 = v <= 57 ? UInt64(v - 48) : (v <= 70 ? UInt64(v - 55) : UInt64(v - 87))
                        any = true
                        value = value &* 16 &+ digit
                        cursor += 1
                    }
                    if any {
                        tokens.append(ArithToken(kind: .number(Int64(bitPattern: value)), start: start))
                        position = cursor
                        continue
                    }
                }
                if scalars[position] == "0", end - position > 1 {
                    for cursor in position..<end {
                        let v = scalars[cursor].value
                        if v == 56 || v == 57 {
                            try fail("value too great for base", at: start)
                        }
                        value = value &* 8 &+ UInt64(v - 48)
                    }
                } else {
                    for cursor in position..<end {
                        value = value &* 10 &+ UInt64(scalars[cursor].value - 48)
                    }
                }
                tokens.append(ArithToken(kind: .number(Int64(bitPattern: value)), start: start))
                position = end
                continue
            }
            if scalar.isNameStarter {
                var end = position + 1
                while end < count, scalars[end].isNameCharacter { end += 1 }
                let name = String(String.UnicodeScalarView(scalars[position..<end]))
                tokens.append(ArithToken(kind: .identifier(name), start: start))
                position = end
                continue
            }
            if scalar == "$" {
                // `$name` is allowed in arithmetic; `$` alone is not an operator.
                if position + 1 < count, scalars[position + 1].isNameStarter {
                    var end = position + 2
                    while end < count, scalars[end].isNameCharacter { end += 1 }
                    let name = String(String.UnicodeScalarView(scalars[(position + 1)..<end]))
                    tokens.append(ArithToken(kind: .identifier(name), start: start))
                    position = end
                    continue
                }
                tokens.append(ArithToken(kind: .unknown("$"), start: start))
                position += 1
                continue
            }
            // Operators, longest first.
            let operators = ["<<=", ">>=", "**", "++", "--", "<<", ">>", "<=", ">=", "==", "!=", "&&", "||",
                             "+=", "-=", "*=", "/=", "%=", "&=", "^=", "|=",
                             "+", "-", "*", "/", "%", "<", ">", "=", "!", "~", "&", "|", "^", "?", ":", ",", "(", ")", "[", "]"]
            var matched = false
            for candidate in operators {
                let candidateScalars = Array(candidate.unicodeScalars)
                if position + candidateScalars.count <= count,
                   Array(scalars[position..<(position + candidateScalars.count)]) == candidateScalars {
                    tokens.append(ArithToken(kind: .op(candidate), start: start))
                    position += candidateScalars.count
                    matched = true
                    break
                }
            }
            if !matched {
                tokens.append(ArithToken(kind: .unknown(Character(String(scalar))), start: start))
                position += 1
            }
        }
        tokens.append(ArithToken(kind: .end, start: count))
    }

    var current: ArithToken { tokens[index] }

    func peek(_ offset: Int = 1) -> ArithToken {
        let target = index + offset
        return target < tokens.count ? tokens[target] : tokens[tokens.count - 1]
    }

    @discardableResult
    func advance() -> ArithToken {
        let token = tokens[index]
        if index < tokens.count - 1 { index += 1 }
        return token
    }

    func isOp(_ text: String) -> Bool {
        if case .op(let op) = current.kind, op == text { return true }
        return false
    }

    func consumeOp(_ text: String) -> Bool {
        if isOp(text) { advance(); return true }
        return false
    }

    // MARK: Parsing and evaluation

    func run() throws -> Int64 {
        try tokenize()
        if current.kind == .end { return 0 }
        let result = try parseComma(evaluate: true)
        if current.kind != .end {
            switch current.kind {
            case .op(let op):
                if op == ":" {
                    try fail("syntax error in expression", at: current.start)
                }
                try fail("syntax error: invalid arithmetic operator", at: current.start)
            case .identifier, .number:
                try fail("syntax error in expression", at: current.start)
            default:
                try fail("syntax error: invalid arithmetic operator", at: current.start)
            }
        }
        return result.value
    }

    func parseComma(evaluate: Bool) throws -> ArithValue {
        var value = try parseAssignment(evaluate: evaluate)
        while isOp(",") {
            advance()
            value = try parseAssignment(evaluate: evaluate)
        }
        return value
    }

    func assignmentOperator() -> String? {
        if case .op(let op) = current.kind {
            switch op {
            case "=", "+=", "-=", "*=", "/=", "%=", "<<=", ">>=", "&=", "^=", "|=": return op
            default: return nil
            }
        }
        return nil
    }

    func parseAssignment(evaluate: Bool) throws -> ArithValue {
        let left = try parseTernary(evaluate: evaluate)
        if let op = assignmentOperator() {
            let opStart = current.start
            guard let lvalue = left.lvalue else {
                try fail("attempted assignment to non-variable", at: opStart)
            }
            advance()
            let right = try parseAssignment(evaluate: evaluate)
            if !evaluate { return ArithValue(value: 0, lvalue: nil) }
            var newValue: Int64
            if op == "=" {
                newValue = right.value
            } else {
                let old = try read(lvalue)
                let rhs = right.value
                switch op {
                case "+=": newValue = old &+ rhs
                case "-=": newValue = old &- rhs
                case "*=": newValue = old &* rhs
                case "/=":
                    if rhs == 0 { try fail("division by 0", at: opStart) }
                    if old == Int64.min && rhs == -1 { newValue = Int64.min } else { newValue = old / rhs }
                case "%=":
                    if rhs == 0 { try fail("division by 0", at: opStart) }
                    if old == Int64.min && rhs == -1 { newValue = 0 } else { newValue = old % rhs }
                case "<<=": newValue = old << (rhs & 63)
                case ">>=": newValue = old >> (rhs & 63)
                case "&=": newValue = old & rhs
                case "^=": newValue = old ^ rhs
                case "|=": newValue = old | rhs
                default: newValue = rhs
                }
            }
            try write(lvalue, newValue)
            return ArithValue(value: newValue, lvalue: nil)
        }
        return left
    }

    func parseTernary(evaluate: Bool) throws -> ArithValue {
        let condition = try parseLogicalOr(evaluate: evaluate)
        if isOp("?") {
            let questionStart = current.start
            advance()
            let conditionTrue = evaluate && condition.value != 0
            let trueValue = try parseComma(evaluate: evaluate && conditionTrue)
            guard isOp(":") else {
                try fail("syntax error: `:' expected", at: current.start)
            }
            advance()
            let falseValue = try parseTernary(evaluate: evaluate && !conditionTrue)
            _ = questionStart
            if !evaluate { return ArithValue(value: 0, lvalue: nil) }
            return ArithValue(value: conditionTrue ? trueValue.value : falseValue.value, lvalue: nil)
        }
        return condition
    }

    func parseLogicalOr(evaluate: Bool) throws -> ArithValue {
        var left = try parseLogicalAnd(evaluate: evaluate)
        while isOp("||") {
            advance()
            let rightActive = evaluate && left.value == 0
            let right = try parseLogicalAnd(evaluate: rightActive)
            if evaluate {
                left = ArithValue(value: (left.value != 0 || right.value != 0) ? 1 : 0, lvalue: nil)
            }
        }
        return left
    }

    func parseLogicalAnd(evaluate: Bool) throws -> ArithValue {
        var left = try parseBitOr(evaluate: evaluate)
        while isOp("&&") {
            advance()
            let rightActive = evaluate && left.value != 0
            let right = try parseBitOr(evaluate: rightActive)
            if evaluate {
                left = ArithValue(value: (left.value != 0 && right.value != 0) ? 1 : 0, lvalue: nil)
            }
        }
        return left
    }

    func parseBitOr(evaluate: Bool) throws -> ArithValue {
        var left = try parseBitXor(evaluate: evaluate)
        while isOp("|") {
            advance()
            let right = try parseBitXor(evaluate: evaluate)
            if evaluate { left = ArithValue(value: left.value | right.value, lvalue: nil) }
        }
        return left
    }

    func parseBitXor(evaluate: Bool) throws -> ArithValue {
        var left = try parseBitAnd(evaluate: evaluate)
        while isOp("^") {
            advance()
            let right = try parseBitAnd(evaluate: evaluate)
            if evaluate { left = ArithValue(value: left.value ^ right.value, lvalue: nil) }
        }
        return left
    }

    func parseBitAnd(evaluate: Bool) throws -> ArithValue {
        var left = try parseEquality(evaluate: evaluate)
        while isOp("&") {
            advance()
            let right = try parseEquality(evaluate: evaluate)
            if evaluate { left = ArithValue(value: left.value & right.value, lvalue: nil) }
        }
        return left
    }

    func parseEquality(evaluate: Bool) throws -> ArithValue {
        var left = try parseRelational(evaluate: evaluate)
        while isOp("==") || isOp("!=") {
            let op = current
            advance()
            let right = try parseRelational(evaluate: evaluate)
            if evaluate, case .op(let text) = op.kind {
                let result = text == "==" ? left.value == right.value : left.value != right.value
                left = ArithValue(value: result ? 1 : 0, lvalue: nil)
            }
        }
        return left
    }

    func parseRelational(evaluate: Bool) throws -> ArithValue {
        var left = try parseShift(evaluate: evaluate)
        while isOp("<") || isOp(">") || isOp("<=") || isOp(">=") {
            let op = current
            advance()
            let right = try parseShift(evaluate: evaluate)
            if evaluate, case .op(let text) = op.kind {
                let result: Bool
                switch text {
                case "<": result = left.value < right.value
                case ">": result = left.value > right.value
                case "<=": result = left.value <= right.value
                default: result = left.value >= right.value
                }
                left = ArithValue(value: result ? 1 : 0, lvalue: nil)
            }
        }
        return left
    }

    func parseShift(evaluate: Bool) throws -> ArithValue {
        var left = try parseAdditive(evaluate: evaluate)
        while isOp("<<") || isOp(">>") {
            let op = current
            advance()
            let right = try parseAdditive(evaluate: evaluate)
            if evaluate, case .op(let text) = op.kind {
                let shift = right.value & 63
                left = ArithValue(value: text == "<<" ? left.value << shift : left.value >> shift, lvalue: nil)
            }
        }
        return left
    }

    func parseAdditive(evaluate: Bool) throws -> ArithValue {
        var left = try parseMultiplicative(evaluate: evaluate)
        while isOp("+") || isOp("-") {
            let op = current
            advance()
            let right = try parseMultiplicative(evaluate: evaluate)
            if evaluate, case .op(let text) = op.kind {
                left = ArithValue(value: text == "+" ? left.value &+ right.value : left.value &- right.value, lvalue: nil)
            }
        }
        return left
    }

    func parseMultiplicative(evaluate: Bool) throws -> ArithValue {
        var left = try parseUnary(evaluate: evaluate)
        while isOp("*") || isOp("/") || isOp("%") {
            let op = current
            let opStart = current.start
            advance()
            let rightStart = current.start
            let right = try parseUnary(evaluate: evaluate)
            if evaluate, case .op(let text) = op.kind {
                if text == "*" {
                    left = ArithValue(value: left.value &* right.value, lvalue: nil)
                } else {
                    if right.value == 0 {
                        try fail("division by 0", at: rightStart)
                    }
                    if text == "/" {
                        if left.value == Int64.min && right.value == -1 {
                            left = ArithValue(value: Int64.min, lvalue: nil)
                        } else {
                            left = ArithValue(value: left.value / right.value, lvalue: nil)
                        }
                    } else {
                        if left.value == Int64.min && right.value == -1 {
                            left = ArithValue(value: 0, lvalue: nil)
                        } else {
                            left = ArithValue(value: left.value % right.value, lvalue: nil)
                        }
                    }
                }
            }
            _ = opStart
        }
        return left
    }

    func applyPower(_ base: Int64, _ exponent: Int64) -> Int64 {
        if exponent < 0 {
            if base == 1 { return 1 }
            if base == -1 { return (exponent & 1) == 0 ? 1 : -1 }
            return 0
        }
        var result: UInt64 = 1
        var factor = UInt64(bitPattern: base)
        var power = UInt64(exponent)
        while power > 0 {
            if power & 1 == 1 { result = result &* factor }
            factor = factor &* factor
            power >>= 1
        }
        return Int64(bitPattern: result)
    }

    func parseUnary(evaluate: Bool) throws -> ArithValue {
        if isOp("+") {
            advance()
            let value = try parseUnary(evaluate: evaluate)
            return ArithValue(value: value.value, lvalue: nil)
        }
        if isOp("-") {
            advance()
            let value = try parseUnary(evaluate: evaluate)
            return ArithValue(value: 0 &- value.value, lvalue: nil)
        }
        if isOp("!") {
            advance()
            let value = try parseUnary(evaluate: evaluate)
            return ArithValue(value: value.value == 0 ? 1 : 0, lvalue: nil)
        }
        if isOp("~") {
            advance()
            let value = try parseUnary(evaluate: evaluate)
            return ArithValue(value: ~value.value, lvalue: nil)
        }
        if isOp("++") || isOp("--") {
            let increment = isOp("++")
            advance()
            let operand = try parseUnary(evaluate: evaluate)
            guard let lvalue = operand.lvalue else {
                try fail("attempted assignment to non-variable", at: current.start)
            }
            if !evaluate { return ArithValue(value: 0, lvalue: nil) }
            let old = try read(lvalue)
            let new = increment ? old &+ 1 : old &- 1
            try write(lvalue, new)
            return ArithValue(value: new, lvalue: nil)
        }
        return try parsePower(evaluate: evaluate)
    }

    func parsePower(evaluate: Bool) throws -> ArithValue {
        let base = try parsePostfix(evaluate: evaluate)
        if isOp("**") {
            advance()
            let exponent = try parseUnary(evaluate: evaluate)
            if evaluate {
                return ArithValue(value: applyPower(base.value, exponent.value), lvalue: nil)
            }
            return ArithValue(value: 0, lvalue: nil)
        }
        return base
    }

    func parsePostfix(evaluate: Bool) throws -> ArithValue {
        var value = try parsePrimary(evaluate: evaluate)
        while isOp("++") || isOp("--") {
            let increment = isOp("++")
            guard let lvalue = value.lvalue else {
                try fail("syntax error: invalid arithmetic operator", at: current.start)
            }
            advance()
            if !evaluate {
                value = ArithValue(value: 0, lvalue: nil)
                continue
            }
            let old = try read(lvalue)
            let new = increment ? old &+ 1 : old &- 1
            try write(lvalue, new)
            value = ArithValue(value: old, lvalue: nil)
        }
        return value
    }

    func parsePrimary(evaluate: Bool) throws -> ArithValue {
        let token = current
        switch token.kind {
        case .number(let value):
            advance()
            return ArithValue(value: value, lvalue: nil)
        case .identifier(let name):
            advance()
            if isOp("[") {
                advance()
                let subValue = try parseComma(evaluate: evaluate)
                guard isOp("]") else {
                    try fail("syntax error: `]' expected", at: current.start)
                }
                advance()
                let lvalue = ArithLValue.element(name, Int(subValue.value))
                if evaluate {
                    let value = try read(lvalue)
                    return ArithValue(value: value, lvalue: lvalue)
                }
                return ArithValue(value: 0, lvalue: lvalue)
            }
            let lvalue = ArithLValue.variable(name)
            if evaluate {
                let value = try read(lvalue)
                return ArithValue(value: value, lvalue: lvalue)
            }
            return ArithValue(value: 0, lvalue: lvalue)
        case .op("("):
            advance()
            let inner = try parseComma(evaluate: evaluate)
            guard isOp(")") else {
                try fail("syntax error: missing `)'", at: current.start)
            }
            advance()
            return ArithValue(value: inner.value, lvalue: nil)
        case .end:
            let position = index > 0 ? tokens[index - 1].start : token.start
            try fail("syntax error: operand expected", at: position)
        case .op(let op):
            _ = op
            try fail("syntax error: operand expected", at: token.start)
        case .unknown:
            try fail("syntax error: operand expected", at: token.start)
        }
    }

    // MARK: Variable access

    func read(_ lvalue: ArithLValue) throws -> Int64 {
        switch lvalue {
        case .variable(let name):
            let resolved = try interpreter.resolveNameref(name)
            guard let variable = interpreter.rawVariable(resolved.name) else { return 0 }
            if let fixed = resolved.fixedSubscript {
                return try readElement(resolved.name, variable: variable, subscriptText: fixed)
            }
            switch variable.value {
            case .scalar(let text):
                return try evaluateVariableString(text, name: name)
            case .indexed(let elements):
                return try evaluateVariableString(elements[0] ?? "", name: name)
            case .associative(let map):
                return try evaluateVariableString(map["0"] ?? "", name: name)
            }
        case .element(let name, let index):
            let resolved = try interpreter.resolveNameref(name)
            guard let variable = interpreter.rawVariable(resolved.name) else { return 0 }
            return try readElement(resolved.name, variable: variable, subscriptText: nil, directIndex: index)
        }
    }

    func readElement(_ name: String, variable: BashVariable, subscriptText: String?, directIndex: Int? = nil) throws -> Int64 {
        var index = directIndex
        if index == nil, let text = subscriptText {
            index = Int(try interpreter.evaluateArithmetic(text, depth: recursionDepth + 1))
        }
        guard let requested = index else { return 0 }
        switch variable.value {
        case .scalar(let text):
            if requested == 0 || requested == -1 { return try evaluateVariableString(text, name: name) }
            return 0
        case .indexed(let elements):
            var realIndex = requested
            if realIndex < 0 {
                realIndex = (elements.keys.max() ?? -1) + 1 + realIndex
            }
            guard let text = elements[realIndex] else { return 0 }
            return try evaluateVariableString(text, name: name)
        case .associative(let map):
            guard let text = map[String(requested)] else { return 0 }
            return try evaluateVariableString(text, name: name)
        }
    }

    func evaluateVariableString(_ text: String, name: String) throws -> Int64 {
        if text.isEmpty { return 0 }
        if recursionDepth > 64 {
            throw BashArithmeticFailure(message: "expression recursion level exceeded", token: text)
        }
        // A plain decimal is by far the common case.
        if let direct = Int64(text) { return direct }
        return try interpreter.evaluateArithmetic(text, depth: recursionDepth + 1)
    }

    func write(_ lvalue: ArithLValue, _ value: Int64) throws {
        let text = String(value)
        switch lvalue {
        case .variable(let name):
            try interpreter.assignScalar(name, text)
        case .element(let name, let index):
            let resolved = try interpreter.resolveNameref(name)
            var variable = interpreter.rawVariable(resolved.name)
            if variable == nil {
                variable = BashVariable(value: .indexed([:]))
                interpreter.writeRawVariable(resolved.name, variable)
            }
            if let variable = variable, variable.attributes.contains(.readonly) {
                throw BashVariableError.readonly(resolved.name)
            }
            switch variable!.value {
            case .associative:
                try interpreter.assignElementInternal(resolved.name, subscriptText: "\"\(index)\"", value: text, append: false, local: false, global: false, forceAssociative: true)
            default:
                try interpreter.assignElementInternal(resolved.name, subscriptText: String(index), value: text, append: false, local: false, global: false, forceAssociative: false)
            }
        }
    }
}

extension BashInterpreter {
    func evaluateArithmetic(_ text: String, depth: Int = 0) throws -> Int64 {
        var source = text
        if source.contains("$") {
            source = try expandDollarConstructsInArithmetic(source)
        }
        let evaluator = ArithmeticEvaluator(interpreter: self, source: source, depth: depth)
        return try evaluator.run()
    }

    /// Expand `$(( … ))`, `$( … )` and `${ … }` embedded in an arithmetic expression,
    /// as bash does before evaluating it.
    func expandDollarConstructsInArithmetic(_ text: String) throws -> String {
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "'" {
                result.append(scalar)
                index += 1
                while index < scalars.count {
                    result.append(scalars[index])
                    if scalars[index] == "'" { index += 1; break }
                    index += 1
                }
                continue
            }
            if scalar == "$", index + 1 < scalars.count {
                if scalars[index + 1] == "(", index + 2 < scalars.count, scalars[index + 2] == "(" {
                    var depth = 0
                    var cursor = index + 3
                    var end: Int?
                    while cursor < scalars.count {
                        let s = scalars[cursor]
                        if s == "(" { depth += 1 }
                        else if s == ")" {
                            if depth == 0, cursor + 1 < scalars.count, scalars[cursor + 1] == ")" {
                                end = cursor
                                break
                            }
                            if depth > 0 { depth -= 1 }
                        }
                        cursor += 1
                    }
                    if let end = end {
                        let inner = String(String.UnicodeScalarView(scalars[(index + 3)..<end]))
                        let value = try evaluateArithmetic(BashText.trimmed(inner))
                        result.append(contentsOf: String(value).unicodeScalars)
                        index = end + 2
                        continue
                    }
                }
                if scalars[index + 1] == "(" {
                    var depth = 0
                    var cursor = index + 2
                    var end: Int?
                    while cursor < scalars.count {
                        let s = scalars[cursor]
                        if s == "(" { depth += 1 }
                        else if s == ")" {
                            if depth == 0 { end = cursor; break }
                            depth -= 1
                        }
                        cursor += 1
                    }
                    if let end = end {
                        let inner = String(String.UnicodeScalarView(scalars[(index + 2)..<end]))
                        do {
                            let program = try BashParser.parse(inner, options: BashParserOptions(extendedGlobbing: state.options.extglob))
                            let (output, _) = commandSubstitution(program)
                            result.append(contentsOf: output.unicodeScalars)
                        } catch {
                            throw BashArithmeticFailure(message: "syntax error in expression", token: inner)
                        }
                        index = end + 1
                        continue
                    }
                }
                if scalars[index + 1].isASCIIDigit {
                    var cursor = index + 1
                    while cursor < scalars.count, scalars[cursor].isASCIIDigit { cursor += 1 }
                    let name = String(String.UnicodeScalarView(scalars[(index + 1)..<cursor]))
                    var value = "0"
                    if name == "0" {
                        value = state.scriptName
                    } else if let n = Int(name), n >= 1, n <= state.positionals.count {
                        value = state.positionals[n - 1]
                    }
                    result.append(contentsOf: value.unicodeScalars)
                    index = cursor
                    continue
                }
                if scalars[index + 1] == "{" {
                    let rest = Array(scalars[index...])
                    let lexer = BashLexer(scalars: rest, extendedGlobbing: state.options.extglob)
                    if let part = try? lexer.readDollarPart(inDoubleQuotes: true) {
                        let raw = try expandPartsRaw([part], inQuotes: true)
                        let value = joinRawFields(raw)
                        result.append(contentsOf: value.unicodeScalars)
                        index += lexer.index
                        continue
                    }
                }
                if scalars[index + 1].isNameStarter
                    || "?#*@!-$".unicodeScalars.contains(scalars[index + 1]) {
                    let rest = Array(scalars[index...])
                    let lexer = BashLexer(scalars: rest, extendedGlobbing: state.options.extglob)
                    if let part = try? lexer.readDollarPart(inDoubleQuotes: true) {
                        let raw = try expandPartsRaw([part], inQuotes: true)
                        let value = joinRawFields(raw)
                        result.append(contentsOf: value.unicodeScalars)
                        index += lexer.index
                        continue
                    }
                }
            }
            result.append(scalar)
            index += 1
        }
        return String(result)
    }

    /// Evaluate an arithmetic expression for `(( … ))`, printing bash's `((:` error.
    func evaluateArithmeticCommand(_ text: String) -> (value: Int64, status: Int32) {
        do {
            let value = try evaluateArithmetic(text)
            return (value, value != 0 ? 0 : 1)
        } catch let failure as BashArithmeticFailure {
            reportBuiltinLineError("((", failure.formatted(expression: text))
            return (0, 1)
        } catch let variableError as BashVariableError {
            reportError(variableError.text)
            return (0, 1)
        } catch {
            return (0, 1)
        }
    }
}
