import Foundation

// Variable storage and resolution: local scopes, namerefs, attributes and arrays.

struct ResolvedVariable {
    var name: String
    var fixedSubscript: String?
    var variable: BashVariable?
}

extension BashInterpreter {

    // MARK: - Local scopes and raw storage

    /// Look up a variable without following namerefs. A name declared local but unset
    /// shadows the global one.
    func rawVariable(_ name: String) -> BashVariable? {
        for scope in state.localScopes.reversed() {
            if let entry = scope[name] {
                return entry
            }
        }
        return state.variables[name]
    }

    func hasLocalBinding(_ name: String) -> Bool {
        for scope in state.localScopes.reversed() {
            if scope[name] != nil { return true }
        }
        return false
    }

    /// Write a raw variable, updating the nearest existing local binding or the global.
    func writeRawVariable(_ name: String, _ variable: BashVariable?) {
        for index in stride(from: state.localScopes.count - 1, through: 0, by: -1) {
            if state.localScopes[index][name] != nil {
                state.localScopes[index][name] = variable
                return
            }
        }
        state.variables[name] = variable
    }

    /// Declare or assign in the current function's local scope.
    func writeLocalVariable(_ name: String, _ variable: BashVariable?) {
        guard !state.localScopes.isEmpty else {
            state.variables[name] = variable
            return
        }
        state.localScopes[state.localScopes.count - 1][name] = variable
    }

    /// Assign a variable created by `declare`/`local` in the right scope.
    func writeScopedVariable(_ name: String, _ variable: BashVariable?, local: Bool, global: Bool) {
        if local {
            writeLocalVariable(name, variable)
        } else if global {
            state.variables[name] = variable
        } else {
            writeRawVariable(name, variable)
        }
    }

    func removeRawVariable(_ name: String) {
        for index in stride(from: state.localScopes.count - 1, through: 0, by: -1) {
            if state.localScopes[index][name] != nil {
                state.localScopes[index][name] = nil
                return
            }
        }
        state.variables.removeValue(forKey: name)
    }

    // MARK: - Names and subscripts

    func parseNameWithSubscript(_ text: String) -> (name: String, index: String?)? {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.first, first.isNameStarter else { return nil }
        var index = 1
        while index < scalars.count, scalars[index].isNameCharacter { index += 1 }
        let name = String(String.UnicodeScalarView(scalars[0..<index]))
        if index == scalars.count { return (name, nil) }
        guard scalars[index] == "[", scalars.last == "]" else { return nil }
        // Only one subscript is allowed.
        var depth = 0
        for position in index..<scalars.count {
            let scalar = scalars[position]
            if scalar == "[" { depth += 1 }
            else if scalar == "]" {
                depth -= 1
                if depth == 0 && position != scalars.count - 1 { return nil }
            }
        }
        guard depth == 0 else { return nil }
        let indexText = String(String.UnicodeScalarView(scalars[(index + 1)..<(scalars.count - 1)]))
        return (name, indexText)
    }

    /// Follow nameref chains to the effective variable name.
    func resolveNameref(_ name: String) throws -> ResolvedVariable {
        var current = name
        var fixedSubscript: String?
        var seen = Set<String>()
        while let variable = rawVariable(current), variable.attributes.contains(.nameref) {
            if seen.contains(current) {
                throw BashVariableError.message("\(name): circular name reference")
            }
            seen.insert(current)
            if seen.count > 32 {
                throw BashVariableError.message("\(name): circular name reference")
            }
            let target = scalarString(variable) ?? ""
            if target.isEmpty {
                return ResolvedVariable(name: current, fixedSubscript: fixedSubscript, variable: nil)
            }
            guard let parsed = parseNameWithSubscript(target) else {
                return ResolvedVariable(name: current, fixedSubscript: fixedSubscript, variable: nil)
            }
            current = parsed.name
            if let sub = parsed.index {
                fixedSubscript = sub
            }
        }
        return ResolvedVariable(name: current, fixedSubscript: fixedSubscript, variable: rawVariable(current))
    }

    /// Case conversion honouring the locale (ASCII only in C, Unicode in UTF-8).
    func convertCase(_ text: String, upper: Bool) -> String {
        if !state.utf8Locale {
            var scalars: [Unicode.Scalar] = []
            for scalar in text.unicodeScalars {
                if scalar.value < 128 {
                    if upper, scalar.value >= 97, scalar.value <= 122 {
                        scalars.append(Unicode.Scalar(scalar.value - 32)!)
                    } else if !upper, scalar.value >= 65, scalar.value <= 90 {
                        scalars.append(Unicode.Scalar(scalar.value + 32)!)
                    } else {
                        scalars.append(scalar)
                    }
                } else {
                    scalars.append(scalar)
                }
            }
            return stringFromScalars(scalars)
        }
        var result = ""
        for scalar in text.unicodeScalars {
            let piece = String(scalar)
            result += upper ? piece.uppercased() : piece.lowercased()
        }
        return result
    }

    func transformValueForAttributes(_ value: String, attributes: BashVariable.Attribute) -> String {
        if attributes.contains(.uppercase) {
            return convertCase(value, upper: true)
        }
        if attributes.contains(.lowercase) {
            return convertCase(value, upper: false)
        }
        return value
    }

    // MARK: - Assignment

    /// Assign `value` to `name` (which may carry a subscript). `local`/`global` direct
    /// the write for `declare`-like builtins.
    func assignScalar(_ nameText: String, _ value: String, append: Bool = false, local: Bool = false,
                      global: Bool = false, sub: String? = nil) throws {
        var name = nameText
        var subscriptText = sub
        if subscriptText == nil, let parsed = parseNameWithSubscript(nameText) {
            name = parsed.name
            subscriptText = parsed.index
        }

        // Special dynamic variables.
        if subscriptText == nil && !BashText.isName(name) {
            // Positional and special parameters cannot be assigned.
            if !name.isEmpty {
                throw BashVariableError.message("\(name): cannot assign in this way")
            }
            throw BashVariableError.invalidName(nameText)
        }
        if subscriptText == nil && handleSpecialAssignment(name: name, value: value, append: append) {
            return
        }

        let resolved = try resolveNameref(name)
        let effectiveName = resolved.name
        let effectiveSubscript = subscriptText ?? resolved.fixedSubscript

        if let variable = rawVariable(effectiveName), variable.attributes.contains(.readonly) {
            throw BashVariableError.readonly(effectiveName)
        }

        if let sub = effectiveSubscript {
            try assignElementInternal(effectiveName, subscriptText: sub, value: value, append: append, local: local, global: global)
            return
        }

        var variable = rawVariable(effectiveName)
        if variable == nil {
            variable = BashVariable(value: .scalar(""))
        }
        var attributes = variable!.attributes
        // A nameref target may itself have attributes.
        var finalValue = value
        if attributes.contains(.integer) {
            let currentForEval = scalarString(variable)
            let evaluated: Int64
            do {
                evaluated = try evaluateArithmetic(value)
            } catch let failure as BashArithmeticFailure {
                _ = currentForEval
                reportError(failure.formatted(expression: value))
                throw BashRuntimeError.status(1)
            }
            finalValue = String(evaluated)
        }
        finalValue = transformValueForAttributes(finalValue, attributes: attributes)

        switch variable!.value {
        case .scalar(let old):
            if append && !attributes.contains(.integer) {
                finalValue = old + finalValue
            }
            variable!.value = .scalar(finalValue)
        case .indexed(var elements):
            if append && !attributes.contains(.integer) {
                // `a+=x` appends the value as a new element when the value is scalar.
                let next = (elements.keys.max() ?? -1) + 1
                elements[next] = finalValue
                variable!.value = .indexed(elements)
            } else {
                elements[0] = finalValue
                variable!.value = .indexed(elements)
            }
        case .associative(var map):
            let key = "0"
            if append && !attributes.contains(.integer) {
                map[key] = (map[key] ?? "") + finalValue
            } else {
                map[key] = finalValue
            }
            variable!.value = .associative(map)
        }
        attributes.remove(.nameref)
        variable!.attributes = attributes
        if state.options.allexport && !attributes.contains(.readonly) {
            // allexport is applied below for new/assigned variables
        }
        if state.options.allexport {
            variable!.attributes.insert(.exported)
        }
        variable!.attributes = attributes.union(variable!.attributes)
        writeScopedVariable(effectiveName, variable, local: local, global: global)
        if effectiveName == "PATH" && global == false {
            state.hashTable.removeAll()
        }
        if effectiveName == "GLOBIGNORE" {
            updateGlobIgnore()
        }
    }

    func handleSpecialAssignment(name: String, value: String, append: Bool) -> Bool {
        switch name {
        case "RANDOM":
            let seed = UInt64(bitPattern: Int64(value) ?? 0)
            state.random = BashRandom(seed: seed ^ 0x9E3779B97F4A7C15)
            return true
        case "SECONDS":
            let seconds = Int(value) ?? 0
            state.secondsStart = Date().addingTimeInterval(-Double(seconds))
            return true
        default:
            return false
        }
    }

    func updateGlobIgnore() {
        if let text = scalarString(rawVariable("GLOBIGNORE")), !text.isEmpty {
            state.globIgnore = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        } else {
            state.globIgnore = []
        }
    }

    func assignElementInternal(_ name: String, subscriptText: String, value: String, append: Bool,
                               local: Bool, global: Bool, forceAssociative: Bool? = nil) throws {
        var variable = rawVariable(name)
        if variable == nil {
            variable = BashVariable(value: forceAssociative == true ? .associative([:]) : .indexed([:]))
            writeScopedVariable(name, variable, local: local, global: global)
        }
        let isAssoc: Bool
        switch variable!.value {
        case .associative: isAssoc = true
        case .scalar:
            // Converting a scalar to an array: element 0 keeps the old value.
            if forceAssociative == true {
                variable!.value = .associative([:])
                isAssoc = true
            } else {
                variable!.value = .indexed([0: scalarString(variable) ?? ""])
                isAssoc = false
            }
        case .indexed:
            isAssoc = false
        }
        var attributes = variable!.attributes
        if attributes.contains(.readonly) {
            throw BashVariableError.readonly(name)
        }
        var finalValue = value
        if isAssoc {
            let key = try expandAssociativeSubscript(subscriptText)
            var map: [String: String]
            if case .associative(let existing) = variable!.value { map = existing } else { map = [:] }
            if attributes.contains(.integer) {
                do {
                    let evaluated = try evaluateArithmetic(value)
                    finalValue = String(evaluated)
                } catch let failure as BashArithmeticFailure {
                    reportError(failure.formatted(expression: value))
                    throw BashRuntimeError.status(1)
                }
            }
            finalValue = transformValueForAttributes(finalValue, attributes: attributes)
            if append {
                if attributes.contains(.integer) {
                    let old = Int64(map[key] ?? "0") ?? 0
                    map[key] = String(old &+ (Int64(finalValue) ?? 0))
                } else {
                    map[key] = (map[key] ?? "") + finalValue
                }
            } else {
                map[key] = finalValue
            }
            variable!.value = .associative(map)
        } else {
            let indexValue: Int64
            do {
                indexValue = try evaluateArithmetic(subscriptText)
            } catch let failure as BashArithmeticFailure {
                reportError(failure.formatted(expression: subscriptText))
                throw BashRuntimeError.fatal(1)
            } catch let variableError as BashVariableError {
                reportError(variableError.text)
                throw BashRuntimeError.fatal(1)
            }
            var elements: [Int: String]
            if case .indexed(let existing) = variable!.value { elements = existing } else { elements = [:] }
            var index = Int(indexValue)
            if index < 0 {
                let maximum = elements.keys.max() ?? -1
                index = maximum + 1 + index
                if index < 0 {
                    reportError("\(name): bad array subscript")
                    throw BashRuntimeError.status(1)
                }
            }
            if attributes.contains(.integer) {
                do {
                    let evaluated = try evaluateArithmetic(value)
                    finalValue = String(evaluated)
                } catch let failure as BashArithmeticFailure {
                    reportError(failure.formatted(expression: value))
                    throw BashRuntimeError.status(1)
                }
            }
            finalValue = transformValueForAttributes(finalValue, attributes: attributes)
            if append {
                if attributes.contains(.integer) {
                    let old = Int64(elements[index] ?? "0") ?? 0
                    elements[index] = String(old &+ (Int64(finalValue) ?? 0))
                } else {
                    elements[index] = (elements[index] ?? "") + finalValue
                }
            } else {
                elements[index] = finalValue
            }
            variable!.value = .indexed(elements)
        }
        attributes.remove(.nameref)
        variable!.attributes = attributes
        if state.options.allexport { variable!.attributes.insert(.exported) }
        writeScopedVariable(name, variable, local: local, global: global)
    }

    /// Unset a variable (following namerefs unless `followNameref` is false).
    func unsetVariable(_ nameText: String, followNameref: Bool = true) throws {
        if !followNameref {
            if hasLocalBinding(nameText) {
                for index in stride(from: state.localScopes.count - 1, through: 0, by: -1) {
                    if state.localScopes[index][nameText] != nil {
                        state.localScopes[index][nameText] = nil
                        return
                    }
                }
            }
            state.variables.removeValue(forKey: nameText)
            return
        }
        let parsed = parseNameWithSubscript(nameText)
        let baseName = parsed?.name ?? nameText
        if let variable = rawVariable(baseName) {
            if variable.attributes.contains(.readonly) {
                throw BashVariableError.message("\(baseName): cannot unset: readonly variable")
            }
            if parsed?.index != nil {
                let resolved = try resolveNameref(baseName)
                var target = rawVariable(resolved.name)
                if let subscriptText = parsed?.index, var variable = target {
                    if variable.attributes.contains(.readonly) { throw BashVariableError.message("\(resolved.name): cannot unset: readonly variable") }
                    switch variable.value {
                    case .indexed(var elements):
                        let index = Int((try? evaluateArithmetic(subscriptText)) ?? 0)
                        var realIndex = index
                        if realIndex < 0 { realIndex = (elements.keys.max() ?? -1) + 1 + realIndex }
                        elements.removeValue(forKey: realIndex)
                        variable.value = .indexed(elements)
                    case .associative(var map):
                        let key = (try? expandAssociativeSubscript(subscriptText)) ?? subscriptText
                        map.removeValue(forKey: key)
                        variable.value = .associative(map)
                    case .scalar:
                        break
                    }
                    target = variable
                    writeRawVariable(resolved.name, target)
                }
                return
            }
            // Follow namerefs: unset the target, not the reference.
            let resolved = try resolveNameref(baseName)
            if resolved.name != baseName || resolved.fixedSubscript == nil {
                if let target = rawVariable(resolved.name), target.attributes.contains(.readonly) {
                    throw BashVariableError.message("\(resolved.name): cannot unset: readonly variable")
                }
                if hasLocalBinding(resolved.name) {
                    for index in stride(from: state.localScopes.count - 1, through: 0, by: -1) {
                        if state.localScopes[index][resolved.name] != nil {
                            state.localScopes[index][resolved.name] = nil
                            return
                        }
                    }
                }
                state.variables.removeValue(forKey: resolved.name)
                return
            }
            removeRawVariable(baseName)
        }
    }

    // MARK: - Export environment

    func exportedEnvironment(extra: [String: String] = [:], extraOrder: [String]? = nil, includeAll: Bool = false) -> [String] {
        var environment: [String: String] = [:]
        for (name, variable) in state.variables {
            guard variable.attributes.contains(.exported) || includeAll else { continue }
            guard let value = scalarString(variable) else { continue }
            guard state.utf8Locale ? true : true else { continue }
            environment[name] = normalString(value)
        }
        // Locals marked exported also count.
        for scope in state.localScopes {
            for (name, variable) in scope {
                guard let variable = variable, variable.attributes.contains(.exported) else { continue }
                guard let value = scalarString(variable) else { continue }
                environment[name] = normalString(value)
            }
        }
        if let ifs = scalarString(rawVariable("IFS")), !environment.keys.contains("IFS") {
            // bash does not export IFS automatically; nothing to do
            _ = ifs
        }
        for (name, value) in extra {
            environment[name] = normalString(value)
        }
        let baseNames = environment.keys.filter { extra[$0] == nil }.sorted()
        let extraNames = Array((extraOrder ?? extra.keys.sorted(by: >)).reversed()).filter { extra[$0] != nil }
        return (baseNames + extraNames).map { "\($0)=\(environment[$0]!)" }
    }

    /// Attribute letters for `declare -p` / `@a`.
    func attributeLetters(_ attributes: BashVariable.Attribute) -> String {
        var letters = ""
        if attributes.contains(.integer) { letters += "i" }
        if attributes.contains(.lowercase) { letters += "l" }
        if attributes.contains(.uppercase) { letters += "u" }
        if attributes.contains(.nameref) { letters += "n" }
        if attributes.contains(.readonly) { letters += "r" }
        if attributes.contains(.trace) { letters += "t" }
        if attributes.contains(.exported) { letters += "x" }
        return letters
    }
}
