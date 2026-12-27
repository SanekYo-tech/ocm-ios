import XCTest
@testable import BashCore

final class SmokeTests: XCTestCase {
    func testTheTreeCanBeBuilt() {
        let position = BashSourcePosition(line: 1, column: 1)
        let command = BashCommand.simple(BashSimpleCommand(words: [BashWord(literal: "true")], position: position))
        let program = BashProgram(commands: [BashCompleteCommand(list: BashAndOrList(first: .single(command, position: position)), position: position)])
        XCTAssertEqual(program.commands.count, 1)
        XCTAssertFalse(program.isEmpty)
    }
}
