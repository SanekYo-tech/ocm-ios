import XCTest
@testable import MarkdownKit

/// Real chat answers: the shapes an AI assistant actually produces.
final class MarkdownCorpusTests: XCTestCase {
    private func kind(_ block: MarkdownBlock) -> String {
        switch block {
        case .heading: "heading"
        case .paragraph: "paragraph"
        case .list(let items, let ordered, _, _): "\(ordered ? "ol" : "ul")(\(items.count))"
        case .code: "code"
        case .quote: "quote"
        case .rule: "rule"
        case .table(_, let align, let rows): "table(\(align.count),\(rows.count))"
        case .html: "html"
        case .footnoteDefinition: "footnote"
        }
    }

    private func kinds(_ text: String) -> [String] {
        MarkdownDocument.parse(text).map(kind)
    }

    private let tea = """
    ## How to make tea

    Boil the water first. Then:

    1. Warm the pot.
    2. Add one spoon of leaves **per cup**.
       - More for a strong brew.
       - Less for a delicate one.
    3. Pour and wait three minutes.

    | Kind | Time | Temperature |
    |---|:--:|--:|
    | Green | 2 min | 80 °C |
    | Black | 3–5 min | 100 °C |

    > Don't let it steep too long,
    > or it turns bitter.

    Serve immediately. Enjoy!
    """

    func testAnswerWithStepsTableAndQuote() {
        XCTAssertEqual(kinds(tea), ["heading", "paragraph", "ol(3)", "table(3,2)", "quote", "paragraph"])
        let blocks = MarkdownDocument.parse(tea)
        XCTAssertEqual(blocks[0], .heading(level: 2, text: [.text("How to make tea")]))
        let head: [[MarkdownInline]] = [[MarkdownInline.text("Kind")], [MarkdownInline.text("Time")], [MarkdownInline.text("Temperature")]]
        let rows: [[[MarkdownInline]]] = [[[MarkdownInline.text("Green")], [MarkdownInline.text("2 min")], [MarkdownInline.text("80 °C")]],
                                          [[MarkdownInline.text("Black")], [MarkdownInline.text("3–5 min")], [MarkdownInline.text("100 °C")]]]
        XCTAssertEqual(blocks[3], .table(head: head, align: [.leading, .center, .trailing], rows: rows))
        XCTAssertEqual(blocks[4], .quote([.paragraph([.text("Don't let it steep too long,"), .softBreak, .text("or it turns bitter.")])]))
        XCTAssertEqual(blocks[5], .paragraph([.text("Serve immediately. Enjoy!")]))
        guard case .list(let items, let ordered, let start, let loose) = blocks[2] else { return XCTFail("not a list") }
        let texts: [[MarkdownInline]] = [[.text("Warm the pot.")],
                                         [.text("Add one spoon of leaves "), .strong([.text("per cup")]), .text(".")],
                                         [.text("Pour and wait three minutes.")]]
        XCTAssertEqual(items.map(\.text), texts)
        XCTAssertEqual(items[1].children, [.list(items: [MarkdownItem(text: [.text("More for a strong brew.")]),
                                                          MarkdownItem(text: [.text("Less for a delicate one.")])],
                                                 ordered: false, start: 1, loose: false)])
        XCTAssertTrue(ordered)
        XCTAssertEqual(start, 1)
        XCTAssertFalse(loose)
    }

    private let troubleshooting = """
    ### Troubleshooting

    If the app does not start, try these in order:

    - [ ] Check that the server is running.
    - [x] Restart the app.
      - On iOS: swipe up and relaunch.
      - On Android: force stop in settings.
    - [ ] Reinstall.

    See the logs[^1] for details, or run:

    ```
    tail -f ~/Library/Logs/app.log
    ```

    [^1]: The logs are in `~/Library/Logs`.

    ---

    Still stuck? Contact support.
    """

    func testAnswerWithTaskListCodeAndFootnote() {
        XCTAssertEqual(kinds(troubleshooting), ["heading", "paragraph", "ul(3)", "paragraph", "code", "footnote", "rule", "paragraph"])
        let blocks = MarkdownDocument.parse(troubleshooting)
        XCTAssertEqual(blocks[0], .heading(level: 3, text: [.text("Troubleshooting")]))
        guard case .list(let items, _, _, let loose) = blocks[2] else { return XCTFail("not a list") }
        XCTAssertEqual(items.map(\.checked), [false, true, false])
        let texts: [[MarkdownInline]] = [[.text("Check that the server is running.")],
                                         [.text("Restart the app.")],
                                         [.text("Reinstall.")]]
        XCTAssertEqual(items.map(\.text), texts)
        XCTAssertEqual(items[1].children, [.list(items: [MarkdownItem(text: [.text("On iOS: swipe up and relaunch.")]),
                                                           MarkdownItem(text: [.text("On Android: force stop in settings.")])],
                                                  ordered: false, start: 1, loose: false)])
        XCTAssertFalse(loose)
        XCTAssertEqual(blocks[3], .paragraph([.text("See the logs"), .footnoteReference("1"), .text(" for details, or run:")]))
        XCTAssertEqual(blocks[4], .code(language: "", code: "tail -f ~/Library/Logs/app.log\n"))
        XCTAssertEqual(blocks[5], .footnoteDefinition(label: "1", blocks: [.paragraph([.text("The logs are in "), .code("~/Library/Logs"), .text(".")])]))
        XCTAssertEqual(blocks[6], .rule)
    }

    private let glued = """
    ## Summary
    The answer is **42**.
    - first
    - second
    ```python
    print(42)
    ```
    """

    /// Nothing breaks when the author leaves out the blank lines between blocks.
    func testAnswerWithoutBlankLines() {
        XCTAssertEqual(kinds(glued), ["heading", "paragraph", "ul(2)", "code"])
        assertParse(glued, TreeDSL.parse("h2(Summary) p(The answer is strong(42).) ul(<first> <second>) code(python,print\\(42\\)\\n)"))
    }

    func testLineEndingsFromDifferentClients() {
        let expected: [MarkdownBlock] = [.paragraph([.text("one"), .softBreak, .text("two")]), .heading(level: 1, text: [.text("h")])]
        assertParse("one\r\ntwo\r\n\r\n# h\r\n", expected)
        assertParse("one\rtwo\r\r# h\r", expected)
        assertParse("\u{FEFF}one\u{2028}two\u{2028}\u{2028}# h", expected)
    }

    func testUnicodeIsNotWhitespaceForIndentation() {
        // U+00A0 is not a space for indentation rules: four of them do not make a code block
        assertTree("\u{00A0}\u{00A0}\u{00A0}\u{00A0}code", "p(\u{00A0}\u{00A0}\u{00A0}\u{00A0}code)")
        // nor a space after a list marker
        assertTree("-\u{00A0}\u{00A0}\u{00A0}item", "p(-\u{00A0}\u{00A0}\u{00A0}item)")
    }

    func testEmptyAndWhitespaceTexts() {
        for text in ["", "\n", "  \n\t\n", "\u{FEFF}", "\r\n"] {
            XCTAssertEqual(MarkdownDocument.parse(text), [], String(reflecting: text))
        }
    }
}
