import Foundation
import XCTest
@testable import OpenCodeMobile

/// The WASI modules the app embeds in `Resources/wasm`: the bundle manifest lists
/// exactly what is shipped, every listed module is on the shell's PATH, and the
/// utilities the app relies on do real work in the app's own interpreter (wasm3 of
/// ios_system, not the one the smoke tests of `tools/wasi` run under).
final class WasiUtilitiesTests: XCTestCase {
    private var sandbox: TestSandbox!

    override func setUpWithError() throws {
        try super.setUpWithError()
        sandbox = try TestSandbox()
        // Nothing from an earlier test may still be queued or running.
        ShellRunner.shared.cancelAll()
    }

    override func tearDownWithError() throws {
        ShellRunner.shared.cancelAll()
        sandbox?.remove()
        sandbox = nil
        try super.tearDownWithError()
    }

    private func run(_ command: String, timeout: TimeInterval = 30) async throws -> ShellResult {
        try await runShell(command, cwd: sandbox.path, timeout: timeout)
    }

    // MARK: bundle

    private static var wasmDirectory: URL {
        // The folder reference sits at the top of the app bundle.
        Bundle.main.bundleURL.appendingPathComponent("wasm", isDirectory: true)
    }

    /// `Resources/wasm/MANIFEST.json`, written by `tools/wasi/bundle_manifest.py` from the
    /// build manifest: one entry per embedded module with its status on the app's interpreter.
    private static func manifest() throws -> (modules: [(name: String, status: String)], json: [String: Any]) {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "MANIFEST", withExtension: "json", subdirectory: "wasm"),
                                "Resources/wasm/MANIFEST.json is not in the bundle")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
                                 "Resources/wasm/MANIFEST.json is not a JSON object")
        let entries = try XCTUnwrap(json["modules"] as? [[String: Any]], "the bundle manifest lists no modules")
        let modules = entries.compactMap { entry -> (String, String)? in
            guard let name = entry["module"] as? String else { return nil }
            return (name, entry["status"] as? String ?? "")
        }
        XCTAssertFalse(modules.isEmpty)
        return (modules, json)
    }

    private func require(_ tool: String) async throws {
        let manifest = try Self.manifest()
        guard manifest.modules.contains(where: { $0.name == tool }) else {
            throw XCTSkip("\(tool).wasm3 is not embedded in this build")
        }
    }

    func testManifestListsTheBundledModulesAndNothingElse() throws {
        let manifest = try Self.manifest()
        let files = try FileManager.default.contentsOfDirectory(at: Self.wasmDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wasm3" }
            .map { $0.deletingPathExtension().lastPathComponent }
        XCTAssertEqual(Set(files), Set(manifest.modules.map(\.name)),
                       "every .wasm3 in Resources/wasm needs an entry in MANIFEST.json and the other way round")
        // Nothing broken is shipped: the status is the one the smoke tests gave the module
        // on the app's own interpreter.
        let notWorking = manifest.modules.filter { $0.status != "works" && $0.status != "works with notes" }
        XCTAssertEqual(notWorking.map(\.name), [], "broken modules in the bundle: \(notWorking)")
    }

    /// ios_system looks for `<name>.wasm3` on its PATH before its own command list, so
    /// `which` finds every embedded module under its bare name.
    func testWhichListsEveryEmbeddedTool() async throws {
        let names = try Self.manifest().modules.map(\.name)
        var found = Set<String>()
        for start in stride(from: 0, to: names.count, by: 12) {
            let batch = names[start..<min(start + 12, names.count)]
            let result = try await run("which " + batch.joined(separator: " "))
            // A name ios_system does not know is skipped and makes `which` exit with 1;
            // the ones it printed are what matters here.
            found.formUnion(result.output.split(separator: "\n").map(String.init))
        }
        XCTAssertEqual(found, Set(names), "which must list every embedded module")
    }

    // MARK: the tools by name

    func testPrintfFormatsItsArguments() async throws {
        let plain = try await run("printf '%s\\n' hi; printf '%05d|%s\\n' 42 there")
        XCTAssertEqual(plain.code, ShellExitCode.ok, plain.output)
        XCTAssertEqual(plain.output, "hi\n00042|there\n")

        // Floating point formats go through the long-double printf of wasi-libc, which
        // is linked into the module on purpose (without it the module traps).
        let floats = try await run("printf '%5.2f|%e|%g\\n' 1.5 1500 0.0001")
        XCTAssertEqual(floats.code, ShellExitCode.ok, floats.output)
        XCTAssertEqual(floats.output, " 1.50|1.500000e+03|0.0001\n")
    }

    func testSeqCountsAndFormats() async throws {
        let integers = try await run("seq 3; seq -s , 2 2 10")
        XCTAssertEqual(integers.code, ShellExitCode.ok, integers.output)
        XCTAssertEqual(integers.output, "1\n2\n3\n2,4,6,8,10\n")

        let fractions = try await run("seq -f '%g' 1 0.5 2")
        XCTAssertEqual(fractions.code, ShellExitCode.ok, fractions.output)
        XCTAssertEqual(fractions.output, "1\n1.5\n2\n")
    }

    func testCmpComparesFilesWithItsExitCodes() async throws {
        try sandbox.write("ab", named: "equal.txt")
        try sandbox.write("ab", named: "same.txt")
        try sandbox.write("ac", named: "other.txt")
        try sandbox.write("abc", named: "longer.txt")

        let equal = try await run("cmp equal.txt same.txt; echo $?", timeout: 5)
        XCTAssertEqual(equal.output, "0\n", equal.output)

        let different = try await run("cmp equal.txt other.txt; echo $?", timeout: 5)
        XCTAssertEqual(different.output, "equal.txt other.txt differ: char 2, line 1\n1\n", different.output)

        let silent = try await run("cmp -s equal.txt other.txt; echo $?", timeout: 5)
        XCTAssertEqual(silent.output, "1\n", silent.output)

        let shorter = try await run("cmp equal.txt longer.txt; echo $?", timeout: 5)
        XCTAssertTrue(shorter.output.contains("cmp: EOF on 'equal.txt' after byte 2, in line 1"), shorter.output)
        XCTAssertTrue(shorter.output.hasSuffix("\n1\n"), shorter.output)
    }

    func testGzipCompressesAndDecompresses() async throws {
        try sandbox.write("hello\n", named: "hello.txt")

        let pipe = try await run("gzip -c hello.txt | gzip -dc")
        XCTAssertEqual(pipe.code, ShellExitCode.ok, pipe.output)
        XCTAssertEqual(pipe.output, "hello\n")

        // In place: the archive replaces the file and is listed and tested by the tool.
        let kept = try await run("gzip -k hello.txt && gzip -t hello.txt.gz && gzip -dc hello.txt.gz")
        XCTAssertEqual(kept.code, ShellExitCode.ok, kept.output)
        XCTAssertEqual(kept.output, "hello\n")

        let replaced = try await run("cp hello.txt copy.txt && gzip copy.txt && [ ! -e copy.txt ] && gzip -d copy.txt.gz && cat copy.txt")
        XCTAssertEqual(replaced.code, ShellExitCode.ok, replaced.output)
        XCTAssertEqual(replaced.output, "hello\n")
    }

    func testBzip2CompressesAndDecompresses() async throws {
        try await require("bzip2")
        try sandbox.write("hello\n", named: "hello.txt")

        let pipe = try await run("bzip2 -c hello.txt | bzip2 -dc")
        XCTAssertEqual(pipe.code, ShellExitCode.ok, pipe.output)
        XCTAssertEqual(pipe.output, "hello\n")

        // In place: bzip2 copies the mode and timestamps of the input onto the archive,
        // which the module treats as "not available here" instead of an I/O error.
        let kept = try await run("bzip2 -k hello.txt && bzip2 -t hello.txt.bz2 && bzip2 -dc hello.txt.bz2")
        XCTAssertEqual(kept.code, ShellExitCode.ok, kept.output)
        XCTAssertEqual(kept.output, "hello\n")

        let replaced = try await run("cp hello.txt copy.txt && bzip2 copy.txt && [ ! -e copy.txt ] && bzip2 -d copy.txt.bz2 && cat copy.txt")
        XCTAssertEqual(replaced.code, ShellExitCode.ok, replaced.output)
        XCTAssertEqual(replaced.output, "hello\n")
    }

    func testYesFeedsAConsumerAndStopsAtTheClosedPipe() async throws {
        try await require("yes")
        // `yes` keeps writing until the consumer is gone; ios_system turns the closed
        // pipe into an EPIPE (F_SETNOSIGPIPE), on which the module exits with a message.
        let result = try await run("yes | head -n 3; echo done", timeout: 5)
        let lines = result.output.split(separator: "\n")
        XCTAssertEqual(lines.filter { $0 == "y" }.count, 3, result.output)
        XCTAssertEqual(lines.last, "done", result.output)
    }

    // MARK: archives with the native tar

    /// `tar` is Apple's bsdtar: it reads and writes gzip itself. With `LC_ALL=C` its locale
    /// call succeeds (no "Failed to set default locale"), and with `COPYFILE_DISABLE` it
    /// packs no AppleDouble `._` entries for the sandbox's file attributes.
    func testTarHandlesGzipWithoutLocaleWarningsAndAppleDoubleEntries() async throws {
        try sandbox.write("hello\n", named: "hello.txt")
        _ = try sandbox.directory(named: "out")

        let created = try await run("tar -czf hello.tgz hello.txt && tar -tzf hello.tgz")
        XCTAssertEqual(created.code, ShellExitCode.ok, created.output)
        XCTAssertEqual(created.output, "hello.txt\n")

        let extracted = try await run("tar -xzf hello.tgz -C out && cat out/hello.txt")
        XCTAssertEqual(extracted.code, ShellExitCode.ok, extracted.output)
        XCTAssertEqual(extracted.output, "hello\n")

        // The recipe that works with any tar: the gzip module in front of it.
        let piped = try await run("rm -rf out && mkdir out && gzip -dc hello.tgz | tar -x -C out && cat out/hello.txt")
        XCTAssertEqual(piped.code, ShellExitCode.ok, piped.output)
        XCTAssertEqual(piped.output, "hello\n")
    }

    /// An archive made on a Mac carries `._name` AppleDouble entries; they are left alone
    /// here (`COPYFILE_DISABLE`), so an extraction skips them explicitly.
    func testTarSkipsAppleDoubleEntriesWhenAsked() async throws {
        // A tarball with two members: `note.txt` and `._note.txt`, written by hand
        // (POSIX ustar, 512-byte blocks) so that the test does not depend on a Mac.
        let archive = Self.ustarWithAppleDouble()
        try archive.write(to: sandbox.url.appendingPathComponent("from-mac.tar"))

        let plain = try await run("mkdir plain && tar -xf from-mac.tar -C plain && ls -1A plain | sort")
        XCTAssertEqual(plain.code, ShellExitCode.ok, plain.output)
        XCTAssertEqual(plain.output, "._note.txt\nnote.txt\n")

        // No quotes in the middle of the argument: ios_system unquotes only an argument that
        // starts with a quote, so `--exclude='._*'` would reach tar with the quotes as part of
        // the pattern. `._*` matches no file in the shell's directory, so the glob leaves it.
        let skipped = try await run("mkdir clean && tar -xf from-mac.tar --exclude=._* -C clean && ls -1A clean")
        XCTAssertEqual(skipped.code, ShellExitCode.ok, skipped.output)
        XCTAssertEqual(skipped.output, "note.txt\n")
        let note = try await run("cat clean/note.txt")
        XCTAssertEqual(note.output, "made on a mac\n")
    }

    // MARK: native grep

    /// `grep` is the BSD grep of ios_system: it recurses in one process and knows
    /// `--include`, so the GNU module is not needed for `grep -r --include=…`.
    func testNativeGrepRecursesWithInclude() async throws {
        try sandbox.write("needle here\n", named: "a.c")
        _ = try sandbox.directory(named: "deep")
        try sandbox.write("needle deep\n", named: "deep/c.c")
        try sandbox.write("needle doc\n", named: "b.txt")
        try sandbox.write("nothing\n", named: "d.c")

        // `--include=*.c` without quotes: a quote inside an argument is kept by ios_system.
        // The order of grep's recursion is the tool's own, so the lines are compared as a set.
        let result = try await run("grep -rn --include=*.c needle .")
        XCTAssertEqual(result.code, ShellExitCode.ok, result.output)
        XCTAssertEqual(Set(result.output.split(separator: "\n").map(String.init)),
                       ["./a.c:1:needle here", "./deep/c.c:1:needle deep"])

        let excluded = try await run("grep -rln --exclude-dir=deep needle .")
        XCTAssertEqual(excluded.code, ShellExitCode.ok, excluded.output)
        XCTAssertEqual(Set(excluded.output.split(separator: "\n").map(String.init)), ["./a.c", "./b.txt"])
    }

    // MARK: environment

    /// What the shell hands to every command: `LC_ALL=C` (Darwin knows no `C.UTF-8`) and
    /// `COPYFILE_DISABLE=1` (no AppleDouble entries from Apple's tar).
    func testShellEnvironmentCarriesTheLocaleAndCopyfileSettings() async throws {
        let environment = try await withinSync(60, "shell environment") { () -> [String: String] in
            prepareShell()
            return OCMShellEnvironment()
        }
        XCTAssertEqual(environment["LC_ALL"], "C")
        XCTAssertEqual(environment["COPYFILE_DISABLE"], "1")
        XCTAssertEqual(environment["LANG"], "C.UTF-8")
    }

    // MARK: fixtures

    /// A POSIX ustar archive with `note.txt` ("made on a mac\n") and an AppleDouble
    /// `._note.txt` member, in tar order: name, mode, uid, gid, size, mtime, checksum,
    /// type. Every field is written with its full width (terminators included); the
    /// result is byte-identical to what Python's `tarfile` writes in USTAR_FORMAT.
    private static func ustarWithAppleDouble() -> Data {
        func header(_ name: String, size: Int) -> Data {
            var field = Data(count: 512)
            func put(_ text: String, at offset: Int, width: Int) {
                let bytes = Array(text.utf8)
                precondition(bytes.count == width, "\(text) is not \(width) bytes")
                field.replaceSubrange(offset..<(offset + width), with: bytes)
            }
            put(name.padding(toLength: 100, withPad: "\0", startingAt: 0), at: 0, width: 100)
            put("0000644\0", at: 100, width: 8)
            put("0000000\0", at: 108, width: 8)
            put("0000000\0", at: 116, width: 8)
            put(String(format: "%011llo\0", UInt64(size)), at: 124, width: 12)
            put("00000000000\0", at: 136, width: 12)
            put("        ", at: 148, width: 8)
            put("0", at: 156, width: 1)
            put("ustar\0", at: 257, width: 6)
            put("00", at: 263, width: 2)
            let sum = field.reduce(0) { $0 + Int($1) }
            put(String(format: "%06o\0 ", sum), at: 148, width: 8)
            return field
        }
        func member(_ name: String, _ content: String) -> Data {
            let body = Data(content.utf8)
            var data = header(name, size: body.count)
            data.append(body)
            data.append(Data(count: (512 - body.count % 512) % 512))
            return data
        }
        var archive = Data()
        archive.append(member("._note.txt", "AppleDouble metadata"))
        archive.append(member("note.txt", "made on a mac\n"))
        archive.append(Data(count: 1024))
        return archive
    }
}
