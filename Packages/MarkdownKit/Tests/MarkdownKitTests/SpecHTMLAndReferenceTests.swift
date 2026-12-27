import XCTest
@testable import MarkdownKit

/// The spec's examples for HTML blocks and link reference definitions, with the exact
/// tree each one parses to and the references it collects.
final class SpecHTMLAndReferenceTests: XCTestCase {
    // MARK: HTML blocks (148–191)

    func testHTMLBlocksStartWithBlockTags() {
        assertTree("<table><tr><td>\n<pre>\n**Hello**,\n\n_world_.\n</pre>\n</td></tr></table>",
                    "html(<table><tr><td>\n<pre>\n**Hello**,) p(em(world).\nhtml(</pre>)) html(</td></tr></table>)")
        assertTree("<table>\n  <tr>\n    <td>\n           hi\n    </td>\n  </tr>\n</table>\n\nokay.",
                    "html(<table>\n  <tr>\n    <td>\n           hi\n    </td>\n  </tr>\n</table>) p(okay.)")
        assertTree(" <div>\n  *hello*\n         <foo><a>", "html( <div>\n  *hello*\n         <foo><a>)")
        assertTree("</div>\n*foo*", "html(</div>\n*foo*)")
        assertTree("<DIV CLASS=\"foo\">\n\n*Markdown*\n\n</DIV>", "html(<DIV CLASS=\"foo\">) p(em(Markdown)) html(</DIV>)")
        assertTree("<div id=\"foo\"\n  class=\"bar\">\n</div>", "html(<div id=\"foo\"\n  class=\"bar\">\n</div>)")
        assertTree("<div id=\"foo\" class=\"bar\n  baz\">\n</div>", "html(<div id=\"foo\" class=\"bar\n  baz\">\n</div>)")
        assertTree("<div>\n*foo*\n\n*bar*", "html(<div>\n*foo*) p(em(bar))")
        assertTree("<div id=\"foo\"\n*hi*", "html(<div id=\"foo\"\n*hi*)")
        assertTree("<div class\nfoo", "html(<div class\nfoo)")
        assertTree("<div *???-&&&-<---\n*foo*", "html(<div *???-&&&-<---\n*foo*)")
        // inline HTML inside an HTML block stays part of the block, verbatim
        assertTree("<div><a href=\"bar\">*foo*</a></div>", "html(<div><a href=\"bar\">*foo*</a></div>)")
        assertTree("<table><tr><td>\nfoo\n</td></tr></table>", "html(<table><tr><td>\nfoo\n</td></tr></table>)")
        assertTree("<div></div>\n``` c\nint x = 33;\n```", "html(<div></div>\n``` c\nint x = 33;\n```)")
        // a tag on a line of its own starts an HTML block, verbatim to the next blank line
        assertTree("<a href=\"foo\">\n*bar*\n</a>", "html(<a href=\"foo\">\n*bar*\n</a>)")
        assertTree("<Warning>\n*bar*\n</Warning>", "html(<Warning>\n*bar*\n</Warning>)")
        assertTree("<i class=\"foo\">\n*bar*\n</i>", "html(<i class=\"foo\">\n*bar*\n</i>)")
        assertTree("</ins>\n*bar*", "html(</ins>\n*bar*)")
        assertTree("<del>\n*foo*\n</del>", "html(<del>\n*foo*\n</del>)")
        assertTree("<del>\n\n*foo*\n\n</del>", "html(<del>) p(em(foo)) html(</del>)")
        // while a tag inside a paragraph is an inline HTML node
        assertTree("<del>*foo*</del>", "p(html(<del>)em(foo)html(</del>))")
    }

    func testHTMLBlocksWithLiteralContent() {
        assertTree("<pre language=\"haskell\"><code>\nimport Text.HTML.TagSoup\n\nmain :: IO ()\nmain = print $ parseTags tags\n</code></pre>\nokay",
                    #"html(<pre language="haskell"><code>\nimport Text.HTML.TagSoup\n\nmain :: IO \(\)\nmain = print $ parseTags tags\n</code></pre>) p(okay)"#)
        assertTree("<script type=\"text/javascript\">\n// JavaScript example\n\ndocument.getElementById(\"demo\").innerHTML = \"Hello JavaScript!\";\n</script>\nokay",
                    #"html(<script type="text/javascript">\n// JavaScript example\n\ndocument.getElementById\("demo"\).innerHTML = "Hello JavaScript!";\n</script>) p(okay)"#)
        assertTree("<textarea>\n\n*foo*\n\n_bar_\n\n</textarea>", "html(<textarea>\n\n*foo*\n\n_bar_\n\n</textarea>)")
        assertTree("<style\n  type=\"text/css\">\nh1 {color:red;}\n\np {color:blue;}\n</style>\nokay",
                    "html(<style\n  type=\"text/css\">\nh1 {color:red;}\n\np {color:blue;}\n</style>) p(okay)")
        assertTree("<style\n  type=\"text/css\">\n\nfoo", "html(<style\n  type=\"text/css\">\n\nfoo)")
        assertTree("<style>p{color:red;}</style>\n*foo*", "html(<style>p{color:red;}</style>) p(em(foo))")
        assertTree("<!-- foo -->*bar*\n*baz*", "html(<!-- foo -->*bar*) p(em(baz))")
        assertTree("<script>\nfoo\n</script>1. *bar*", "html(<script>\nfoo\n</script>1. *bar*)")
        assertTree("<!-- Foo\n\nbar\n   baz -->\nokay", "html(<!-- Foo\n\nbar\n   baz -->) p(okay)")
        assertTree("<?php\n\n  echo '>';\n\n?>\nokay", #"html(<?php\n\n  echo '\>';\n\n?\>) p(okay)"#)
        assertTree("<!DOCTYPE html>", "html(<!DOCTYPE html>)")
        assertTree("<![CDATA[\nfunction matchwo(a,b)\n{\n  if (a < b && a < 0) then {\n    return 1;\n\n  } else {\n\n    return 0;\n  }\n}\n]]>\nokay",
                    #"html(<![CDATA[\nfunction matchwo\(a,b\)\n{\n  if \(a \< b && a \< 0\) then {\n    return 1;\n\n  } else {\n\n    return 0;\n  }\n}\n]]>) p(okay)"#)
    }

    func testHTMLBlocksInContainers() {
        assertTree("> <div>\n> foo\n\nbar", "quote(html(<div>\nfoo)) p(bar)")
        assertTree("- <div>\n- foo", "ul(<| html(<div>)> <foo>)")
        assertTree("  <!-- foo -->\n\n    <!-- foo -->", "html(  <!-- foo -->) code(<!-- foo -->\n)")
        assertTree("  <div>\n\n    <div>", "html(  <div>) code(<div>\n)")
        assertTree("Foo\n<div>\nbar\n</div>", "p(Foo) html(<div>\nbar\n</div>)")
        assertTree("<div>\nbar\n</div>\n*foo*", "html(<div>\nbar\n</div>\n*foo*)")
        assertTree("Foo\n<a href=\"bar\">\nbaz", "p(Foo\nhtml(<a href=\"bar\">)\nbaz)")
        assertTree("<div>\n\n*Emphasized* text.\n\n</div>", "html(<div>) p(em(Emphasized) text.) html(</div>)")
        assertTree("<div>\n*Emphasized* text.\n</div>", "html(<div>\n*Emphasized* text.\n</div>)")
        assertTree("<table>\n\n<tr>\n\n<td>\nHi\n</td>\n\n</tr>\n\n</table>",
                    "html(<table>) html(<tr>) html(<td>\nHi\n</td>) html(</tr>) html(</table>)")
        assertTree("<table>\n\n  <tr>\n\n    <td>\n      Hi\n    </td>\n\n  </tr>\n\n</table>",
                    "html(<table>) html(  <tr>) code(<td>\n  Hi\n</td>\n) html(  </tr>) html(</table>)")
        // a type 7 block cannot interrupt a paragraph, types 1 to 6 can
        assertTree("foo\n<custom-tag>", "p(foo\nhtml(<custom-tag>))")
        assertTree("foo\n<div>", "p(foo) html(<div>)")
        assertTree("<custom-tag>\nbar", "html(<custom-tag>\nbar)")
        assertTree("<custom-tag attr=\"x\">  \nbar", "html(<custom-tag attr=\"x\">  \nbar)")
        // the whole line including its indentation is the block's text
        assertParse("   <p>", [.html("   <p>")])
    }

    // MARK: Link reference definitions (192–218)

    private func assertReferences(_ markdown: String, _ tree: String, _ references: [String: MarkdownReference],
                                  file: StaticString = #filePath, line: UInt = #line) {
        var collected: [String: MarkdownReference] = [:]
        let blocks = MarkdownDocument.parse(markdown, references: &collected)
        XCTAssertEqual(blocks, TreeDSL.parse(tree), "\nsource: \(String(reflecting: markdown))", file: file, line: line)
        XCTAssertEqual(collected, references, "\nsource: \(String(reflecting: markdown))", file: file, line: line)
    }

    func testLinkReferenceDefinitions() {
        assertReferences("[foo]: /url \"title\"\n\n[foo]", "p(link(/url, title){foo})",
                         ["foo": .init(destination: "/url", title: "title")])
        assertReferences("   [foo]: \n      /url  \n           'the title'  \n\n[foo]", "p(link(/url, the title){foo})",
                         ["foo": .init(destination: "/url", title: "the title")])
        assertReferences("[Foo*bar\\]]:my_(url) 'title (with parens)'\n\n[Foo*bar\\]]", #"p(link(my_\(url\), title \(with parens\)){Foo*bar]})"#,
                         ["foo*bar\\]": .init(destination: "my_(url)", title: "title (with parens)")])
        assertReferences("[Foo bar]:\n<my url>\n'title'\n\n[Foo bar]", "p(link(my url, title){Foo bar})",
                         ["foo bar": .init(destination: "my url", title: "title")])
        assertReferences("[foo]: /url '\ntitle\nline1\nline2\n'\n\n[foo]", "p(link(/url, \ntitle\nline1\nline2\n){foo})",
                         ["foo": .init(destination: "/url", title: "\ntitle\nline1\nline2\n")])
        assertReferences("[foo]: /url 'title\n\nwith blank line'\n\n[foo]",
                         "p([foo]: /url 'title) p(with blank line') p([foo])", [:])
        assertReferences("[foo]:\n/url\n\n[foo]", "p(link(/url){foo})", ["foo": .init(destination: "/url")])
        assertReferences("[foo]:\n\n[foo]", "p([foo]:) p([foo])", [:])
        assertReferences("[foo]: <>\n\n[foo]", "p(link(){foo})", ["foo": .init(destination: "")])
        assertReferences("[foo]: <bar>(baz)\n\n[foo]", #"p([foo]: html(<bar>)\(baz\)) p([foo])"#, [:])
        assertReferences("[foo]: /url\\bar\\*baz \"foo\\\"bar\\baz\"\n\n[foo]", "p(link(/url\\bar*baz, foo\"bar\\baz){foo})",
                         ["foo": .init(destination: "/url\\bar*baz", title: "foo\"bar\\baz")])
        assertReferences("[foo]\n\n[foo]: url", "p(link(url){foo})", ["foo": .init(destination: "url")])
        assertReferences("[foo]\n\n[foo]: first\n[foo]: second", "p(link(first){foo})", ["foo": .init(destination: "first")])
        assertReferences("[FOO]: /url\n\n[Foo]", "p(link(/url){Foo})", ["foo": .init(destination: "/url")])
        assertReferences("[ΑΓΩ]: /φου\n\n[αγω]", "p(link(/φου){αγω})", ["αγω": .init(destination: "/φου")])
        assertReferences("[foo]: /url\n", "", ["foo": .init(destination: "/url")])
        assertReferences("[\nfoo\n]: /url\nbar", "p(bar)", ["foo": .init(destination: "/url")])
        assertReferences("[foo]: /url \"title\" ok", "p([foo]: /url \"title\" ok)", [:])
        // a title that is not the end of the definition stays text, and is kept by the reference
        assertReferences("[foo]: /url\n\"title\" ok\n\n[foo]", "p(\"title\" ok) p(link(/url, title){foo})",
                         ["foo": .init(destination: "/url", title: "title")])
        assertReferences("    [foo]: /url \"title\"\n\n[foo]", "code([foo]: /url \"title\"\n) p([foo])", [:])
        assertReferences("```\n[foo]: /url\n```\n\n[foo]", "code([foo]: /url\n) p([foo])", [:])
        assertReferences("Foo\n[bar]: /baz\n\n[bar]", "p(Foo\n[bar]: /baz) p([bar])", [:])
        assertReferences("# [Foo]\n[foo]: /url\n> bar", "h1(link(/url){Foo}) quote(p(bar))", ["foo": .init(destination: "/url")])
        assertReferences("[foo]: /url\nbar\n===\n[foo]", "h1(bar) p(link(/url){foo})", ["foo": .init(destination: "/url")])
        assertReferences("[foo]: /url\n===\n[foo]", "p(===\nlink(/url){foo})", ["foo": .init(destination: "/url")])
        assertReferences("[foo]: /foo-url \"foo\"\n[bar]: /bar-url\n  \"bar\"\n[baz]: /baz-url\n\n[foo],\n[bar],\n[baz]",
                         "p(link(/foo-url, foo){foo},\nlink(/bar-url, bar){bar},\nlink(/baz-url){baz})",
                         ["foo": .init(destination: "/foo-url", title: "foo"),
                          "bar": .init(destination: "/bar-url", title: "bar"),
                          "baz": .init(destination: "/baz-url")])
        assertReferences("[foo]\n\n> [foo]: /url", "p(link(/url){foo}) quote()", ["foo": .init(destination: "/url")])
        // escaped brackets never start a definition
        assertReferences("\\[foo]: /url \"not a reference\"", "p([foo]: /url \"not a reference\")", [:])
    }
}
