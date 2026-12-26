import Foundation

/// `cut`: byte positions (`-b`), character positions (`-c`) or fields (`-f`) of each line of
/// the given files. ios_system has no `cut`, so this is the only one; it takes file operands
/// (there is no stdin to read from when it runs as a builtin).
extension Builtins {

    /// One position range of a `cut` list: `5`, `3-`, `-7` or `2-4`.
    struct CutRange: Equatable {
        var low: Int
        /// `nil` means "up to the end".
        var high: Int?
    }

    /// The ranges of a list such as `1,3-5,9-`; `nil` when the list is malformed.
    static func cutRanges(_ list: String) -> [CutRange]? {
        guard !list.isEmpty else { return nil }
        var ranges: [CutRange] = []
        for part in list.split(separator: ",", omittingEmptySubsequences: false) {
            let text = String(part)
            let bounds = text.split(separator: "-", omittingEmptySubsequences: false)
            switch bounds.count {
            case 1:
                guard let position = Int(text), position >= 1 else { return nil }
                ranges.append(CutRange(low: position, high: position))
            case 2:
                let lowText = String(bounds[0])
                let highText = String(bounds[1])
                var low = 1
                if !lowText.isEmpty {
                    guard let position = Int(lowText), position >= 1 else { return nil }
                    low = position
                }
                if highText.isEmpty {
                    ranges.append(CutRange(low: low, high: nil))
                } else {
                    guard let high = Int(highText), high >= 1 else { return nil }
                    ranges.append(CutRange(low: low, high: max(low, high)))
                }
            default:
                return nil
            }
        }
        return ranges
    }

    static func runCut(_ argv: [String], _ context: inout ShellContext) -> BuiltinResult {
        var mode: Character?
        var list = ""
        var delimiter: Character = "\t"
        var onlyDelimited = false
        var operands: [String] = []
        var index = 1
        var endOfOptions = false

        while index < argv.count {
            let argument = argv[index]
            index += 1
            if endOfOptions || argument == "-" || !argument.hasPrefix("-") {
                operands.append(argument)
                continue
            }
            if argument == "--" {
                endOfOptions = true
                continue
            }
            // Short options only, attached (`-c1-3`, `-d,`) or separate (`-c 1-3`, `-d ,`).
            let flag = argument[argument.index(after: argument.startIndex)]
            let attached = argument.count > 2 ? String(argument.dropFirst(2)) : nil
            func value() -> String? {
                if let attached { return attached }
                guard index < argv.count else { return nil }
                defer { index += 1 }
                return argv[index]
            }
            switch flag {
            case "s":
                onlyDelimited = true
            case "d":
                guard let value = value(), let first = value.first else {
                    return .stderr("cut: option requires an argument -- d\n", status: ExitStatus.usage)
                }
                delimiter = first
            case "b", "c", "f":
                guard let value = value() else {
                    return .stderr("cut: option requires an argument -- \(flag)\n", status: ExitStatus.usage)
                }
                mode = flag
                list = value
            default:
                return .stderr("cut: invalid option -- '\(flag)'\n", status: ExitStatus.usage)
            }
        }

        guard let mode, !list.isEmpty else {
            return .stderr("cut: you must specify a list of bytes, characters, or fields\n", status: ExitStatus.usage)
        }
        guard let ranges = cutRanges(list) else {
            return .stderr("cut: invalid list value '\(list)'\n", status: ExitStatus.usage)
        }
        guard !operands.isEmpty else {
            return .stderr("cut: no input: name a file (cat file | cut has no cut to pipe to)\n",
                           status: ExitStatus.general)
        }

        var output = ""
        var failed = false
        for operand in operands {
            guard let url = PathResolver.resolve(operand, root: context.workspace, base: context.cwd, fs: context.fs),
                  context.fs.exists(url) else {
                output += "cut: \(operand): No such file or directory\n"
                failed = true
                continue
            }
            guard let text = context.fs.readText(url) else {
                output += "cut: \(operand): cannot be read as text\n"
                failed = true
                continue
            }
            var lines = text.components(separatedBy: "\n")
            if text.hasSuffix("\n") { lines.removeLast() }
            for line in lines {
                if let cut = cutLine(line, mode: mode, ranges: ranges, delimiter: delimiter, onlyDelimited: onlyDelimited) {
                    output += cut + "\n"
                }
            }
        }
        return BuiltinResult(status: failed ? ExitStatus.general : ExitStatus.ok, output: output)
    }

    /// The selected part of one line; `nil` when a `-s` run skips a line without the delimiter.
    private static func cutLine(_ line: String, mode: Character, ranges: [CutRange],
                                delimiter: Character, onlyDelimited: Bool) -> String? {
        switch mode {
        case "f":
            let fields = line.split(separator: delimiter, omittingEmptySubsequences: false).map(String.init)
            if fields.count == 1 { return onlyDelimited ? nil : line }
            return fields.enumerated()
                .filter { selected(ranges, $0.offset + 1) }
                .map(\.element)
                .joined(separator: String(delimiter))
        case "b":
            let bytes = Array(line.utf8)
            return String(decoding: bytes.enumerated().filter { selected(ranges, $0.offset + 1) }.map(\.element),
                          as: UTF8.self)
        default:
            let characters = Array(line)
            return String(characters.enumerated().filter { selected(ranges, $0.offset + 1) }.map(\.element))
        }
    }

    private static func selected(_ ranges: [CutRange], _ position: Int) -> Bool {
        ranges.contains { $0.low <= position && position <= ($0.high ?? Int.max) }
    }
}
