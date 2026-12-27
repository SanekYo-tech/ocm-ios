import XCTest
import Foundation
@testable import BashCore

/// Direct checks of the public runtime surface of BashInterpreter and the value types.
final class RuntimeAPITests: XCTestCase {
    private func withInterpreter(_ body: (BashInterpreter, URL) throws -> Void) throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("bashcore-api-\(getpid())-\(UInt32.random(in: 0..<UInt32.max))")
        let home = root.appendingPathComponent("home")
        let work = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let env = ["PATH": "/usr/bin:/bin", "HOME": home.path, "LC_ALL": "C"]
        let state = RuntimeTestHarness.makeState(environment: env, directory: work.path,
                                                 scriptName: "bashcorpus", positionals: [])
        let facts = TestHostFacts(environment: env.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 },
                                  homeDirectory: home.path)
        let interpreter = BashInterpreter(state: state, spawner: RuntimeTestHarness.spawner,
                                          filesystem: RuntimeTestHarness.filesystem, facts: facts)
        interpreter.ensureDefaultVariables()
        try body(interpreter, work)
        interpreter.closeAllDescriptors()
        interpreter.runtime.cleanUpTemporaryFiles()
    }

    func testEvaluateExpandAndArithmetic() throws {
        try withInterpreter { interpreter, _ in
            XCTAssertEqual(interpreter.run(text: "x='hello world'"), 0)
            let quoted = BashWord([.doubleQuoted([.parameter(BashParameter(name: "x"))])])
            XCTAssertEqual(interpreter.evaluate(quoted), "hello world")
            let unquoted = BashWord([.parameter(BashParameter(name: "x"))])
            XCTAssertEqual(interpreter.expand(unquoted), ["hello", "world"])
            XCTAssertEqual(interpreter.arithmetic("2 ** 10"), 1024)
            XCTAssertEqual(interpreter.run(text: "n=7"), 0)
            XCTAssertEqual(interpreter.arithmetic("n * 6"), 42)
            let isEqual = BashConditionalExpression.binary(
                operator: "==",
                left: BashWord([.parameter(BashParameter(name: "x"))]),
                right: BashWord([.doubleQuoted([.literal("hello world")])])
            )
            XCTAssertTrue(interpreter.test(isEqual))
            let isNotEqual = BashConditionalExpression.binary(
                operator: "!=",
                left: BashWord(literal: "a"),
                right: BashWord(literal: "b")
            )
            XCTAssertTrue(interpreter.test(isNotEqual))
        }
    }

    func testCommandSubstitutionAndSubshell() throws {
        try withInterpreter { interpreter, _ in
            let program = try BashParser.parse("echo inner")
            let result = interpreter.commandSubstitution(program)
            XCTAssertEqual(result.text, "inner")
            XCTAssertEqual(result.status, 0)
            let failing = try BashParser.parse("echo out; exit 3")
            let failed = interpreter.commandSubstitution(failing)
            XCTAssertEqual(failed.text, "out")
            XCTAssertEqual(failed.status, 3)

            let status = interpreter.subshell { child in
                _ = child.run(text: "subonly=yes")
                return 5
            }
            XCTAssertEqual(status, 5)
            XCTAssertNil(interpreter.state.variables["subonly"])
        }
    }

    func testWriteAndSource() throws {
        try withInterpreter { interpreter, work in
            let buffer = BashBuffer()
            interpreter.descriptors[1]?.close()
            interpreter.descriptors[1] = BashDescriptor(buffer: buffer)
            interpreter.write("direct\n", to: 1)
            XCTAssertEqual(String(decoding: buffer.allBytes(), as: UTF8.self), "direct\n")

            let script = work.appendingPathComponent("lib.sh")
            try Data("sourced=1\necho from-source\n".utf8).write(to: script)
            XCTAssertEqual(interpreter.source(script.path, arguments: []), 0)
            XCTAssertEqual(interpreter.state.variables["sourced"]?.value, .scalar("1"))
        }
    }

    func testProcessSubstitutionPath() throws {
        try withInterpreter { interpreter, _ in
            let program = try BashParser.parse(":")
            let path = try BashProcessSubstitution.make(program, in: interpreter, output: false)
            XCTAssertTrue(path.hasPrefix("/dev/fd/"))
            interpreter.closeDeferredProcessSubstitutionFDs()
            _ = interpreter.builtinWait([])
        }
    }

    func testValueTypes() {
        var random = BashRandom(seed: 42)
        let first = random.nextRandom()
        var copy = random
        XCTAssertEqual(copy.nextRandom(), random.nextRandom())
        XCTAssertTrue(first >= 0 && first < 32768)
        XCTAssertEqual(BashVariable(value: .scalar("x"), attributes: [.exported, .readonly]).attributes.contains(.exported), true)
        var options = BashOptions()
        XCTAssertTrue(options.braceexpand)
        options.errexit = true
        XCTAssertTrue(options.errexit)
        let job = BashJob(identifier: 7, status: 0, command: "sleep 1", state: .running)
        XCTAssertEqual(job.identifier, 7)
    }
}
