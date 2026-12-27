import XCTest
@testable import MarkdownKit

final class MarkdownDocumentTests: XCTestCase {
    private func text(_ string: String) -> MarkdownInline { .text(string) }

    func testEmptyTextHasNoBlocks() {
        XCTAssertEqual(MarkdownDocument.parse(""), [])
        XCTAssertEqual(MarkdownDocument.parse("\n\n  \n"), [])
    }

    func testAParagraphKeepsItsLineBreaks() {
        XCTAssertEqual(MarkdownDocument.parse("first line\nsecond line\n\nsecond paragraph."),
                       [.paragraph([text("first line"), .softBreak, text("second line")]),
                        .paragraph([text("second paragraph.")])])
    }

    func testContentConventions() {
        // code keeps its line endings, html blocks do not end with one, headings are trimmed
        XCTAssertEqual(MarkdownDocument.parse("# Heading #\n"), [.heading(level: 1, text: [text("Heading")])])
        XCTAssertEqual(MarkdownDocument.parse("```\nfoo\n```\n"), [.code(language: "", code: "foo\n")])
        XCTAssertEqual(MarkdownDocument.parse("```swift\nfoo\n```"), [.code(language: "swift", code: "foo\n")])
        XCTAssertEqual(MarkdownDocument.parse("<div>\nfoo\n</div>\n"), [.html("<div>\nfoo\n</div>")])
    }

    func testLineEndings() {
        let expected: [MarkdownBlock] = [.paragraph([text("a"), .softBreak, text("b")])]
        XCTAssertEqual(MarkdownDocument.parse("a\nb"), expected)
        XCTAssertEqual(MarkdownDocument.parse("a\r\nb\r\n"), expected)
        XCTAssertEqual(MarkdownDocument.parse("a\rb"), expected)
        XCTAssertEqual(MarkdownDocument.parse("\u{FEFF}a\nb"), expected)
    }
}
