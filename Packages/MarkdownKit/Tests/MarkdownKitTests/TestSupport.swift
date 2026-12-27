import XCTest
@testable import MarkdownKit

/// Asserts the exact tree a Markdown text parses to.
func assertParse(_ markdown: String, _ expected: [MarkdownBlock],
                 file: StaticString = #filePath, line: UInt = #line) {
    let actual = MarkdownDocument.parse(markdown)
    XCTAssertEqual(actual, expected, "\nsource: \(String(reflecting: markdown))", file: file, line: line)
}

/// Asserts the tree a Markdown text parses to, written in the compact notation of ``TreeDSL``.
func assertTree(_ markdown: String, _ expected: String,
                file: StaticString = #filePath, line: UInt = #line) {
    assertParse(markdown, TreeDSL.parse(expected), file: file, line: line)
}

/// Asserts the HTML an inline fragment parses to when it is a paragraph on its own.
func assertHTML(_ markdown: String, _ expected: String,
                file: StaticString = #filePath, line: UInt = #line) {
    let actual = SpecHTMLRenderer.render(MarkdownDocument.parse(markdown))
    XCTAssertEqual(actual, "<p>\(expected)</p>\n", "\nsource: \(String(reflecting: markdown))", file: file, line: line)
}

/// A compact notation for expected trees, so that a spec example fits on one line.
///
///     h1(text) … h6(text)        headings            p(text)   a paragraph
///     hr                           a thematic break  fn(label){blocks}  a footnote definition
///     code(body)  code(lang,body)  a code block; `\n` in the body is a line ending
///     html(body)                  an HTML block, its lines joined by `\n`
///     quote(blocks)               a block quote
///     ul(items)  ull(items)       a bullet list, tight or loose
///     ol(items)  ol2(items)  oll3(items)   an ordered list starting at 1, 2, 3…; `oll` is loose
///
/// A list item is `<text|children>`: `<foo>`, `<>`, `| code(x\n)>`, `<foo | p(b) ul(<> <bar>)>`.
/// A task item's text starts with `[ ] `, `[x] ` or `[X] `.
///
/// Inline content is literal text — escapes and entities are resolved, so `\*` in the
/// Markdown is `*` here — in which a line feed is a soft break and `\N` a hard break.
/// The words `em`, `strong`, `strike` and `link` followed by `(` name a node that holds
/// inline content: `em(x)`, `strong(a b)`, `link(/url){text}`, `link(/url,title){text}`.
/// `c(text)` is a code span, `html(text)` raw inline HTML and `fn(label)` a footnote
/// reference, each holding a string; `img(url)`, `img(url,alt)` and `img(url,alt,title)`
/// an image. In strings, `\n` and `\N` are line endings and `\t` a tab; `\(`, `\)`,
/// `\{`, `\}`, `\<`, `\>`, `\|`, `\,` and `\\` are the literal characters.
enum TreeDSL {
    static func parse(_ source: String) -> [MarkdownBlock] {
        var parser = Parser(source)
        return parser.parseBlocks(stoppingAt: nil)
    }

    private struct Parser {
        private let characters: [Character]
        private var position = 0

        private static let containerKeywords: Set<String> = ["em", "strong", "strike"]
        private static let stringKeywords: Set<String> = ["c", "html", "fn"]

        init(_ source: String) {
            characters = Array(source)
        }

        // MARK: - Characters

        private mutating func skipWhitespace() {
            while let character = peek(), character.isWhitespace { position += 1 }
        }

        /// After the comma between a destination and a title, one space is layout;
        /// the rest of the whitespace belongs to the title.
        private mutating func skipSeparatorSpace() {
            if peek() == " " { position += 1 }
        }

        private func peek() -> Character? {
            position < characters.count ? characters[position] : nil
        }

        private mutating func expect(_ character: Character) {
            guard peek() == character else {
                XCTFail("TreeDSL: expected \(character) at \(position) in \(String(characters))")
                return
            }
            position += 1
        }

        private mutating func readWord() -> String {
            let start = position
            while let character = peek(), character.isLetter || character.isNumber { position += 1 }
            return String(characters[start..<position])
        }

        /// Puts a character in a string, resolving the escapes; `escaped` carries the
        /// pending backslash over the calls that make up one string.
        private func resolved(_ character: Character) -> String {
            switch character {
            case "n", "N": "\n"
            case "t": "\t"
            case "(", ")", "{", "}", "<", ">", "|", ",", "\\": String(character)
            default: "\\\(character)"
            }
        }

        private func append(_ character: Character, to text: inout String, escaped: inout Bool) {
            if escaped {
                escaped = false
                text += resolved(character)
            } else if character == "\\" {
                escaped = true
            } else {
                text.append(character)
            }
        }

        /// Reads a string up to one of `stops` (which is not consumed).
        private mutating func readString(until stops: Set<Character>) -> String {
            var result = ""
            var escaped = false
            while let character = peek() {
                if stops.contains(character), !escaped { break }
                position += 1
                append(character, to: &result, escaped: &escaped)
            }
            return result
        }

        // MARK: - Blocks

        mutating func parseBlocks(stoppingAt stop: Character?) -> [MarkdownBlock] {
            var blocks: [MarkdownBlock] = []
            while true {
                skipWhitespace()
                if peek() == nil { return blocks }
                if let stop, peek() == stop { return blocks }
                let before = position
                blocks.append(parseBlock())
                if position == before {
                    XCTFail("TreeDSL: stuck at \(position) in \(String(characters))")
                    position += 1
                }
            }
        }

        mutating func parseBlock() -> MarkdownBlock {
            let keyword = readWord()
            switch keyword {
            case "hr":
                return .rule
            case "quote":
                expect("(")
                let blocks = parseBlocks(stoppingAt: ")")
                expect(")")
                return .quote(blocks)
            case "html":
                expect("(")
                let body = readString(until: [")"])
                expect(")")
                return .html(body)
            case "code":
                expect("(")
                var language = ""
                var body = readString(until: [",", ")"])
                if peek() == "," {
                    language = body
                    position += 1
                    body = readString(until: [")"])
                }
                expect(")")
                return .code(language: language, code: body)
            case "ul": return parseList(ordered: false, start: 1, loose: false)
            case "ull": return parseList(ordered: false, start: 1, loose: true)
            case "ol": return parseList(ordered: true, start: 1, loose: false)
            case "oll": return parseList(ordered: true, start: 1, loose: true)
            case "fn":
                expect("(")
                let label = readString(until: [")"])
                expect(")")
                skipWhitespace()
                var blocks: [MarkdownBlock] = []
                if peek() == "{" {
                    position += 1
                    blocks = parseBlocks(stoppingAt: "}")
                    expect("}")
                }
                return .footnoteDefinition(label: label, blocks: blocks)
            case "p":
                expect("(")
                let text = parseInlines(until: [")"])
                expect(")")
                return .paragraph(text)
            default:
                if keyword.hasPrefix("oll"), let start = Int(keyword.dropFirst(3)) {
                    return parseList(ordered: true, start: start, loose: true)
                }
                if keyword.hasPrefix("ol"), let start = Int(keyword.dropFirst(2)) {
                    return parseList(ordered: true, start: start, loose: false)
                }
                if keyword.hasPrefix("h"), let level = Int(keyword.dropFirst()), (1...6).contains(level) {
                    expect("(")
                    let text = parseInlines(until: [")"])
                    expect(")")
                    return .heading(level: level, text: text)
                }
                XCTFail("TreeDSL: unknown block \(keyword) in \(String(characters))")
                return .paragraph([])
            }
        }

        private mutating func parseList(ordered: Bool, start: Int, loose: Bool) -> MarkdownBlock {
            expect("(")
            var items: [MarkdownItem] = []
            while true {
                skipWhitespace()
                guard peek() == "<" else { break }
                let before = position
                items.append(parseItem())
                if position == before {
                    XCTFail("TreeDSL: stuck in a list at \(position) in \(String(characters))")
                    position += 1
                }
            }
            expect(")")
            return .list(items: items, ordered: ordered, start: start, loose: loose)
        }

        private mutating func parseItem() -> MarkdownItem {
            expect("<")
            var checked: Bool? = nil
            let marks: [Character: Bool] = [" ": false, "x": true, "X": true]
            if peek() == "[", position + 3 < characters.count, characters[position + 2] == "]",
               characters[position + 3] == " ", let mark = marks[characters[position + 1]] {
                checked = mark
                position += 4
            }
            let text = parseInlines(until: ["|", ">"])
            var children: [MarkdownBlock] = []
            if peek() == "|" {
                position += 1
                children = parseBlocks(stoppingAt: ">")
            }
            expect(">")
            return MarkdownItem(text: text, checked: checked, children: children)
        }

        // MARK: - Inlines

        /// Inline content up to one of `stops`. As the parser trims the lines of a
        /// paragraph, spaces at the very start, after a break and before a break or the
        /// end are dropped.
        mutating func parseInlines(until stops: Set<Character>) -> [MarkdownInline] {
            var nodes: [MarkdownInline] = []
            var text = ""
            var escaped = false
            var atBreak = true
            func flush() {
                if !text.isEmpty { nodes.append(.text(text)) }
                text = ""
            }
            /// Before a break and at the end, the trailing spaces of the line go.
            func flushLine() {
                while text.last == " " { text.removeLast() }
                flush()
            }
            while let character = peek() {
                if stops.contains(character), !escaped { break }
                if escaped {
                    // a backslash escape: `\n` and `\N` are breaks, the rest literal characters
                    position += 1
                    escaped = false
                    switch character {
                    case "n":
                        flushLine()
                        nodes.append(.softBreak)
                        atBreak = true
                    case "N":
                        flushLine()
                        nodes.append(.hardBreak)
                        atBreak = true
                    default:
                        text += resolved(character)
                        atBreak = false
                    }
                    continue
                }
                if character == "\\" {
                    position += 1
                    escaped = true
                    continue
                }
                if character == "\n" {
                    position += 1
                    flushLine()
                    nodes.append(.softBreak)
                    atBreak = true
                    continue
                }
                if character.isLetter {
                    let word = readWord()
                    if let node = parseInlineNode(named: word) {
                        flush()
                        nodes.append(node)
                        atBreak = false
                        continue
                    }
                    text += word
                    atBreak = false
                    continue
                }
                position += 1
                if atBreak, character == " " { continue }
                append(character, to: &text, escaped: &escaped)
                atBreak = false
            }
            flushLine()
            return nodes
        }

        /// The inline node a keyword names, when the word is one and is followed by its
        /// `(`; `nil` when the word is just text.
        private mutating func parseInlineNode(named keyword: String) -> MarkdownInline? {
            guard peek() == "(" else { return nil }
            if Self.containerKeywords.contains(keyword) {
                position += 1
                let items = parseInlines(until: [")"])
                expect(")")
                switch keyword {
                case "em": return .emphasis(items)
                case "strong": return .strong(items)
                default: return .strikethrough(items)
                }
            }
            if Self.stringKeywords.contains(keyword) {
                position += 1
                let string = readString(until: [")"])
                expect(")")
                switch keyword {
                case "c": return .code(string)
                case "html": return .html(string)
                default: return .footnoteReference(string)
                }
            }
            guard keyword == "link" || keyword == "img" else { return nil }
            position += 1
            let destination = readString(until: [",", ")", "}"])
            if keyword == "img" {
                var alt = ""
                var title: String? = nil
                if peek() == "," {
                    position += 1
                    skipSeparatorSpace()
                    alt = readString(until: [",", ")"])
                }
                if peek() == "," {
                    position += 1
                    skipSeparatorSpace()
                    title = readString(until: [")"])
                }
                expect(")")
                return .image(alt: alt, url: destination, title: title)
            }
            var title: String? = nil
            if peek() == "," {
                position += 1
                skipSeparatorSpace()
                title = readString(until: [")", "}"])
            }
            expect(")")
            guard peek() == "{" else {
                XCTFail("TreeDSL: a link needs its text in braces: \(String(characters))")
                return .link(text: [], url: destination, title: title)
            }
            position += 1
            let items = parseInlines(until: ["}"])
            expect("}")
            return .link(text: items, url: destination, title: title)
        }
    }
}

/// The specs' examples, loaded from `Fixtures/CommonMarkSpec.json` and
/// `Fixtures/GFMSpec.json` (the latter made by `tools/extract-gfm-examples.py`).
enum SpecLoader {
    struct Example: Decodable {
        let example: Int
        let markdown: String
        let html: String
        let section: String
        /// The GFM extension an example belongs to; `nil` for the CommonMark core.
        let `extension`: String?
    }

    static let all: [Example] = load("CommonMarkSpec")
    static let gfm: [Example] = load("GFMSpec")

    private static func load(_ name: String) -> [Example] {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url) else {
            XCTFail("\(name).json fixture not found")
            return []
        }
        do {
            return try JSONDecoder().decode([Example].self, from: data)
        } catch {
            XCTFail("\(name).json could not be decoded: \(error)")
            return []
        }
    }

    static func example(_ number: Int) -> Example? {
        all.first { $0.example == number }
    }

    /// The first place where two strings differ, with some context around it.
    static func difference(_ expected: String, _ actual: String) -> String {
        let left = Array(expected)
        let right = Array(actual)
        var index = 0
        while index < left.count, index < right.count, left[index] == right[index] { index += 1 }
        let from = Swift.max(0, index - 30)
        let to = Swift.min(Swift.max(left.count, right.count), index + 40)
        func excerpt(_ characters: [Character]) -> String {
            let head = from < index ? "…" : ""
            let body = characters[from..<Swift.min(characters.count, to)]
            let tail = to < characters.count ? "…" : ""
            return head + String(body) + tail
        }
        return "  expected: \(String(reflecting: excerpt(left)))\n  actual:   \(String(reflecting: excerpt(right)))"
    }
}
