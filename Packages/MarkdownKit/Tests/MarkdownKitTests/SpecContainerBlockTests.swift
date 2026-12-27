import XCTest
@testable import MarkdownKit

/// The spec's examples for paragraphs, blank lines, block quotes and lists, with the
/// exact tree each one parses to, plus the line-break examples that are decided per line.
final class SpecContainerBlockTests: XCTestCase {
    // MARK: Paragraphs and blank lines (219–227)

    func testParagraphs() {
        assertTree("aaa\n\nbbb", "p(aaa) p(bbb)")
        assertTree("aaa\nbbb\n\nccc\nddd", "p(aaa\nbbb) p(ccc\nddd)")
        assertTree("aaa\n\n\nbbb", "p(aaa) p(bbb)")
        assertTree("  aaa\n bbb", "p(aaa\nbbb)")
        assertTree("aaa\n             bbb\n                                       ccc", "p(aaa\nbbb\nccc)")
        assertTree("   aaa\nbbb", "p(aaa\nbbb)")
        assertTree("    aaa\nbbb", "code(aaa\n) p(bbb)")
        assertTree("aaa     \nbbb     ", #"p(aaa\Nbbb)"#)
        assertTree("  \n\naaa\n  \n\n# aaa\n\n  \n", "p(aaa) h1(aaa)")
    }

    // MARK: Block quotes (228–252)

    func testBlockQuotes() {
        assertTree("> # Foo\n> bar\n> baz", "quote(h1(Foo) p(bar\nbaz))")
        assertTree("># Foo\n>bar\n> baz", "quote(h1(Foo) p(bar\nbaz))")
        assertTree("   > # Foo\n   > bar\n > baz", "quote(h1(Foo) p(bar\nbaz))")
        assertTree("    > # Foo\n    > bar\n    > baz", "code(> # Foo\n> bar\n> baz\n)")
        assertTree("> # Foo\n> bar\nbaz", "quote(h1(Foo) p(bar\nbaz))")
        assertTree("> bar\nbaz\n> foo", "quote(p(bar\nbaz\nfoo))")
        assertTree("> foo\n---", "quote(p(foo)) hr")
        assertTree("> - foo\n- bar", "quote(ul(<foo>)) ul(<bar>)")
        assertTree(">     foo\n    bar", "quote(code(foo\n)) code(bar\n)")
        assertTree("> ```\nfoo\n```", "quote(code()) p(foo) code()")
        assertTree("> foo\n    - bar", "quote(p(foo\n- bar))")
        assertTree(">", "quote()")
        assertTree(">\n>  \n> ", "quote()")
        assertTree(">\n> foo\n>  ", "quote(p(foo))")
        assertTree("> foo\n\n> bar", "quote(p(foo)) quote(p(bar))")
        assertTree("> foo\n> bar", "quote(p(foo\nbar))")
        assertTree("> foo\n>\n> bar", "quote(p(foo) p(bar))")
        assertTree("foo\n> bar", "p(foo) quote(p(bar))")
        assertTree("> aaa\n***\n> bbb", "quote(p(aaa)) hr quote(p(bbb))")
        assertTree("> bar\nbaz", "quote(p(bar\nbaz))")
        assertTree("> bar\n\nbaz", "quote(p(bar)) p(baz)")
        assertTree("> bar\n>\nbaz", "quote(p(bar)) p(baz)")
        assertTree("> > > foo\nbar", "quote(quote(quote(p(foo\nbar))))")
        assertTree(">>> foo\n> bar\n>>baz", "quote(quote(quote(p(foo\nbar\nbaz))))")
        assertTree(">     code\n\n>    not code", "quote(code(code\n)) quote(p(not code))")
    }

    // MARK: Line breaks (633–652)

    func testLineBreaks() {
        assertTree("foo  \nbaz", #"p(foo\Nbaz)"#)
        assertTree("foo\\\nbaz", #"p(foo\Nbaz)"#)
        assertTree("foo       \nbaz", #"p(foo\Nbaz)"#)
        assertTree("foo  \n     bar", #"p(foo\Nbar)"#)
        assertTree("foo\\\n     bar", #"p(foo\Nbar)"#)
        assertTree("*foo  \nbar*", #"p(em(foo\Nbar))"#)
        assertTree("*foo\\\nbar*", #"p(em(foo\Nbar))"#)
        assertTree("foo\\", #"p(foo\\)"#)
        assertTree("foo  ", "p(foo)")
        assertTree("### foo\\", #"h3(foo\\)"#)
        assertTree("### foo  ", "h3(foo)")
        assertTree("foo\nbaz", "p(foo\nbaz)")
        assertTree("foo \n baz", "p(foo\nbaz)")
        assertTree("hello $.;'there", "p(hello $.;'there)")
        assertTree("Foo χρῆν", "p(Foo χρῆν)")
        assertTree("Multiple     spaces", "p(Multiple     spaces)")
        // an even number of backslashes before a line ending is text, and the break stays soft;
        // an odd one ends the line with a hard break, the rest being text
        assertTree("foo" + String(repeating: "\\", count: 2) + "\nbaz", #"p(foo\\\nbaz)"#)
        assertTree("foo" + String(repeating: "\\", count: 3) + "\nbaz", #"p(foo\\\Nbaz)"#)
        assertTree("foo" + String(repeating: "\\", count: 5) + "\nbaz", #"p(foo\\\\\Nbaz)"#)
        assertTree("- foo  \n  bar", #"ul(<foo\Nbar>)"#)
    }

    // MARK: List items (253–300)

    func testListItems() {
        assertTree("A paragraph\nwith two lines.\n\n    indented code\n\n> A block quote.",
                   "p(A paragraph\nwith two lines.) code(indented code\n) quote(p(A block quote.))")
        assertTree("1.  A paragraph\n    with two lines.\n\n        indented code\n\n    > A block quote.",
                   "oll(<A paragraph\nwith two lines. | code(indented code\n) quote(p(A block quote.))>)")
        assertTree("- one\n\n two", "ul(<one>) p(two)")
        assertTree("- one\n\n  two", "ull(<one | p(two)>)")
        assertTree(" -    one\n\n     two", "ul(<one>) code( two\n)")
        assertTree(" -    one\n\n       two", "ull(<one | p(two)>)")
        assertTree("   > > 1.  one\n>>\n>>     two", "quote(quote(oll(<one | p(two)>)))")
        assertTree(">>- one\n>>\n  >  > two", "quote(quote(ul(<one>) p(two)))")
        assertTree("-one\n\n2.two", "p(-one) p(2.two)")
        assertTree("- foo\n\n\n  bar", "ull(<foo | p(bar)>)")
        assertTree("1.  foo\n\n    ```\n    bar\n    ```\n\n    baz\n\n    > bam",
                   "oll(<foo | code(bar\n) p(baz) quote(p(bam))>)")
        assertTree("- Foo\n\n      bar\n\n\n      baz", "ull(<Foo | code(bar\n\n\nbaz\n)>)")
        assertTree("123456789. ok", "ol123456789(<ok>)")
        assertTree("1234567890. not ok", "p(1234567890. not ok)")
        assertTree("0. ok", "ol0(<ok>)")
        assertTree("003. ok", "ol3(<ok>)")
        assertTree("-1. not ok", "p(-1. not ok)")
        assertTree("- foo\n\n      bar", "ull(<foo | code(bar\n)>)")
        assertTree("  10.  foo\n\n           bar", "oll10(<foo | code(bar\n)>)")
        assertTree("    indented code\n\nparagraph\n\n    more code", "code(indented code\n) p(paragraph) code(more code\n)")
        assertTree("1.     indented code\n\n   paragraph\n\n       more code",
                   "oll(<| code(indented code\n) p(paragraph) code(more code\n)>)")
        assertTree("1.      indented code\n\n   paragraph\n\n       more code",
                   "oll(<| code( indented code\n) p(paragraph) code(more code\n)>)")
        assertTree("   foo\n\nbar", "p(foo) p(bar)")
        assertTree("-    foo\n\n  bar", "ul(<foo>) p(bar)")
        assertTree("-  foo\n\n   bar", "ull(<foo | p(bar)>)")
        assertTree("-\n  foo\n-\n  ```\n  bar\n  ```\n-\n      baz", "ul(<foo> <| code(bar\n)> <| code(baz\n)>)")
        assertTree("-   \n  foo", "ul(<foo>)")
        assertTree("-\n\n  foo", "ul(<>) p(foo)")
        assertTree("- foo\n-\n- bar", "ul(<foo> <> <bar>)")
        assertTree("- foo\n-   \n- bar", "ul(<foo> <> <bar>)")
        assertTree("1. foo\n2.\n3. bar", "ol(<foo> <> <bar>)")
        assertTree("*", "ul(<>)")
        assertTree("foo\n*\n\nfoo\n1.", "p(foo\n*) p(foo\n1.)")
        let complex = "oll(<A paragraph\nwith two lines. | code(indented code\n) quote(p(A block quote.))>)"
        assertTree("  1.  A paragraph\n      with two lines.\n\n          indented code\n\n      > A block quote.", complex)
        assertTree("   1.  A paragraph\n       with two lines.\n\n           indented code\n\n       > A block quote.", complex)
        assertTree("    1.  A paragraph\n        with two lines.\n\n            indented code\n\n        > A block quote.",
                   "code(1.  A paragraph\n    with two lines.\n\n        indented code\n\n    > A block quote.\n)")
        assertTree("  1.  A paragraph\nwith two lines.\n\n          indented code\n\n      > A block quote.", complex)
        assertTree("  1.  A paragraph\n    with two lines.", "ol(<A paragraph\nwith two lines.>)")
        let quoted = "quote(ol(<| quote(p(Blockquote\ncontinued here.))>))"
        assertTree("> 1. > Blockquote\ncontinued here.", quoted)
        assertTree("> 1. > Blockquote\n> continued here.", quoted)
        assertTree("- foo\n  - bar\n    - baz\n      - boo", "ul(<foo | ul(<bar | ul(<baz | ul(<boo>)>)>)>)")
        assertTree("- foo\n - bar\n  - baz\n   - boo", "ul(<foo> <bar> <baz> <boo>)")
        assertTree("10) foo\n    - bar", "ol10(<foo | ul(<bar>)>)")
        assertTree("10) foo\n   - bar", "ol10(<foo>) ul(<bar>)")
        assertTree("- - foo", "ul(<| ul(<foo>)>)")
        assertTree("1. - 2. foo", "ol(<| ul(<| ol2(<foo>)>)>)")
        assertTree("- # Foo\n- Bar\n  ---\n  baz", "ul(<| h1(Foo)> <| h2(Bar) p(baz)>)")
    }

    // MARK: Lists (301–326)

    func testLists() {
        assertTree("- foo\n- bar\n+ baz", "ul(<foo> <bar>) ul(<baz>)")
        assertTree("1. foo\n2. bar\n3) baz", "ol(<foo> <bar>) ol3(<baz>)")
        assertTree("Foo\n- bar\n- baz", "p(Foo) ul(<bar> <baz>)")
        assertTree("The number of windows in my house is\n14.  The number of doors is 6.",
                   "p(The number of windows in my house is\n14.  The number of doors is 6.)")
        assertTree("The number of windows in my house is\n1.  The number of doors is 6.",
                   "p(The number of windows in my house is) ol(<The number of doors is 6.>)")
        assertTree("- foo\n\n- bar\n\n\n- baz", "ull(<foo> <bar> <baz>)")
        assertTree("- foo\n  - bar\n    - baz\n\n      bim", "ul(<foo | ul(<bar | ull(<baz | p(bim)>)>)>)")
        assertTree("- foo\n- bar\n\n<!-- -->\n\n- baz\n- bim", "ul(<foo> <bar>) html(<!-- -->) ul(<baz> <bim>)")
        assertTree("-   foo\n\n    notcode\n\n-   foo\n\n<!-- -->\n\n    code",
                   "ull(<foo | p(notcode)> <foo>) html(<!-- -->) code(code\n)")
        assertTree("- a\n - b\n  - c\n   - d\n  - e\n - f\n- g", "ul(<a> <b> <c> <d> <e> <f> <g>)")
        assertTree("1. a\n\n  2. b\n\n   3. c", "oll(<a> <b> <c>)")
        assertTree("- a\n - b\n  - c\n   - d\n    - e", "ul(<a> <b> <c> <d\n- e>)")
        assertTree("1. a\n\n  2. b\n\n    3. c", "oll(<a> <b>) code(3. c\n)")
        assertTree("- a\n- b\n\n- c", "ull(<a> <b> <c>)")
        assertTree("* a\n*\n\n* c", "ull(<a> <> <c>)")
        assertTree("- a\n- b\n\n  c\n- d", "ull(<a> <b | p(c)> <d>)")
        assertTree("- a\n- ```\n  b\n\n\n  ```\n- c", "ul(<a> <| code(b\n\n\n)> <c>)")
        assertTree("- a\n  - b\n\n    c\n- d", "ul(<a | ull(<b | p(c)>)> <d>)")
        assertTree("* a\n  > b\n  >\n* c", "ul(<a | quote(p(b))> <c>)")
        assertTree("- a\n  > b\n  ```\n  c\n  ```\n- d", "ul(<a | quote(p(b)) code(c\n)> <d>)")
        assertTree("- a\n\n", "ul(<a>)")
        assertTree("- a\n  - b\n\n", "ul(<a | ul(<b>)>)")
        assertTree("1. ```\n   foo\n   ```\n\n   bar", "oll(<| code(foo\n) p(bar)>)")
        assertTree("* foo\n  * bar\n\n  baz", "ull(<foo | ul(<bar>) p(baz)>)")
        assertTree("- a\n  - b\n  - c\n\n- d\n  - e\n  - f", "ull(<a | ul(<b> <c>)> <d | ul(<e> <f>)>)")
    }

    /// Example 317: a definition inside a list item is collected, and the item stays empty-handed.
    func testDefinitionInsideAListItem() {
        var references: [String: MarkdownReference] = [:]
        let blocks = MarkdownDocument.parse("- a\n- b\n\n  [ref]: /url\n- d", references: &references)
        XCTAssertEqual(blocks, TreeDSL.parse("ull(<a> <b> <d>)"))
        XCTAssertEqual(references, ["ref": MarkdownReference(destination: "/url")])
    }

    /// Item text may itself contain pipes when no delimiter row follows.
    func testPipesInsideItems() {
        assertTree("- a | b\n- c | d", #"ul(<a \| b> <c \| d>)"#)
    }
}
