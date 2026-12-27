import XCTest
@testable import MarkdownKit

/// The spec's own examples, run against the HTML the spec expects: all 652 of them,
/// tag for tag, through a complete renderer. One test walks every example, so that a
/// failure names the example; the others run each section on its own.
///
/// The package always reads the GFM extensions (stage 1's decision), and GFM's
/// extended autolinks change five of the CommonMark examples: a bare `http://` URL
/// and a bare email address become links. For those five the expected HTML is what
/// cmark-gfm renders with the extension on, which was taken from it and checked.
final class MarkdownSpecTests: XCTestCase {
    /// The CommonMark examples the GFM autolink extension changes, with cmark-gfm's HTML.
    private static let changedByAutolinkExtension: [Int: String] = [
        602: "<p>&lt;<a href=\"https://foo.bar/baz\">https://foo.bar/baz</a> bim&gt;</p>\n",
        606: "<p>&lt;<a href=\"mailto:foo+@bar.example.com\">foo+@bar.example.com</a>&gt;</p>\n",
        608: "<p>&lt; <a href=\"https://foo.bar\">https://foo.bar</a> &gt;</p>\n",
        611: "<p><a href=\"https://example.com\">https://example.com</a></p>\n",
        612: "<p><a href=\"mailto:foo@bar.example.com\">foo@bar.example.com</a></p>\n",
    ]

    private func failures(in section: String?) -> [String] {
        var failures: [String] = []
        for example in SpecLoader.all where section == nil || example.section == section {
            let actual = SpecHTMLRenderer.render(MarkdownDocument.parse(example.markdown))
            let expected = Self.changedByAutolinkExtension[example.example] ?? example.html
            if actual != expected {
                failures.append("Example \(example.example) [\(example.section)] \(String(reflecting: example.markdown))\n"
                                 + SpecLoader.difference(expected, actual))
            }
        }
        return failures
    }

    func testEveryExampleMatchesTheSpecHTML() {
        let failures = failures(in: nil)
        print("SPEC: \(SpecLoader.all.count) examples checked against the spec's HTML, \(failures.count) differ")
        XCTAssertEqual(SpecLoader.all.count, 652, "the fixture should hold every example of CommonMark 0.31.2")
        XCTAssertTrue(failures.isEmpty, "\n\n" + failures.joined(separator: "\n\n"))
    }

    /// The five exceptions above are only that: the rest of the autolink section, and
    /// every example that has no bare URL or address, is the CommonMark HTML itself.
    func testOnlyTheAutolinkExamplesChangedByTheExtensionDiffer() {
        var differing: [Int] = []
        for example in SpecLoader.all where SpecHTMLRenderer.render(MarkdownDocument.parse(example.markdown)) != example.html {
            differing.append(example.example)
        }
        XCTAssertEqual(differing, Self.changedByAutolinkExtension.keys.sorted())
    }

    private func assertSection(_ section: String, file: StaticString = #filePath, line: UInt = #line) {
        let failures = self.failures(in: section)
        XCTAssertGreaterThan(SpecLoader.all.filter { $0.section == section }.count, 0, file: file, line: line)
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n\n"), file: file, line: line)
    }

    func testTabs() { assertSection("Tabs") }
    func testBackslashEscapes() { assertSection("Backslash escapes") }
    func testEntityAndNumericCharacterReferences() { assertSection("Entity and numeric character references") }
    func testPrecedence() { assertSection("Precedence") }
    func testThematicBreaks() { assertSection("Thematic breaks") }
    func testATXHeadings() { assertSection("ATX headings") }
    func testSetextHeadings() { assertSection("Setext headings") }
    func testIndentedCodeBlocks() { assertSection("Indented code blocks") }
    func testFencedCodeBlocks() { assertSection("Fenced code blocks") }
    func testHTMLBlocks() { assertSection("HTML blocks") }
    func testLinkReferenceDefinitions() { assertSection("Link reference definitions") }
    func testParagraphs() { assertSection("Paragraphs") }
    func testBlankLines() { assertSection("Blank lines") }
    func testBlockQuotes() { assertSection("Block quotes") }
    func testListItems() { assertSection("List items") }
    func testLists() { assertSection("Lists") }
    func testInlines() { assertSection("Inlines") }
    func testCodeSpans() { assertSection("Code spans") }
    func testEmphasisAndStrongEmphasis() { assertSection("Emphasis and strong emphasis") }
    func testLinks() { assertSection("Links") }
    func testImages() { assertSection("Images") }
    func testAutolinks() { assertSection("Autolinks") }
    func testRawHTML() { assertSection("Raw HTML") }
    func testHardLineBreaks() { assertSection("Hard line breaks") }
    func testSoftLineBreaks() { assertSection("Soft line breaks") }
    func testTextualContent() { assertSection("Textual content") }
}

/// The GFM spec's examples for its extensions — tables, task list items,
/// strikethrough, extended autolinks and the tag filter — against the HTML the spec
/// expects. The CommonMark core examples of that spec are 0.29 and are not run.
final class GFMSpecTests: XCTestCase {
    private func failures(in name: String?) -> [String] {
        var failures: [String] = []
        for example in SpecLoader.gfm where example.extension != nil && (name == nil || example.extension == name) {
            // the tag filter is a rendering sanitisation; every other example renders raw
            let actual = SpecHTMLRenderer.render(MarkdownDocument.parse(example.markdown), filteringTags: true)
            if actual != example.html {
                failures.append("Example \(example.example) [\(example.section)] \(String(reflecting: example.markdown))\n"
                                 + SpecLoader.difference(example.html, actual))
            }
        }
        return failures
    }

    func testEveryExtensionExampleMatchesTheSpecHTML() {
        let failures = failures(in: nil)
        print("GFM: \(SpecLoader.gfm.filter { $0.extension != nil }.count) extension examples checked, \(failures.count) differ")
        XCTAssertTrue(failures.isEmpty, "\n\n" + failures.joined(separator: "\n\n"))
    }

    func testTables() { XCTAssertTrue(failures(in: "table").isEmpty, failures(in: "table").joined(separator: "\n\n")) }
    func testTaskListItems() { XCTAssertTrue(failures(in: "disabled").isEmpty, failures(in: "disabled").joined(separator: "\n\n")) }
    func testStrikethrough() { XCTAssertTrue(failures(in: "strikethrough").isEmpty, failures(in: "strikethrough").joined(separator: "\n\n")) }
    func testAutolinks() { XCTAssertTrue(failures(in: "autolink").isEmpty, failures(in: "autolink").joined(separator: "\n\n")) }
    func testTagFilter() { XCTAssertTrue(failures(in: "tagfilter").isEmpty, failures(in: "tagfilter").joined(separator: "\n\n")) }
}
