import XCTest
@testable import MarkdownKit

/// ``MarkdownPlainText``: the characters a reader sees.
final class MarkdownPlainTextTests: XCTestCase {
    private func text(_ markdown: String) -> String {
        let blocks = MarkdownDocument.parse(markdown)
        guard case .paragraph(let inlines)? = blocks.first else {
            XCTFail("not a paragraph: \(String(reflecting: markdown))")
            return ""
        }
        return MarkdownPlainText.text(inlines)
    }

    func testMarkupIsStripped() {
        XCTAssertEqual(text("*a* **b** ~~c~~ `d` <b>e</b>"), "a b c d <b>e</b>")
        XCTAssertEqual(text("[e](/u \"t\")"), "e")
        XCTAssertEqual(text("![alt text](/u)"), "alt text")
        XCTAssertEqual(text("[![img](/u)](/v)"), "img")
        XCTAssertEqual(text("[*a* `b`](/u)"), "a b")
        XCTAssertEqual(text("\\* not emphasis \\[brackets\\]"), "* not emphasis [brackets]")
        XCTAssertEqual(text("&amp; &copy; &#65;"), "& © A")
        XCTAssertEqual(text("`&amp;`"), "&amp;")
    }

    func testBreaksAreNewlines() {
        XCTAssertEqual(text("a\nb"), "a\nb")
        XCTAssertEqual(text("a  \nb"), "a\nb")
        XCTAssertEqual(text("a\\\nb"), "a\nb")
        XCTAssertEqual(text("*a\nb* [c\nd](/u)"), "a\nb c\nd")
    }

    func testFootnotesAndEmptyContent() {
        XCTAssertEqual(text("[^1] and [^note]\n\n[^1]: n\n\n[^note]: m"), "[1] and [note]")
        XCTAssertEqual(MarkdownPlainText.text([.text("a"), .footnoteReference("note")]), "a[note]")
        XCTAssertEqual(text(""), "")
        XCTAssertEqual(MarkdownPlainText.text([]), "")
    }

    func testInlineArrays() {
        XCTAssertEqual(MarkdownPlainText.text([.text("a"), .softBreak, .text("b")]), "a\nb")
        XCTAssertEqual(MarkdownPlainText.text([.emphasis([.text("x"), .strong([.text("y")])]), .code("z")]), "xyz")
        // the text of a heading and of a list item is inline content, too
        guard case .heading(_, let heading) = MarkdownDocument.parse("# *a* b")[0],
              case .list(let items, _, _, _) = MarkdownDocument.parse("- [x] *done*\n- ![i](/u)")[0] else {
            return XCTFail("not a heading and a list")
        }
        XCTAssertEqual(MarkdownPlainText.text(heading), "a b")
        XCTAssertEqual(items.map { MarkdownPlainText.text($0.text) }, ["done", "i"])
    }
}
