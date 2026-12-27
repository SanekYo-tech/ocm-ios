import XCTest
@testable import MarkdownKit

/// GFM strikethrough: one or two tildes, flanking like the asterisk, inside a word
/// too; only runs of the same length pair. cmark-gfm's behaviour, confirmed with it.
final class MarkdownStrikethroughTests: XCTestCase {
    func testOneOrTwoTildes() {
        assertHTML("~Hi~ Hello, world!", "<del>Hi</del> Hello, world!")
        assertHTML("~~Hi~~ Hello, ~there~ world!", "<del>Hi</del> Hello, <del>there</del> world!")
        assertHTML("~~foo~~", "<del>foo</del>")
        assertHTML("~foo~", "<del>foo</del>")
        assertHTML("a~b~c", "a<del>b</del>c")
        assertHTML("a~~b~~c", "a<del>b</del>c")
        // three or more are text, as is a run of a hundred and one
        assertHTML("~~~foo~~~", "~~~foo~~~")
        assertHTML("foo~~~bar", "foo~~~bar")
        assertHTML("~~~~", "~~~~")
        assertHTML("~", "~")
        assertHTML("~~", "~~")
        assertHTML("a ~ b", "a ~ b")
    }

    func testFlanking() {
        // like the asterisk: not after whitespace on the left, not before it on the right
        assertHTML("~ foo~", "~ foo~")
        assertHTML("~foo ~", "~foo ~")
        assertHTML("~~foo ~bar~~", "~~foo ~bar~~")
        assertHTML("~~a~ ~b~~", "~~a~ ~b~~")
        assertHTML("x~foo~x", "x<del>foo</del>x")
        assertHTML("(~foo~)", "(<del>foo</del>)")
        assertHTML("*.~foo~.*", "<em>.<del>foo</del>.</em>")
        assertTree("~foo~", "p(strike(foo))")
    }

    func testOnlyEqualRunsPair() {
        // a single tilde inside a double run is swallowed with the content
        assertHTML("~~foo~bar~~", "<del>foo~bar</del>")
        assertHTML("~~foo~~~~bar~~", "<del>foo~~~~bar</del>")
        assertHTML("~~a~b~~c~", "<del>a~b</del>c~")
        // runs of different lengths do not match; the one that fits does
        assertHTML("~foo~~bar~~", "~foo<del>bar</del>")
        assertHTML("a~~b~c~~d", "a<del>b~c</del>d")
        assertHTML("~a~~b~", "<del>a~~b</del>")
        // the first pair wins
        assertHTML("~~foo~~bar~~", "<del>foo</del>bar~~")
        assertHTML("~~foo~~bar~~~~", "<del>foo</del>bar~~~~")
        assertHTML("~a~ ~b~ ~c~", "<del>a</del> <del>b</del> <del>c</del>")
    }

    func testWithOtherMarkupAndAcrossLines() {
        assertHTML("*~~foo~~*", "<em><del>foo</del></em>")
        assertHTML("_~foo~_", "<em><del>foo</del></em>")
        assertHTML("~~**foo**~~", "<del><strong>foo</strong></del>")
        assertHTML("~~*foo*~~", "<del><em>foo</em></del>")
        assertHTML("~~`foo`~~", "<del><code>foo</code></del>")
        assertHTML("~~[foo](/url)~~", "<del><a href=\"/url\">foo</a></del>")
        assertHTML("~~foo\nbar~~", "<del>foo\nbar</del>")
        assertHTML("~~www.foo.com~~", "<del><a href=\"http://www.foo.com\">www.foo.com</a></del>")
        assertHTML("**~~a~~ b~~c**", "<strong><del>a</del> b~~c</strong>")
        // a paragraph ends the run
        assertHTML("This ~~has a\n\nnew paragraph~~.", "<p>This ~~has a</p>\n<p>new paragraph~~.</p>")
        // in a table cell and a heading
        assertParse("| ~~a~~ | b |\n| - | - |\n| ~~c~~ | d |",
                    [.table(head: [[.strikethrough([.text("a")])], [.text("b")]], align: [.leading, .leading],
                            rows: [[[.strikethrough([.text("c")])], [.text("d")]]])])
        assertParse("# ~~a~~", [.heading(level: 1, text: [.strikethrough([.text("a")])])])
    }
}
