import XCTest
@testable import MarkdownKit

/// The streaming property: parsing a prefix of a document gives, for every block that
/// is complete in the prefix, the same block as the full document. Plus robustness
/// against hostile input and the parse time of a long chat answer.
final class MarkdownStreamingTests: XCTestCase {
    /// A realistic chat answer of 40 lines: headings, lists, a table, code, a quote.
    static let document = [
        "## Setting up the project",
        "",
        "First, create the package and open it:",
        "",
        "```bash",
        "swift package init --type executable",
        "cd Hello",
        "```",
        "",
        "Then edit `Sources/main.swift`:",
        "",
        "1. Import Foundation.",
        "2. Print a greeting.",
        "   - Keep it short.",
        "   - Use the user's name.",
        "3. Run `swift run`.",
        "",
        "### Options",
        "",
        "| Flag | Meaning | Default |",
        "| :-- | :-: | --: |",
        "| `-v` | verbose | off |",
        "| `-o` | output path | `.` |",
        "",
        "Notes:",
        "",
        "> The cache is rebuilt when the manifest changes.",
        "> Keep the Derived Data folder small.",
        "",
        "- **Fast**: no network access.",
        "- *Slow* (default): resolves dependencies.",
        "",
        "---",
        "",
        "## Troubleshooting",
        "",
        "If the build fails, check the following:",
        "",
        "- The Swift toolchain version (5.9 or later)",
        "    - `swift --version` prints it",
        "- The package manifest",
        "",
        "That is all. Good luck!",
    ].joined(separator: "\n")

    private var lines: [String] { MarkdownStreamingTests.document.components(separatedBy: "\n") }

    /// Everything but the last block of a prefix (which may still be in progress) is
    /// the same as in the full document.
    func testEveryPrefixEndsWithTheSameCompleteBlocks() {
        let full = MarkdownDocument.parse(MarkdownStreamingTests.document)
        XCTAssertGreaterThan(full.count, 8)
        var prefix = ""
        for (index, line) in lines.enumerated() {
            prefix += line + "\n"
            let parsed = MarkdownDocument.parse(prefix)
            let complete = parsed.dropLast()
            XCTAssertEqual(Array(complete), Array(full.prefix(complete.count)),
                           "after line \(index + 1): \(String(reflecting: line))")
        }
    }

    /// A heading at the left margin closes every open block, so a prefix ending right
    /// before one is complete: all of its blocks are the full document's first blocks.
    func testACutBeforeAHeadingIsComplete() {
        let full = MarkdownDocument.parse(MarkdownStreamingTests.document)
        var cuts = 0
        for (index, line) in lines.enumerated() where line.hasPrefix("#") {
            let prefix = lines[0..<index].joined(separator: "\n") + "\n"
            let parsed = MarkdownDocument.parse(prefix)
            XCTAssertEqual(parsed, Array(full.prefix(parsed.count)), "cut before line \(index + 1)")
            cuts += 1
        }
        XCTAssertEqual(cuts, 3)
    }

    /// A prefix ending in a blank line is complete once the next line is a heading too.
    func testPrefixEndingInABlankLine() {
        let full = MarkdownDocument.parse(MarkdownStreamingTests.document)
        let cut = lines[0..<9].joined(separator: "\n") + "\n"   // up to the blank line after the code fence
        let parsed = MarkdownDocument.parse(cut)
        XCTAssertEqual(parsed, Array(full.prefix(parsed.count)))
    }

    // MARK: Robustness

    /// 2 000 seeded random strings over the Markdown metacharacters never crash.
    func testFuzz() {
        let alphabet: [String] = ["-", "*", "+", "#", ">", "_", "`", "|", "(", ")", "[", "]", "!", ".", ":", "\\", "\n", "\n", " ", " ", " ", "\t", "x", "y", "z", "0", "1", "^", "~", "=", "<", "/"]
        for seed in 0..<2000 {
            // a SplitMix64 generator, seeded so that a failure can be reproduced
            var state = UInt64(seed) &* 0x2545F4914F6CDD1D
            func next() -> UInt64 {
                state = state &+ 0x9E3779B97F4A7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
                z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
                return z ^ (z >> 31)
            }
            let length = Int(next() % 60) + 1
            var text = ""
            for _ in 0..<length { text += alphabet[Int(next() % UInt64(alphabet.count))] }
            let blocks = MarkdownDocument.parse(text)
            XCTAssertEqual(blocks, blocks)
            var references: [String: MarkdownReference] = [:]
            _ = MarkdownDocument.parse(text, references: &references)
        }
    }

    /// Shapes that once made the parser loop or would make another one quadratic: a line
    /// that ends inside a marker, deep nesting, long runs of blank lines, a one-column
    /// table fed with wide rows.
    func testUnterminatedMarkersTerminate() {
        for text in ["[^", "a[^", "[^\n[^:", "  [^label", "> [^", "- [^", "[^]:", "[^a]: ", "``", "~~~", "<a", "<a b=\"", "<!--", "<?", "<![", "#", ">", "-", "1.", "[", "](", "|", "|-", "[a]:", "[a]: /b '", "[a]: /b ("] {
            XCTAssertEqual(MarkdownDocument.parse(text), MarkdownDocument.parse(text), String(reflecting: text))
        }
    }

    /// Hostile shapes that made other parsers quadratic or recursive without bound: deep
    /// nesting, long runs of blank lines, a table with a one-cell header and long rows.
    func testPathologicalInputFinishes() {
        let deep = String(repeating: "> ", count: 2000) + "x"
        XCTAssertEqual(MarkdownDocument.parse(deep).count, 1)
        XCTAssertEqual(quoteDepth(MarkdownDocument.parse(deep)[0]), MarkdownBlockParser.maximumDepth)
        let nested = String(repeating: "- ", count: 3000) + "x"
        XCTAssertEqual(MarkdownDocument.parse(nested).count, 1)
        let blanks = "- a\n" + String(repeating: "\n", count: 5000) + "- b"
        XCTAssertEqual(MarkdownDocument.parse(blanks).count, 1)
        let table = "| a |\n| - |\n" + String(repeating: "| b | c | d |\n", count: 2000)
        XCTAssertEqual(MarkdownDocument.parse(table).count, 1)
        let run = String(repeating: "*", count: 10000)
        XCTAssertEqual(MarkdownDocument.parse(run), [.rule])
    }

    private func quoteDepth(_ block: MarkdownBlock) -> Int {
        guard case .quote(let inner) = block, let first = inner.first else { return 0 }
        return 1 + quoteDepth(first)
    }

    // MARK: Streaming inlines

    /// A text rich in inline markup: every prefix ends, apart from its last block
    /// (which may still be in progress), with the same blocks as the full text, inline
    /// trees included. The last block itself changes while it is written: a half-made
    /// `**bold` is literal until its second `**` arrives, which is what a reader expects.
    func testInlineTreesAreStableAcrossPrefixes() {
        let lines = [
            "See **the docs** at https://example.com/docs and *write to* me@example.com.",
            "A `code span`, some ~~removed~~ text, an [edge](/url \"title\") link,",
            "an ![image](/u) and entities &amp; escapes \\*here\\* — done.",
            "",
            "[ref]: /ref \"Ref\"",
            "",
            "[^1]: The *note* with `code` and <b>html</b>.",
            "",
            "Use [ref], [ref][] and footnote[^1]; [missing] stays.",
            "",
            "| a *b* | `c` |",
            "| - | - |",
            "| ~~d~~ | [e](/u) |",
            "",
            "- item *one* with `code`",
            "  and a lazy continuation line",
            "- item two with <b>html</b> &amp; more",
            "",
            "## Heading with **emphasis** and a [link](/u)",
            "",
        ]
        let document = lines.joined(separator: "\n")
        let full = MarkdownDocument.parse(document)
        XCTAssertGreaterThan(full.count, 7)
        var prefix = ""
        for (index, line) in lines.enumerated() {
            prefix += line + "\n"
            let parsed = MarkdownDocument.parse(prefix)
            let complete = parsed.dropLast()
            XCTAssertEqual(Array(complete), Array(full.prefix(complete.count)), "after line \(index + 1): \(String(reflecting: line))")
        }
        XCTAssertEqual(MarkdownDocument.parse(document), full)
    }

    /// While a paragraph is being written, what exists is parsed: the delimiters are
    /// paired as far as they go, and the rest is literal until more text arrives.
    func testAHalfWrittenInlineIsLiteralUntilItCloses() {
        assertTree("*bold", "p(*bold)")
        assertTree("*bold*", "p(em(bold))")
        assertTree("**bold", "p(**bold)")
        assertTree("**bold**", "p(strong(bold))")
        assertTree("[link](/u", "p([link](/u)")
        assertTree("[link](/u)", "p(link(/u){link})")
        assertTree("`code", "p(`code)")
        assertTree("`code`", "p(c(code))")
        assertTree("<!-- com", "p(<!-- com)")
        assertTree("<!-- comment -->", "p(html(<!-- comment -->))")
        assertTree("<a href=\"x\"", "p(<a href=\"x\")")
        assertTree("<a href=\"x\">", "p(html(<a href=\"x\">))")
    }

    /// A definition counts wherever it is in the text, so a paragraph that is complete
    /// in a prefix may still change when its reference or footnote definition arrives
    /// later: the spec's rule, and the one exception to the streaming property.
    func testADefinedLaterReferenceChangesTheEarlierParagraph() {
        let prefix = MarkdownDocument.parse("[ref]\n")
        XCTAssertEqual(prefix.last, .paragraph([.text("[ref]")]))
        let full = MarkdownDocument.parse("[ref]\n\n[ref]: /u\n")
        XCTAssertEqual(full, [.paragraph([.link(text: [.text("ref")], url: "/u", title: nil)])])
        // the first definition of a label wins, wherever it is
        let twice = MarkdownDocument.parse("[ref]: /u\n\n[ref]\n\n[ref]: /v\n")
        XCTAssertEqual(twice.dropFirst().last, .paragraph([.link(text: [.text("ref")], url: "/u", title: nil)]))
        // a footnote reference resolves only once its definition is in the text
        assertParse("Note[^1]\n", [.paragraph([.text("Note[^1]")])])
        assertParse("Note[^1]\n\n[^1]: n", [.paragraph([.text("Note"), .footnoteReference("1")]),
                                           .footnoteDefinition(label: "1", blocks: [.paragraph([.text("n")])])])
    }

    // MARK: Hostile inline input

    /// Shapes that would make an inline parser quadratic or recursive without bound:
    /// long runs of every metacharacter, deeply nested brackets and parentheses, many
    /// small links, and long autolink candidates. All must finish well under a second.
    func testHostileInlineInputsFinishQuickly() {
        let shapes: [(name: String, text: String)] = [
            ("a run of stars", "a " + String(repeating: "*", count: 10_000) + " b"),
            ("paired stars", String(repeating: "*a*", count: 5_000)),
            ("nested stars", String(repeating: "***a***", count: 3_000)),
            ("underscores in words", String(repeating: "a_b_", count: 5_000)),
            ("tildes", String(repeating: "~~a~~", count: 5_000)),
            ("open brackets", String(repeating: "[", count: 10_000)),
            ("closed brackets", String(repeating: "[", count: 5_000) + "a" + String(repeating: "]", count: 5_000)),
            ("backticks", "a " + String(repeating: "`", count: 10_000) + " b"),
            ("unmatched code spans", String(repeating: "`a", count: 5_000)),
            ("angle brackets", String(repeating: "<", count: 10_000)),
            ("ampersands", String(repeating: "&", count: 10_000)),
            ("unknown entities", String(repeating: "&notanentity;", count: 2_000)),
            ("nested parentheses", "[a](" + String(repeating: "(", count: 10_000) + String(repeating: ")", count: 10_000) + ")"),
            ("many links", String(repeating: "[a](/u)", count: 3_000)),
            ("many www", String(repeating: "www.", count: 5_000)),
            ("many addresses", String(repeating: "a@b.cc ", count: 3_000)),
            ("many comments", String(repeating: "<!--", count: 3_000)),
            ("long tag", "<a " + String(repeating: "b='c' ", count: 3_000) + ">"),
            ("long title", "[a](/u \"" + String(repeating: "t", count: 20_000) + "\")"),
        ]
        for shape in shapes {
            let start = Date()
            let blocks = MarkdownDocument.parse(shape.text)
            let elapsed = Date().timeIntervalSince(start)
            XCTAssertFalse(blocks.isEmpty, shape.name)
            XCTAssertLessThan(elapsed, 0.5, "\(shape.name) took \(elapsed) s")
        }
    }

    /// A 150 KB document parses in well under a second in a debug build.
    func testLongDocumentParseTime() {
        let unit = MarkdownStreamingTests.document + "\n\n" + String(repeating: "Lorem ipsum dolor sit amet, consectetur adipiscing elit. ", count: 40) + "\n\n"
        var text = ""
        while text.utf8.count < 150_000 { text += unit }
        let start = Date()
        let blocks = MarkdownDocument.parse(text)
        let elapsed = Date().timeIntervalSince(start)
        print("PERF: \(text.utf8.count) bytes parsed in \(Int(elapsed * 1000)) ms (\(blocks.count) blocks)")
        XCTAssertLessThan(elapsed, 1.0, "150 KB took \(elapsed) s")
        XCTAssertGreaterThan(blocks.count, 100)
    }
}
