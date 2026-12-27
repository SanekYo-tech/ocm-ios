import XCTest
@testable import MarkdownKit

/// GFM tables, the way cmark-gfm reads them.
final class MarkdownTableTests: XCTestCase {
    private func cell(_ text: String) -> [MarkdownInline] { text.isEmpty ? [] : [.text(text)] }

    func testBasicTable() {
        assertParse("| foo | bar |\n| --- | --- |\n| baz | bim |",
                    [.table(head: [cell("foo"), cell("bar")], align: [.leading, .leading], rows: [[cell("baz"), cell("bim")]])])
        assertParse("abc | def\n--- | ---\nxyz | ghi",
                    [.table(head: [cell("abc"), cell("def")], align: [.leading, .leading], rows: [[cell("xyz"), cell("ghi")]])])
        assertParse("| abc | defghi |\n:-: | -----------:\nbar | baz",
                    [.table(head: [cell("abc"), cell("defghi")], align: [.center, .trailing], rows: [[cell("bar"), cell("baz")]])])
        assertParse("aaa | bbb | ccc | ddd | eee\n:-- | --- | :-: | --- | --:\nfff | ggg | hhh | iii | jjj",
                    [.table(head: [cell("aaa"), cell("bbb"), cell("ccc"), cell("ddd"), cell("eee")],
                            align: [.leading, .leading, .center, .leading, .trailing],
                            rows: [[cell("fff"), cell("ggg"), cell("hhh"), cell("iii"), cell("jjj")]])])
    }

    func testDelimiterRowShapes() {
        let head = [cell("a"), cell("b")]
        let expected = MarkdownBlock.table(head: head, align: [.leading, .trailing], rows: [])
        assertParse("| a | b |\n| --- | --: |", [expected])
        assertParse("| a | b |\n|---|--:|", [expected])
        assertParse("| a | b |\n--- | --:", [expected])
        assertParse("| a | b |\n---|--:|", [expected])
        assertParse("| a | b |\n  ---  |  --:  ", [expected])
        assertParse("| a | b |\n|-|-|", [MarkdownBlock.table(head: head, align: [.leading, .leading], rows: [])])
        // one hyphen with a leading colon is a left-aligned column too
        assertParse("| a | b |\n| :- | :- |", [MarkdownBlock.table(head: head, align: [.leading, .leading], rows: [])])
        // not delimiter rows: a cell needs a hyphen, and colons only at its ends
        assertParse("| a | b |\n| :: | :: |", [.paragraph([.text("| a | b |"), .softBreak, .text("| :: | :: |")])])
        assertParse("| a | b |\n| -:- | --- |", [.paragraph([.text("| a | b |"), .softBreak, .text("| -:- | --- |")])])
        assertParse("| a | b |\n| -- - | --- |", [.paragraph([.text("| a | b |"), .softBreak, .text("| -- - | --- |")])])
    }

    func testHeaderMustMatchTheDelimiterRow() {
        assertParse("| abc | def |\n| --- |\n| bar |",
                    [.paragraph([.text("| abc | def |"), .softBreak, .text("| --- |"), .softBreak, .text("| bar |")])])
        // once rejected, a paragraph never becomes a table
        assertParse("| abc | def |\n| --- |\n| --- |",
                    [.paragraph([.text("| abc | def |"), .softBreak, .text("| --- |"), .softBreak, .text("| --- |")])])
    }

    func testRowsArePaddedAndCut() {
        assertParse("| abc | def |\n| --- | --- |\n| bar |\n| bar | baz | boo |",
                    [.table(head: [cell("abc"), cell("def")], align: [.leading, .leading],
                            rows: [[cell("bar"), []], [cell("bar"), cell("baz")]])])
        assertParse("| abc | def |\n| --- | --- |\n|     |     |",
                    [.table(head: [cell("abc"), cell("def")], align: [.leading, .leading], rows: [[[], []]])])
        assertParse("| abc | def |\n| --- | --- |", [.table(head: [cell("abc"), cell("def")], align: [.leading, .leading], rows: [])])
        assertParse("| a | b | c |\n| --- | --- | --- |\n| d || e |",
                    [.table(head: [cell("a"), cell("b"), cell("c")], align: [.leading, .leading, .leading],
                            rows: [[cell("d"), [], cell("e")]])])
    }

    func testEscapedPipes() {
        assertParse("| f\\|oo  |\n| ------ |\n| b `\\|` az |",
                    [.table(head: [cell("f|oo")], align: [.leading], rows: [[[.text("b "), .code("|"), .text(" az")]]])])
        // an unescaped pipe is a separator even inside a code span, as GitHub renders it
        assertParse("| a | b |\n| - | - |\n| `x|y` | z |",
                    [.table(head: [cell("a"), cell("b")], align: [.leading, .leading], rows: [[cell("`x"), cell("y`")]])])
    }

    func testWhatEndsATable() {
        let head = [cell("abc"), cell("def")]
        let rows = [[cell("bar"), cell("baz")]]
        let table = MarkdownBlock.table(head: head, align: [.leading, .leading], rows: rows)
        // a blank line
        assertParse("| abc | def |\n| --- | --- |\n| bar | baz |\n\nbar", [table, .paragraph([.text("bar")])])
        // another block structure
        assertParse("| abc | def |\n| --- | --- |\n| bar | baz |\n> bar", [table, .quote([.paragraph([.text("bar")])])])
        assertParse("| abc | def |\n| --- | --- |\n| bar | baz |\n---", [table, .rule])
        assertParse("| abc | def |\n| --- | --- |\n| bar | baz |\n# h", [table, .heading(level: 1, text: [.text("h")])])
        assertParse("| abc | def |\n| --- | --- |\n| bar | baz |\n```\nc\n```", [table, .code(language: "", code: "c\n")])
        assertParse("| abc | def |\n| --- | --- |\n| bar | baz |\n- item\n| c |",
                    [table, .list(items: [MarkdownItem(text: [.text("item"), .softBreak, .text("| c |")])],
                                  ordered: false, start: 1, loose: false)])
        assertParse("| abc | def |\n| --- | --- |\n| bar | baz |\n    code", [table, .code(language: "", code: "code\n")])
        // any other line is a row, padded or cut to the header's width
        assertParse("| abc | def |\n| --- | --- |\n| bar | baz |\nbar\nbar",
                    [.table(head: head, align: [.leading, .leading],
                            rows: [rows[0], [cell("bar"), []], [cell("bar"), []]])])
    }

    func testTableNeedsAHeaderLine() {
        // a setext underline wins over a delimiter row, and a delimiter row alone is a paragraph
        assertParse("abc\n---\ndef", [.heading(level: 2, text: [.text("abc")]), .paragraph([.text("def")])])
        assertParse("| --- |", [.paragraph([.text("| --- |")])])
        assertParse("# h\n| --- |", [.heading(level: 1, text: [.text("h")]), .paragraph([.text("| --- |")])])
        // the lines before the header stay a paragraph
        assertParse("123\n456\n| a | b |\n| ---| --- |\nd | e",
                    [.paragraph([.text("123"), .softBreak, .text("456")]),
                     .table(head: [cell("a"), cell("b")], align: [.leading, .leading], rows: [[cell("d"), cell("e")]])])
    }

    func testTablesInContainers() {
        let table = MarkdownBlock.table(head: [cell("a"), cell("b")], align: [.leading, .leading], rows: [[cell("1"), cell("2")]])
        assertParse("> | a | b |\n> | - | - |\n> | 1 | 2 |", [.quote([table])])
        assertParse("- | a |\n  | - |\n  | 1 |", [.list(items: [MarkdownItem(text: [], checked: nil, children: [
            .table(head: [cell("a")], align: [.leading], rows: [[cell("1")]])])], ordered: false, start: 1, loose: false)])
        // a table in an item does not make the list loose
        assertParse("- | a |\n  | - |\n- b",
                    [.list(items: [MarkdownItem(text: [], checked: nil, children: [.table(head: [cell("a")], align: [.leading], rows: [])]),
                                   MarkdownItem(text: [.text("b")])], ordered: false, start: 1, loose: false)])
        assertParse("- x\n\n  | a |\n  | - |\n\n  y\n- b",
                    [.list(items: [MarkdownItem(text: [.text("x")], checked: nil, children: [
                        .table(head: [cell("a")], align: [.leading], rows: []), .paragraph([.text("y")])]),
                        MarkdownItem(text: [.text("b")])], ordered: false, start: 1, loose: true)])
    }

    func testCellsAreTrimmedAndKeepTheirText() {
        // cells are inline content, like a paragraph
        assertParse("|  a  |\n| - |\n|  **b**  |",
                    [.table(head: [cell("a")], align: [.leading], rows: [[[.strong([.text("b")])]]])])
        // an escaped backslash stays in the cell for the inline parser, and the pipe after it separates
        assertParse("| a\\|b | c |\n| - | - |\n| d\\\\|e | f |",
                    [.table(head: [cell("a|b"), cell("c")], align: [.leading, .leading],
                            rows: [[cell("d\\"), cell("e")]])])
    }
}
