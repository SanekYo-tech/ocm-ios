import Foundation

/// POSIX shell globbing: `*`, `?`, `[abc]`, `[a-z]`, `[!abc]`, plus `**` in `expand`.
public enum Glob {
    /// Matches a single file name against a pattern (`/` never appears in either).
    /// A leading dot in `name` is only matched when the pattern starts with a dot.
    public static func matches(_ name: String, pattern: String) -> Bool {
        matchComponent(Array(name.unicodeScalars), Array(pattern.unicodeScalars))
    }

    /// Expands a pattern relative to `cwd`.
    ///
    /// Patterns without `/` match the children of `cwd`. A `**` segment matches
    /// zero or more directories, so `src/**/*.ts` finds `src/a.ts` and
    /// `src/x/y/z.ts`; `*` never crosses a `/`. Results are sorted by path.
    /// A pattern that matches nothing yields an empty array.
    public static func expand(_ pattern: String, cwd: URL, fs: any ShellFileSystem) -> [URL] {
        let components = pattern.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty else { return [] }
        let directoriesOnly = pattern.hasSuffix("/")
        let start = pattern.hasPrefix("/") ? URL(fileURLWithPath: "/", isDirectory: true) : cwd
        var results: [URL] = []
        walk(start, components, directoriesOnly: directoriesOnly, fs: fs, into: &results)
        var seen = Set<String>()
        return results
            .filter { seen.insert($0.path).inserted }
            .sorted { $0.path < $1.path }
    }

    private static func walk(_ base: URL,
                             _ components: [String],
                             directoriesOnly: Bool,
                             fs: any ShellFileSystem,
                             into results: inout [URL]) {
        guard let component = components.first else { return }
        let rest = Array(components.dropFirst())
        let isLast = rest.isEmpty
        if component == "**" {
            var queue = [base]
            var cursor = 0
            while cursor < queue.count {
                let directory = queue[cursor]
                cursor += 1
                if isLast {
                    results.append(contentsOf: (try? fs.children(directory)) ?? [])
                } else {
                    walk(directory, rest, directoriesOnly: directoriesOnly, fs: fs, into: &results)
                }
                for child in (try? fs.children(directory)) ?? [] where fs.isDirectory(child) {
                    queue.append(child)
                }
            }
            return
        }
        for child in (try? fs.children(base)) ?? [] {
            guard matches(child.lastPathComponent, pattern: component) else { continue }
            if isLast {
                if directoriesOnly && !fs.isDirectory(child) { continue }
                results.append(child)
            } else if fs.isDirectory(child) {
                walk(child, rest, directoriesOnly: directoriesOnly, fs: fs, into: &results)
            }
        }
    }

    private static func matchComponent(_ name: [Unicode.Scalar], _ pattern: [Unicode.Scalar]) -> Bool {
        if name.first == ".", pattern.first != "." { return false }
        return match(name[...], pattern[...])
    }

    private static func match(_ name: ArraySlice<Unicode.Scalar>, _ pattern: ArraySlice<Unicode.Scalar>) -> Bool {
        if pattern.isEmpty { return name.isEmpty }
        let head = pattern[pattern.startIndex]
        if head == "*" {
            var rest = pattern.dropFirst()
            while rest.first == "*" { rest = rest.dropFirst() }
            if rest.isEmpty { return true }
            var candidate = name
            while true {
                if match(candidate, rest) { return true }
                if candidate.isEmpty { return false }
                candidate = candidate.dropFirst()
            }
        }
        if name.isEmpty { return false }
        let scalar = name[name.startIndex]
        if head == "?" { return match(name.dropFirst(), pattern.dropFirst()) }
        if head == "[" { return matchBracket(name, pattern) }
        return scalar == head && match(name.dropFirst(), pattern.dropFirst())
    }

    private static func matchBracket(_ name: ArraySlice<Unicode.Scalar>, _ pattern: ArraySlice<Unicode.Scalar>) -> Bool {
        let scalar = name[name.startIndex]
        let end = pattern.endIndex
        var index = pattern.startIndex + 1
        var negated = false
        if index < end, pattern[index] == "!" || pattern[index] == "^" {
            negated = true
            index += 1
        }
        var matched = false
        var isFirst = true
        var closed = false
        while index < end {
            let current = pattern[index]
            if current == "]", !isFirst {
                closed = true
                index += 1
                break
            }
            isFirst = false
            if index + 2 < end, pattern[index + 1] == "-", pattern[index + 2] != "]" {
                if pattern[index] <= scalar, scalar <= pattern[index + 2] { matched = true }
                index += 3
                continue
            }
            if current == scalar { matched = true }
            index += 1
        }
        guard closed else {
            // An unterminated bracket is a literal '['.
            return scalar == "[" && match(name.dropFirst(), pattern.dropFirst())
        }
        return (matched != negated) && match(name.dropFirst(), pattern[index...])
    }
}
