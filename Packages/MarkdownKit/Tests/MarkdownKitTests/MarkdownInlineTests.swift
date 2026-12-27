import XCTest
@testable import MarkdownKit

/// Escapes, entity references, code spans and line breaks (§6.1, 6.3, 6.5, 6.9), rule
/// by rule, with the exact inline trees.
final class MarkdownInlineTests: XCTestCase {
    private func blocks(_ markdown: String) -> [MarkdownBlock] {
        MarkdownDocument.parse(markdown)
    }

    // MARK: - Backslash escapes (§6.1)

    func testEveryAsciiPunctuationCanBeEscaped() {
        let punctuation = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"
        for character in punctuation {
            let escaped = "\\" + String(character)
            XCTAssertEqual(blocks(escaped), [.paragraph([.text(String(character))])], String(reflecting: escaped))
        }
    }

    func testAnythingElseAfterABackslashIsLiteral() {
        // a letter, a digit, a space, a tab and a non-ASCII character: the backslash stays
        assertTree(#"\a \3 \ é　"#, #"p(\a \3 \  é　)"#)
        // a backslash before a line ending is a hard break, the backslash goes
        assertTree("foo\\\nbar", "p(foo\\Nbar)")
        // an even number of backslashes is text and the break stays soft
        assertTree("foo" + String(repeating: "\\", count: 2) + "\nbaz", #"p(foo\\\nbaz)"#)
        // a backslash at the very end is text
        assertTree("foo\\", #"p(foo\\)"#)
        // escapes do not work inside code spans, autolinks or raw HTML
        assertHTML("`foo\\`", "<code>foo\\</code>")
        assertHTML("<http://a.b/\\*>", "<a href=\"http://a.b/%5C*\">http://a.b/\\*</a>")
        assertHTML("<a href=\"\\*\">", "<a href=\"\\*\">")
    }

    func testEscapedBlockMarkersAreText() {
        // escapes are resolved before any delimiter is read
        assertTree(#"\*not emphasized\*"#, #"p(*not emphasized*)"#)
        assertTree(#"\[not a link](/foo)"#, #"p([not a link](/foo))"#)
        assertTree(#"\`not code`"#, "p(`not code`)")
        assertTree("1\\. not a list", "p(1. not a list)")
        assertTree(##"\# not a heading"##, "p(# not a heading)")
        assertTree(#"\[foo]: /url "not a reference""#, #"p([foo]: /url "not a reference")"#)
        assertTree(#"\&ouml; not a character entity"#, "p(&ouml; not a character entity)")
        assertTree(#"\\*emphasis*"#, #"p(\\em(emphasis))"#)
    }

    // MARK: - Entity and numeric character references (§6.2)

    func testNamedReferencesNeedTheirSemicolonAndAreCaseSensitive() {
        assertHTML("&nbsp; &amp; &copy; &AElig; &Dcaron;", "\u{00A0} &amp; © Æ Ď")
        assertHTML("&frac34; &HilbertSpace; &DifferentialD;", "¾ ℋ ⅆ")
        assertHTML("&ClockwiseContourIntegral; &ngE;", "∲ ≧\u{0338}")
        // HTML5 also knows `&copy`, the spec does not
        assertHTML("&copy &nbsp &ouml", "&amp;copy &amp;nbsp &amp;ouml")
        assertHTML("&MadeUpEntity; &notanentity;", "&amp;MadeUpEntity; &amp;notanentity;")
        // the names are case sensitive, and the list holds a few uppercase ones of its own
        assertHTML("&amp; &AMP; &Amp;", "&amp; &amp; &amp;Amp;")
        assertHTML("&COPY; &QUOT; &lt; &LT;", "© &quot; &lt; &LT;")
        assertHTML("&notin; &notit; &NotEqualTilde;", "∉ &amp;notit; ≂\u{0338}")
        // the longest name
        assertHTML("&CounterClockwiseContourIntegral;", "∳")
        // one reference is resolved once: the result is never read again
        assertHTML("&amp;lt;", "&amp;lt;")
        assertHTML("&amp;#35;", "&amp;#35;")
        // nothing but a name ends a reference: text follows an unknown one untouched
        assertHTML("&nbsp;x &nbsp_x; &amp&quot", "\u{00A0}x &amp;nbsp_x; &amp;amp&quot")
        assertHTML("&; &x ; &amp ;", "&amp;; &amp;x ; &amp;amp ;")
        assertHTML("&\n;", "&amp;\n;")
        // a name longer than any in the list stays as it is
        assertHTML("&" + String(repeating: "a", count: 40) + ";", "&amp;" + String(repeating: "a", count: 40) + ";")
    }

    func testDecimalReferences() {
        assertHTML("&#35;", "#")
        assertHTML("&#0; &#x0; &#00;", "\u{FFFD} \u{FFFD} \u{FFFD}")
        assertHTML("&#1234; &#992;", "Ӓ Ϡ")
        assertHTML("&#1; &#9; &#10; &#13;", "\u{01} \u{09} \n \u{0D}")
        // up to seven digits
        assertHTML("&#0000035; &#00000035;", "# &#00000035;")
        assertHTML("&#12345678;", "&amp;#12345678;")
        // beyond the range, the surrogates and the replacement character itself
        assertHTML("&#1114111; &#1114112;", "\u{10FFFF} \u{FFFD}")
        assertHTML("&#xD800; &#xDFFF; &#xFFFD;", "\u{FFFD} \u{FFFD} \u{FFFD}")
        assertHTML("&#99999999999999999999;", "&amp;#99999999999999999999;")
        // digits must be followed by the semicolon at once
        assertHTML("&#35 &#x22; &#X22", "&amp;#35 &quot; &amp;#X22")
        assertHTML("&#; &#x; &#X;", "&amp;#; &amp;#x; &amp;#X;")
        assertHTML("&#1 2; &#[0];", "&amp;#1 2; &amp;#[0];")
    }

    func testHexadecimalReferences() {
        assertHTML("&#X22; &#XD06; &#xcab;", "&quot; ആ ಫ")
        assertHTML("&#x2; &#xA;", "\u{02} \n")
        // up to six digits, with or without leading zeros
        assertHTML("&#x035; &#x000035;", "# &#x000035;")
        assertHTML("&#x10FFFF;", "\u{10FFFF}")
        assertHTML("&#x110000; &#X110000;", "\u{FFFD} \u{FFFD}")
        assertHTML("&#87654321;", "&amp;#87654321;")
        assertHTML("&#x 1; &#xg;", "&amp;#x 1; &amp;#xg;")
    }

    func testC1ControlsAreNotRemappedToWindows1252() {
        // the spec resolves a numeric reference to the Unicode code point; the
        // Windows-1252 remapping of the C1 range that HTML5 does is not part of it,
        // as cmark confirms: `&#128;` is U+0080, not the euro sign
        assertHTML("&#128; &#146; &#x80; &#x92;", "\u{80} \u{92} \u{80} \u{92}")
        assertHTML("&#8364;", "€")
    }

    func testEntitiesResolveInEveryContextButCode() {
        assertHTML("*foo&amp;bar*", "<em>foo&amp;bar</em>")
        assertHTML("[x](/u?a=&amp;b \"t&amp;t\")", "<a href=\"/u?a=&amp;b\" title=\"t&amp;t\">x</a>")
        assertHTML("<a href=\"&amp;\">", "<a href=\"&amp;\">")
        assertHTML("`&amp;`", "<code>&amp;amp;</code>")
        assertHTML("&#42;foo&#42;\n\n*foo*", "*foo*\n\n<em>foo</em>")
        assertHTML("&#9;foo", "\tfoo")
    }

    // MARK: - Code spans (§6.3)

    func testCodeSpans() {
        // a backtick string is closed by the next run of the same length
        assertHTML("`foo`", "<code>foo</code>")
        assertHTML("``foo`bar``", "<code>foo`bar</code>")
        assertHTML("`foo `` bar`", "<code>foo `` bar</code>")
        assertHTML("` `` `", "<code>``</code>")
        // a shorter run inside is content; a longer one ends nothing
        assertHTML("`foo`bar`", "<code>foo</code>bar`")
        assertHTML("`foo``bar``", "`foo<code>bar</code>")
        assertHTML("`foo` `bar`", "<code>foo</code> <code>bar</code>")
        // line endings become spaces; one space comes off each end unless all is space
        assertHTML("`foo\nbar`", "<code>foo bar</code>")
        assertHTML("`foo   bar \nbaz`", "<code>foo   bar  baz</code>")
        assertHTML("``\nfoo\nbar  \nbaz\n``", "<code>foo bar   baz</code>")
        assertHTML("` foo `", "<code>foo</code>")
        assertHTML("`  ``  `", "<code> `` </code>")
        assertHTML("` ` `  `", "<code> </code> <code>  </code>")
        assertHTML("``\n``", "<code> </code>")
        assertHTML("`` ``", "<code> </code>")
        // everything inside is literal: escapes, entities, emphasis, tags
        assertHTML("*a `*`*", "<em>a <code>*</code></em>")
        assertHTML("`<a href=\"`\">`", "<code>&lt;a href=&quot;</code>&quot;&gt;`")
        assertHTML("`\t`", "<code>\t</code>")
        // an unmatched run is text, and the rest is parsed for what it is
        assertHTML("`", "`")
        assertHTML("``", "``")
        assertHTML("`foo", "`foo")
        assertHTML("`foo `bar`", "`foo <code>bar</code>")
        assertHTML("<https://foo.bar.`baz>`", "<a href=\"https://foo.bar.%60baz\">https://foo.bar.`baz</a>")
        // delimiters and brackets inside are not seen
        assertHTML("[not a `link](/foo`)", "[not a <code>link](/foo</code>)")
        assertHTML("*foo`*`", "*foo<code>*</code>")
    }

    func testCodeSpanContentInTheTree() {
        assertParse("` foo `", [.paragraph([.code("foo")])])
        assertParse("`  `", [.paragraph([.code("  ")])])
        assertParse("`a\r\nb`", [.paragraph([.code("a b")])])
        // a run of more than a thousand backticks is text, as in cmark
        assertParse(String(repeating: "`", count: 1001), [.paragraph([.text(String(repeating: "`", count: 1001))])])
    }

    // MARK: - Hard and soft line breaks (§6.5)

    func testHardBreaks() {
        assertTree("foo  \nbaz", #"p(foo\Nbaz)"#)
        assertTree("foo       \nbaz", #"p(foo\Nbaz)"#)
        assertTree("foo  \n     bar", #"p(foo\Nbar)"#)
        assertTree("*foo  \nbar*", #"p(em(foo\Nbar))"#)
        // a tab before the line ending is not a hard break, and is removed
        assertTree("foo\t\nbar", "p(foo\nbar)")
        assertTree("foo \t\nbar", "p(foo\nbar)")
        // two spaces at the end of the last line are just trailing whitespace
        assertTree("foo  ", "p(foo)")
        assertTree("foo\\", #"p(foo\\)"#)
        assertTree("a  \nb  ", #"p(a\Nb)"#)
        // the break is not a break inside a code span or a tag
        assertTree("`code  \nspan`", "p(c(code   span))")
        assertTree("<a href=\"foo  \nbar\">", "p(html(<a href=\"foo  \nbar\">))")
    }

    func testSoftBreaks() {
        assertTree("foo\nbaz", "p(foo\nbaz)")
        assertTree("foo \n baz", "p(foo\nbaz)")
        // a lazy continuation line keeps its indentation, which the break skips
        assertTree("> foo\n    bar", "quote(p(foo\nbar))")
        // the spaces before a soft break go, wherever the break is
        assertTree("*foo \nbar*", "p(em(foo\nbar))")
        assertTree("[foo \nbar](/u)", "p(link(/u){foo\nbar})")
        // U+2028 and U+2029 end lines like the chat clients that send them
        assertTree("foo\u{2028}bar", "p(foo\nbar)")
    }

    // MARK: - Textual content (§6.9)

    func testTextIsMergedAndTrimmed() {
        // escapes, entities and runs that meet are one text node
        assertParse(#"a\!b&#65;c"#, [.paragraph([.text("a!bAc")])])
        assertParse("&amp;&amp;", [.paragraph([.text("&&")])])
        assertParse("<a>x</a>", [.paragraph([.html("<a>"), .text("x"), .html("</a>")])])
        assertParse("*a*b*c*", [.paragraph([.emphasis([.text("a")]), .text("b"), .emphasis([.text("c")])])])
        // spaces inside a line stay; the ends of the text are trimmed
        assertParse("hello $.;'there", [.paragraph([.text("hello $.;'there")])])
        assertParse("Multiple     spaces", [.paragraph([.text("Multiple     spaces")])])
        assertParse("a  \nb", [.paragraph([.text("a"), .hardBreak, .text("b")])])
    }

    func testAnEmptyTextContainerHasNoInlines() {
        assertParse("## \n#\n### ###", [.heading(level: 2, text: []), .heading(level: 1, text: []), .heading(level: 3, text: [])])
        assertParse("| a | b |\n| - | - |\n|  | x |",
                    [.table(head: [[.text("a")], [.text("b")]], align: [.leading, .leading], rows: [[[], [.text("x")]]])])
    }
}
