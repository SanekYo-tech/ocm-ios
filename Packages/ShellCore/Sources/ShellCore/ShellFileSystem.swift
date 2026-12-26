import Foundation

/// `lstat`-style attributes of one directory entry.
///
/// A symlink is reported as a link, never as a directory, even when it points
/// at one: that is what `ls -l` and recursive listings need.
public struct FileAttributes: Sendable, Equatable {
    public var isDirectory: Bool
    public var isSymbolicLink: Bool
    public var size: Int
    /// Permission bits only (`rwxrwxrwx`, type bits masked out).
    public var permissions: Int
    public var modificationDate: Date?
    public var linkCount: Int

    public init(isDirectory: Bool,
                isSymbolicLink: Bool,
                size: Int,
                permissions: Int,
                modificationDate: Date?,
                linkCount: Int) {
        self.isDirectory = isDirectory
        self.isSymbolicLink = isSymbolicLink
        self.size = size
        self.permissions = permissions
        self.modificationDate = modificationDate
        self.linkCount = linkCount
    }

    /// A plain readable file with no metadata, used when attributes are unavailable.
    public static let unknown = FileAttributes(isDirectory: false,
                                               isSymbolicLink: false,
                                               size: 0,
                                               permissions: 0o644,
                                               modificationDate: nil,
                                               linkCount: 1)
}

/// The file system as the shell sees it.
///
/// All queries use `lstat` semantics for the final path component: a symlink
/// is a symlink, whatever it points to. Callers that want to follow a link
/// resolve it first with `PathResolver`.
public protocol ShellFileSystem: Sendable {
    /// `stat` semantics: follows symlinks (a dangling link does not exist).
    func exists(_ url: URL) -> Bool
    /// `false` for a symlink, even one that points at a directory.
    func isDirectory(_ url: URL) -> Bool
    func isSymbolicLink(_ url: URL) -> Bool
    /// `readlink`: the raw target, or `nil` when `url` is not a symlink.
    func destinationOfSymbolicLink(_ url: URL) -> String?
    /// Throws when the entry does not exist.
    func attributes(_ url: URL) throws -> FileAttributes
    /// Entries of a directory, `.` and `..` excluded. Throws when it cannot be read.
    func children(_ url: URL) throws -> [URL]
    /// Text of a file, or `nil` when it is missing, is a directory or is not UTF-8.
    /// At most `limit` bytes are read, so a huge file is never loaded whole.
    func readText(_ url: URL, limit: Int) -> String?
}

public extension ShellFileSystem {
    func readText(_ url: URL, limit: Int = 1_048_576) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: limit)) ?? Data()
        return String(data: data, encoding: .utf8)
    }
}

/// The real file system, through `FileManager`.
public struct FileManagerFileSystem: ShellFileSystem {
    public init() {}

    private var fm: FileManager { FileManager.default }

    public func exists(_ url: URL) -> Bool {
        fm.fileExists(atPath: url.path)
    }

    public func isDirectory(_ url: URL) -> Bool {
        guard !isSymbolicLink(url) else { return false }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
        return isDirectory.boolValue
    }

    public func isSymbolicLink(_ url: URL) -> Bool {
        destinationOfSymbolicLink(url) != nil
    }

    public func destinationOfSymbolicLink(_ url: URL) -> String? {
        try? fm.destinationOfSymbolicLink(atPath: url.path)
    }

    public func attributes(_ url: URL) throws -> FileAttributes {
        // attributesOfItem does not follow symlinks (lstat).
        let raw = try fm.attributesOfItem(atPath: url.path)
        let isLink = isSymbolicLink(url)
        var isDirectory = false
        if !isLink {
            var flag: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &flag) {
                isDirectory = flag.boolValue
            }
        }
        let permissions = FileManagerFileSystem.number(raw[.posixPermissions]) ?? (isDirectory ? 0o755 : 0o644)
        return FileAttributes(isDirectory: isDirectory,
                              isSymbolicLink: isLink,
                              size: FileManagerFileSystem.number(raw[.size]) ?? 0,
                              permissions: permissions & 0o777,
                              modificationDate: raw[.modificationDate] as? Date,
                              linkCount: FileManagerFileSystem.number(raw[.referenceCount]) ?? 1)
    }

    public func children(_ url: URL) throws -> [URL] {
        try fm.contentsOfDirectory(atPath: url.path).map { url.appendingPathComponent($0) }
    }

    /// Numeric attribute values are boxed differently on Darwin and Linux.
    private static func number(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber:
            return number.intValue
        case let number as Int:
            return number
        case let number as UInt:
            return Int(clamping: number)
        case let number as UInt64:
            return Int(clamping: number)
        case let number as Int64:
            return Int(clamping: number)
        default:
            return nil
        }
    }
}
