import Foundation

// Declaration builtins: declare/typeset, local, export, readonly, unset.

extension BashInterpreter {

    struct DeclareFlags {
        var array = false
        var associative = false
        var integer = false
        var lowercase = false
        var uppercase = false
        var nameref = false
        var readonly = false
        var exported = false
        var trace = false
        var global = false
        var function = false
        var functionNames = false
        var print = false
        var removeExport = false
        var removeTrace = false
    }

    func declarationLine(name: String, variable: BashVariable?) -> String {
        guard let variable = variable else {
            return "declare -- \(name)"
        }
        var letters = ""
        switch variable.value {
        case .indexed: letters += "a"
        case .associative: letters += "A"
        case .scalar: break
        }
        letters += attributeLetters(variable.attributes)
        let flagText = letters.isEmpty ? "--" : "-" + letters
        switch variable.value {
        case .scalar(let text):
            return "declare \(flagText) \(name)=\(doubleQuoteValue(text))"
        case .indexed(let elements):
            if elements.isEmpty { return "declare \(flagText) \(name)=()" }
            let parts = elements.keys.sorted().map { "[\($0)]=\(doubleQuoteValue(elements[$0]!))" }
            return "declare \(flagText) \(name)=(\(parts.joined(separator: " ")))"
        case .associative(let map):
            if map.isEmpty { return "declare \(flagText) \(name)=()" }
            let keys = map.keys.sorted { rawBytes(of: $0).lexicographicallyPrecedes(rawBytes(of: $1)) }
            let parts = keys.map { "[\($0)]=\(doubleQuoteValue(map[$0]!))" }
            return "declare \(flagText) \(name)=(\(parts.joined(separator: " ")) )"
        }
    }

    func builtinDeclare(_ arguments: [String]) throws -> Int32 {
        return try declareLike(arguments, command: "declare", defaultLocal: !state.localScopes.isEmpty)
    }

    func builtinLocal(_ arguments: [String]) throws -> Int32 {
        guard !state.localScopes.isEmpty else {
            reportBuiltinError("local", "can only be used in a function")
            return 1
        }
        return try declareLike(arguments, command: "local", defaultLocal: true)
    }

    func parseDeclareArguments(_ arguments: [String]) -> (flags: DeclareFlags, names: [String], removeFlags: Set<String>, error: String?, errorStatus: Int32) {
        var flags = DeclareFlags()
        var remove = Set<String>()
        var names: [String] = []
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            if arg == "--" {
                index += 1
                names.append(contentsOf: arguments[index...])
                break
            }
            if arg.hasPrefix("-") || arg.hasPrefix("+") {
                if arg == "-" || arg == "+" {
                    names.append(arg)
                    index += 1
                    continue
                }
                let enable = arg.hasPrefix("-")
                let chars = Array(arg.dropFirst())
                // A flag-looking name (`-p` after -- is handled above); all chars must be flags.
                let validFlags = Set("aAilnrtuxgfFpI")
                guard chars.allSatisfy({ validFlags.contains($0) }) else {
                    if !enable { index += 1; continue }
                    // Treat as a name if it contains '=' or invalid flag characters?
                    if arg.contains("=") || !arg.hasPrefix("-") {
                        names.append(contentsOf: arguments[index...])
                        break
                    }
                    names.append(contentsOf: arguments[index...])
                    break
                }
                for char in chars {
                    switch char {
                    case "a": if enable { flags.array = true } else { remove.insert("a") }
                    case "A": if enable { flags.associative = true } else { remove.insert("A") }
                    case "i": if enable { flags.integer = true } else { remove.insert("i") }
                    case "l": if enable { flags.lowercase = true } else { remove.insert("l") }
                    case "u": if enable { flags.uppercase = true } else { remove.insert("u") }
                    case "n": if enable { flags.nameref = true } else { remove.insert("n") }
                    case "r": if enable { flags.readonly = true } else { remove.insert("r") }
                    case "t": if enable { flags.trace = true } else { remove.insert("t") }
                    case "x": if enable { flags.exported = true } else { flags.removeExport = true; remove.insert("x") }
                    case "g": flags.global = true
                    case "f": flags.function = true
                    case "F": flags.functionNames = true
                    case "p": flags.print = true
                    case "I": break
                    default: break
                    }
                }
                index += 1
                continue
            }
            names.append(contentsOf: arguments[index...])
            break
        }
        return (flags, names, remove, nil, 0)
    }

    func declareLike(_ arguments: [String], command: String, defaultLocal: Bool) throws -> Int32 {
        let parsed = parseDeclareArguments(arguments)
        let flags = parsed.flags
        let names = parsed.names
        let remove = parsed.removeFlags
        let local = defaultLocal && !flags.global
        let global = flags.global

        if flags.function || flags.functionNames {
            if names.isEmpty {
                for name in state.functions.keys.sorted() {
                    if flags.functionNames {
                        write("declare -f \(name)\n", to: 1)
                    } else if let definition = state.functions[name] {
                        write(functionDefinitionText(definition) + "\n", to: 1)
                    }
                }
                return 0
            }
            var status: Int32 = 0
            for name in names {
                if let definition = state.functions[name] {
                    if flags.functionNames {
                        write("declare -f \(name)\n", to: 1)
                    } else {
                        write(functionDefinitionText(definition) + "\n", to: 1)
                    }
                } else {
                    status = 1
                }
            }
            return status
        }

        if flags.print || (names.isEmpty && !flags.array && !flags.associative && !flags.integer && !flags.lowercase
                           && !flags.uppercase && !flags.nameref && !flags.readonly && !flags.exported && !flags.trace) {
            if names.isEmpty {
                if defaultLocal {
                    // `local` with no arguments: list local variables of this function.
                    guard let scope = state.localScopes.last else { return 0 }
                    for name in scope.keys.sorted() {
                        let variable = scope[name] ?? nil
                        if let variable = variable {
                            if flags.readonly && !variable.attributes.contains(.readonly) { continue }
                            if flags.exported && !variable.attributes.contains(.exported) { continue }
                            write(declarationLine(name: name, variable: variable) + "\n", to: 1)
                        } else {
                            write(declarationLine(name: name, variable: nil) + "\n", to: 1)
                        }
                    }
                    return 0
                }
                for name in state.variables.keys.sorted() {
                    guard let variable = state.variables[name] else { continue }
                    if flags.readonly && !variable.attributes.contains(.readonly) { continue }
                    if flags.exported && !variable.attributes.contains(.exported) { continue }
                    write(declarationLine(name: name, variable: variable) + "\n", to: 1)
                }
                return 0
            }
            var status: Int32 = 0
            for name in names {
                let base = parseNameWithSubscript(name)?.name ?? name
                if let variable = rawVariable(base) {
                    if flags.readonly && !variable.attributes.contains(.readonly) {
                        reportBuiltinError(command, "\(name): not found")
                        status = 1
                        continue
                    }
                    if flags.exported && !variable.attributes.contains(.exported) {
                        reportBuiltinError(command, "\(name): not found")
                        status = 1
                        continue
                    }
                    write(declarationLine(name: base, variable: variable) + "\n", to: 1)
                } else {
                    reportBuiltinError(command, "\(name): not found")
                    status = 1
                }
            }
            return status
        }

        var status: Int32 = 0
        for arg in names {
            guard let (nameText, valueText) = splitAssignmentArgument(arg) else { continue }
            guard let parsed = parseNameWithSubscript(nameText), BashText.isName(parsed.name) else {
                reportBuiltinError(command, "`\(arg)': not a valid identifier")
                status = 1
                continue
            }
            let name = parsed.name
            let subscriptText = parsed.index

            // Existing variable (and readonly check).
            if let existing = rawVariable(name), existing.attributes.contains(.readonly) {
                if valueText != nil || flags.nameref && existing.attributes.contains(.nameref) == false {
                    reportBuiltinError(command, "\(name): readonly variable")
                    status = 1
                    continue
                }
            }
            // Conversion checks.
            if let existing = rawVariable(name) {
                if case .indexed = existing.value, flags.associative {
                    reportBuiltinError(command, "\(name): cannot convert indexed to associative array")
                    status = 1
                    continue
                }
                if case .associative = existing.value, flags.array {
                    reportBuiltinError(command, "\(name): cannot convert associative to indexed array")
                    status = 1
                    continue
                }
            }

            // Determine the starting variable in the right scope.
            var existing: BashVariable?
            if local, let scope = state.localScopes.last, let entry = scope[name] {
                existing = entry
            } else if !local {
                existing = rawVariable(name)
            } else if let outer = rawVariable(name) {
                // `local x` shadows an outer variable as unset.
                existing = nil
            }

            if let valueText = valueText, valueText.hasPrefix("(") && valueText.hasSuffix(")"), !flags.nameref {
                var isAssoc = flags.associative
                if case .associative = existing?.value { isAssoc = true }
                var variable = existing ?? BashVariable(value: isAssoc ? .associative([:]) : .indexed([:]))
                if case .scalar = variable.value {
                    variable.value = isAssoc ? .associative([:]) : .indexed([:])
                }
                var attributes = variable.attributes
                if flags.integer { attributes.insert(.integer) }
                if flags.lowercase { attributes.insert(.lowercase) }
                if flags.uppercase { attributes.insert(.uppercase) }
                if flags.exported { attributes.insert(.exported) }
                if flags.readonly { attributes.insert(.readonly) }
                if flags.trace { attributes.insert(.trace) }
                if flags.removeExport { attributes.remove(.exported) }
                variable.attributes = attributes
                writeRawVariableForDeclare(name, variable, local: local, global: global)
                let inner = String(valueText.dropFirst().dropLast())
                do {
                    try assignCompoundArrayTokens(name: name, tokens: splitCompoundTokens(inner), append: false, local: local, global: global)
                } catch let error as BashVariableError {
                    reportError(error.text)
                    status = 1
                } catch let error as BashRuntimeError {
                    if case .fatal = error { throw error }
                    status = 1
                }
                continue
            }

            if flags.array || flags.associative {
                // Array declaration: create or retype.
                var variable = existing ?? BashVariable(value: flags.associative ? .associative([:]) : .indexed([:]))
                if flags.associative {
                    if case .scalar(let old) = variable.value {
                        variable.value = .associative(old.isEmpty ? [:] : ["0": old])
                    } else if case .indexed = variable.value {
                        reportBuiltinError(command, "\(name): cannot convert indexed to associative array")
                        status = 1
                        continue
                    } else if case .associative = variable.value {
                        // keep
                    }
                } else {
                    if case .scalar(let old) = variable.value {
                        variable.value = .indexed(old.isEmpty ? [:] : [0: old])
                    } else if case .associative = variable.value {
                        reportBuiltinError(command, "\(name): cannot convert associative to indexed array")
                        status = 1
                        continue
                    }
                }
                var attributes = variable.attributes
                if flags.integer { attributes.insert(.integer) }
                if flags.lowercase { attributes.insert(.lowercase) }
                if flags.uppercase { attributes.insert(.uppercase) }
                if flags.exported { attributes.insert(.exported) }
                if flags.readonly { attributes.insert(.readonly) }
                if flags.trace { attributes.insert(.trace) }
                if flags.removeExport { attributes.remove(.exported) }
                for key in remove {
                    switch key {
                    case "i": attributes.remove(.integer)
                    case "l": attributes.remove(.lowercase)
                    case "u": attributes.remove(.uppercase)
                    case "r": attributes.remove(.readonly)
                    case "t": attributes.remove(.trace)
                    default: break
                    }
                }
                variable.attributes = attributes
                writeRawVariableForDeclare(name, variable, local: local, global: global)
                if let valueText = valueText {
                    if valueText.hasPrefix("(") && valueText.hasSuffix(")") {
                        // Compound assignment after declare: `declare -A m=([a]=1 ...)`.
                        let inner = String(valueText.dropFirst().dropLast())
                        let tokens = splitCompoundTokens(inner)
                        try assignCompoundArrayTokens(name: name, tokens: tokens, append: false, local: local, global: global)
                    } else if !valueText.isEmpty {
                        // Scalar value into array element 0.
                        do {
                            try assignScalar(name, valueText)
                        } catch let error as BashVariableError {
                            reportError(error.text)
                            status = 1
                        }
                    }
                }
                if subscriptText != nil { _ = subscriptText }
                continue
            }

            if flags.nameref {
                if let valueText = valueText, valueText == name {
                    reportBuiltinError(command, "\(name): nameref variable self references not allowed")
                    status = 1
                    continue
                }
                var variable = existing ?? BashVariable(value: .scalar(""))
                variable.attributes.insert(.nameref)
                if flags.exported { variable.attributes.insert(.exported) }
                if flags.readonly { variable.attributes.insert(.readonly) }
                if let valueText = valueText {
                    variable.value = .scalar(valueText)
                }
                writeRawVariableForDeclare(name, variable, local: local, global: global)
                continue
            }

            if defaultLocal && valueText == nil && existing == nil {
                // `local x`: declared local but unset.
                writeLocalVariable(name, nil)
                continue
            }

            var variable = existing ?? BashVariable(value: .scalar(""))
            var attributes = variable.attributes
            if flags.integer { attributes.insert(.integer) }
            if flags.lowercase { attributes.insert(.lowercase) }
            if flags.uppercase { attributes.insert(.uppercase) }
            if flags.exported { attributes.insert(.exported) }
            if flags.readonly { attributes.insert(.readonly) }
            if flags.trace { attributes.insert(.trace) }
            if flags.removeExport { attributes.remove(.exported) }
            for key in remove {
                switch key {
                case "i": attributes.remove(.integer)
                case "l": attributes.remove(.lowercase)
                case "u": attributes.remove(.uppercase)
                case "r": attributes.remove(.readonly)
                case "t": attributes.remove(.trace)
                default: break
                }
            }
            variable.attributes = attributes
            if let valueText = valueText {
                let value: String
                if let subscriptText = subscriptText {
                    // Element assignment on a declared variable.
                    writeRawVariableForDeclare(name, variable, local: local, global: global)
                    do {
                        try assignElementInternal(name, subscriptText: subscriptText, value: valueText, append: false,
                                                  local: local, global: global, forceAssociative: flags.associative ? true : nil)
                    } catch let error as BashVariableError {
                        reportError(error.text)
                        status = 1
                    } catch let error as BashRuntimeError {
                        if case .fatal = error { throw error }
                        status = 1
                    }
                    continue
                }
                if variable.attributes.contains(.integer) {
                    // Evaluate before storing so `n="n+5"` sees the old value.
                    writeRawVariableForDeclare(name, variable, local: local, global: global)
                    do {
                        let evaluated = try evaluateArithmetic(valueText)
                        value = String(evaluated)
                    } catch let failure as BashArithmeticFailure {
                        reportError(failure.formatted(expression: valueText))
                        status = 1
                        continue
                    } catch let error as BashVariableError {
                        reportError(error.text)
                        status = 1
                        continue
                    }
                } else {
                    value = transformValueForAttributes(valueText, attributes: variable.attributes)
                }
                variable.value = .scalar(value)
                writeRawVariableForDeclare(name, variable, local: local, global: global)
            } else {
                writeRawVariableForDeclare(name, variable, local: local, global: global)
            }
        }
        return status
    }

    func writeRawVariableForDeclare(_ name: String, _ variable: BashVariable?, local: Bool, global: Bool) {
        if global {
            state.variables[name] = variable
        } else if local && !state.localScopes.isEmpty {
            state.localScopes[state.localScopes.count - 1][name] = variable
        } else {
            writeRawVariable(name, variable)
        }
    }

    func splitAssignmentArgument(_ arg: String) -> (name: String, value: String?)? {
        if let equals = arg.firstIndex(of: "=") {
            var name = String(arg[..<equals])
            if name.hasSuffix("+") { name = String(name.dropLast()) }
            let value = String(arg[arg.index(after: equals)...])
            return (name, value)
        }
        return (arg, nil)
    }

    /// Split the inside of `( ... )` into element tokens, respecting quotes and
    /// backslash escapes (the shell already removed them in declare arguments, so
    /// this is used for the already-expanded token list).
    func splitCompoundTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        for scalar in text.unicodeScalars {
            if escaped {
                current.unicodeScalars.append(scalar)
                escaped = false
                continue
            }
            switch scalar {
            case "\\" where !inSingle:
                escaped = true
            case "'" where !inDouble:
                inSingle.toggle()
            case "\"" where !inSingle:
                inDouble.toggle()
            case " ", "\t", "\n" where !inSingle && !inDouble:
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            default:
                current.unicodeScalars.append(scalar)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    func assignCompoundArrayTokens(name: String, tokens: [String], append: Bool, local: Bool, global: Bool) throws {
        var variable = (global ? state.variables[name] : rawVariable(name)) ?? BashVariable(value: .indexed([:]))
        if variable.attributes.contains(.readonly) {
            throw BashVariableError.readonly(name)
        }
        var isAssoc = false
        switch variable.value {
        case .associative: isAssoc = true
        case .indexed: isAssoc = false
        case .scalar(let old):
            if variable.attributes.contains(.nameref) {
                isAssoc = false
            } else if state.variables[name] != nil, case .associative = state.variables[name]!.value {
                isAssoc = true
            } else {
                variable.value = .indexed([:])
                _ = old
            }
        }
        if append {
            // Keep existing elements.
        } else if isAssoc {
            variable.value = .associative([:])
        } else {
            variable.value = .indexed([:])
        }
        var indexed: [Int: String] = [:]
        var assoc: [String: String] = [:]
        if case .indexed(let existing) = variable.value { indexed = existing }
        if case .associative(let existing) = variable.value { assoc = existing }
        var nextIndex = (indexed.keys.max() ?? -1) + 1

        for token in tokens {
            if token.hasPrefix("["), let close = token.firstIndex(of: "]"), close < token.index(before: token.endIndex),
               token[token.index(after: close)] == "=" {
                let keyText = String(token[token.index(after: token.startIndex)..<close])
                let value = String(token[token.index(after: token.index(after: close))...])
                let finalValue = transformValueForAttributes(value, attributes: variable.attributes)
                if isAssoc {
                    let key = try expandAssociativeSubscript(keyText)
                    assoc[key] = finalValue
                } else {
                    let indexValue = try evaluateArithmetic(keyText)
                    var index = Int(indexValue)
                    if index < 0 {
                        index = (indexed.keys.max() ?? -1) + 1 + index
                        if index < 0 { index = 0 }
                    }
                    indexed[index] = finalValue
                    nextIndex = max(nextIndex, index + 1)
                }
            } else {
                let finalValue = transformValueForAttributes(token, attributes: variable.attributes)
                if isAssoc {
                    // A bare value in an associative compound assignment is an error in bash;
                    // store it under its index as a fallback.
                    assoc[token] = ""
                } else {
                    indexed[nextIndex] = finalValue
                    nextIndex += 1
                }
            }
        }
        if isAssoc {
            variable.value = .associative(assoc)
        } else {
            variable.value = .indexed(indexed)
        }
        writeRawVariableForDeclare(name, variable, local: local, global: global)
    }

    // MARK: - export / readonly

    func builtinExport(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var printMode = false
        var removeExport = false
        var functionMode = false
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; break }
            if arg.hasPrefix("-") && arg.count > 1 {
                var valid = true
                for char in arg.dropFirst() {
                    switch char {
                    case "p": printMode = true
                    case "n": removeExport = true
                    case "f": functionMode = true
                    default: valid = false
                    }
                }
                if valid {
                    index += 1
                    continue
                }
            }
            break
        }
        let names = Array(args[index...])
        if functionMode {
            for name in names {
                if removeExport { state.exportedFunctions.remove(name) } else { state.exportedFunctions.insert(name) }
            }
            return 0
        }
        if names.isEmpty || printMode && names.isEmpty {
            for name in state.variables.keys.sorted() {
                guard let variable = state.variables[name], variable.attributes.contains(.exported) else { continue }
                write(declarationLine(name: name, variable: variable) + "\n", to: 1)
            }
            return 0
        }
        var status: Int32 = 0
        for arg in names {
            guard let (nameText, valueText) = splitAssignmentArgument(arg) else { continue }
            guard BashText.isName(nameText) else {
                reportBuiltinError("export", "`\(arg)': not a valid identifier")
                status = 1
                continue
            }
            if removeExport {
                if let valueText = valueText {
                    do { try assignScalar(nameText, valueText) } catch let error as BashVariableError {
                        reportError(error.text); status = 1; continue
                    } catch { status = 1; continue }
                }
                if var variable = rawVariable(nameText) {
                    variable.attributes.remove(.exported)
                    writeRawVariable(nameText, variable)
                }
                continue
            }
            if let valueText = valueText {
                if let variable = rawVariable(nameText), variable.attributes.contains(.readonly) {
                    reportError("\(nameText): readonly variable")
                    status = 1
                    continue
                }
                do {
                    try assignScalar(nameText, valueText)
                } catch let error as BashVariableError {
                    reportError(error.text)
                    status = 1
                    continue
                } catch let error as BashRuntimeError {
                    if case .fatal = error { throw error }
                    status = 1
                    continue
                }
            }
            if var variable = rawVariable(nameText) {
                variable.attributes.insert(.exported)
                writeRawVariable(nameText, variable)
            } else {
                state.variables[nameText] = BashVariable(value: .scalar(""), attributes: .exported)
            }
        }
        return status
    }

    func builtinReadonly(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var printMode = false
        var functionMode = false
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; break }
            if arg.hasPrefix("-") && arg.count > 1 {
                var valid = true
                for char in arg.dropFirst() {
                    switch char {
                    case "p": printMode = true
                    case "f": functionMode = true
                    default: valid = false
                    }
                }
                if valid { index += 1; continue }
            }
            break
        }
        let names = Array(args[index...])
        if functionMode {
            for name in names {
                if let definition = state.functions[name] {
                    state.functions[name] = definition
                }
            }
            return 0
        }
        if names.isEmpty {
            for name in state.variables.keys.sorted() {
                guard let variable = state.variables[name], variable.attributes.contains(.readonly) else { continue }
                write(declarationLine(name: name, variable: variable) + "\n", to: 1)
            }
            return 0
        }
        var status: Int32 = 0
        for arg in names {
            guard let (nameText, valueText) = splitAssignmentArgument(arg) else { continue }
            guard BashText.isName(nameText) else {
                reportBuiltinError("readonly", "`\(arg)': not a valid identifier")
                status = 1
                continue
            }
            if let variable = rawVariable(nameText), variable.attributes.contains(.readonly) {
                if valueText != nil {
                    reportError("\(nameText): readonly variable")
                    status = 1
                }
                continue
            }
            if let valueText = valueText {
                do {
                    try assignScalar(nameText, valueText)
                } catch let error as BashVariableError {
                    reportError(error.text)
                    status = 1
                    continue
                } catch let error as BashRuntimeError {
                    if case .fatal = error { throw error }
                    status = 1
                    continue
                }
            }
            if var variable = rawVariable(nameText) {
                variable.attributes.insert(.readonly)
                writeRawVariable(nameText, variable)
            } else {
                state.variables[nameText] = BashVariable(value: .scalar(""), attributes: .readonly)
            }
        }
        return status
    }

    // MARK: - unset

    func builtinUnset(_ arguments: [String]) throws -> Int32 {
        var args = arguments
        var mode: Character = "v"
        var explicit = false
        var namerefOnly = false
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--" { index += 1; break }
            if arg.hasPrefix("-") && arg.count > 1 {
                var valid = true
                for char in arg.dropFirst() {
                    switch char {
                    case "v": mode = "v"; explicit = true
                    case "f": mode = "f"; explicit = true
                    case "n": namerefOnly = true
                    default: valid = false
                    }
                }
                if valid { index += 1; continue }
            }
            break
        }
        let names = Array(args[index...])
        var status: Int32 = 0
        for name in names {
            if mode == "f" {
                if state.functions.removeValue(forKey: name) == nil {
                    // unsetting a missing function is not an error
                }
                continue
            }
            // Positional and special parameters are silently ignored.
            if name.count >= 1, name.allSatisfy({ $0.isNumber }) { continue }
            if ["@", "*", "#", "?", "-", "$", "!"].contains(name) { continue }
            let parsed = parseNameWithSubscript(name)
            if parsed == nil && !BashText.isName(name) {
                // Invalid identifier: bash ignores it.
                continue
            }
            let baseName = parsed?.name ?? name
            if let variable = rawVariable(baseName), variable.attributes.contains(.readonly) {
                reportBuiltinError("unset", "\(baseName): cannot unset: readonly variable")
                status = 1
                continue
            }
            if !explicit {
                // Without -v/-f: unset variable if it exists, otherwise function.
                let variableExists = rawVariable(baseName) != nil || hasLocalBinding(baseName)
                if variableExists {
                    do {
                        try unsetVariable(name, followNameref: !namerefOnly)
                    } catch let error as BashVariableError {
                        reportBuiltinError("unset", error.text)
                        status = 1
                    }
                } else if state.functions.removeValue(forKey: baseName) != nil {
                    continue
                }
                continue
            }
            do {
                try unsetVariable(name, followNameref: !namerefOnly)
            } catch let error as BashVariableError {
                reportBuiltinError("unset", error.text)
                status = 1
            }
        }
        return status
    }
}
