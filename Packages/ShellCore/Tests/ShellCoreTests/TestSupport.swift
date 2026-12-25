import Foundation
import XCTest
@testable import ShellCore

// MARK: - Fixtures shared by the test files

enum TestSystem {
    static let iPhone = SystemInfo(userName: "mobile",
                                   groupName: "staff",
                                   uid: 501,
                                   gid: 20,
                                   nodeName: "iPhone",
                                   kernelRelease: "24.6.0",
                                   kernelVersion: "Darwin Kernel Version 24.6.0",
                                   machine: "arm64",
                                   osVersion: "iOS 18.6")
}

/// A real temporary sandbox with the layout the tests rely on:
///
///     f.txt  .hidden  -x            regular files
///     sub/a.txt  sub/deep/d.txt      a directory tree
///     src/a.ts  src/x/y/z.ts        a deeper tree for `**`
///     link -> sub                    a symlink that stays inside
///     escape -> <temporary dir>      a symlink that leaves the sandbox
final class Sandbox {
    static let fileManager = FileManager.default

    let root: URL

    init() throws {
        let fm = Sandbox.fileManager
        root = fm.temporaryDirectory.appendingPathComponent("shellcore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: Sandbox.subdirectory("sub/deep", of: root), withIntermediateDirectories: true)
        try fm.createDirectory(at: Sandbox.subdirectory("src/x/y", of: root), withIntermediateDirectories: true)
        try "hello\n".write(to: Sandbox.entry("f.txt", of: root), atomically: true, encoding: .utf8)
        try "secret\n".write(to: Sandbox.entry(".hidden", of: root), atomically: true, encoding: .utf8)
        try "dash\n".write(to: Sandbox.entry("-x", of: root), atomically: true, encoding: .utf8)
        try "a\n".write(to: Sandbox.entry("sub/a.txt", of: root), atomically: true, encoding: .utf8)
        try "deep\n".write(to: Sandbox.entry("sub/deep/d.txt", of: root), atomically: true, encoding: .utf8)
        try "export const a = 1\n".write(to: Sandbox.entry("src/a.ts", of: root), atomically: true, encoding: .utf8)
        try "export const z = 1\n".write(to: Sandbox.entry("src/x/y/z.ts", of: root), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: Sandbox.entry("link", of: root).path, withDestinationPath: "sub")
        try fm.createSymbolicLink(atPath: Sandbox.entry("escape", of: root).path, withDestinationPath: fm.temporaryDirectory.path)
        try fm.createSymbolicLink(atPath: Sandbox.entry("dangling", of: root).path, withDestinationPath: "nowhere")
    }

    private static func entry(_ relative: String, of root: URL) -> URL {
        var url = root
        for component in relative.split(separator: "/") {
            url.appendPathComponent(String(component))
        }
        return url
    }

    private static func subdirectory(_ relative: String, of root: URL) -> URL {
        entry(relative, of: root)
    }

    var sub: URL { Sandbox.entry("sub", of: root) }
    var file: URL { Sandbox.entry("f.txt", of: root) }
    var hidden: URL { Sandbox.entry(".hidden", of: root) }
    var link: URL { Sandbox.entry("link", of: root) }
    var escape: URL { Sandbox.entry("escape", of: root) }
    var dangling: URL { Sandbox.entry("dangling", of: root) }

    var context: ShellContext {
        ShellContext(workspace: root, system: TestSystem.iPhone)
    }

    /// The physical (symlink-resolved) path, for comparisons that must hold on
    /// platforms where the temporary directory is itself a symlink.
    var physicalPath: String {
        PathResolver.normalize(PathResolver.resolvingSymlinks(root, fs: FileManagerFileSystem()).path)
    }

    func cleanup() {
        try? Sandbox.fileManager.removeItem(at: root)
    }
}

/// A path string that ignores trailing slashes and symlinked temp directories.
func normalizedPath(_ url: URL) -> String {
    PathResolver.normalize(url.path)
}

func makeAttributes(isDirectory: Bool = false,
                    isSymbolicLink: Bool = false,
                    size: Int,
                    permissions: Int,
                    date: Date,
                    links: Int = 1) -> FileAttributes {
    FileAttributes(isDirectory: isDirectory,
                   isSymbolicLink: isSymbolicLink,
                   size: size,
                   permissions: permissions,
                   modificationDate: date,
                   linkCount: links)
}

// MARK: - In-memory file system

/// A deterministic in-memory `ShellFileSystem` for exact-format tests.
struct FakeFileSystem: ShellFileSystem {
    var nodes: [String: FileAttributes]
    var links: [String: String]

    func exists(_ url: URL) -> Bool {
        nodes[PathResolver.normalize(url.path)] != nil
    }

    func isDirectory(_ url: URL) -> Bool {
        nodes[PathResolver.normalize(url.path)]?.isDirectory ?? false
    }

    func isSymbolicLink(_ url: URL) -> Bool {
        links[PathResolver.normalize(url.path)] != nil
    }

    func destinationOfSymbolicLink(_ url: URL) -> String? {
        links[PathResolver.normalize(url.path)]
    }

    func attributes(_ url: URL) throws -> FileAttributes {
        guard let attributes = nodes[PathResolver.normalize(url.path)] else {
            throw CocoaError(.fileNoSuchFile)
        }
        return attributes
    }

    func children(_ url: URL) throws -> [URL] {
        let directory = PathResolver.normalize(url.path)
        let prefix = directory == "/" ? "/" : directory + "/"
        // A symlink is both a node (it has attributes) and a link (it has a target); list it once.
        let names = Set(Array(nodes.keys) + Array(links.keys))
        return names
            .filter { name in
                name != directory && name.hasPrefix(prefix) && !name.dropFirst(prefix.count).contains("/")
            }
            .sorted()
            .map { URL(fileURLWithPath: $0, isDirectory: nodes[$0]?.isDirectory ?? false) }
    }
}
