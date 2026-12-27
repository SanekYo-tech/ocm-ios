import XCTest
@testable import MarkdownKit

/// Links, images, autolinks and raw HTML: the corners of §6.6 to §6.8 beyond what
/// the spec's own examples cover, and GFM's extended autolinks. The expectations
/// follow cmark and cmark-gfm, which the oracle confirmed for every case.
final class MarkdownLinkTests: XCTestCase {
    // MARK: - Inline links

    func testInlineLinkDestinations() {
        // empty, in angle brackets, with balanced or escaped parentheses, with escapes and entities
        assertHTML("[x](<>)", "<a href=\"\">x</a>")
        assertHTML("[x]( )", "<a href=\"\">x</a>")
        assertHTML("[a](b(c)d)", "<a href=\"b(c)d\">a</a>")
        assertHTML("[a](b(c)\\)d)", "[a](b(c))d)")
        assertHTML("[a](b\\(c)", "<a href=\"b(c\">a</a>")
        assertHTML("[a](<b c>)", "<a href=\"b%20c\">a</a>")
        assertHTML("[a](<b\\>c>)", "<a href=\"b%3Ec\">a</a>")
        assertHTML("[a](/u?x=&amp;y&z \"t&amp;t\")", "<a href=\"/u?x=&amp;y&amp;z\" title=\"t&amp;t\">a</a>")
        assertHTML("[link](foo\\)\\:)", "<a href=\"foo):\">link</a>")
        // entities first, then escapes: `&#92;*` is a backslash that escapes the star
        assertHTML("[a](&#92;*)", "<a href=\"*\">a</a>")
        assertHTML("[a](&#38;*)", "<a href=\"&amp;*\">a</a>")
        assertHTML("[a](b\\c)", "<a href=\"b%5Cc\">a</a>")
        // an unfinished destination or parenthesis makes the brackets literal
        assertHTML("[foo](a(b)", "[foo](a(b)")
        assertHTML("[foo](a(b)c))", "<a href=\"a(b)c\">foo</a>)")
        assertHTML("[a](<b)", "[a](&lt;b)")
        assertHTML("[a](b c)", "[a](b c)")
        // parentheses nested more than 32 deep are not a destination
        let deep = "[" + "x](" + String(repeating: "(", count: 33) + String(repeating: ")", count: 33) + ")"
        assertHTML(deep, deep.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;"))
    }

    func testInlineLinkTitles() {
        assertHTML("[a](/u \"title\")", "<a href=\"/u\" title=\"title\">a</a>")
        assertHTML("[a](/u 'title')", "<a href=\"/u\" title=\"title\">a</a>")
        assertHTML("[a](/u (title))", "<a href=\"/u\" title=\"title\">a</a>")
        assertHTML("[a](  /u  \"title\"  )", "<a href=\"/u\" title=\"title\">a</a>")
        // quotes inside quotes, escaped or of the other kind
        assertHTML(#"[a](/u "ti\"tle")"#, "<a href=\"/u\" title=\"ti&quot;tle\">a</a>")
        assertHTML("[a](/u 'ti\"tle')", "<a href=\"/u\" title=\"ti&quot;tle\">a</a>")
        assertHTML("[a](/u \"ti'title\")", "<a href=\"/u\" title=\"ti'title\">a</a>")
        // a title in parentheses holds no unescaped parenthesis, the others do
        assertHTML("[a](/u (ti(tle))", "[a](/u (ti(tle))")
        assertHTML("[a](/u (ti\\(tle))", "<a href=\"/u\" title=\"ti(tle\">a</a>")
        assertHTML(#"[a](/u "\;")"#, "<a href=\"/u\" title=\";\">a</a>")
        assertHTML(#"[a](/u "\n")"#, "<a href=\"/u\" title=\"\n\">a</a>")
        // line endings are allowed in a title, blank lines are not
        assertHTML("[a](/u \"ti\ntle\")", "<a href=\"/u\" title=\"ti\ntle\">a</a>")
        assertHTML("[a](/u\ntitle \"t\")", "[a](/u\ntitle \"t\")")
        assertHTML("[a](\n/u \"t\")", "<a href=\"/u\" title=\"t\">a</a>")
        assertHTML("[a](/u (ti\ntle))", "<a href=\"/u\" title=\"ti\ntle\">a</a>")
        assertHTML("[a](/u \"t\" )", "<a href=\"/u\" title=\"t\">a</a>")
        // without whitespace before it, a quote is part of the destination, not a title
        assertHTML("[a](/u\"t\")", "<a href=\"/u%22t%22\">a</a>")
    }

    func testLinkTextMayHoldMarkupButNotALink() {
        assertHTML("[*foo* bar](/u)", "<a href=\"/u\"><em>foo</em> bar</a>")
        assertHTML("[foo [bar](/u)](/v)", "<a href=\"/v\">foo [bar](/u)</a>")
        assertHTML("[foo [bar](/u)]", "[foo <a href=\"/u\">bar</a>]")
        assertHTML("[foo](/u) [bar](/v)", "<a href=\"/u\">foo</a> <a href=\"/v\">bar</a>")
        // the inner link wins, the outer brackets are text
        assertHTML("[[foo](/u)](/v)", "[<a href=\"/u\">foo</a>](/v)")
        // an image inside a link is fine, a link inside an image is not
        assertHTML("[![foo](/u)](/v)", "<a href=\"/v\"><img src=\"/u\" alt=\"foo\" /></a>")
        assertHTML("![foo [bar](/u)](/v)", "<img src=\"/v\" alt=\"foo bar\" />")
        assertHTML("[foo](/u \"t\")\n[b]: /u\n\n[a][b]", "<a href=\"/u\" title=\"t\">foo</a>\n[b]: /u\n\n[a][b]")
        assertHTML("*foo [bar*](/u)", "*foo <a href=\"/u\">bar*</a>")
    }

    func testBracketsWithoutALinkAreText() {
        assertHTML("[]", "[]")
        assertHTML("[foo]", "[foo]")
        assertHTML("[foo][]", "[foo][]")
        assertHTML("[foo][bar]", "[foo][bar]")
        assertHTML("[foo] [bar]", "[foo] [bar]")
        assertHTML("[foo]", "[foo]")
        assertHTML("[foo][", "[foo][")
        assertHTML("[foo](b", "[foo](b")
        assertHTML("[foo`: /u", "[foo`: /u")
        assertHTML("[foo`: /u\n\n[foo`]", "[foo`: /u\n\n[foo`]")
    }

    // MARK: - Reference links

    func testReferenceLabelsAreNormalised() {
        // whitespace runs collapse, case folds, and the ends are trimmed
        var references: [String: MarkdownReference] = [:]
        let blocks = MarkdownDocument.parse("[a b]: /u\n\n[a\nb] [  a   b  ] [A B]", references: &references)
        XCTAssertEqual(references, ["a b": .init(destination: "/u")])
        assertHTML("[a\tb]: /u\n\n[a b]", "<a href=\"/u\">a b</a>")
        assertHTML("[ΑΓΩ]: /φου\n\n[αγω]", "<a href=\"/%CF%86%CE%BF%CF%85\">αγω</a>")
        assertHTML("[ẞ]: /u\n\n[ss]", "<a href=\"/u\">ss</a>")
        // a label is spelled as it was defined: no unescaping, no entity resolution
        assertHTML("[foo\\bar]: /u\n\n[foo\\bar]", "<a href=\"/u\">foo\\bar</a>")
        assertHTML("[foo&nbsp;bar]: /u\n\n[foo&nbsp;bar]", "<a href=\"/u\">foo\u{00A0}bar</a>")
        assertHTML("[foo&amp;bar]: /u\n\n[foo&amp;bar]", "<a href=\"/u\">foo&amp;bar</a>")
        _ = blocks
    }

    func testReferenceKinds() {
        assertHTML("[foo]: /u\n\n[foo]", "<a href=\"/u\">foo</a>")
        assertHTML("[foo]: /u\n\n[foo][]", "<a href=\"/u\">foo</a>")
        assertHTML("[foo]: /u\n\n[foo][foo]", "<a href=\"/u\">foo</a>")
        assertHTML("[foo]: /u\n\n[x][foo]", "<a href=\"/u\">x</a>")
        assertHTML("[foo]: /u\n\n[foo] [bar]", "<a href=\"/u\">foo</a> [bar]")
        assertHTML("[foo]: /u\n\n[foo][]", "<a href=\"/u\">foo</a>")
        // an empty label is not a reference; neither is one with a bracket in it
        assertHTML("[foo]: /u\n\n[]", "[]")
        assertHTML("[foo]: /u\n\n[ ]", "[ ]")
        assertHTML("[foo]: /u\n\n[[foo]]", "[<a href=\"/u\">foo</a>]")
        assertHTML("[foo]: /u\n\n[foo]]", "<a href=\"/u\">foo</a>]")
        assertHTML("[foo]: /u\n\n[foo][]]", "<a href=\"/u\">foo</a>]")
        // a shortcut reference is not tried when the text holds another bracket
        assertHTML("[foo]: /u\n\n[a [b]]", "[a [b]]")
        assertHTML("[foo]: /u\n\n[foo][bar]", "[foo][bar]")
        // the full reference wins over the shortcut, even when it fails
        assertHTML("[foo]: /u\n\n[foo] []", "<a href=\"/u\">foo</a> []")
        assertHTML("[foo]: /u \"t\"\n\n[foo] [bar]", "<a href=\"/u\" title=\"t\">foo</a> [bar]")
        // a label may be at most 999 bytes
        let long = String(repeating: "a", count: 1000)
        assertHTML("[\(long)]: /u\n\n[\(long)]", "[\(long)]: /u\n\n[\(long)]")
        let fit = String(repeating: "a", count: 999)
        assertHTML("[\(fit)]: /u\n\n[\(fit)]", "<a href=\"/u\">\(fit)</a>")
    }

    func testDefinitionsAnywhereInTheDocument() {
        // a definition later in the text counts for an earlier paragraph
        assertHTML("[foo]\n\n[foo]: /url", "<a href=\"/url\">foo</a>")
        assertHTML("# [Foo]\n[foo]: /url\n> bar", "<h1><a href=\"/url\">Foo</a></h1>\n<blockquote>\n<p>bar</p>\n</blockquote>")
        // the first definition wins, and case does not make a second one
        assertHTML("[foo]: /url1\n\n[foo]: /url2\n\n[foo]", "<a href=\"/url1\">foo</a>")
        assertHTML("[foo]: /url1\n\n[FOO]: /url2\n\n[foo]", "<a href=\"/url1\">foo</a>")
        // definitions in a container count outside it
        assertHTML("- a\n- b\n\n  [ref]: /url\n- d\n\n[ref]", "<ul>\n<li>a</li>\n<li>b</li>\n<li>d</li>\n</ul>\n<p><a href=\"/url\">ref</a></p>")
        // not inside code
        assertHTML("```\n[foo]: /url\n```\n\n[foo]", "<pre><code>[foo]: /url\n</code></pre>\n<p>[foo]</p>")
    }

    // MARK: - Images

    func testImages() {
        // the alt text is the plain text of the content: markup stripped, breaks as spaces
        assertParse("![foo](/u)", [.paragraph([.image(alt: "foo", url: "/u", title: nil)])])
        assertParse("![*foo* bar**baz**](/u)", [.paragraph([.image(alt: "foobarbaz", url: "/u", title: nil)])])
        assertParse("![foo\nbar](/u)", [.paragraph([.image(alt: "foo bar", url: "/u", title: nil)])])
        assertParse("![`code`](/u)", [.paragraph([.image(alt: "code", url: "/u", title: nil)])])
        assertParse("![<b>x</b>](/u)", [.paragraph([.image(alt: "<b>x</b>", url: "/u", title: nil)])])
        assertParse("![foo ![bar](/u)](/v)", [.paragraph([.image(alt: "foo bar", url: "/v", title: nil)])])
        assertParse("![foo [bar](/u)](/v)", [.paragraph([.image(alt: "foo bar", url: "/v", title: nil)])])
        assertParse("![*foo*](/u)", [.paragraph([.image(alt: "*foo*", url: "/u", title: nil)])])
        assertParse("![foo](/u \"ti\\\"tle\")", [.paragraph([.image(alt: "foo", url: "/u", title: "ti\"tle")])])
        assertParse("![a[^1]](/u)\n\n[^1]: n", [.paragraph([.image(alt: "a[1]", url: "/u", title: nil)]),
                                                  .footnoteDefinition(label: "1", blocks: [.paragraph([.text("n")])])])
        // without a destination, an image is text too
        assertHTML("![foo]", "![foo]")
        assertHTML("![foo][bar]", "![foo][bar]")
        assertHTML("![foo][]", "![foo][]")
        assertHTML("![foo](/u \"t\")", "<img src=\"/u\" alt=\"foo\" title=\"t\" />")
        // an image alone does not stop the brackets before it from becoming a link
        assertHTML("[foo ![bar](/u)](/v)", "<a href=\"/v\">foo <img src=\"/u\" alt=\"bar\" /></a>")
        // a dangerous destination is the renderer's business, not the parser's
        assertParse("[a](javascript:alert(1))", [.paragraph([.link(text: [.text("a")], url: "javascript:alert(1)", title: nil)])])
    }

    // MARK: - Autolinks in angle brackets (§6.6)

    func testAutolinks() {
        assertParse("<http://foo.bar.baz>", [.paragraph([.link(text: [.text("http://foo.bar.baz")], url: "http://foo.bar.baz", title: nil)])])
        assertParse("<MAILTO:FOO@BAR.BAZ>", [.paragraph([.link(text: [.text("MAILTO:FOO@BAR.BAZ")], url: "MAILTO:FOO@BAR.BAZ", title: nil)])])
        assertParse("<foo@bar.example.com>", [.paragraph([.link(text: [.text("foo@bar.example.com")], url: "mailto:foo@bar.example.com", title: nil)])])
        // in the middle of text, next to markup, with entities resolved in text and destination
        assertHTML("a <http://a.b> b", "a <a href=\"http://a.b\">http://a.b</a> b")
        assertHTML("*foo*<http://a.b>*bar*", "<em>foo</em><a href=\"http://a.b\">http://a.b</a><em>bar</em>")
        assertHTML("<http://a&b;c>", "<a href=\"http://a&amp;b;c\">http://a&amp;b;c</a>")
        assertHTML("<a&b;c:d>", "&lt;a&amp;b;c:d&gt;")
        // the scheme is two to thirty-two characters
        assertHTML("<abcdefghijklmnopqrstuvwxyzabcdef:x>", "<a href=\"abcdefghijklmnopqrstuvwxyzabcdef:x\">abcdefghijklmnopqrstuvwxyzabcdef:x</a>")
        assertHTML("<abcdefghijklmnopqrstuvwxyzabcdefg:x>", "&lt;abcdefghijklmnopqrstuvwxyzabcdefg:x&gt;")
        assertHTML("<a:b>", "&lt;a:b&gt;")
        // no whitespace, `<` or `>` inside
        assertHTML("<http://foo.bar/baz bim>", "&lt;<a href=\"https://foo.bar/baz\">https://foo.bar/baz</a> bim&gt;")
        assertHTML("<>", "&lt;&gt;")
        // backslash escapes do nothing inside
        assertHTML("<http://example.com/\\[\\>", "<a href=\"http://example.com/%5C%5B%5C\">http://example.com/\\[\\</a>")
        assertHTML("<foo\\+@bar.example.com>", "&lt;<a href=\"mailto:foo+@bar.example.com\">foo+@bar.example.com</a>&gt;")
        // the email grammar: labels end in a letter or digit, at most 63 characters
        assertHTML("<foo+special@Bar.baz-bar0.com>", "<a href=\"mailto:foo+special@Bar.baz-bar0.com\">foo+special@Bar.baz-bar0.com</a>")
        assertHTML("<foo@bar.example.com>", "<a href=\"mailto:foo@bar.example.com\">foo@bar.example.com</a>")
        assertHTML("<foo@-bar.example.com>", "&lt;foo@-bar.example.com&gt;")
        assertHTML("<foo@bar.example.com->", "&lt;foo@bar.example.com-&gt;")
        assertHTML("<foo@bar", "&lt;foo@bar")
    }

    // MARK: - GFM extended autolinks

    func testExtendedWWWAutolinks() {
        assertHTML("www.commonmark.org", "<a href=\"http://www.commonmark.org\">www.commonmark.org</a>")
        assertHTML("Visit www.commonmark.org/help for more information.", "Visit <a href=\"http://www.commonmark.org/help\">www.commonmark.org/help</a> for more information.")
        // only at the start, after whitespace, or after `*`, `_`, `~` or `(`
        assertHTML("xwww.foo.com", "xwww.foo.com")
        assertHTML("a.www.foo.com", "a.www.foo.com")
        assertHTML("a www.foo.com", "a <a href=\"http://www.foo.com\">www.foo.com</a>")
        assertHTML("a\nwww.foo.com", "a\n<a href=\"http://www.foo.com\">www.foo.com</a>")
        assertHTML("a\u{00A0}www.foo.com", "a\u{00A0}www.foo.com")
        assertHTML("*www.foo.com*", "<em><a href=\"http://www.foo.com\">www.foo.com</a></em>")
        assertHTML("_www.foo.com_", "<em><a href=\"http://www.foo.com\">www.foo.com</a></em>")
        assertHTML("~www.foo.com~", "<del><a href=\"http://www.foo.com\">www.foo.com</a></del>")
        assertHTML("a(www.foo.com", "a(<a href=\"http://www.foo.com\">www.foo.com</a>")
        assertHTML("\\www.foo.com", "\\www.foo.com")
        // the domain needs a period, and no underscore in its last two segments
        assertHTML("www.foo", "www.foo")
        assertHTML("www.xxx.yyy._zzz", "www.xxx.yyy._zzz")
        assertHTML("www.xxx._yyy.zzz", "www.xxx._yyy.zzz")
        assertHTML("www._xxx.yyy.zzz", "<a href=\"http://www._xxx.yyy.zzz\">www._xxx.yyy.zzz</a>")
        assertHTML("www.a.b/~user", "<a href=\"http://www.a.b/~user\">www.a.b/~user</a>")
    }

    func testExtendedURLAutolinks() {
        assertHTML("http://commonmark.org", "<a href=\"http://commonmark.org\">http://commonmark.org</a>")
        assertHTML("(Visit https://encrypted.google.com/search?q=Markup+(business))", "(Visit <a href=\"https://encrypted.google.com/search?q=Markup+(business)\">https://encrypted.google.com/search?q=Markup+(business)</a>)")
        assertHTML("Anonymous FTP is available at ftp://foo.bar.baz.", "Anonymous FTP is available at <a href=\"ftp://foo.bar.baz\">ftp://foo.bar.baz</a>.")
        assertHTML("HTTP://FOO.COM", "<a href=\"HTTP://FOO.COM\">HTTP://FOO.COM</a>")
        assertHTML("a.http://foo", "a.<a href=\"http://foo\">http://foo</a>")
        assertHTML("http://foo", "<a href=\"http://foo\">http://foo</a>")
        // the scheme must be a word of its own: a letter before it makes it text
        assertHTML("xhttp://foo", "xhttp://foo")
        assertHTML("1http://foo", "1<a href=\"http://foo\">http://foo</a>")
        // no link inside a link's text
        assertHTML("[http://foo](/u)", "<a href=\"/u\">http://foo</a>")
        assertHTML("[www.foo.com](/u)", "<a href=\"/u\">www.foo.com</a>")
    }

    func testExtendedAutolinkEnds() {
        // trailing punctuation is not part of the link
        for ending in ["?", "!", ".", ",", ":", "*", "_", "~", "'"] {
            assertHTML("www.commonmark.org/path" + ending, "<a href=\"http://www.commonmark.org/path\">www.commonmark.org/path</a>" + ending, ending)
        }
        assertHTML("www.commonmark.org/path\"", "<a href=\"http://www.commonmark.org/path\">www.commonmark.org/path</a>&quot;")
        // unless it is inside the link
        assertHTML("www.commonmark.org/a.b.", "<a href=\"http://www.commonmark.org/a.b\">www.commonmark.org/a.b</a>.")
        assertHTML("www.a.b/path~~x", "<a href=\"http://www.a.b/path~~x\">www.a.b/path~~x</a>")
        // an entity reference at the end is text
        assertHTML("www.google.com/search?q=commonmark&hl=en", "<a href=\"http://www.google.com/search?q=commonmark&amp;hl=en\">www.google.com/search?q=commonmark&amp;hl=en</a>")
        assertHTML("www.google.com/search?q=commonmark&hl;", "<a href=\"http://www.google.com/search?q=commonmark\">www.google.com/search?q=commonmark</a>&amp;hl;")
        assertHTML("www.a.b/x&;", "<a href=\"http://www.a.b/x&amp;\">www.a.b/x&amp;</a>;")
        assertHTML("www.a.b/x&123;", "<a href=\"http://www.a.b/x&amp;123\">www.a.b/x&amp;123</a>;")
        // a `<` ends the link at once
        assertHTML("www.commonmark.org/he<lp", "<a href=\"http://www.commonmark.org/he\">www.commonmark.org/he</a>&lt;lp")
        assertHTML("http://foo<bar", "<a href=\"http://foo\">http://foo</a>&lt;bar")
        // parentheses: as many close as opened stay in the link
        assertHTML("www.google.com/search?q=Markup+(business)", "<a href=\"http://www.google.com/search?q=Markup+(business)\">www.google.com/search?q=Markup+(business)</a>")
        assertHTML("www.google.com/search?q=Markup+(business)))", "<a href=\"http://www.google.com/search?q=Markup+(business)\">www.google.com/search?q=Markup+(business)</a>))")
        assertHTML("(www.google.com/search?q=Markup+(business))", "(<a href=\"http://www.google.com/search?q=Markup+(business)\">www.google.com/search?q=Markup+(business)</a>)")
        assertHTML("(www.google.com/search?q=Markup+(business)", "(<a href=\"http://www.google.com/search?q=Markup+(business)\">www.google.com/search?q=Markup+(business)</a>")
        assertHTML("www.google.com/search?q=(business))+ok", "<a href=\"http://www.google.com/search?q=(business))+ok\">www.google.com/search?q=(business))+ok</a>")
        assertHTML("http://a.b/(c))", "<a href=\"http://a.b/(c)\">http://a.b/(c)</a>)")
        assertHTML("http://a.b/))", "<a href=\"http://a.b/\">http://a.b/</a>))")
        assertHTML("http://a.b/()", "<a href=\"http://a.b/()\">http://a.b/()</a>")
    }

    func testExtendedEmailAutolinks() {
        assertHTML("foo@bar.baz", "<a href=\"mailto:foo@bar.baz\">foo@bar.baz</a>")
        assertHTML("hello@mail+xyz.example isn't valid, but hello+xyz@mail.example is.", "hello@mail+xyz.example isn't valid, but <a href=\"mailto:hello+xyz@mail.example\">hello+xyz@mail.example</a> is.")
        // `.`, `-` and `_` before the `@`; only `.` may end the address, outside it
        assertHTML("a.b-c_d@a.b", "<a href=\"mailto:a.b-c_d@a.b\">a.b-c_d@a.b</a>")
        assertHTML("a.b-c_d@a.b.", "<a href=\"mailto:a.b-c_d@a.b\">a.b-c_d@a.b</a>.")
        assertHTML("a.b-c_d@a.b-", "a.b-c_d@a.b-")
        assertHTML("a.b-c_d@a.b_", "a.b-c_d@a.b_")
        assertHTML("foo@bar.baz)", "<a href=\"mailto:foo@bar.baz\">foo@bar.baz</a>)")
        assertHTML("foo@bar.baz,", "<a href=\"mailto:foo@bar.baz\">foo@bar.baz</a>,")
        assertHTML("foo@bar.baz;", "<a href=\"mailto:foo@bar.baz\">foo@bar.baz</a>;")
        assertHTML("foo@bar.baz>", "<a href=\"mailto:foo@bar.baz\">foo@bar.baz</a>&gt;")
        // a period is needed, and the last character must be a letter or a period
        assertHTML("foo@bar", "foo@bar")
        assertHTML("foo.bar@baz", "foo.bar@baz")
        assertHTML("foo@bar..baz", "foo@bar..baz")
        assertHTML("1@2.3", "1@2.3")
        assertHTML("a@b.c/d", "<a href=\"mailto:a@b.c\">a@b.c</a>/d")
        // another `@` starts the address over
        assertHTML("a@b@c.de", "a@<a href=\"mailto:b@c.de\">b@c.de</a>")
        assertHTML("a@@b.com", "a@@b.com")
        assertHTML("a@b.com@@", "a@b.com@@")
        // ASCII letters only, in the domain
        assertHTML("foo@bücher.de", "foo@bücher.de")
        assertHTML("www.bücher.de", "<a href=\"http://www.b%C3%BCcher.de\">www.bücher.de</a>")
        // a scheme in front is kept, and `xmpp:` allows a path
        assertHTML("mailto:foo@bar.baz", "<a href=\"mailto:foo@bar.baz\">mailto:foo@bar.baz</a>")
        assertHTML("MAILTO:foo@bar.baz", "MAILTO:<a href=\"mailto:foo@bar.baz\">foo@bar.baz</a>")
        assertHTML("xmailto:foo@bar.baz", "xmailto:<a href=\"mailto:foo@bar.baz\">foo@bar.baz</a>")
        assertHTML("mailto:foo@bar.baz/xy", "<a href=\"mailto:foo@bar.baz\">mailto:foo@bar.baz</a>/xy")
        assertHTML("xmpp:foo@bar.baz/xy", "<a href=\"xmpp:foo@bar.baz/xy\">xmpp:foo@bar.baz/xy</a>")
        assertHTML("mailto:a@b@c.de", "mailto:a@<a href=\"mailto:b@c.de\">b@c.de</a>")
        // inside markup, but never inside a link's text
        assertHTML("**foo@bar.baz**", "<strong><a href=\"mailto:foo@bar.baz\">foo@bar.baz</a></strong>")
        assertHTML("[foo@bar.baz]", "[<a href=\"mailto:foo@bar.baz\">foo@bar.baz</a>]")
        assertHTML("[foo@bar.baz](/x)", "<a href=\"/x\">foo@bar.baz</a>")
        assertHTML("![foo@bar.baz](x)", "<img src=\"x\" alt=\"foo@bar.baz\" />")
        assertHTML("`foo@bar.baz` foo@bar.baz", "<code>foo@bar.baz</code> <a href=\"mailto:foo@bar.baz\">foo@bar.baz</a>")
    }

    // MARK: - Raw HTML (§6.8)

    func testRawHTMLTags() {
        assertHTML("<a><bab><c2c>", "<a><bab><c2c>")
        assertHTML("<a/><b2/>", "<a/><b2/>")
        assertHTML("<a  /><b2 data=\"foo\" >", "<a  /><b2 data=\"foo\" >")
        assertHTML("<a foo=\"bar\" bam = 'baz <em>\"</em>'\n_boolean zoop:33=zoop:33 />", "<a foo=\"bar\" bam = 'baz <em>\"</em>'\n_boolean zoop:33=zoop:33 />")
        assertHTML("Foo <responsive-image src=\"foo.jpg\" />", "Foo <responsive-image src=\"foo.jpg\" />")
        assertHTML("</a></fg >", "</a></fg >")
        // in the middle of text, around markup
        assertHTML("a <b>c", "a <b>c")
        assertHTML("*foo*<b>*bar*", "<em>foo</em><b><em>bar</em>")
        assertHTML("<a href=\"x\">*foo*</a>", "<a href=\"x\"><em>foo</em></a>")
        assertHTML("<x a:b=c>", "<x a:b=c>")
        assertHTML("<x a.b:c-d=e>", "<x a.b:c-d=e>")
        assertHTML("<x a= \"q\">", "<x a= \"q\">")
    }

    func testTagsThatAreNotTags() {
        assertHTML("<33> <__>", "&lt;33> &lt;__>")
        assertHTML("<a h*#ref=\"hi\">", "&lt;a h*#ref=\"hi\">")
        assertHTML("<a href=\"hi'> <a href=hi'>", "&lt;a href=\"hi'&gt; &lt;a href=hi'&gt;")
        assertHTML("< a><\nfd><fe    >", "&lt; a&gt;&lt;\nfd&gt;<fe    >")
        assertHTML("<a href=\"bar\"title = \"baz\">", "&lt;a href=\"bar\"title = \"baz\">")
        assertHTML("<a b/c>", "&lt;a b/c&gt;")
        assertHTML("<a b=>", "&lt;a b=&gt;")
        assertHTML("<a b= > ", "&lt;a b= &gt; ")
        assertHTML("<a href=\"unterminated>", "&lt;a href=\"unterminated&gt;")
        assertHTML("<x a=\"1\"b=\"2\">", "&lt;x a=\"1\"b=\"2\">")
        assertHTML("<x / >", "&lt;x / &gt;")
        assertHTML("<_x> <:x>", "&lt;_x> &lt;:x>")
        assertHTML("<x a=`b`>", "&lt;x a=<code>b</code>&gt;")
        assertHTML("<a href=\"foo\" /b>", "&lt;a href=\"foo\" /b&gt;")
        assertHTML("<a b=\"c>d\">", "<a b=\"c>d\">")
        // the `<` is text, and the rest is parsed as markdown
        assertHTML("<foo.bar.baz>", "&lt;foo.bar.baz>")
        assertHTML("[foo <bar attr=\"](baz)\">", "[foo &lt;bar attr=\"](baz)&gt;")
        assertHTML("[foo`](/uri)`", "[foo<code>](/uri)</code>")
    }

    func testTagsAcrossLines() {
        assertHTML("<a\nhref=\"x\">y</a>", "<a\nhref=\"x\">y</a>")
        assertHTML("<x\n a=\"1\"\n b='2'\n c=d\n e>", "<x\n a=\"1\"\n b='2'\n c=d\n e>")
        assertHTML("[foo <bar attr=\"][ref]\">", "[foo &lt;bar attr=\"][ref]&gt;")
        assertHTML("[foo<https://example.com/?search=](uri)>", "[foo<a href=\"https://example.com/?search=%5D(uri)\">https://example.com/?search=](uri)</a>")
    }

    func testCommentsInstructionsDeclarationsAndCDATA() {
        assertHTML("foo <!-- this is a\ncomment - with hyphens -->", "foo <!-- this is a\ncomment - with hyphens -->")
        assertHTML("foo <!-- not a comment -- two hyphens -->", "foo <!-- not a comment -- two hyphens -->")
        assertHTML("foo <!--> foo -->", "foo <!--> foo --&gt;")
        assertHTML("foo <!--->", "foo <!--->")
        assertHTML("foo <!---->", "foo <!---->")
        // three hyphens before the closing one make it no comment, as cmark reads it
        assertHTML("foo <!-- a --->", "foo &lt;!-- a ---&gt;")
        assertHTML("foo <!-- a -- -->", "foo <!-- a -- -->")
        assertHTML("foo <?php echo $a; ?>", "foo <?php echo $a; ?>")
        assertHTML("foo <??>x", "foo <??>x")
        assertHTML("foo <?a <?b?>", "foo <?a <?b?>")
        assertHTML("foo <!ELEMENT br EMPTY>", "foo <!ELEMENT br EMPTY>")
        assertHTML("foo <!abc\ndef>", "foo <!abc\ndef>")
        assertHTML("foo <!a> <!b>", "foo <!a> <!b>")
        assertHTML("foo <![CDATA[>&<]]>", "foo <![CDATA[>&<]]>")
        assertHTML("foo <![CDATA[]]>", "foo <![CDATA[]]>")
        assertHTML("foo <![CDATA[x]]>y", "foo <![CDATA[x]]>y")
        assertHTML("foo <a href=\"&ouml;\">", "foo <a href=\"&ouml;\">")
        assertHTML("foo <a href=\"\\*\">", "foo <a href=\"\\*\">")
    }

    func testUnterminatedConstructsDoNotRescan() {
        // once a comment is found to run past the end, later ones are not looked for
        assertHTML("foo <!--> foo -->", "foo <!--> foo --&gt;")
        assertHTML("foo <!---> foo -->", "foo <!---> foo --&gt;")
        // a comment that never closes is text, and so is everything after it
        assertHTML("foo <!-- a", "foo &lt;!-- a")
        assertHTML("foo <!-- a <!-- b -->", "foo <!-- a <!-- b -->")
        assertHTML("foo <!a", "foo &lt;!a")
        assertHTML("foo <!a> <!b>", "foo <!a> <!b>")
        assertHTML("foo <![a <![CDATA[b]]>", "foo &lt;![a <![CDATA[b]]>")
        assertHTML("foo <?a", "foo &lt;?a")
    }
}
