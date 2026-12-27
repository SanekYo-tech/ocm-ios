import XCTest
@testable import MarkdownKit

/// GFM task list items and GitHub-style footnote definitions and references.
final class MarkdownTaskAndFootnoteTests: XCTestCase {
    // MARK: Task list items

    func testTaskItems() {
        assertTree("- [ ] foo\n- [x] bar", "ul(<[ ] foo> <[x] bar>)")
        assertParse("- [ ] foo\n- [x] bar",
                    [.list(items: [MarkdownItem(text: [.text("foo")], checked: false),
                                   MarkdownItem(text: [.text("bar")], checked: true)],
                           ordered: false, start: 1, loose: false)])
        assertTree("- [X] baz", "ul(<[x] baz>)")
        assertTree("- [x] foo\n  - [ ] bar\n  - [x] baz\n- [ ] bim", "ul(<[x] foo | ul(<[ ] bar> <[x] baz>)> <[ ] bim>)")
        assertTree("1. [x] done\n2. [ ] todo", "ol(<[x] done> <[ ] todo>)")
        assertTree("- [ ]   foo  ", "ul(<[ ] foo>)")
        assertTree("- [ ]\n- [x] \n- [ ]\tfoo", "ul(<[ ]> <[x] > <[ ] foo>)")
    }

    func testWhatIsNotATaskItem() {
        assertTree("[ ] foo", "p([ ] foo)")
        assertTree("> [ ] x", "quote(p([ ] x))")
        assertTree("- [y] foo", "ul(<[y] foo>)")
        assertTree("-[ ] foo", "p(-[ ] foo)")
        // the marker must be followed by a space or a tab
        assertTree("- [ ]", "ul(<[ ]>)")
        // only the item's first paragraph counts
        assertTree("- foo\n\n  [ ] bar", "ull(<foo | p([ ] bar)>)")
        // a heading before the paragraph does not count either
        assertTree("- # h\n  [ ] x", "ul(<| h1(h) p([ ] x)>)")
    }

    // MARK: Footnote definitions

    func testFootnoteDefinitions() {
        assertTree("[^1]: note", "fn(1){p(note)}")
        // a label with whitespace in it is not a footnote label; the line is then a
        // plain link reference definition, which is not content either
        var references: [String: MarkdownReference] = [:]
        XCTAssertEqual(MarkdownDocument.parse("[^two words]: x", references: &references), [])
        XCTAssertEqual(references, ["^two words": MarkdownReference(destination: "x")])
        assertTree("[^1]: one\n\n    two", "fn(1){p(one) p(two)}")
        assertTree("[^1]: one\n    continued", "fn(1){p(one\ncontinued)}")
        assertTree("[^1]: one\nlazy line", "fn(1){p(one\nlazy line)}")
        assertTree("[^1]: text\n\n        code", "fn(1){p(text) code(code\\n)}")
        assertTree("[^1]:\n    after a blank first line", "fn(1){p(after a blank first line)}")
        assertTree("[^1]: - a\n    - b\n\n    > q", "fn(1){ul(<a> <b>) quote(p(q))}")
        assertTree("para\n[^1]: note", "p(para) fn(1){p(note)}")
        assertTree("[^a]: first\n[^b]: second\n\n[^a]: again", "fn(a){p(first)} fn(b){p(second)} fn(a){p(again)}")
        assertTree("- item\n\n  [^1]: in an item", "ull(<item | fn(1){p(in an item)}>)")
        // a label needs at least one character, and a definition needs its colon
        assertTree("[]: x\n[^]: y\n[^a] z", "p([]: x\n[^]: y\n[^a] z)")
    }

    // MARK: Footnote references

    func testFootnoteReferences() {
        assertParse("Text[^1]\n\n[^1]: note",
                    [.paragraph([.text("Text"), .footnoteReference("1")]),
                     .footnoteDefinition(label: "1", blocks: [.paragraph([.text("note")])])])
        assertParse("[^1]: note\n\nBefore[^1] and[^1] after.",
                    [.footnoteDefinition(label: "1", blocks: [.paragraph([.text("note")])]),
                     .paragraph([.text("Before"), .footnoteReference("1"), .text(" and"), .footnoteReference("1"), .text(" after.")])])
        // a reference without a definition is plain text, escapes resolved
        assertParse("Text[^1] and [^2 x]", [.paragraph([.text("Text[^1] and [^2 x]")])])
        assertParse("[^a]: n\n\n\\[^a] escaped", [.footnoteDefinition(label: "a", blocks: [.paragraph([.text("n")])]),
                                                .paragraph([.text("[^a] escaped")])])
        // labels match case-insensitively
        assertParse("[^Note]: n\n\nsee [^note]", [.footnoteDefinition(label: "Note", blocks: [.paragraph([.text("n")])]),
                                                 .paragraph([.text("see "), .footnoteReference("note")])])
        // in headings and table cells too
        assertParse("[^k]: n\n\n# Title[^k]\n\n| a[^k] | b |\n| - | - |",
                    [.footnoteDefinition(label: "k", blocks: [.paragraph([.text("n")])]),
                     .heading(level: 1, text: [.text("Title"), .footnoteReference("k")]),
                     .table(head: [[.text("a"), .footnoteReference("k")], [.text("b")]], align: [.leading, .leading], rows: [])])
        assertParse("- [ ] task[^1]\n\n[^1]: n",
                    [.list(items: [MarkdownItem(text: [.text("task"), .footnoteReference("1")], checked: false)],
                           ordered: false, start: 1, loose: false),
                     .footnoteDefinition(label: "1", blocks: [.paragraph([.text("n")])])])
    }
}
