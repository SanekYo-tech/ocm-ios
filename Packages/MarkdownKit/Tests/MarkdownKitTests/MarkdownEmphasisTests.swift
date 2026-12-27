import XCTest
@testable import MarkdownKit

/// The corners of the delimiter-run rules of §6.2 on text that is not plain ASCII:
/// the Unicode classes the flanking rules read, and the "rule of 3" that pairs runs.
/// The expectations are cmark 0.31.2's output, taken from the reference implementation.
final class MarkdownEmphasisTests: XCTestCase {
    // MARK: - Flanking around Unicode whitespace and punctuation

    func testLettersOfAnyScriptAreNotPunctuation() {
        // Cyrillic, CJK, a symbol and an astral character all count as ordinary text
        assertHTML("*а*б*в*", "<em>а</em>б<em>в</em>")
        assertHTML("*你好*世界*", "<em>你好</em>世界*")
        assertHTML("𪚥*foo*", "𪚥<em>foo</em>")
        assertHTML("👩*foo*👩‍💻", "👩<em>foo</em>👩‍💻")
        assertHTML("👍*x*👍", "👍<em>x</em>👍")
        assertHTML("*👍*", "<em>👍</em>")
    }

    func testCJKAndFullwidthPunctuationIsPunctuation() {
        // U+3001 is Po, U+FF01, U+FF3F are fullwidth forms: punctuation around a run lets it open and close
        assertHTML("*、*", "<em>、</em>")
        assertHTML("！*foo*！", "！<em>foo</em>！")
        assertHTML("你好，*世界*再见", "你好，<em>世界</em>再见")
        assertHTML("＿_foo_", "＿<em>foo</em>")
        assertHTML("_foo_＿", "<em>foo</em>＿")
        // but a fullwidth letter-like mark (Lm) is a letter: the underscore stays intraword
        assertHTML("ｰ_foo_ｰ", "ｰ_foo_ｰ")
        assertHTML("\u{200D}_x_\u{200D}", "\u{200D}_x_\u{200D}")
    }

    func testSymbolsArePunctuation() {
        // Sc, So, Sm: a run next to them flanks both ways
        assertHTML("£*foo*", "£<em>foo</em>")
        assertHTML("©*foo*", "©<em>foo</em>")
        assertHTML("™_x_™", "™<em>x</em>")
        assertHTML("*+*", "<em>+</em>")
        assertHTML("᾽*x*", "᾽<em>x</em>")
        assertHTML("*x*᾽", "<em>x</em>᾽")
        assertHTML("«*foo*»", "«<em>foo</em>»")
        assertHTML("*foo*»", "<em>foo</em>»")
        assertHTML("«*foo*", "«<em>foo</em>")
    }

    func testCombiningMarksAtTheEdgeOfARun() {
        // a combining mark (Mn) is neither whitespace nor punctuation, like a letter
        assertHTML("*́*", "<em>́</em>")
        assertHTML("a*́*b", "a<em>́</em>b")
        assertHTML("*́x́*", "<em>́x́</em>")
        assertHTML("̈*x*̈", "̈<em>x</em>̈")
        assertHTML("*̂*̂", "<em>̂</em>̂")
        assertHTML("*̧*̧", "<em>̧</em>̧")
        assertHTML("*foo*́", "<em>foo</em>́")
        assertHTML("́*foo", "́*foo")
        // and inside a word it keeps the underscore intraword
        assertHTML("_при́вет_пока", "_при́вет_пока")
    }

    func testUnicodeWhitespaceIsWhitespace() {
        // U+00A0, U+2003, U+202F and U+3000 are Zs: the run after them is left-flanking only
        assertHTML("foo\u{00A0}*bar*\u{00A0}baz", "foo\u{00A0}<em>bar</em>\u{00A0}baz")
        assertHTML("foo\u{3000}*bar*", "foo\u{3000}<em>bar</em>")
        assertHTML("foo\u{2003}*bar*", "foo\u{2003}<em>bar</em>")
        assertHTML("foo\u{202F}*bar*", "foo\u{202F}<em>bar</em>")
        // the zero-width space and the soft hyphen are not: Cf, not Zs
        assertHTML("*foo*\u{200B}", "<em>foo</em>\u{200B}")
        assertHTML("\u{200B}*foo*", "\u{200B}<em>foo</em>")
        assertHTML("*foo*\u{00AD}", "<em>foo</em>\u{00AD}")
        assertHTML("*foo*\u{200D}", "<em>foo</em>\u{200D}")
    }

    // MARK: - Underscores inside words

    func testUnderscoresWorkOutsideWordsOnly() {
        assertHTML("._x_.", ".<em>x</em>.")
        assertHTML("1_x_1", "1_x_1")
        assertHTML("x²_y_x²", "x²_y_x²")
        assertHTML("5_6_7", "5_6_7")
        assertHTML("_foo_bar_", "<em>foo_bar</em>")
        assertHTML("_foo_bar_baz_", "<em>foo<em>bar</em>baz</em>")
        // a run of underscores next to punctuation opens or closes inside a word
        assertHTML("foo-_(bar)_", "foo-<em>(bar)</em>")
        assertHTML("_(bar)_", "<em>(bar)</em>")
    }

    // MARK: - The rule of 3 and the pairing of runs

    func testRunsOfDifferentLengths() {
        assertHTML("**foo**bar**baz**", "<strong>foo</strong>bar<strong>baz</strong>")
        assertHTML("*foo**bar*", "<em>foo**bar</em>")
        assertHTML("**foo*bar**", "<strong>foo*bar</strong>")
        assertHTML("*foo**bar**baz*", "<em>foo<strong>bar</strong>baz</em>")
        assertHTML("***foo** bar*", "<em><strong>foo</strong> bar</em>")
        assertHTML("**foo *bar baz***", "<strong>foo <em>bar baz</em></strong>")
        assertHTML("*a**b**c*", "<em>a<strong>b</strong>c</em>")
        assertHTML("a***b***c", "a<em><strong>b</strong></em>c")
        assertHTML("a****b****c", "a<strong><strong>b</strong></strong>c")
        assertHTML("*****foo*****", "<em><strong><strong>foo</strong></strong></em>")
        assertHTML("******foo******", "<strong><strong><strong>foo</strong></strong></strong>")
    }

    func testTheRuleOfThree() {
        // when both runs could open and close, they match only if their lengths
        // together are not a multiple of three — unless one of them is a multiple itself
        assertHTML("**foo*bar**", "<strong>foo*bar</strong>")
        assertHTML("*foo**bar**baz***", "<em>foo<strong>bar</strong>baz</em>**")
        assertHTML("**foo**bar**baz****", "<strong>foo</strong>bar**baz****")
        assertHTML("**foo**bar**baz******", "<strong>foo</strong>bar<strong>baz</strong>****")
        assertHTML("**foo *bar *baz bim* bam**", "*<em>foo <em>bar <em>baz bim</em> bam</em></em>")
        assertHTML("**foo *bar baz***", "<strong>foo <em>bar baz</em></strong>")
        assertHTML("**foo*bar baz***", "<strong>foo<em>bar baz</em></strong>")
        assertHTML("***foo* bar**", "<strong><em>foo</em> bar</strong>")
        assertHTML("***foo** bar***", "<em><strong>foo</strong> bar</em>**")
        assertHTML("*****foo******", "<em><strong><strong>foo</strong></strong></em>*****")
        assertHTML("******foo******", "<strong><strong><strong>foo</strong></strong></strong>")
        assertHTML("**foo**bar**baz******", "<strong>foo</strong>bar<strong>baz</strong>****")
    }

    func testUnderscoreRunsFollowTheSameRule() {
        assertHTML("__foo__bar__baz__", "<strong>foo</strong>bar<strong>baz</strong>")
        assertHTML("__foo_bar__baz__", "<strong>foo<em>bar</em>baz</strong>")
        assertHTML("___foo_ bar_", "<em><em>foo</em> bar</em>")
        assertHTML("_foo _bar_ baz_", "<em>foo <em>bar</em> baz</em>")
        assertHTML("__foo _bar_ baz__", "<strong>foo <em>bar</em> baz</strong>")
        assertHTML("__foo__ bar_", "<strong>foo</strong> bar_")
        assertHTML("_foo __bar__ baz_", "<em>foo <strong>bar</strong> baz</em>")
        assertHTML("____foo____", "<strong>foo</strong>")
        assertHTML("___foo___", "<em>foo</em>")
        assertHTML("_____foo_____", "<em><strong><strong>foo</strong></strong></em>")
    }

    func testMisnestingAndDelimitersOfPunctuation() {
        assertHTML("*foo **bar* baz**", "<em>foo <em>bar</em> baz</em></em>")
        assertHTML("**foo *bar baz*", "**<em>foo bar baz</em>")
        assertHTML("*(*foo*)*", "<em>(<em>foo</em>)</em>")
        assertHTML("*(**foo**)*", "<em>(<strong>foo</strong>)</em>")
        assertHTML("**(*foo*)**", "<strong>(<em>foo</em>)</strong>")
        assertHTML("**(**foo**)**", "<strong>(<strong>foo</strong>)</strong>")
        assertHTML("*foo*(bar)", "<em>foo</em>(bar)")
        assertHTML("*(foo)*bar*", "<em>(foo)</em>bar*")
    }

    func testDelimitersMadeInertByEscapes() {
        // an escaped delimiter is text; the run around it is read as what is left
        assertHTML("\\*foo*", "*foo*")
        assertHTML("*foo\\*", "*foo*")
        assertHTML("*foo\\**", "<em>foo*</em>")
        assertHTML("_foo\\**_", "<em>foo**</em>")
        assertHTML("*foo\\_*", "<em>foo_</em>")
        assertHTML("_foo\\__", "<em>foo_</em>")
        assertHTML("**foo\\!*", "*<em>foo!</em>")
    }

    func testDelimitersAroundQuotes() {
        // quotes are punctuation: a star run next to a letter and a quote flanks both
        // ways and stays, and an underscore needs punctuation on its other side to count
        assertHTML("a**\"foo\"**b", "a**\"foo\"**b")
        assertHTML("a*\"foo\"*b", "a<em>\"foo\"</em>b")
        assertHTML("a_\"foo\"_b", "a_\"foo\"_b")
        assertHTML("a_\"foo\"b_c", "a_\"foo\"b_c")
        assertHTML("aa_\"bb\"_cc", "aa_\"bb\"_cc")
        assertHTML("aa_\"bb\"cc_", "aa_\"bb\"cc_")
        assertHTML("_(bar)_", "<em>(bar)</em>")
        assertHTML("._x_.", ".<em>x</em>.")
    }

    func testDelimitersNextToLinksCodeAndHTML() {
        assertHTML("*foo [bar*](/url)", "*foo <a href=\"/url\">bar*</a>")
        assertHTML("_foo [bar_](/url)", "_foo <a href=\"/url\">bar_</a>")
        assertHTML("*<img src=\"foo\" title=\"*\"/>", "*<img src=\"foo\" title=\"*\"/>")
        assertHTML("**<a href=\"**\">", "**<a href=\"**\">")
        assertHTML("__<a href=\"__\">", "__<a href=\"__\">")
        assertHTML("*a `*`*", "<em>a <code>*</code></em>")
        assertHTML("_a `_`_", "<em>a <code>_</code></em>")
        assertHTML("**a<https://foo.bar/?q=**>", "**<a href=\"https://foo.bar/?q=**\">https://foo.bar/?q=**</a>")
        assertHTML("__a<https://foo.bar/?q=__>", "__<a href=\"https://foo.bar/?q=__\">https://foo.bar/?q=__</a>")
    }

    // MARK: - The tree

    func testEmptyEmphasisAndNesting() {
        // a run at both ends of the text flanks neither way and stays as it is
        assertTree("a **** b", "p(a **** b)")
        assertTree("***foo** bar*", "p(em(strong(foo) bar))")
        assertTree("*foo **bar** baz*", "p(em(foo strong(bar) baz))")
        assertTree("**foo, *bar*, baz**", "p(strong(foo, em(bar), baz))")
        assertTree("*foo **bar* baz**", "p(em(foo em(bar) baz))")
        assertTree("_foo_bar_baz_", "p(em(foo em(bar) baz))")
    }
}
