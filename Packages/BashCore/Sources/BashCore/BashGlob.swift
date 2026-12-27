import Foundation

// Pathname expansion (globbing): matches a split field carrying per-character
// "active" flags against the file system, component by component.

extension BashInterpreter {

    func patternChars(fromElems elems: [ExpandedElem]) -> [BashPatternChar] {
        return elems.map { BashPatternChar(value: $0.scalar, active: $0.active) }
    }

    func compileWordPattern(_ word: BashWord) throws -> BashPattern {
        let raw = try expandPartsRaw(word.parts, inQuotes: false)
        var elems: [ExpandedElem] = []
        for field in raw.fields { elems.append(contentsOf: field.elems) }
        let chars = patternChars(fromElems: elems)
        return BashPattern(chars: chars, extglob: state.options.extglob, nocase: state.options.nocasematch)
    }

    /// Compile a pattern word for `[[ == ]]`, where extglob is always recognised, and
    /// `nocasematch` controls case folding.
    func compileConditionalPattern(_ word: BashWord) throws -> BashPattern {
        let raw = try expandPartsRaw(word.parts, inQuotes: false)
        var elems: [ExpandedElem] = []
        for field in raw.fields { elems.append(contentsOf: field.elems) }
        let chars = patternChars(fromElems: elems)
        return BashPattern(chars: chars, extglob: true, nocase: state.options.nocasematch)
    }

    func globIgnorePatterns() -> [BashPattern] {
        guard let text = scalarString(rawVariable("GLOBIGNORE")), !text.isEmpty else { return [] }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        return parts.filter { !$0.isEmpty }.map { part in
            BashPattern(chars: BashPattern.characters(of: part, active: true, utf8: state.utf8Locale),
                        extglob: state.options.extglob, nocase: false)
        }
    }

    var dotglobEnabled: Bool {
        if state.shopts["dotglob"] ?? false { return true }
        if let text = scalarString(rawVariable("GLOBIGNORE")), !text.isEmpty { return true }
        return false
    }

    func expandPathname(_ elems: [ExpandedElem], original: String? = nil) throws -> [String] {
        let originalText = original ?? expansionString(elems.map { $0.scalar })
        let chars = patternChars(fromElems: elems)
        let whole = BashPattern(chars: chars, extglob: state.options.extglob, nocase: false)
        guard whole.hasMagic else { return [originalText] }

        // Split into components at slashes.
        var components: [[ExpandedElem]] = []
        var current: [ExpandedElem] = []
        var leadingSlash = false
        var trailingSlash = false
        for (offset, element) in elems.enumerated() {
            if element.scalar == "/" {
                if current.isEmpty {
                    if offset == 0 { leadingSlash = true }
                    continue
                }
                components.append(current)
                current = []
            } else {
                current.append(element)
            }
        }
        if !current.isEmpty {
            components.append(current)
        } else if let last = elems.last, last.scalar == "/", !elems.isEmpty {
            trailingSlash = true
        }
        guard !components.isEmpty else { return [originalText] }

        let startDisplay = leadingSlash ? "/" : ""
        let startFS = leadingSlash ? "/" : normalString(state.directory)
        var results: [String] = []
        try walkGlob(components: components, index: 0, display: startDisplay, fsPath: startFS,
                     trailingSlash: trailingSlash, results: &results)

        // Remove duplicates and filter GLOBIGNORE.
        var unique = Array(Set(results))
        let ignorePatterns = globIgnorePatterns()
        if !ignorePatterns.isEmpty {
            unique = unique.filter { candidate in
                let elements = expansionElements(candidate)
                for pattern in ignorePatterns where pattern.matches(elements) {
                    return false
                }
                return true
            }
        }
        unique.sort { rawBytes(of: $0).lexicographicallyPrecedes(rawBytes(of: $1)) }

        if unique.isEmpty {
            if state.options.nullglob { return [] }
            if state.options.failglob {
                reportError("no match: \(originalText)")
                throw BashRuntimeError.fatal(1)
            }
            return [originalText]
        }
        return unique
    }

    private func joinGlobPath(_ base: String, _ name: String) -> String {
        if base.isEmpty { return name }
        if base == "/" { return "/" + name }
        return base + "/" + name
    }

    private func walkGlob(components: [[ExpandedElem]], index: Int, display: String, fsPath: String,
                          trailingSlash: Bool, results: inout [String]) throws {
        if index == components.count {
            if trailingSlash {
                if filesystem.isDirectory(fsPath) {
                    results.append(display.hasSuffix("/") ? display : display + "/")
                }
            } else {
                results.append(display)
            }
            return
        }
        let component = components[index]
        let isLast = index == components.count - 1

        // globstar component: `**` with the globstar option.
        let isGlobstar = component.count == 2 && component[0].scalar == "*" && component[1].scalar == "*"
            && component[0].active && component[1].active && state.options.globstar
        if isGlobstar {
            if isLast {
                collectGlobstar(display: display, fsPath: fsPath, trailingSlash: trailingSlash, results: &results)
            } else {
                // Zero directories.
                try walkGlob(components: components, index: index + 1, display: display, fsPath: fsPath,
                             trailingSlash: trailingSlash, results: &results)
                // One or more directories consumed by `**`.
                let entries = filesystem.entries(fsPath)
                let dotOk = dotglobEnabled
                for entry in entries {
                    if entry.hasPrefix(".") && !dotOk { continue }
                    let candidateFS = joinGlobPath(fsPath, entry)
                    if !filesystem.isDirectory(candidateFS) { continue }
                    if filesystem.isSymbolicLink(candidateFS) { continue }
                    let candidateDisplay = joinGlobPath(display, entry)
                    try walkGlob(components: components, index: index, display: candidateDisplay, fsPath: candidateFS,
                                 trailingSlash: trailingSlash, results: &results)
                }
            }
            return
        }

        let chars = patternChars(fromElems: component)
        let pattern = BashPattern(chars: chars, extglob: state.options.extglob, nocase: false)
        if !pattern.hasMagic {
            let literalElements = component.map { $0.scalar }
            let literalDisplay = expansionString(literalElements)
            // Match exact entry against the directory listing (or `.`/`..`).
            if literalDisplay == "." || literalDisplay == ".." {
                let candidateDisplay = joinGlobPath(display, literalDisplay)
                let candidateFS = joinGlobPath(fsPath, literalDisplay)
                if isLast {
                    if trailingSlash {
                        if filesystem.isDirectory(candidateFS) {
                            results.append(candidateDisplay.hasSuffix("/") ? candidateDisplay : candidateDisplay + "/")
                        }
                    } else if filesystem.exists(candidateFS) {
                        results.append(candidateDisplay)
                    }
                } else if filesystem.isDirectory(candidateFS) {
                    try walkGlob(components: components, index: index + 1, display: candidateDisplay, fsPath: candidateFS,
                                 trailingSlash: trailingSlash, results: &results)
                }
                return
            }
            let entries = filesystem.entries(fsPath)
            for entry in entries {
                if expansionElements(entry) != literalElements { continue }
                let candidateDisplay = joinGlobPath(display, entry)
                let candidateFS = joinGlobPath(fsPath, entry)
                if isLast {
                    if trailingSlash {
                        if filesystem.isDirectory(candidateFS) {
                            results.append(candidateDisplay + "/")
                        }
                    } else {
                        results.append(candidateDisplay)
                    }
                } else if filesystem.isDirectory(candidateFS) {
                    try walkGlob(components: components, index: index + 1, display: candidateDisplay, fsPath: candidateFS,
                                 trailingSlash: trailingSlash, results: &results)
                }
            }
            return
        }

        // A wildcard component.
        let entries = filesystem.entries(fsPath)
        let dotOk = dotglobEnabled
        let patternStartsWithDot: Bool = {
            if let first = component.first {
                return first.scalar == "." && !first.active
            }
            return false
        }()
        let patternHasActiveDot: Bool = {
            if let first = component.first {
                return first.scalar == "."
            }
            return false
        }()
        _ = patternStartsWithDot
        for entry in entries {
            if entry.hasPrefix(".") && !dotOk && !patternHasActiveDot { continue }
            let entryElements = expansionElements(entry).map { ExpandedElem(scalar: $0, active: true, split: false) }
            let entryScalars = entryElements.map { $0.scalar }
            guard pattern.matches(entryScalars) else { continue }
            let candidateDisplay = joinGlobPath(display, entry)
            let candidateFS = joinGlobPath(fsPath, entry)
            if isLast {
                if trailingSlash {
                    if filesystem.isDirectory(candidateFS) {
                        results.append(candidateDisplay + "/")
                    }
                } else {
                    results.append(candidateDisplay)
                }
            } else if filesystem.isDirectory(candidateFS) {
                try walkGlob(components: components, index: index + 1, display: candidateDisplay, fsPath: candidateFS,
                             trailingSlash: trailingSlash, results: &results)
            }
        }
    }

    private func collectGlobstar(display: String, fsPath: String, trailingSlash: Bool, results: inout [String]) {
        let entries = filesystem.entries(fsPath)
        let dotOk = dotglobEnabled
        for entry in entries {
            if entry.hasPrefix(".") && !dotOk { continue }
            let candidateDisplay = joinGlobPath(display, entry)
            let candidateFS = joinGlobPath(fsPath, entry)
            let isDir = filesystem.isDirectory(candidateFS)
            if isDir {
                if trailingSlash {
                    results.append(candidateDisplay + "/")
                } else {
                    results.append(candidateDisplay)
                }
                if !filesystem.isSymbolicLink(candidateFS) {
                    collectGlobstar(display: candidateDisplay, fsPath: candidateFS, trailingSlash: trailingSlash, results: &results)
                }
            } else if !trailingSlash {
                results.append(candidateDisplay)
            }
        }
    }
}
