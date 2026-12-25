import Foundation

/// Lexical path standardisation, symlink resolution and sandbox containment.
///
/// Every function takes the file system as a parameter so the logic can be
/// exercised against a fake; the default is the real `FileManager`.
public enum PathResolver {
    /// Resolves `raw` the way a shell resolves an operand.
    ///
    /// Relative paths are joined to `base` (or to `root` when `base` is `nil`),
    /// `.` and `..` are collapsed, symlinks are followed component by
    /// component, and the physical URL is returned only when it lies inside
    /// `root`; otherwise `nil`. A missing leaf is kept, so new files resolve.
    public static func resolve(_ raw: String,
                               root: URL,
                               base: URL? = nil,
                               fs: any ShellFileSystem = FileManagerFileSystem()) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let rootPath = normalize(root.path)
        let start = normalize(base?.path ?? rootPath)
        let candidatePath: String
        if trimmed == "/" && base == nil {
            candidatePath = rootPath
        } else if trimmed.hasPrefix("/") {
            candidatePath = trimmed
        } else if trimmed.isEmpty || trimmed == "." {
            candidatePath = start
        } else {
            candidatePath = start + "/" + trimmed
        }
        let resolvedRoot = resolvingSymlinks(URL(fileURLWithPath: rootPath, isDirectory: true), fs: fs)
        let resolved = resolvingSymlinks(URL(fileURLWithPath: standardize(path: candidatePath)), fs: fs)
        guard contains(normalize(resolvedRoot.path), normalize(resolved.path)) else { return nil }
        return resolved
    }

    /// `true` when the physical path of `url` lies inside the physical `root`.
    public static func isInside(_ url: URL,
                                root: URL,
                                fs: any ShellFileSystem = FileManagerFileSystem()) -> Bool {
        let resolvedRoot = resolvingSymlinks(URL(fileURLWithPath: normalize(root.path), isDirectory: true), fs: fs)
        let resolved = resolvingSymlinks(url, fs: fs)
        return contains(normalize(resolvedRoot.path), normalize(resolved.path))
    }

    /// The path of `url` relative to `root` (`""` for the root itself).
    /// Lexical only: when `url` is not below `root` its full path is returned.
    public static func relative(_ url: URL, root: URL) -> String {
        let rootPath = standardize(path: normalize(root.path))
        let path = standardize(path: normalize(url.path))
        if path == rootPath { return "" }
        if rootPath == "/" { return String(path.dropFirst()) }
        if path.hasPrefix(rootPath + "/") { return String(path.dropFirst(rootPath.count + 1)) }
        return path
    }

    /// Lexical resolution without touching the file system, the way a shell
    /// keeps `$PWD`: `..` is collapsed textually and symlinks are not followed.
    public static func logicalURL(_ raw: String, root: URL, base: URL? = nil) -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = normalize(base?.path ?? normalize(root.path))
        let candidatePath: String
        if trimmed.hasPrefix("/") {
            candidatePath = trimmed
        } else if trimmed.isEmpty || trimmed == "." {
            candidatePath = start
        } else {
            candidatePath = start + "/" + trimmed
        }
        return URL(fileURLWithPath: standardize(path: candidatePath), isDirectory: true)
    }

    /// `true` when `url` is textually below `root` (no symlinks involved).
    public static func isLexicallyInside(_ url: URL, root: URL) -> Bool {
        contains(standardize(path: normalize(root.path)), standardize(path: normalize(url.path)))
    }

    /// Collapses `.` and `..` and duplicate slashes. A leading `/` is kept;
    /// `..` above the root clamps to the root.
    public static func standardize(path: String) -> String {
        let isAbsolute = path.hasPrefix("/")
        var components: [String] = []
        for piece in path.split(separator: "/", omittingEmptySubsequences: true) {
            let component = String(piece)
            switch component {
            case ".":
                continue
            case "..":
                if let last = components.last, last != ".." {
                    components.removeLast()
                } else if !isAbsolute {
                    components.append("..")
                }
            default:
                components.append(component)
            }
        }
        let joined = components.joined(separator: "/")
        if isAbsolute { return "/" + joined }
        return joined.isEmpty ? "." : joined
    }

    /// Removes trailing slashes (`"/"` stays `"/"`).
    public static func normalize(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    /// Follows symlinks component by component. Components that do not exist
    /// are kept as they are, so the result can still name a new file.
    public static func resolvingSymlinks(_ url: URL, fs: any ShellFileSystem) -> URL {
        var path = standardize(path: normalize(url.path))
        guard path.hasPrefix("/") else { return url }
        var hops = 0
        var resolved = ""
        var components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var index = 0
        while index < components.count {
            let candidate = resolved + "/" + components[index]
            guard let destination = fs.destinationOfSymbolicLink(URL(fileURLWithPath: candidate)) else {
                resolved = candidate
                index += 1
                continue
            }
            hops += 1
            if hops > 40 { return url }
            let rest = index + 1 < components.count ? components[(index + 1)...].joined(separator: "/") : ""
            let suffix = rest.isEmpty ? "" : "/" + rest
            path = standardize(path: destination.hasPrefix("/") ? destination + suffix : resolved + "/" + destination + suffix)
            components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            index = 0
            resolved = ""
        }
        return URL(fileURLWithPath: resolved.isEmpty ? "/" : resolved, isDirectory: url.hasDirectoryPath)
    }

    private static func contains(_ root: String, _ path: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }
}
