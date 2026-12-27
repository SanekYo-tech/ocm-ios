import Foundation

// Brace expansion: `{a,b,c}`, `{1..10}`, `{01..5..2}`, `{a..z}`, nested braces. It is
// performed first, on the unquoted literal characters of the word.

private enum BraceAtom {
    case control(Unicode.Scalar, escaped: Bool)
    case opaque(BashWordPart)
}

extension BashInterpreter {

    func braceExpand(_ parts: [BashWordPart]) -> [[BashWordPart]] {
        var atoms: [BraceAtom] = []
        for part in parts {
            switch part {
            case .literal(let text):
                let scalars = Array(text.unicodeScalars)
                var index = 0
                while index < scalars.count {
                    let scalar = scalars[index]
                    if scalar == "\\", index + 1 < scalars.count {
                        atoms.append(.control(scalars[index + 1], escaped: true))
                        index += 2
                        continue
                    }
                    atoms.append(.control(scalar, escaped: false))
                    index += 1
                }
            default:
                atoms.append(.opaque(part))
            }
        }
        return expandAtoms(atoms, depth: 0).map { atomsToParts($0) }
    }

    private func atomsToParts(_ atoms: [BraceAtom]) -> [BashWordPart] {
        var parts: [BashWordPart] = []
        var literal = String.UnicodeScalarView()
        func flush() {
            if !literal.isEmpty {
                parts.append(.literal(String(literal)))
                literal.removeAll(keepingCapacity: true)
            }
        }
        for atom in atoms {
            switch atom {
            case .control(let scalar, let escaped):
                if escaped { literal.append("\\") }
                literal.append(scalar)
            case .opaque(let part):
                flush()
                parts.append(part)
            }
        }
        flush()
        return parts
    }

    private func expandAtoms(_ atoms: [BraceAtom], depth: Int) -> [[BraceAtom]] {
        if depth > 64 { return [atoms] }
        let count = atoms.count
        var index = 0
        while index < count {
            guard case .control("{", escaped: false) = atoms[index] else {
                index += 1
                continue
            }
            // Find the matching close brace and top-level commas.
            var level = 0
            var closeIndex: Int?
            var commas: [Int] = []
            var cursor = index
            while cursor < count {
                if case .control(let scalar, let escaped) = atoms[cursor], !escaped {
                    if scalar == "{" {
                        level += 1
                    } else if scalar == "}" {
                        level -= 1
                        if level == 0 {
                            closeIndex = cursor
                            break
                        }
                    } else if scalar == ",", level == 1 {
                        commas.append(cursor)
                    }
                }
                cursor += 1
            }
            guard let close = closeIndex else {
                index += 1
                continue
            }
            let prefix = Array(atoms[0..<index])
            let suffix = Array(atoms[(close + 1)...])
            if !commas.isEmpty {
                var alternatives: [[BraceAtom]] = []
                var start = index + 1
                for comma in commas {
                    alternatives.append(Array(atoms[start..<comma]))
                    start = comma + 1
                }
                alternatives.append(Array(atoms[start..<close]))
                var results: [[BraceAtom]] = []
                for alternative in alternatives {
                    results.append(contentsOf: expandAtoms(prefix + alternative + suffix, depth: depth + 1))
                }
                return results
            }
            // A sequence expression: all literal characters inside.
            let inner = Array(atoms[(index + 1)..<close])
            if let texts = sequenceAlternatives(inner) {
                var results: [[BraceAtom]] = []
                for text in texts {
                    let alternative = text.unicodeScalars.map { BraceAtom.control($0, escaped: false) }
                    results.append(contentsOf: expandAtoms(prefix + alternative + suffix, depth: depth + 1))
                }
                return results
            }
            index += 1
        }
        return [atoms]
    }

    private func sequenceAlternatives(_ atoms: [BraceAtom]) -> [String]? {
        var text = String.UnicodeScalarView()
        for atom in atoms {
            guard case .control(let scalar, _) = atom else { return nil }
            text.append(scalar)
        }
        let parts = String(text).components(separatedBy: "..")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let first = parts[0]
        let second = parts[1]
        var explicitStep: Int?
        if parts.count == 3 {
            guard let step = Int(parts[2]), step != 0 else { return nil }
            explicitStep = step
        }

        if let low = Int(first), let high = Int(second) {
            // Both numeric.
            let padWidth = zeroPadWidth(first, second)
            let step = abs(explicitStep ?? 1)
            var values: [Int] = []
            if low <= high {
                var value = low
                while value <= high {
                    values.append(value)
                    if value > Int.max - step { break }
                    value += step
                }
            } else {
                var value = low
                while value >= high {
                    values.append(value)
                    if value < Int.min + step { break }
                    value -= step
                }
            }
            return values.map { formatNumber($0, width: padWidth) }
        }

        // Characters: each endpoint must be a single character and not both digits.
        let firstScalars = Array(first.unicodeScalars)
        let secondScalars = Array(second.unicodeScalars)
        guard firstScalars.count == 1, secondScalars.count == 1 else { return nil }
        let low = firstScalars[0].value
        let high = secondScalars[0].value
        let step = UInt32(abs(explicitStep ?? 1))
        var values: [String] = []
        if low <= high {
            var value = low
            while value <= high {
                if let scalar = Unicode.Scalar(value) { values.append(String(scalar)) }
                if value > UInt32.max - step { break }
                value += step
            }
        } else {
            var value = low
            while value >= high {
                if let scalar = Unicode.Scalar(value) { values.append(String(scalar)) }
                if value < step { break }
                value -= step
            }
        }
        return values
    }

    private func zeroPadWidth(_ first: String, _ second: String) -> Int? {
        func digits(_ s: String) -> (count: Int, padded: Bool, negative: Bool) {
            let negative = s.hasPrefix("-")
            let body = negative ? String(s.dropFirst()) : s
            let padded = body.count > 1 && body.hasPrefix("0")
            return (body.count, padded, negative)
        }
        let a = digits(first)
        let b = digits(second)
        guard a.padded || b.padded else { return nil }
        return max(a.count, b.count)
    }

    private func formatNumber(_ value: Int, width: Int?) -> String {
        guard let width = width else { return String(value) }
        let negative = value < 0
        let magnitude = negative ? String(-value) : String(value)
        let padded = String(repeating: "0", count: max(0, width - magnitude.count)) + magnitude
        return negative ? "-" + padded : padded
    }
}
