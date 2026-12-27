import XCTest
@testable import MarkdownKit

/// The spec's examples for tabs, thematic breaks, ATX and setext headings, indented and
/// fenced code blocks, with the exact tree each one parses to. The markdown is the
/// spec's, the trees are written by hand from the expected HTML.
final class SpecLeafBlockTests: XCTestCase {
    private let text = MarkdownInline.text

    // MARK: Tabs (1–11)

    func testTabs() {
        assertTree("\tfoo\tbaz\t\tbim", #"code(foo\tbaz\t\tbim\n)"#)
        assertTree("  \tfoo\tbaz\t\tbim", #"code(foo\tbaz\t\tbim\n)"#)
        assertTree("    a\ta\n    ὐ\ta", #"code(a\ta\nὐ\ta\n)"#)
        assertTree("  - foo\n\n\tbar", #"ull(<foo | p(bar)>)"#)
        assertTree("- foo\n\n\t\tbar", #"ull(<foo | code(  bar\n)>)"#)
        assertTree(">\t\tfoo", #"quote(code(  foo\n))"#)
        assertTree("-\t\tfoo", #"ul(<| code(  foo\n)>)"#)
        assertTree("    foo\n\tbar", #"code(foo\nbar\n)"#)
        assertTree(" - foo\n   - bar\n\t - baz", #"ul(<foo | ul(<bar | ul(<baz>)>)>)"#)
        assertTree("#\tFoo", "h1(Foo)")
        assertTree("*\t*\t*\t", "hr")
    }

    // MARK: Thematic breaks (43–61)

    func testThematicBreaks() {
        assertTree("***\n---\n___", "hr hr hr")
        assertTree("+++", "p(+++)")
        assertTree("===", "p(===)")
        assertTree("--\n**\n__", #"p(--\n**\n__)"#)
        assertTree(" ***\n  ***\n   ***", "hr hr hr")
        assertTree("    ***", #"code(***\n)"#)
        assertTree("Foo\n    ***", #"p(Foo\n***)"#)
        assertTree("_____________________________________", "hr")
        assertTree(" - - -", "hr")
        assertTree(" **  * ** * ** * **", "hr")
        assertTree("-     -      -      -", "hr")
        assertTree("- - - -    ", "hr")
        assertTree("_ _ _ _ a\n\na------\n\n---a---", "p(_ _ _ _ a) p(a------) p(---a---)")
        assertTree(" *-*", "p(em(-))")
        assertTree("- foo\n***\n- bar", "ul(<foo>) hr ul(<bar>)")
        assertTree("Foo\n***\nbar", "p(Foo) hr p(bar)")
        assertTree("Foo\n---\nbar", "h2(Foo) p(bar)")
        assertTree("* Foo\n* * *\n* Bar", "ul(<Foo>) hr ul(<Bar>)")
        assertTree("- Foo\n- * * *", "ul(<Foo> <| hr>)")
    }

    // MARK: ATX headings (62–79)

    func testATXHeadings() {
        assertTree("# foo\n## foo\n### foo\n#### foo\n##### foo\n###### foo", "h1(foo) h2(foo) h3(foo) h4(foo) h5(foo) h6(foo)")
        assertTree("####### foo", "p(####### foo)")
        assertTree("#5 bolt\n\n#hashtag", "p(#5 bolt) p(#hashtag)")
        // a backslash before a block marker makes it text, and the escape is resolved
        assertTree("\\## foo", "p(## foo)")
        assertTree("# foo *bar* \\*baz\\*", "h1(foo em(bar) *baz*)")
        assertTree("#                  foo                     ", "h1(foo)")
        assertTree(" ### foo\n  ## foo\n   # foo", "h3(foo) h2(foo) h1(foo)")
        assertTree("    # foo", #"code(# foo\n)"#)
        assertTree("foo\n    # bar", #"p(foo\n# bar)"#)
        assertTree("## foo ##\n  ###   bar    ###", "h2(foo) h3(bar)")
        assertTree("# foo ##################################\n##### foo ##", "h1(foo) h5(foo)")
        assertTree("### foo ###     ", "h3(foo)")
        assertTree("### foo ### b", "h3(foo ### b)")
        assertTree("# foo#", "h1(foo#)")
        assertTree("### foo \\###\n## foo #\\##\n# foo \\#", "h3(foo ###) h2(foo ###) h1(foo #)")
        assertTree("****\n## foo\n****", "hr h2(foo) hr")
        assertTree("Foo bar\n# baz\nBar foo", "p(Foo bar) h1(baz) p(Bar foo)")
        assertTree("## \n#\n### ###", "h2() h1() h3()")
        assertParse("## \n#\n### ###", [.heading(level: 2, text: []), .heading(level: 1, text: []), .heading(level: 3, text: [])])
    }

    // MARK: Setext headings (80–106)

    func testSetextHeadings() {
        assertTree("Foo *bar*\n=========\n\nFoo *bar*\n---------", "h1(Foo em(bar)) h2(Foo em(bar))")
        assertTree("Foo *bar\nbaz*\n====", "h1(Foo em(bar\nbaz))")
        assertTree("  Foo *bar\nbaz*\t\n====", "h1(Foo em(bar\nbaz))")
        assertTree("Foo\n-------------------------\n\nFoo\n=", "h2(Foo) h1(Foo)")
        assertTree("   Foo\n---\n\n  Foo\n-----\n\n  Foo\n  ===", "h2(Foo) h2(Foo) h1(Foo)")
        assertTree("    Foo\n    ---\n\n    Foo\n---", #"code(Foo\n---\n\nFoo\n) hr"#)
        assertTree("Foo\n   ----      ", "h2(Foo)")
        assertTree("Foo\n    ---", #"p(Foo\n---)"#)
        assertTree("Foo\n= =\n\nFoo\n--- -", #"p(Foo\n= =) p(Foo) hr"#)
        assertTree("Foo  \n-----", "h2(Foo)")
        assertTree("Foo\\\n----", #"h2(Foo\\)"#)
        // an unclosed code span is text; a tag cannot run over a setext underline
        assertTree("`Foo\n----\n`\n\n<a title=\"a lot\n---\nof dashes\"/>",
                    "h2(`Foo) p(`) h2(<a title=\"a lot) p(of dashes\"/>)")
        assertTree("> Foo\n---", "quote(p(Foo)) hr")
        assertTree("> foo\nbar\n===", #"quote(p(foo\nbar\n===))"#)
        assertTree("- Foo\n---", "ul(<Foo>) hr")
        assertTree("Foo\nBar\n---", #"h2(Foo\nBar)"#)
        assertTree("---\nFoo\n---\nBar\n---\nBaz", "hr h2(Foo) h2(Bar) p(Baz)")
        assertTree("\n====\n", "p(====)")
        assertTree("---\n---", "hr hr")
        assertTree("- foo\n-----", "ul(<foo>) hr")
        assertTree("    foo\n---", #"code(foo\n) hr"#)
        assertTree("> foo\n-----", "quote(p(foo)) hr")
        assertTree("\\> foo\n------", "h2(> foo)")
        assertTree("Foo\n\nbar\n---\nbaz", "p(Foo) h2(bar) p(baz)")
        assertTree("Foo\nbar\n\n---\n\nbaz", #"p(Foo\nbar) hr p(baz)"#)
        assertTree("Foo\nbar\n* * *\nbaz", #"p(Foo\nbar) hr p(baz)"#)
        assertTree("Foo\nbar\n\\---\nbaz", "p(Foo\nbar\n---\nbaz)")
        // trailing spaces of the last line never make a hard break in a setext heading
        assertParse("Foo  \n---\n", [.heading(level: 2, text: [text("Foo")])])
        // a multi-line heading keeps soft breaks, and hard ones between its lines
        assertParse("a  \nb\n---", [.heading(level: 2, text: [text("a"), .hardBreak, text("b")])])
    }

    // MARK: Indented code blocks (107–118)

    func testIndentedCodeBlocks() {
        assertTree("    a simple\n      indented code block", #"code(a simple\n  indented code block\n)"#)
        assertTree("  - foo\n\n    bar", #"ull(<foo | p(bar)>)"#)
        assertTree("1.  foo\n\n    - bar", #"oll(<foo | ul(<bar>)>)"#)
        assertTree("    <a/>\n    *hi*\n\n    - one", #"code(\<a/>\n*hi*\n\n- one\n)"#)
        assertTree("    chunk1\n\n    chunk2\n  \n \n \n    chunk3", #"code(chunk1\n\nchunk2\n\n\n\nchunk3\n)"#)
        assertTree("    chunk1\n      \n      chunk2", "code(chunk1\n  \n  chunk2\n)")
        assertTree("Foo\n    bar\n\n", #"p(Foo\nbar)"#)
        assertTree("    foo\nbar", #"code(foo\n) p(bar)"#)
        assertTree("# Heading\n    foo\nHeading\n------\n    foo\n----", #"h1(Heading) code(foo\n) h2(Heading) code(foo\n) hr"#)
        assertTree("        foo\n    bar", #"code(    foo\nbar\n)"#)
        assertTree("\n    \n    foo\n    \n\n", #"code(foo\n)"#)
        assertTree("    foo  ", #"code(foo  \n)"#)
    }

    // MARK: Fenced code blocks (119–147)

    func testFencedCodeBlocks() {
        assertTree("```\n<\n >\n```", #"code(\<\n >\n)"#)
        assertTree("~~~\n<\n >\n~~~", #"code(\<\n >\n)"#)
        assertTree("``\nfoo\n``", "p(c(foo))")
        assertTree("```\naaa\n~~~\n```", "code(aaa\n~~~\n)")
        assertTree("~~~\naaa\n```\n~~~", "code(aaa\n```\n)")
        assertTree("````\naaa\n```\n``````", "code(aaa\n```\n)")
        assertTree("~~~~\naaa\n~~~\n~~~~", "code(aaa\n~~~\n)")
        assertTree("```\n", "code()")
        assertTree("`````\n\n```\naaa", "code(\n```\naaa\n)")
        assertTree("> ```\n> aaa\n\nbbb", "quote(code(aaa\n)) p(bbb)")
        assertTree("```\n\n  \n```", "code(\n  \n)")
        assertTree("```\n```", "code()")
        assertTree(" ```\n aaa\naaa\n```", "code(aaa\naaa\n)")
        assertTree("  ```\naaa\n  aaa\naaa\n  ```", "code(aaa\naaa\naaa\n)")
        assertTree("   ```\n   aaa\n    aaa\n  aaa\n   ```", "code(aaa\n aaa\naaa\n)")
        assertTree("    ```\n    aaa\n    ```", "code(```\naaa\n```\n)")
        assertTree("```\naaa\n  ```", "code(aaa\n)")
        assertTree("   ```\naaa\n  ```", "code(aaa\n)")
        assertTree("```\naaa\n    ```", "code(aaa\n    ```\n)")
        assertTree("`` ``\naaa", "p(c( )\naaa)")
        assertTree("~~~~~~\naaa\n~~~ ~~", "code(aaa\n~~~ ~~\n)")
        assertTree("foo\n```\nbar\n```\nbaz", "p(foo) code(bar\n) p(baz)")
        assertTree("foo\n---\n~~~\nbar\n~~~\n# baz", "h2(foo) code(bar\n) h1(baz)")
        assertTree("```ruby\ndef foo(x)\n  return 3\nend\n```", #"code(ruby,def foo(x\)\n  return 3\nend\n)"#)
        assertTree("~~~~    ruby startline=3 $%@#$\ndef foo(x)\n  return 3\nend\n~~~~~~~", #"code(ruby,def foo(x\)\n  return 3\nend\n)"#)
        assertTree("````;\n````", "code(;,)")
        assertTree("``` aa ```\nfoo", "p(c(aa)\nfoo)")
        assertTree("~~~ aa ``` ~~~\nfoo\n~~~", "code(aa,foo\n)")
        assertTree("```\n``` aaa\n```", "code(``` aaa\n)")
        // an unclosed fence runs to the end of the document, also inside a container
        assertTree("> ```\n> aaa", "quote(code(aaa\n))")
        assertTree("- ```\n  a", "ul(<| code(a\n)>)")
        // a fence cannot start inside an indented code block, and escapes in the info string are resolved
        assertTree("    ```", "code(```\n)")
        assertTree("``` foo\\+bar\nfoo\n```", "code(foo+bar,foo\n)")
        assertTree("```   ", "code()")
    }
}
