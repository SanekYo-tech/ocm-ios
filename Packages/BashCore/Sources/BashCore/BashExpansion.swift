import Foundation

// Stage 2: word expansion. Brace expansion lives in BashBrace.swift, pathname
// expansion in BashGlob.swift, and this file holds the raw expansion engine:
// parameters, command/arithmetic substitution, tilde, field splitting and the
// parameter expansion operators.

struct ExpandedElem: Equatable {
    var scalar: Unicode.Scalar
    var active: Bool
    var split: Bool
}

struct ExpandedField {
    var elems: [ExpandedElem]
    var protected: Bool

    init(_ elems: [ExpandedElem] = [], protected: Bool = false) {
        self.elems = elems
        self.protected = protected
    }
}

struct ExpandedWord {
    var fields: [ExpandedField]
}

struct ParamField {
    var elems: [ExpandedElem]
    var protected: Bool
}

extension BashInterpreter {

    // MARK: - Locale-aware element conversion

    /// The expansion alphabet: Unicode scalars in UTF-8 locales, raw bytes (each as a
    /// scalar 0...255) in C locales.
    func expansionElements(_ text: String) -> [Unicode.Scalar] {
        if state.utf8Locale {
            return text.unicodeScalars.map { $0.value == 1 ? "\r" : $0 }
        }
        return rawBytes(of: text).map { Unicode.Scalar($0 == 1 ? 13 : $0) }
    }

    /// Convert expansion elements back to the internal string form.
    func expansionString(_ scalars: [Unicode.Scalar]) -> String {
        if state.utf8Locale {
            return stringFromScalars(scalars)
        }
        return stringFromBytes(scalars.map { UInt8(truncatingIfNeeded: $0.value) }, utf8: false)
    }

    func quotedElems(_ text: String) -> [ExpandedElem] {
        return expansionElements(text).map { ExpandedElem(scalar: $0, active: false, split: false) }
    }

    func unquotedElems(_ text: String) -> [ExpandedElem] {
        return expansionElements(text).map { ExpandedElem(scalar: $0, active: true, split: true) }
    }

    func nonSplittingElems(_ text: String, active: Bool) -> [ExpandedElem] {
        return expansionElements(text).map { ExpandedElem(scalar: $0, active: active, split: false) }
    }

    func quotedField(_ text: String) -> ParamField {
        return ParamField(elems: quotedElems(text), protected: true)
    }

    func unquotedField(_ text: String) -> ParamField {
        return ParamField(elems: unquotedElems(text), protected: false)
    }

    func quotedFieldFromElems(_ elems: [ExpandedElem]) -> ParamField {
        return ParamField(elems: elems.map { ExpandedElem(scalar: $0.scalar, active: false, split: false) }, protected: true)
    }

    func unquotedFieldFromElems(_ elems: [ExpandedElem]) -> ParamField {
        return ParamField(elems: elems.map { ExpandedElem(scalar: $0.scalar, active: $0.active, split: true) }, protected: false)
    }

    // MARK: - Raw expansion of a word

    /// Expand word parts without word splitting or pathname expansion. The result is a
    /// list of raw fields; "$@" and array [@] expansions may yield several.
    func expandPartsRaw(_ parts: [BashWordPart], inQuotes: Bool, splitBlanks: Bool = false) throws -> ExpandedWord {
        if parts.isEmpty {
            return ExpandedWord(fields: [ExpandedField([], protected: inQuotes)])
        }
        var fields: [ExpandedField] = []

        func appendSingle(_ elems: [ExpandedElem], protected: Bool) {
            if fields.isEmpty {
                fields.append(ExpandedField(elems, protected: protected))
            } else {
                fields[fields.count - 1].elems.append(contentsOf: elems)
                if protected { fields[fields.count - 1].protected = true }
            }
        }

        func appendMulti(_ groups: [ParamField]) {
            guard !groups.isEmpty else { return }
            if fields.isEmpty {
                for group in groups {
                    fields.append(ExpandedField(group.elems, protected: group.protected))
                }
            } else {
                fields[fields.count - 1].elems.append(contentsOf: groups[0].elems)
                if groups[0].protected { fields[fields.count - 1].protected = true }
                for group in groups.dropFirst() {
                    fields.append(ExpandedField(group.elems, protected: group.protected))
                }
            }
        }

        func processParts(_ parts: [BashWordPart]) throws {
            for part in parts {
                switch part {
                case .literal(let text):
                    if inQuotes {
                        appendSingle(quotedElems(text), protected: true)
                    } else {
                        var elems: [ExpandedElem] = []
                        let scalars = Array(text.unicodeScalars)
                        var index = 0
                        while index < scalars.count {
                            let scalar = scalars[index]
                            if scalar == "\\", index + 1 < scalars.count {
                                let next = scalars[index + 1]
                                elems.append(contentsOf: expansionElements(String(next)).map {
                                    ExpandedElem(scalar: $0, active: false, split: false)
                                })
                                index += 2
                                continue
                            }
                            let isBlank = splitBlanks && (scalar == " " || scalar == "\t" || scalar == "\n")
                            elems.append(contentsOf: expansionElements(String(scalar)).map {
                                ExpandedElem(scalar: $0, active: true, split: isBlank)
                            })
                            index += 1
                        }
                        appendSingle(elems, protected: false)
                    }
                case .singleQuoted(let text):
                    appendSingle(quotedElems(text), protected: true)
                case .ansiCQuoted(let text):
                    appendSingle(quotedElems(text), protected: true)
                case .tilde(let user):
                    let expanded = tildeExpansion(user)
                    if let expanded = expanded {
                        appendSingle(nonSplittingElems(expanded, active: false), protected: false)
                    } else {
                        appendSingle(nonSplittingElems("~" + user, active: false), protected: false)
                    }
                case .doubleQuoted(let inner):
                    if inner.isEmpty {
                        appendSingle([], protected: true)
                    } else {
                        let sub = try expandPartsRaw(inner, inQuotes: true, splitBlanks: splitBlanks)
                        appendMulti(sub.fields.map { ParamField(elems: $0.elems, protected: $0.protected) })
                    }
                case .parameter(let parameter):
                    let result = try expandParameter(parameter, inQuotes: inQuotes)
                    appendMulti(result)
                case .commandSubstitution(let program):
                    let (text, status) = commandSubstitution(program)
                    state.lastStatus = status
                    lastCommandSubstitutionStatus = status
                    if inQuotes {
                        appendSingle(quotedElems(text), protected: true)
                    } else {
                        appendSingle(unquotedElems(text), protected: false)
                    }
                case .backtickSubstitution(let raw):
                    let text = unescapeBackticks(raw)
                    let program: BashProgram
                    do {
                        program = try BashParser.parse(text, options: BashParserOptions(extendedGlobbing: state.options.extglob))
                    } catch let error as BashSyntaxError {
                        writeError("\(state.scriptName): -c: line \(error.position.line): \(error.message)\n")
                        throw BashRuntimeError.fatal(2)
                    }
                    let (output, status) = commandSubstitution(program)
                    state.lastStatus = status
                    lastCommandSubstitutionStatus = status
                    if inQuotes {
                        appendSingle(quotedElems(output), protected: true)
                    } else {
                        appendSingle(unquotedElems(output), protected: false)
                    }
                case .arithmetic(let source):
                    let value: Int64
                    do {
                        value = try evaluateArithmetic(source)
                    } catch let failure as BashArithmeticFailure {
                        reportError(failure.formatted(expression: source))
                        throw BashRuntimeError.fatal(1)
                    } catch let variableError as BashVariableError {
                        reportError(variableError.text)
                        throw BashRuntimeError.fatal(1)
                    }
                    appendSingle(nonSplittingElems(String(value), active: false), protected: false)
                case .processSubstitution(let program, let output):
                    let path = try makeProcessSubstitution(program, output: output)
                    appendSingle(nonSplittingElems(path, active: false), protected: false)
                }
            }
        }

        try processParts(parts)
        return ExpandedWord(fields: fields)
    }

    func tildeExpansion(_ user: String) -> String? {
        if user.isEmpty {
            if let variable = rawVariable("HOME"), let value = scalarString(variable) { return value }
            return filesystem.homeDirectory(ofUser: nil) ?? facts.homeDirectory
        }
        if user == "+" { return state.directory }
        if user == "-" { return state.previousDirectory }
        return filesystem.homeDirectory(ofUser: user)
    }

    /// Unescape the body of a backtick substitution.
    func unescapeBackticks(_ raw: String) -> String {
        let scalars = Array(raw.unicodeScalars)
        var output = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\\", index + 1 < scalars.count {
                let next = scalars[index + 1]
                if next == "$" || next == "`" || next == "\\" {
                    output.append(next)
                    index += 2
                    continue
                }
                if next == "\n" {
                    index += 2
                    continue
                }
            }
            output.append(scalar)
            index += 1
        }
        return String(output)
    }

    // MARK: - Public expansion entry points

    public func evaluate(_ word: BashWord) -> String {
        do {
            return try evaluateWord(word)
        } catch {
            handleExpansionError(error)
            return ""
        }
    }

    public func expand(_ word: BashWord) -> [String] {
        do {
            return try expandWord(word)
        } catch {
            handleExpansionError(error)
            return []
        }
    }

    func handleExpansionError(_ error: Error) {
        if let runtime = error as? BashRuntimeError {
            switch runtime {
            case .fatal(let code), .status(let code, _):
                state.lastStatus = code
            }
        } else if let variableError = error as? BashVariableError {
            reportError(variableError.text)
            state.lastStatus = 1
        }
    }

    /// Full expansion of a word: brace, tilde, parameters, substitution, splitting,
    /// pathname expansion and quote removal.
    func expandWord(_ word: BashWord) throws -> [String] {
        let variants = state.options.braceexpand ? braceExpand(word.parts) : [word.parts]
        var result: [String] = []
        for variant in variants {
            let raw = try expandPartsRaw(variant, inQuotes: false)
            let split = splitExpandedWord(raw)
            for field in split {
                if state.options.noglob {
                    result.append(fieldString(field))
                } else {
                    let matches = try expandPathname(field)
                    result.append(contentsOf: matches)
                }
            }
        }
        return result
    }

    /// Expand a word into one string: no splitting, no pathname expansion.
    func evaluateWord(_ word: BashWord) throws -> String {
        let raw = try expandPartsRaw(word.parts, inQuotes: false)
        return joinRawFields(raw)
    }

    func joinRawFields(_ raw: ExpandedWord) -> String {
        if raw.fields.isEmpty { return "" }
        if raw.fields.count == 1 {
            return expansionString(raw.fields[0].elems.map { $0.scalar })
        }
        // Multiple fields only arise from "$@" / arrays: join with a space.
        return raw.fields.map { expansionString($0.elems.map { $0.scalar }) }.joined(separator: " ")
    }

    func fieldString(_ elems: [ExpandedElem]) -> String {
        return expansionString(elems.map { $0.scalar })
    }

    // MARK: - Parameter expansion

    func displayName(for parameter: BashParameter) -> String {
        if let index = parameter.index {
            return "\(parameter.name)[\(index)]"
        }
        if parameter.name.count >= 1, parameter.name.allSatisfy({ $0.isNumber }) {
            return "$" + parameter.name
        }
        return parameter.name
    }

    func ifsValue() -> String {
        if let variable = rawVariable("IFS"), let value = scalarString(variable) {
            return value
        }
        return " \t\n"
    }

    func ifsFirstCharacter() -> String {
        if let variable = rawVariable("IFS") {
            guard let value = scalarString(variable) else { return "" }
            return value.unicodeScalars.first.map { String($0) } ?? ""
        }
        return " "
    }

    /// The dynamic variables bash computes rather than stores.
    func dynamicScalarValue(_ name: String) -> String? {
        switch name {
        case "RANDOM":
            return String(state.random.nextRandom())
        case "SECONDS":
            let elapsed = Int(Date().timeIntervalSince(state.secondsStart))
            return String(max(0, elapsed))
        case "LINENO":
            return String(state.lineNumber)
        case "BASH_SUBSHELL":
            return String(max(0, state.subshellLevel - 1))
        default:
            return nil
        }
    }

    func dynamicArrayValue(_ name: String) -> [String]? {
        switch name {
        case "FUNCNAME":
            return state.functionStack
        case "BASH_LINENO":
            return state.callLines.map { String($0) }
        case "BASH_SOURCE":
            return Array(state.sourceStack.reversed())
        case "PIPESTATUS":
            return state.pipeStatus.map { String($0) }
        default:
            return nil
        }
    }

    /// Value of a named variable for expansion (following namerefs and dynamic values).
    func readVariableValue(_ name: String) -> BashVariable? {
        if let dynamic = dynamicArrayValue(name) {
            var elements: [Int: String] = [:]
            for (index, value) in dynamic.enumerated() { elements[index] = value }
            return BashVariable(value: .indexed(elements))
        }
        if let dynamic = dynamicScalarValue(name), name == "RANDOM" || name == "SECONDS" || name == "LINENO" || name == "BASH_SUBSHELL" {
            // RANDOM only when not explicitly unset from the environment.
            if rawVariable(name) == nil || name == "LINENO" || name == "SECONDS" || name == "BASH_SUBSHELL" || name == "RANDOM" {
                if name == "RANDOM" && state.variables["RANDOM"] != nil {
                    return state.variables["RANDOM"]
                }
                return BashVariable(value: .scalar(dynamic))
            }
        }
        if let resolved = try? resolveNameref(name) {
            return resolved.variable
        }
        return rawVariable(name)
    }

    /// The scalar value when a parameter names a single value.
    func parameterStringValue(_ name: String) -> (value: String?, isSet: Bool) {
        if let dynamic = dynamicArrayValue(name) {
            let value = dynamic.first
            return (value, dynamic.first != nil)
        }
        if name == "RANDOM" || name == "SECONDS" || name == "LINENO" || name == "BASH_SUBSHELL" {
            if name == "RANDOM", let variable = state.variables["RANDOM"] {
                return (scalarString(variable), true)
            }
            if let dynamic = dynamicScalarValue(name) { return (dynamic, true) }
        }
        guard let resolved = try? resolveNameref(name), let variable = resolved.variable else {
            return (nil, false)
        }
        switch variable.value {
        case .scalar(let text):
            return (text, true)
        case .indexed(let elements):
            if let value = elements[0] { return (value, true) }
            return (nil, false)
        case .associative(let map):
            if let value = map["0"] { return (value, true) }
            return (nil, false)
        }
    }

    func expandParameter(_ parameter: BashParameter, inQuotes: Bool) throws -> [ParamField] {
        let name = parameter.name

        // Forms that do not expand a value first.
        if let operation = parameter.operation {
            switch operation {
            case .names(let prefix, let expanded):
                return try expandParameterNames(prefix: prefix, expanded: expanded, inQuotes: inQuotes)
            case .keys(let expanded):
                return try expandParameterKeys(name: name, expanded: expanded, inQuotes: inQuotes)
            case .indirect:
                return try expandIndirect(parameter, inQuotes: inQuotes)
            default:
                break
            }
        }

        // Subject: what the parameter denotes.
        var subject = try parameterSubject(parameter, inQuotes: inQuotes)

        if !subject.isSet && state.options.nounset {
            let exempt: Bool
            if let operation = parameter.operation {
                switch operation {
                case .useDefault, .alternate, .assignDefault, .error, .names, .keys, .indirect:
                    exempt = true
                default:
                    exempt = false
                }
            } else {
                if (parameter.name == "@" || parameter.name == "*") && parameter.index != nil {
                    exempt = true
                } else {
                    exempt = false
                }
            }
            if !exempt {
                var messageName = displayName(for: parameter)
                if parameter.index == nil, parameter.name.count >= 1, parameter.name.allSatisfy({ $0.isNumber }) {
                    messageName = "$\(parameter.name)"
                }
                reportError("\(messageName): unbound variable")
                throw BashRuntimeError.fatal(127)
            }
        }

        guard let operation = parameter.operation else {
            return subjectFields(subject, inQuotes: inQuotes)
        }

        switch operation {
        case .length:
            let display = displayName(for: parameter)
            if subject.isMulti {
                if !subject.isSet {
                    if state.options.nounset {
                        reportError("\(display): unbound variable")
                        throw BashRuntimeError.fatal(127)
                    }
                    return subjectFields(ParamSubject.single("0", set: true, name: display), inQuotes: inQuotes)
                }
                let count = String(subject.values.count)
                return subjectFields(ParamSubject.single(count, set: true, name: display), inQuotes: inQuotes)
            }
            if !subject.isSet {
                if state.options.nounset {
                    reportError("\(display): unbound variable")
                    throw BashRuntimeError.fatal(127)
                }
                return subjectFields(ParamSubject.single("0", set: true, name: display), inQuotes: inQuotes)
            }
            let value = subject.values.first ?? ""
            let length = expansionElements(value).count
            return subjectFields(ParamSubject.single(String(length), set: true, name: display), inQuotes: inQuotes)

        case .useDefault(let word, let colon):
            let missing = isMissing(subject, colon: colon)
            if missing {
                let raw = try expandPartsRaw(word.parts, inQuotes: inQuotes, splitBlanks: true)
                return raw.fields.map { ParamField(elems: $0.elems, protected: $0.protected) }
            }
            return subjectFields(subject, inQuotes: inQuotes)

        case .alternate(let word, let colon):
            let missing = isMissing(subject, colon: colon)
            if missing {
                return [inQuotes ? quotedField("") : unquotedField("")]
            }
            let raw = try expandPartsRaw(word.parts, inQuotes: inQuotes, splitBlanks: true)
            return raw.fields.map { ParamField(elems: $0.elems, protected: $0.protected) }

        case .assignDefault(let word, let colon):
            let missing = isMissing(subject, colon: colon)
            if missing {
                let value = try evaluateWordForDefault(word)
                let target = displayName(for: parameter)
                if BashText.isName(name) && parameter.index == nil {
                    try assignScalar(name, value)
                } else if parameter.index != nil {
                    let targetName = parameter.index! == "@" || parameter.index! == "*" ? "" : (try? expandAssociativeOrIndexKey(name, parameter)) ?? ""
                    if !targetName.isEmpty {
                        try assignScalar(rawParameterTarget(parameter, key: targetName), value)
                    }
                } else {
                    reportError("\(target): cannot assign in this way")
                    throw BashRuntimeError.fatal(1)
                }
                let newSubject = ParamSubject.single(value, set: true, name: target, variable: subject.variable)
                return subjectFields(newSubject, inQuotes: inQuotes)
            }
            return subjectFields(subject, inQuotes: inQuotes)

        case .error(let word, let colon):
            let missing = isMissing(subject, colon: colon)
            if missing {
                let message: String
                if word.parts.isEmpty {
                    message = colon ? "parameter null or not set" : "parameter not set"
                } else {
                    message = try evaluateWordForDefault(word)
                }
                let display = displayName(for: parameter)
                reportError("\(display): \(message)")
                throw BashRuntimeError.fatal(127)
            }
            return subjectFields(subject, inQuotes: inQuotes)

        case .substring(let offsetText, let lengthText):
            let evalSub: (String) throws -> Int64 = { text in
                do {
                    return try self.evaluateArithmetic(text)
                } catch let failure as BashArithmeticFailure {
                    self.reportError("\(parameter.name): \(failure.formatted(expression: text))")
                    throw BashRuntimeError.fatal(1)
                }
            }
            let offsetValue = try evalSub(offsetText.isEmpty ? "0" : offsetText)
            var lengthValue: Int64?
            if let lengthText = lengthText {
                lengthValue = try evalSub(lengthText.isEmpty ? "0" : lengthText)
            }
            if subject.isMulti {
                if !subject.isSet {
                    if state.options.nounset {
                        reportError("\(displayName(for: parameter)): unbound variable")
                        throw BashRuntimeError.fatal(127)
                    }
                    return []
                }
                var values = subject.values
                if (parameter.name == "@" || parameter.name == "*") && parameter.index == nil {
                    values.insert(state.scriptName, at: 0)
                }
                let count = values.count
                var start = Int(offsetValue)
                if start < 0 { start = count + start }
                if start < 0 || start > count { return multiInQuotes(subject, values: [], inQuotes: inQuotes) }
                var end = count
                if let lengthValue = lengthValue {
                    if lengthValue < 0 {
                        end = count + Int(lengthValue)
                    } else {
                        end = min(count, start + Int(lengthValue))
                    }
                }
                if end < start { end = start }
                let slice = Array(values[start..<end])
                return multiInQuotes(subject, values: slice, inQuotes: inQuotes)
            }
            if !subject.isSet {
                if state.options.nounset {
                    reportError("\(displayName(for: parameter)): unbound variable")
                    throw BashRuntimeError.fatal(1)
                }
                return [inQuotes ? quotedField("") : unquotedField("")]
            }
            let value = subject.values.first ?? ""
            let elements = expansionElements(value)
            let count = elements.count
            var start = Int(offsetValue)
            if start < 0 { start = count + start }
            if start < 0 {
                return subjectFields(ParamSubject.single("", set: true, name: subject.name, variable: subject.variable), inQuotes: inQuotes)
            }
            var end = count
            if let lengthValue = lengthValue {
                if lengthValue < 0 {
                    end = count + Int(lengthValue)
                } else {
                    end = min(count, start + Int(lengthValue))
                }
            }
            if start > count { start = count }
            if end < start { end = start }
            if end > count { end = count }
            if end < 0 { end = 0 }
            let slice = Array(elements[start..<max(start, end)])
            let resultText = expansionString(slice)
            return subjectFields(ParamSubject.single(resultText, set: true, name: subject.name, variable: subject.variable), inQuotes: inQuotes)

        case .removePrefix(let patternWord, let longest):
            let pattern = try compileWordPattern(patternWord)
            return mapSubjectValues(subject, inQuotes: inQuotes) { value in
                let elements = self.expansionElements(value)
                let lengths = pattern.matchingPrefixLengths(elements)
                guard let chosen = longest ? lengths.max() : lengths.min() else { return value }
                return self.expansionString(Array(elements[chosen...]))
            }

        case .removeSuffix(let patternWord, let longest):
            let pattern = try compileWordPattern(patternWord)
            return mapSubjectValues(subject, inQuotes: inQuotes) { value in
                let elements = self.expansionElements(value)
                let count = elements.count
                var lengths: [Int] = []
                for length in 0...count {
                    if pattern.matches(Array(elements[(count - length)...])) { lengths.append(length) }
                }
                guard let chosen = longest ? lengths.max() : lengths.min() else { return value }
                return self.expansionString(Array(elements[0..<(count - chosen)]))
            }

        case .substitute(let patternWord, let word, let all, let anchorStart, let anchorEnd):
            let pattern = try compileWordPattern(patternWord)
            let replacementWord = word
            return try mapSubjectValuesThrowing(subject, inQuotes: inQuotes) { value in
                try self.substitutePattern(value, pattern: pattern, replacementWord: replacementWord,
                                           all: all, anchorStart: anchorStart, anchorEnd: anchorEnd)
            }

        case .changeCase(let upper, let all, let patternWord):
            let pattern = try patternWord.map { try compileWordPattern($0) }
            return mapSubjectValues(subject, inQuotes: inQuotes) { value in
                let elements = self.expansionElements(value)
                var result: [Unicode.Scalar] = []
                for (offset, scalar) in elements.enumerated() {
                    let converted: Bool
                    if all {
                        converted = pattern.map { $0.matches([scalar]) } ?? true
                    } else if offset == 0 {
                        converted = pattern.map { $0.matches([scalar]) } ?? true
                    } else {
                        converted = false
                    }
                    if converted {
                        result.append(contentsOf: self.convertCase(String(scalar), upper: upper).unicodeScalars)
                    } else {
                        result.append(scalar)
                    }
                }
                return self.expansionString(result)
            }

        case .transform(let transform):
            return try expandTransform(parameter, subject: subject, transform: transform, inQuotes: inQuotes)

        case .indirect, .names, .keys:
            // Handled above.
            return subjectFields(subject, inQuotes: inQuotes)
        }
    }

    func rawParameterTarget(_ parameter: BashParameter, key: String) -> String {
        return "\(parameter.name)[\(key)]"
    }

    func expandAssociativeSubscript(_ raw: String) throws -> String {
        let lexer = BashLexer(scalars: Array(raw.unicodeScalars), extendedGlobbing: state.options.extglob)
        var mode = BashWordMode()
        mode.stopsAtBrace = true
        let result: BashPartsResult
        do {
            result = try lexer.readParts(mode: mode)
        } catch {
            return raw
        }
        let expanded = try expandPartsRaw(result.parts, inQuotes: false)
        var elems: [ExpandedElem] = []
        for field in expanded.fields { elems.append(contentsOf: field.elems) }
        return expansionString(elems.map { $0.scalar })
    }

    func expandAssociativeOrIndexKey(_ name: String, _ parameter: BashParameter) throws -> String {
        guard let index = parameter.index else { return "" }
        let resolved = try resolveNameref(name)
        if let variable = resolved.variable, case .associative = variable.value {
            return try expandAssociativeSubscript(index)
        }
        return String(try evaluateArithmetic(index))
    }

    func evaluateWordForDefault(_ word: BashWord) throws -> String {
        let raw = try expandPartsRaw(word.parts, inQuotes: false)
        return joinRawFields(raw)
    }

    func isMissing(_ subject: ParamSubject, colon: Bool) -> Bool {
        if !subject.isSet { return true }
        if colon {
            if subject.isMulti {
                return subject.values.allSatisfy { $0.isEmpty }
            }
            return (subject.values.first ?? "").isEmpty
        }
        return false
    }

    func subjectFields(_ subject: ParamSubject, inQuotes: Bool) -> [ParamField] {
        if subject.isMulti {
            return multiInQuotes(subject, values: subject.values, inQuotes: inQuotes)
        }
        let value = subject.values.first ?? ""
        if inQuotes {
            return [quotedField(value)]
        }
        if subject.nonSplitting {
            return [ParamField(elems: nonSplittingElems(value, active: false), protected: false)]
        }
        return [unquotedField(value)]
    }

    func multiInQuotes(_ subject: ParamSubject, values: [String], inQuotes: Bool) -> [ParamField] {
        if subject.joined {
            let separator = ifsFirstCharacter()
            let joined = values.joined(separator: separator)
            return [inQuotes ? quotedField(joined) : unquotedField(joined)]
        }
        if inQuotes {
            return values.map { quotedField($0) }
        }
        return values.map { unquotedField($0) }
    }

    func mapSubjectValues(_ subject: ParamSubject, inQuotes: Bool, transform: (String) -> String) -> [ParamField] {
        if subject.isMulti {
            return multiInQuotes(subject, values: subject.values.map(transform), inQuotes: inQuotes)
        }
        let value = subject.values.first ?? ""
        return subjectFields(ParamSubject.single(transform(value), set: true, name: subject.name, variable: subject.variable), inQuotes: inQuotes)
    }

    func mapSubjectValuesThrowing(_ subject: ParamSubject, inQuotes: Bool, transform: (String) throws -> String) throws -> [ParamField] {
        if subject.isMulti {
            var mapped: [String] = []
            for value in subject.values { mapped.append(try transform(value)) }
            return multiInQuotes(subject, values: mapped, inQuotes: inQuotes)
        }
        let value = subject.values.first ?? ""
        let transformed = try transform(value)
        return subjectFields(ParamSubject.single(transformed, set: true, name: subject.name, variable: subject.variable), inQuotes: inQuotes)
    }

    // MARK: Parameter subjects

    struct ParamSubject {
        var name: String
        var values: [String]
        var isSet: Bool
        var isMulti: Bool
        var joined: Bool
        var nonSplitting: Bool
        var variable: BashVariable?

        static func single(_ value: String, set: Bool, name: String, variable: BashVariable? = nil, nonSplitting: Bool = false) -> ParamSubject {
            return ParamSubject(name: name, values: [value], isSet: set, isMulti: false, joined: false, nonSplitting: nonSplitting, variable: variable)
        }
    }

    func arrayEntries(_ variable: BashVariable) -> (values: [String], keys: [String]) {
        switch variable.value {
        case .indexed(let elements):
            let sortedKeys = elements.keys.sorted()
            return (sortedKeys.map { elements[$0]! }, sortedKeys.map { String($0) })
        case .associative(let map):
            let sortedKeys = map.keys.sorted { rawBytes(of: $0).lexicographicallyPrecedes(rawBytes(of: $1)) }
            return (sortedKeys.map { map[$0]! }, sortedKeys)
        case .scalar(let text):
            return ([text], ["0"])
        }
    }

    func parameterSubject(_ parameter: BashParameter, inQuotes: Bool) throws -> ParamSubject {
        let name = parameter.name

        // Array element or whole array.
        if let indexText = parameter.index {
            var dynamicVariable: BashVariable?
            if let dynamic = dynamicArrayValue(name) {
                var elements: [Int: String] = [:]
                for (offset, value) in dynamic.enumerated() { elements[offset] = value }
                dynamicVariable = BashVariable(value: .indexed(elements))
            }
            let resolved = try resolveNameref(name)
            let variable = resolved.variable ?? dynamicVariable
            let trimmedIndex = stripQuotes(indexText.trimmingCharacters(in: .whitespaces))
            if trimmedIndex == "@" || trimmedIndex == "*" {
                var values: [String] = []
                var isSet = variable != nil
                if let variable = variable {
                    let entries = arrayEntries(variable)
                    values = entries.values
                    if case .scalar = variable.value { isSet = true }
                }
                let joined = trimmedIndex == "*"
                return ParamSubject(name: name, values: values, isSet: isSet, isMulti: true, joined: joined, nonSplitting: false, variable: variable)
            }
            guard let variable = variable else {
                return ParamSubject.single("", set: false, name: name, variable: nil)
            }
            switch variable.value {
            case .associative(let map):
                let key = try expandAssociativeSubscript(indexText)
                if let value = map[key] {
                    return ParamSubject.single(value, set: true, name: name, variable: variable)
                }
                return ParamSubject.single("", set: false, name: name, variable: variable)
            case .indexed(let elements):
                let indexValue = try evaluateArithmetic(indexText)
                var index = Int(indexValue)
                if index < 0 {
                    let maximum = elements.keys.max() ?? -1
                    index = maximum + 1 + index
                    if index < 0 {
                        reportError("\(name): bad array subscript")
                        return ParamSubject.single("", set: false, name: name, variable: variable)
                    }
                }
                if let value = elements[index] {
                    return ParamSubject.single(value, set: true, name: name, variable: variable)
                }
                return ParamSubject.single("", set: false, name: name, variable: variable)
            case .scalar(let text):
                let indexValue = try evaluateArithmetic(indexText)
                if indexValue == 0 {
                    return ParamSubject.single(text, set: true, name: name, variable: variable)
                }
                return ParamSubject.single("", set: false, name: name, variable: variable)
            }
        }

        // Special and positional parameters.
        switch name {
        case "@":
            let values = state.positionals
            return ParamSubject(name: "@", values: values, isSet: true, isMulti: true, joined: false, nonSplitting: false, variable: nil)
        case "*":
            let values = state.positionals
            return ParamSubject(name: "*", values: values, isSet: true, isMulti: true, joined: true, nonSplitting: false, variable: nil)
        case "#":
            return ParamSubject.single(String(state.positionals.count), set: true, name: name)
        case "?":
            return ParamSubject.single(String(state.lastStatus), set: true, name: name)
        case "-":
            return ParamSubject.single(shellFlagsString(), set: true, name: name)
        case "$":
            return ParamSubject.single(String(facts.processIdentifier), set: true, name: name)
        case "!":
            if state.lastBackgroundIdentifier == 0 {
                return ParamSubject.single("", set: false, name: name)
            }
            return ParamSubject.single(String(state.lastBackgroundIdentifier), set: true, name: name)
        case "0":
            return ParamSubject.single(state.scriptName, set: true, name: name)
        default:
            if name.count >= 1, name.allSatisfy({ $0.isNumber }) {
                if let position = Int(name), position >= 1 {
                    if position <= state.positionals.count {
                        return ParamSubject.single(state.positionals[position - 1], set: true, name: name)
                    }
                    return ParamSubject.single("", set: false, name: name)
                }
            }
        }

        // Named variable (including dynamic ones).
        if let variable = dynamicArrayValue(name) {
            let joined = false
            return ParamSubject(name: name, values: variable, isSet: true, isMulti: true, joined: joined, nonSplitting: false, variable: nil)
        }
        if name == "RANDOM" || name == "SECONDS" || name == "LINENO" || name == "BASH_SUBSHELL" {
            if name == "RANDOM", let variable = state.variables["RANDOM"] {
                return ParamSubject.single(scalarString(variable) ?? "", set: true, name: name, variable: variable)
            }
            return ParamSubject.single(dynamicScalarValue(name) ?? "", set: true, name: name)
        }
        let resolved = try resolveNameref(name)
        guard let variable = resolved.variable else {
            return ParamSubject.single("", set: false, name: name, variable: nil)
        }
        if let fixed = resolved.fixedSubscript, let parsed = parseSubscriptExpression(fixed) {
            var parameterCopy = BashParameter(name: resolved.name, index: fixed)
            let subject = try parameterSubjectForResolved(parameterCopy, resolved: resolved, variable: variable, subscriptText: parsed)
            _ = parameterCopy
            return subject
        }
        switch variable.value {
        case .scalar(let text):
            return ParamSubject.single(text, set: true, name: name, variable: variable)
        case .indexed(let elements):
            if let value = elements[0] {
                return ParamSubject.single(value, set: true, name: name, variable: variable)
            }
            return ParamSubject.single("", set: false, name: name, variable: variable)
        case .associative(let map):
            if let value = map["0"] {
                return ParamSubject.single(value, set: true, name: name, variable: variable)
            }
            return ParamSubject.single("", set: false, name: name, variable: variable)
        }
    }

    private func parameterSubjectForResolved(_ parameter: BashParameter, resolved: ResolvedVariable, variable: BashVariable,
                                             subscriptText: String) throws -> ParamSubject {
        switch variable.value {
        case .associative(let map):
            let key = try expandAssociativeSubscript(subscriptText)
            if let value = map[key] {
                return ParamSubject.single(value, set: true, name: parameter.name, variable: variable)
            }
            return ParamSubject.single("", set: false, name: parameter.name, variable: variable)
        case .indexed(let elements):
            let indexValue = try evaluateArithmetic(subscriptText)
            var index = Int(indexValue)
            if index < 0 {
                let maximum = elements.keys.max() ?? -1
                index = maximum + 1 + index
                if index < 0 {
                    reportError("\(parameter.name): bad array subscript")
                    return ParamSubject.single("", set: false, name: parameter.name, variable: variable)
                }
            }
            if let value = elements[index] {
                return ParamSubject.single(value, set: true, name: parameter.name, variable: variable)
            }
            return ParamSubject.single("", set: false, name: parameter.name, variable: variable)
        case .scalar(let text):
            let indexValue = try evaluateArithmetic(subscriptText)
            if indexValue == 0 { return ParamSubject.single(text, set: true, name: parameter.name, variable: variable) }
            return ParamSubject.single("", set: false, name: parameter.name, variable: variable)
        }
    }

    private func parseSubscriptExpression(_ text: String) -> String? {
        return text
    }

    func stripQuotes(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            if scalar == "\"" || scalar == "'" { continue }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    func shellFlagsString() -> String {
        var flags = ""
        if state.options.errexit { flags.append("e") }
        if state.options.nounset { flags.append("u") }
        if state.options.xtrace { flags.append("x") }
        if state.verbose { flags.append("v") }
        if state.options.noglob { flags.append("f") }
        if state.options.allexport { flags.append("a") }
        if state.options.noclobber { flags.append("C") }
        if state.options.physical { flags.append("P") }
        if state.options.xtrace || true {
            // order: e h u x? bash shows e,h,u,x,B,c for -eu + defaults
        }
        // Build in bash's order: e, h (hashall), u, x, f, a, b, C, ...
        // Recompute with the ordering bash uses.
        var ordered = ""
        if state.options.errexit { ordered.append("e") }
        if state.options.noglob { ordered.append("f") }
        if state.hashall { ordered.append("h") }
        if state.options.nounset { ordered.append("u") }
        if state.options.xtrace { ordered.append("x") }
        if state.verbose { ordered.append("v") }
        if state.options.allexport { ordered.append("a") }
        if state.options.noclobber { ordered.append("C") }
        if state.options.physical { ordered.append("P") }
        if state.options.braceexpand { ordered.append("B") }
        if state.monitor { ordered.append("m") }
        if state.functrace { ordered.append("T") }
        if state.errtrace { ordered.append("E") }
        if state.keywordMode { ordered.append("k") }
        if state.privileged { ordered.append("p") }
        if state.onecmd { ordered.append("t") }
        if state.notify { ordered.append("b") }
        if state.shellFlagsExtra.contains("c") { ordered.append("c") }
        return ordered
    }

    // MARK: Names, keys, indirect

    func expandParameterNames(prefix: String, expanded: Bool, inQuotes: Bool) throws -> [ParamField] {
        var names = Set<String>()
        for name in state.variables.keys where name.hasPrefix(prefix) && name != "IFS" {
            names.insert(name)
        }
        for scope in state.localScopes {
            for (name, value) in scope where value != nil && name.hasPrefix(prefix) {
                names.insert(name)
            }
        }
        if prefix.isEmpty {
            // bash includes variables only, not functions.
        }
        let sorted = names.sorted { rawBytes(of: $0).lexicographicallyPrecedes(rawBytes(of: $1)) }
        if sorted.isEmpty {
            if expanded {
                return inQuotes ? [] : []
            }
            return [inQuotes ? quotedField("") : unquotedField("")]
        }
        if expanded {
            if inQuotes {
                return sorted.map { quotedField($0) }
            }
            return sorted.map { unquotedField($0) }
        }
        let joined = sorted.joined(separator: ifsFirstCharacter())
        return [inQuotes ? quotedField(joined) : unquotedField(joined)]
    }

    func expandParameterKeys(name: String, expanded: Bool, inQuotes: Bool) throws -> [ParamField] {
        let resolved = try resolveNameref(name)
        guard let variable = resolved.variable else {
            if expanded { return [] }
            return [inQuotes ? quotedField("") : unquotedField("")]
        }
        let entries = arrayEntries(variable)
        let keys = entries.keys
        if keys.isEmpty {
            if expanded { return [] }
            return [inQuotes ? quotedField("") : unquotedField("")]
        }
        if expanded {
            if inQuotes {
                return keys.map { quotedField($0) }
            }
            return keys.map { unquotedField($0) }
        }
        let joined = keys.joined(separator: ifsFirstCharacter())
        return [inQuotes ? quotedField(joined) : unquotedField(joined)]
    }

    func expandIndirect(_ parameter: BashParameter, inQuotes: Bool) throws -> [ParamField] {
        let intermediate: String?
        let intermediateSet: Bool
        if BashText.isName(parameter.name) || parameter.name == "@" || parameter.name == "*" || parameter.name == "#" || parameter.name == "?" || parameter.name == "-" || parameter.name == "$" || parameter.name == "!" || parameter.name.first?.isNumber == true {
            let base = try parameterSubject(BashParameter(name: parameter.name), inQuotes: inQuotes)
            intermediate = base.values.first
            intermediateSet = base.isSet
        } else {
            intermediate = nil
            intermediateSet = false
        }
        guard intermediateSet, let target = intermediate, !target.isEmpty else {
            let display = displayName(for: parameter)
            reportError("\(display): invalid indirect expansion")
            throw BashRuntimeError.fatal(1)
        }
        if (target.count >= 1 && target.allSatisfy({ $0.isNumber })) || ["@", "*", "#", "?", "-", "$", "!"].contains(target) {
            return try expandParameter(BashParameter(name: target), inQuotes: inQuotes)
        }
        guard let parsed = parseNameWithSubscript(target) else {
            reportError("\(target): invalid variable name")
            throw BashRuntimeError.fatal(1)
        }
        let targetParameter = BashParameter(name: parsed.name, index: parsed.index)
        return try expandParameter(targetParameter, inQuotes: inQuotes)
    }

    // MARK: Replacement and transforms

    func substitutePattern(_ value: String, pattern: BashPattern, replacementWord: BashWord,
                           all: Bool, anchorStart: Bool, anchorEnd: Bool) throws -> String {
        let replacementRaw = try expandPartsRaw(replacementWord.parts, inQuotes: false)
        var replacementElems: [ExpandedElem] = []
        for field in replacementRaw.fields {
            replacementElems.append(contentsOf: field.elems)
        }
        let patsub = state.shopts["patsub_replacement"] ?? true

        func replacement(for matched: [Unicode.Scalar]) -> [Unicode.Scalar] {
            var result: [Unicode.Scalar] = []
            for elem in replacementElems {
                if elem.scalar == "&" && elem.active && patsub {
                    result.append(contentsOf: matched)
                } else {
                    result.append(elem.scalar)
                }
            }
            return result
        }

        let input = expansionElements(value)
        let count = input.count

        func longestMatch(at start: Int, limit: Int? = nil) -> Int? {
            let end = limit ?? count
            if end < start { return nil }
            for length in stride(from: end - start, through: 0, by: -1) {
                if pattern.matches(Array(input[start..<(start + length)])) { return length }
            }
            return nil
        }

        // Anchored at start: one match at offset zero.
        if anchorStart {
            guard let length = longestMatch(at: 0) else { return value }
            var result = replacement(for: Array(input[0..<length]))
            result.append(contentsOf: input[length...])
            return expansionString(result)
        }

        // Anchored at end: longest suffix match.
        if anchorEnd {
            var chosen: Int?
            for length in stride(from: count, through: 0, by: -1) {
                if pattern.matches(Array(input[(count - length)...])) { chosen = length; break }
            }
            guard let length = chosen else { return value }
            var result = Array(input[0..<(count - length)])
            result.append(contentsOf: replacement(for: Array(input[(count - length)...])))
            return expansionString(result)
        }

        if !all {
            // First match, longest at the earliest position.
            for start in 0...count {
                if let length = longestMatch(at: start) {
                    var result = Array(input[0..<start])
                    result.append(contentsOf: replacement(for: Array(input[start..<(start + length)])))
                    result.append(contentsOf: input[(start + length)...])
                    return expansionString(result)
                }
            }
            return value
        }

        // Replace all, left to right, skipping past replaced text; an empty match
        // copies one character so the scan always advances.
        var result: [Unicode.Scalar] = []
        var position = 0
        while position <= count {
            if let length = longestMatch(at: position) {
                let matched = Array(input[position..<(position + length)])
                result.append(contentsOf: replacement(for: matched))
                if length == 0 {
                    if position < count { result.append(input[position]) }
                    position += 1
                } else {
                    position += length
                }
            } else {
                if position < count { result.append(input[position]) }
                position += 1
            }
        }
        return expansionString(result)
    }

    func expandTransform(_ parameter: BashParameter, subject: ParamSubject, transform: BashParameterTransform,
                         inQuotes: Bool) throws -> [ParamField] {
        let display = displayName(for: parameter)
        if !subject.isSet && state.options.nounset {
            let messageName = (parameter.index == nil && parameter.name.count >= 1 && parameter.name.allSatisfy({ $0.isNumber })) ? "$\(parameter.name)" : display
            reportError("\(messageName): unbound variable")
            throw BashRuntimeError.fatal(127)
        }
        let values = subject.values
        switch transform {
        case .quote, .quotedPairs, .pairs:
            if subject.isMulti, subject.joined, transform == .quote {
                let joined = values.map { bashQQuote($0) }.joined(separator: ifsFirstCharacter())
                return subjectFields(ParamSubject.single(joined, set: true, name: subject.name, variable: subject.variable), inQuotes: inQuotes)
            }
            if subject.isMulti {
                var quoteFields: [String] = []
                if transform == .quotedPairs || transform == .pairs {
                    if let resolved = try? resolveNameref(parameter.name), let variable = resolved.variable {
                        let entries = arrayEntries(variable)
                        if transform == .quotedPairs {
                            return entries.keys.enumerated().map { pair in
                                let key = bashQQuote(entries.keys[pair.offset])
                                let value = bashQQuote(entries.values[pair.offset])
                                return quotedField("[\(key)]=\(value)")
                            }
                        } else {
                            var keys: [String] = []
                            for (index, key) in entries.keys.enumerated() {
                                keys.append(bashQQuote(key))
                                quoteFields.append(bashQQuote(entries.values[index]))
                            }
                            return (keys + quoteFields).map { quotedField($0) }
                        }
                    }
                }
                for value in values { quoteFields.append(bashQQuote(value)) }
                if inQuotes {
                    return quoteFields.map { quotedField($0) }
                }
                return quoteFields.map { unquotedField($0) }
            }
            let quoted = bashQQuote(values.first ?? "")
            return subjectFields(ParamSubject.single(quoted, set: true, name: subject.name, variable: subject.variable), inQuotes: inQuotes)
        case .escape:
            return mapSubjectValues(subject, inQuotes: inQuotes) { BashANSIEscapes.decode($0) }
        case .uppercase:
            return mapSubjectValues(subject, inQuotes: inQuotes) { self.convertCase($0, upper: true) }
        case .lowercase:
            return mapSubjectValues(subject, inQuotes: inQuotes) { self.convertCase($0, upper: false) }
        case .unsets:
            return mapSubjectValues(subject, inQuotes: inQuotes) { value in
                guard let first = value.unicodeScalars.first else { return value }
                let converted = self.convertCase(String(first), upper: true)
                return converted + String(value.unicodeScalars.dropFirst())
            }
        case .attributes:
            let resolved = try? resolveNameref(parameter.name)
            var letters = ""
            if let variable = resolved?.variable {
                switch variable.value {
                case .indexed: letters += "a"
                case .associative: letters += "A"
                case .scalar: break
                }
                letters += attributeLetters(variable.attributes)
            }
            return subjectFields(ParamSubject.single(letters, set: true, name: subject.name, variable: subject.variable), inQuotes: inQuotes)
        case .assign:
            // `name='value'` or `declare -attrs name='value'` recreating the parameter.
            let value = values.first ?? ""
            var declaration = ""
            var lettersText = ""
            if let resolved = try? resolveNameref(parameter.name), let variable = resolved.variable {
                switch variable.value {
                case .indexed: lettersText += "a"
                case .associative: lettersText += "A"
                case .scalar: break
                }
                lettersText += attributeLetters(variable.attributes)
            }
            if !lettersText.isEmpty {
                declaration = "declare -\(lettersText) \(parameter.name)="
            } else {
                declaration = "\(parameter.name)="
            }
            let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
            return subjectFields(ParamSubject.single(declaration + "'\(escaped)'", set: true, name: subject.name, variable: subject.variable), inQuotes: inQuotes)
        case .prompt:
            return mapSubjectValues(subject, inQuotes: inQuotes) { self.expandPromptString($0) }
        }
    }

    /// `${x@Q}` quoting: bare when safe, otherwise single-quoted.
    func bashQQuote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        var needsQuote = false
        let safe = "_@%+=:,./-".unicodeScalars
        for scalar in value.unicodeScalars {
            if scalar.isASCIILetter || scalar.isASCIIDigit { continue }
            if safe.contains(scalar) { continue }
            needsQuote = true
            break
        }
        if !needsQuote { return value }
        let hasControl = value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        if hasControl {
            return printfQuote(value)
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Quote a value the way `printf %q` does.
    func shellQuoteForTransform(_ value: String) -> String {
        let bytes = rawBytes(of: value)
        if bytes.isEmpty { return "''" }
        var needsAnsiC = false
        var allPrintable = true
        for byte in bytes {
            if byte < 0x20 || byte == 0x7F || byte >= 0x80 {
                allPrintable = false
                if byte < 0x20 || byte == 0x7F { needsAnsiC = true }
            }
        }
        if !allPrintable && !state.utf8Locale {
            needsAnsiC = true
        }
        if state.utf8Locale {
            // Non-ASCII printable characters stay as they are.
            needsAnsiC = bytes.contains { $0 < 0x20 || $0 == 0x7F }
        }
        if needsAnsiC {
            var result = "$'"
            for byte in bytes {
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
            }
            result += "'"
            return result
        }
        // Plain backslash quoting of shell metacharacters.
        var result = ""
        let meta: Set<UInt8> = [0x20, 0x09, 0x0A, 0x22, 0x23, 0x24, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x3B, 0x3C, 0x3D, 0x3E,
                                0x3F, 0x5B, 0x5C, 0x5D, 0x5E, 0x60, 0x7B, 0x7C, 0x7D, 0x21, 0x7E]
        for scalar in value.unicodeScalars {
            if isByteMarker(scalar) {
                let byte = UInt8(scalar.value - 0xF0000 + 0x80)
                result += String(format: "\\%03o", byte)
                continue
            }
            if scalar.value < 128 {
                let byte = UInt8(scalar.value)
                if meta.contains(byte) {
                    if byte == 0x20 || byte == 0x09 || byte == 0x0A {
                        result += "\\" + String(scalar)
                    } else if byte == 0x27 {
                        result += "\\'"
                    } else if byte == 0x3D || byte == 0x23 || byte == 0x7E || byte == 0x3A || byte == 0x2C || byte == 0x25 || byte == 0x40 || byte == 0x2B || byte == 0x2D || byte == 0x2E || byte == 0x2F {
                        result.append(String(scalar))
                    } else {
                        result += "\\" + String(scalar)
                    }
                } else {
                    result.append(String(scalar))
                }
            } else {
                result.append(String(scalar))
            }
        }
        return result
    }

    func declarationText(name: String, variable: BashVariable) -> String {
        var flags = "-"
        var letters = ""
        switch variable.value {
        case .indexed: letters += "a"
        case .associative: letters += "A"
        case .scalar: break
        }
        letters += attributeLetters(variable.attributes)
        if letters.isEmpty { flags = "--" } else { flags = "-" + letters }
        switch variable.value {
        case .scalar(let text):
            return "declare \(flags) \(name)=\(doubleQuoteValue(text))"
        case .indexed(let elements):
            let parts = elements.keys.sorted().map { "[\($0)]=\(doubleQuoteValue(elements[$0]!))" }
            return "declare \(flags) \(name)=(\(parts.joined(separator: " ")))"
        case .associative(let map):
            let keys = map.keys.sorted { rawBytes(of: $0).lexicographicallyPrecedes(rawBytes(of: $1)) }
            let parts = keys.map { "[\($0)]=\(doubleQuoteValue(map[$0]!))" }
            return "declare \(flags) \(name)=(\(parts.joined(separator: " ")) )" .replacingOccurrences(of: " )", with: " )")
        }
    }

    func doubleQuoteValue(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "$": result += "\\$"
            case "`": result += "\\`"
            default: result.unicodeScalars.append(scalar)
            }
        }
        result += "\""
        return result
    }

    func expandPromptString(_ text: String) -> String {
        // Prompt escapes: \u user, \h host (short), \H host, \w cwd (~ for home), \W basename,
        // \$ #/$, \n newline, \\ backslash, \e escape, \[ \] ignored.
        let scalars = Array(text.unicodeScalars)
        var result = ""
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\\", index + 1 < scalars.count {
                let next = scalars[index + 1]
                index += 2
                switch next {
                case "u": result += facts.userName
                case "h":
                    let host = facts.hostName
                    result += host.split(separator: ".").first.map(String.init) ?? host
                case "H": result += facts.hostName
                case "w":
                    let home = scalarString(rawVariable("HOME"))
                    var display = state.directory
                    if let home = home, !home.isEmpty, display.hasPrefix(home) {
                        display = "~" + display.dropFirst(home.count)
                    }
                    result += display
                case "W":
                    let trimmed = state.directory.hasSuffix("/") ? String(state.directory.dropLast()) : state.directory
                    result += (trimmed as NSString).lastPathComponent
                case "$": result += (geteuid() == 0 ? "#" : "$")
                case "n": result += "\n"
                case "r": result += "\r"
                case "e", "E": result += "\u{1B}"
                case "\\": result += "\\"
                case "[", "]": break
                case "t": result += String(Int(Date().timeIntervalSince1970))
                case "d": result += DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .none)
                default:
                    result += "\\" + String(next)
                }
                continue
            }
            result.unicodeScalars.append(scalar)
            index += 1
        }
        return result
    }

    // MARK: Splitting

    enum IFSKind {
        case whitespace
        case nonWhitespace
    }

    func ifsKind(_ scalar: Unicode.Scalar) -> IFSKind? {
        let ifs = expansionElements(ifsValue())
        guard ifs.contains(scalar) else { return nil }
        if scalar == " " || scalar == "\t" || scalar == "\n" {
            return .whitespace
        }
        return .nonWhitespace
    }

    /// Word splitting on IFS. Splitting only applies to characters marked splittable.
    func splitExpandedWord(_ raw: ExpandedWord) -> [[ExpandedElem]] {
        var result: [[ExpandedElem]] = []
        for field in raw.fields {
            let elems = field.elems
            if !elems.contains(where: { $0.split }) {
                if elems.isEmpty {
                    if field.protected { result.append([]) }
                } else {
                    result.append(elems)
                }
                continue
            }
            var current: [ExpandedElem] = []
            var started = field.protected
            var index = 0
            let count = elems.count
            func flush() {
                result.append(current)
                current = []
                started = false
            }
            while index < count {
                let element = elems[index]
                if element.split, let kind = ifsKind(element.scalar) {
                    switch kind {
                    case .whitespace:
                        while index < count, elems[index].split, ifsKind(elems[index].scalar) == .whitespace {
                            index += 1
                        }
                        if index < count, elems[index].split, ifsKind(elems[index].scalar) == .nonWhitespace {
                            index += 1
                            flush()
                        } else if started || !current.isEmpty {
                            flush()
                        }
                    case .nonWhitespace:
                        index += 1
                        flush()
                    }
                    continue
                }
                current.append(element)
                started = true
                index += 1
            }
            if started || !current.isEmpty {
                result.append(current)
            }
        }
        return result
    }
}
