import Foundation

/// The `ls` builtin, implemented only through `ShellFileSystem`.
///
/// Covers the flags an agent is likely to use. `isSupported` tells the caller
/// when an invocation uses flags this implementation lacks (`-i`, `-G`, …)
/// so that it can fall back to the real `ls` instead.
public enum LsBuiltin {
    private struct Options {
        var showAll = false            // -a
        var almostAll = false          // -A
        var long = false               // -l
        var directoriesOnly = false    // -d
        var recursive = false          // -R
        var sortByTime = false         // -t
        var reverse = false            // -r
        var sortBySize = false         // -S
        var humanSizes = false         // -h
        var classify = false           // -F
        var directoryIndicator = false // -p
    }

    private enum ParseResult {
        case ok(Options, operands: [String])
        case invalidOption(Character)
    }

    private struct Entry {
        var url: URL
        /// Printed name: relative to the cwd for operands, bare inside a directory listing.
        var display: String
        var attributes: FileAttributes
        var linkTarget: String?
    }

    private enum Row {
        case line(String)
        case blank
        case entry(Entry)
    }

    private static let supportedFlags: Set<Character> = ["a", "A", "l", "1", "d", "R", "t", "r", "S", "h", "F", "p"]

    /// `true` when `run` understands every flag in `argv` (`argv[0]` is the command name).
    public static func isSupported(_ argv: [String]) -> Bool {
        if case .ok = parse(argv) {
            return true
        }
        return false
    }

    /// Lists `argv[1...]`. `argv[0]` is the command name; arguments must already
    /// be split and expanded by the caller (`~` included). Returns status 1
    /// when an operand is missing or outside the workspace.
    public static func run(_ argv: [String], context: inout ShellContext, now: Date = Date()) -> BuiltinResult {
        let parsed = parse(argv)
        let options: Options
        let explicitOperands: [String]
        switch parsed {
        case .invalidOption(let flag):
            return finish(.stderr("ls: invalid option -- '\(flag)'\n", status: ExitStatus.usage), context: &context)
        case .ok(let parsedOptions, let operands):
            options = parsedOptions
            explicitOperands = operands
        }

        let implicit = explicitOperands.isEmpty
        let operands = implicit ? ["."] : explicitOperands
        let fs = context.fs
        let workspace = context.workspace
        let cwd = context.cwd
        var status: Int32 = ExitStatus.ok
        var errors: [String] = []
        var files: [Entry] = []
        var directories: [Entry] = []

        for operand in operands {
            // The implicit operand prints as `.` with -d (like `ls -d`); as a
            // header prefix it stays empty so that `ls -R` prints `sub:`.
            let display = implicit ? (options.directoriesOnly ? "." : "") : operand
            if containsGlob(operand) {
                let logical = PathResolver.logicalURL(operand, root: workspace, base: cwd)
                guard PathResolver.isLexicallyInside(logical, root: workspace) else {
                    errors.append("ls: \(operand): outside workspace")
                    status = ExitStatus.general
                    continue
                }
                let matches = Glob.expand(operand, cwd: cwd, fs: fs).filter {
                    PathResolver.isInside($0, root: workspace, fs: fs)
                }
                if !matches.isEmpty {
                    for match in matches {
                        let name = PathResolver.relative(match, root: cwd)
                        let resolved = PathResolver.resolvingSymlinks(match, fs: fs)
                        if !classify(lexical: match, resolved: resolved, display: name, options: options,
                                     fs: fs, files: &files, directories: &directories) {
                            errors.append("ls: \(name): No such file or directory")
                            status = ExitStatus.general
                        }
                    }
                    continue
                }
                // Nothing matched: the pattern is a literal (and missing) name.
            }
            guard let resolved = PathResolver.resolve(operand, root: workspace, base: cwd, fs: fs) else {
                errors.append("ls: \(display): outside workspace")
                status = ExitStatus.general
                continue
            }
            let logical = PathResolver.logicalURL(operand, root: workspace, base: cwd)
            if !classify(lexical: logical, resolved: resolved, display: display, options: options,
                         fs: fs, files: &files, directories: &directories) {
                errors.append("ls: \(display): No such file or directory")
                status = ExitStatus.general
            }
        }

        let order = comparator(options)
        files.sort(by: order)
        directories.sort(by: order)

        var rows: [Row] = []
        for error in errors {
            rows.append(.line(error))
        }
        for file in files {
            rows.append(.entry(file))
        }
        let showHeaders = directories.count > 1 || !files.isEmpty || explicitOperands.count > 1
        for (position, directory) in directories.enumerated() {
            if position > 0 || !files.isEmpty {
                rows.append(.blank)
            }
            listDirectory(directory, headerPrefix: directory.display, showHeader: showHeaders,
                          options: options, workspace: workspace, fs: fs, rows: &rows, status: &status)
        }

        var formatter: DateFormatter?
        var linkWidth = 1
        var userWidth = 1
        var groupWidth = 1
        var sizeWidth = 1
        if options.long {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "MMM dd HH:mm"
            formatter = df
            userWidth = context.system.userName.count
            groupWidth = context.system.groupName.count
            for row in rows {
                guard case .entry(let entry) = row else { continue }
                linkWidth = max(linkWidth, String(entry.attributes.linkCount).count)
                sizeWidth = max(sizeWidth, sizeText(entry.attributes.size, human: options.humanSizes).count)
            }
        }

        let system = context.system
        var lines: [String] = rows.map { row in
            switch row {
            case .line(let text):
                return text
            case .blank:
                return ""
            case .entry(let entry):
                guard options.long, let df = formatter else {
                    return displayName(entry, options: options)
                }
                return longLine(entry, options: options, system: system, formatter: df, now: now,
                                linkWidth: linkWidth, userWidth: userWidth,
                                groupWidth: groupWidth, sizeWidth: sizeWidth)
            }
        }
        while let last = lines.last, last.isEmpty {
            lines.removeLast()
        }
        let output = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        return finish(BuiltinResult(status: status, output: output, stdoutOnly: errors.isEmpty), context: &context)
    }

    // MARK: Options

    private static func parse(_ argv: [String]) -> ParseResult {
        var options = Options()
        var operands: [String] = []
        var endOfOptions = false
        for argument in argv.dropFirst() {
            if endOfOptions {
                operands.append(argument)
                continue
            }
            if argument == "--" {
                endOfOptions = true
                continue
            }
            guard argument.hasPrefix("-"), argument.count > 1 else {
                operands.append(argument)
                continue
            }
            for flag in argument.dropFirst() {
                guard supportedFlags.contains(flag) else {
                    return .invalidOption(flag)
                }
                switch flag {
                case "a":
                    options.showAll = true
                case "A":
                    options.almostAll = true
                case "l":
                    options.long = true
                case "d":
                    options.directoriesOnly = true
                case "R":
                    options.recursive = true
                case "t":
                    options.sortByTime = true
                case "r":
                    options.reverse = true
                case "S":
                    options.sortBySize = true
                case "h":
                    options.humanSizes = true
                case "F":
                    options.classify = true
                case "p":
                    options.directoryIndicator = true
                default:
                    break // -1: one entry per line is the only layout
                }
            }
        }
        return .ok(options, operands: operands)
    }

    private static func containsGlob(_ operand: String) -> Bool {
        operand.contains("*") || operand.contains("?") || operand.contains("[")
    }

    // MARK: Operands

    /// Puts one existing operand into `files` or `directories`. `false` when it does not exist.
    private static func classify(lexical: URL, resolved: URL, display: String, options: Options,
                                 fs: any ShellFileSystem, files: inout [Entry], directories: inout [Entry]) -> Bool {
        guard let attributes = try? fs.attributes(lexical) else { return false }
        let isDirectoryTarget = fs.isDirectory(resolved)
        // A symlink to a directory given on the command line is followed,
        // except with -d or -l, where the link itself is shown.
        if options.directoriesOnly || !isDirectoryTarget || (options.long && attributes.isSymbolicLink) {
            files.append(makeEntry(url: lexical, display: display, attributes: attributes, fs: fs))
        } else {
            directories.append(Entry(url: resolved, display: display, attributes: attributes, linkTarget: nil))
        }
        return true
    }

    private static func makeEntry(url: URL, display: String, attributes: FileAttributes, fs: any ShellFileSystem) -> Entry {
        Entry(url: url,
              display: display,
              attributes: attributes,
              linkTarget: attributes.isSymbolicLink ? fs.destinationOfSymbolicLink(url) : nil)
    }

    private static func listDirectory(_ directory: Entry, headerPrefix: String, showHeader: Bool, options: Options,
                                      workspace: URL, fs: any ShellFileSystem, rows: inout [Row], status: inout Int32) {
        if showHeader {
            rows.append(.line(headerPrefix + ":"))
        }
        let children: [URL]
        do {
            children = try fs.children(directory.url)
        } catch {
            rows.append(.line("ls: \(headerPrefix): \(error.localizedDescription)"))
            status = ExitStatus.general
            return
        }
        let includeDotfiles = options.showAll || options.almostAll
        var entries: [Entry] = children.compactMap { child in
            let name = child.lastPathComponent
            guard includeDotfiles || !name.hasPrefix(".") else { return nil }
            let attributes = (try? fs.attributes(child)) ?? .unknown
            return makeEntry(url: child, display: name, attributes: attributes, fs: fs)
        }
        if options.showAll {
            let parent = directory.url.deletingLastPathComponent()
            let parentAttributes: FileAttributes
            if PathResolver.isInside(parent, root: workspace, fs: fs), let known = try? fs.attributes(parent) {
                parentAttributes = known
            } else {
                // Never read the attributes of a directory outside the sandbox.
                parentAttributes = directory.attributes
            }
            entries.insert(makeEntry(url: parent, display: "..", attributes: parentAttributes, fs: fs), at: 0)
            entries.insert(makeEntry(url: directory.url, display: ".", attributes: directory.attributes, fs: fs), at: 0)
        }
        entries.sort(by: comparator(options))
        rows.append(contentsOf: entries.map { Row.entry($0) })
        if options.recursive {
            for entry in entries where entry.display != "." && entry.display != ".." && entry.attributes.isDirectory {
                rows.append(.blank)
                let prefix = headerPrefix.isEmpty ? entry.display : headerPrefix + "/" + entry.display
                listDirectory(entry, headerPrefix: prefix, showHeader: true, options: options,
                              workspace: workspace, fs: fs, rows: &rows, status: &status)
            }
        }
    }

    // MARK: Sorting

    private static func comparator(_ options: Options) -> (Entry, Entry) -> Bool {
        let base: (Entry, Entry) -> Bool
        if options.sortBySize {
            base = { lhs, rhs in
                let l = lhs.attributes.size
                let r = rhs.attributes.size
                return l != r ? l > r : lhs.display < rhs.display
            }
        } else if options.sortByTime {
            base = { lhs, rhs in
                let l = lhs.attributes.modificationDate?.timeIntervalSince1970 ?? 0
                let r = rhs.attributes.modificationDate?.timeIntervalSince1970 ?? 0
                return l != r ? l > r : lhs.display < rhs.display
            }
        } else {
            // Unicode scalar order, like `LC_ALL=C sort`.
            base = { lhs, rhs in
                lhs.display.unicodeScalars.lexicographicallyPrecedes(rhs.display.unicodeScalars)
            }
        }
        if options.reverse {
            return { lhs, rhs in base(rhs, lhs) }
        }
        return base
    }

    // MARK: Formatting

    private static func displayName(_ entry: Entry, options: Options) -> String {
        var name = entry.display
        if entry.attributes.isDirectory, options.classify || options.directoryIndicator {
            name += "/"
        }
        if entry.attributes.isSymbolicLink, options.classify {
            name += "@"
        }
        return name
    }

    private static func longLine(_ entry: Entry, options: Options, system: SystemInfo, formatter: DateFormatter, now: Date,
                                 linkWidth: Int, userWidth: Int, groupWidth: Int, sizeWidth: Int) -> String {
        let attributes = entry.attributes
        let link = leftPad(String(attributes.linkCount), linkWidth)
        let user = rightPad(system.userName, userWidth)
        let group = rightPad(system.groupName, groupWidth)
        let size = leftPad(sizeText(attributes.size, human: options.humanSizes), sizeWidth)
        let date = dateString(attributes.modificationDate, formatter: formatter, now: now)
        var line = "\(modeString(attributes)) \(link) \(user) \(group) \(size) \(date) \(displayName(entry, options: options))"
        if let target = entry.linkTarget {
            line += " -> \(target)"
        }
        return line
    }

    private static func modeString(_ attributes: FileAttributes) -> String {
        var mode = attributes.isDirectory ? "d" : (attributes.isSymbolicLink ? "l" : "-")
        let bits: [(mask: Int, symbol: Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x"),
        ]
        for bit in bits {
            mode.append(attributes.permissions & bit.mask != 0 ? bit.symbol : "-")
        }
        return mode
    }

    /// `B/K/M/G` with one decimal (bytes without), like BSD `ls -h`.
    private static func sizeText(_ size: Int, human: Bool) -> String {
        guard human else { return String(size) }
        guard size > 0 else { return "0B" }
        let units = ["B", "K", "M", "G", "T"]
        var value = Double(size)
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        if unit == 0 {
            return "\(size)B"
        }
        return String(format: "%.1f", value) + units[unit]
    }

    /// Recent dates print `MMM dd HH:mm`; older ones print the year, as BSD `ls` does.
    private static func dateString(_ date: Date?, formatter: DateFormatter, now: Date) -> String {
        guard let date = date else { return rightPad("-", 12) }
        let sixMonths: TimeInterval = 182 * 24 * 60 * 60
        let recent = date > now.addingTimeInterval(-sixMonths) && date < now.addingTimeInterval(1)
        let format = recent ? "MMM dd HH:mm" : "MMM dd  yyyy"
        if formatter.dateFormat != format {
            formatter.dateFormat = format
        }
        return formatter.string(from: date)
    }

    private static func leftPad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }

    private static func rightPad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }

    private static func finish(_ result: BuiltinResult, context: inout ShellContext) -> BuiltinResult {
        context.environment.lastStatus = result.status
        return result
    }
}
