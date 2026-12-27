import XCTest
@testable import MarkdownKit

/// Renders blocks to HTML the way cmark and cmark-gfm do, so that the trees can be
/// compared with the HTML the specs expect, tag for tag. A port of cmark's `html.c`
/// (raw HTML allowed, dangerous URLs left empty) and of cmark-gfm's table, task list
/// and strikethrough output.
enum SpecHTMLRenderer {
    static func render(_ blocks: [MarkdownBlock], filteringTags: Bool = false) -> String {
        var renderer = Renderer()
        renderer.filterTags = filteringTags
        renderer.blocks(blocks, tight: false)
        return renderer.out
    }

    /// The inline content of one block, rendered the same way.
    static func inlines(_ nodes: [MarkdownInline]) -> String {
        var renderer = Renderer()
        renderer.inlines(nodes, plain: false)
        return renderer.out
    }

    /// The tags GFM's tagfilter extension renders harmless: the leading `<` of each
    /// becomes `&lt;`.
    private static let filteredTags: [String] = [
        "title", "textarea", "style", "xmp", "iframe", "noembed", "noframes", "script", "plaintext",
    ]

    private struct Renderer {
        var out = ""
        var filterTags = false

        /// A line break before a block, unless the output is empty or already at one.
        mutating func cr() {
            if let last = out.last, last != "\n" { out.append("\n") }
        }

        mutating func blocks(_ blocks: [MarkdownBlock], tight: Bool) {
            for entry in blocks { block(entry, tight: tight) }
        }

        mutating func block(_ block: MarkdownBlock, tight: Bool) {
            switch block {
            case .heading(let level, let content):
                cr()
                out += "<h\(level)>"
                inlines(content, plain: false)
                out += "</h\(level)>\n"
            case .paragraph(let content):
                if !tight {
                    cr()
                    out += "<p>"
                }
                inlines(content, plain: false)
                if !tight { out += "</p>\n" }
            case .rule:
                cr()
                out += "<hr />\n"
            case .code(let language, let code):
                cr()
                out += "<pre><code"
                if !language.isEmpty {
                    out += " class=\""
                    if !language.hasPrefix("language-") { out += "language-" }
                    out += escape(language)
                    out += "\""
                }
                out += ">" + escape(code) + "</code></pre>\n"
            case .html(let html):
                cr()
                out += filterTags ? filtered(html) : html
                cr()
            case .quote(let inner):
                cr()
                out += "<blockquote>\n"
                self.blocks(inner, tight: false)
                cr()
                out += "</blockquote>\n"
            case .list(let items, let ordered, let start, let loose):
                cr()
                if ordered {
                    out += start == 1 ? "<ol>\n" : "<ol start=\"\(start)\">\n"
                } else {
                    out += "<ul>\n"
                }
                for entry in items { item(entry, tight: !loose) }
                out += ordered ? "</ol>\n" : "</ul>\n"
            case .table(let head, let align, let rows):
                cr()
                out += "<table>\n<thead>\n<tr>\n"
                for (index, column) in head.enumerated() {
                    cell(column, header: true, align: alignment(align, index))
                }
                cr()
                out += "</tr>\n</thead>\n"
                if !rows.isEmpty {
                    out += "<tbody>\n"
                    for row in rows {
                        out += "<tr>\n"
                        for (index, column) in row.enumerated() { cell(column, header: false, align: alignment(align, index)) }
                        cr()
                        out += "</tr>\n"
                    }
                    out += "</tbody>\n"
                }
                out += "</table>\n"
            case .footnoteDefinition(let label, let inner):
                // not part of either spec's HTML: a labelled block that holds its content
                cr()
                out += "<div class=\"footnote\" id=\"fn-\(escape(label))\">\n"
                blocks(inner, tight: false)
                out += "</div>\n"
            }
        }

        private func alignment(_ align: [MarkdownTableAlign], _ index: Int) -> MarkdownTableAlign {
            align.indices.contains(index) ? align[index] : .leading
        }

        mutating func item(_ entry: MarkdownItem, tight: Bool) {
            cr()
            out += "<li>"
            // the task list marker becomes a checkbox, before the paragraph's own line
            if entry.checked == true {
                out += "<input checked=\"\" disabled=\"\" type=\"checkbox\"> "
            } else if entry.checked == false {
                out += "<input disabled=\"\" type=\"checkbox\"> "
            }
            if !tight {
                if !entry.text.isEmpty || !entry.children.isEmpty { cr() }
                if !entry.text.isEmpty {
                    out += "<p>"
                    inlines(entry.text, plain: false)
                    out += "</p>\n"
                }
                blocks(entry.children, tight: false)
            } else {
                inlines(entry.text, plain: false)
                if entry.text.isEmpty, !entry.children.isEmpty { cr() }
                blocks(entry.children, tight: true)
            }
            out += "</li>\n"
        }

        /// A table cell. A column with only a leading colon is `align="left"` in the
        /// GFM spec; the public alignment cannot tell it from no colon at all, so both
        /// render without the attribute, as every spec example needs.
        mutating func cell(_ content: [MarkdownInline], header: Bool, align: MarkdownTableAlign) {
            cr()
            out += header ? "<th" : "<td"
            switch align {
            case .leading: break
            case .center: out += " align=\"center\""
            case .trailing: out += " align=\"right\""
            }
            out += ">"
            inlines(content, plain: false)
            out += header ? "</th>" : "</td>"
        }

        mutating func inlines(_ nodes: [MarkdownInline], plain: Bool) {
            for entry in nodes {
                switch entry {
                case .text(let string):
                    out += escape(string)
                case .code(let string):
                    out += "<code>" + escape(string) + "</code>"
                case .html(let string):
                    out += filterTags ? filtered(string) : string
                case .softBreak:
                    out += plain ? " " : "\n"
                case .hardBreak:
                    out += plain ? " " : "<br />\n"
                case .emphasis(let items):
                    if !plain { out += "<em>" }
                    inlines(items, plain: plain)
                    if !plain { out += "</em>" }
                case .strong(let items):
                    if !plain { out += "<strong>" }
                    inlines(items, plain: plain)
                    if !plain { out += "</strong>" }
                case .strikethrough(let items):
                    if !plain { out += "<del>" }
                    inlines(items, plain: plain)
                    if !plain { out += "</del>" }
                case .link(let items, let url, let title):
                    if !plain {
                        out += "<a href=\""
                        if !isDangerous(url) { out += escapeHref(url) }
                        if let title { out += "\" title=\"\(escape(title))" }
                        out += "\">"
                    }
                    inlines(items, plain: plain)
                    if !plain { out += "</a>" }
                case .image(let alt, let url, let title):
                    out += "<img src=\""
                    if !isDangerous(url) { out += escapeHref(url) }
                    out += "\" alt=\"\(escape(alt))\""
                    if let title { out += " title=\"\(escape(title))\"" }
                    out += " />"
                case .footnoteReference(let label):
                    out += "<sup class=\"footnote-ref\">\(escape("[\(label)]"))</sup>"
                }
            }
        }

        /// Raw HTML with the `<` of every filtered tag replaced: a filtered tag is `<`,
        /// an optional `/`, the name in any case, then whitespace, `>` or `/>` — as
        /// cmark-gfm's tag filter reads it, anywhere in the text.
        private func filtered(_ html: String) -> String {
            let bytes = Array(html.utf8)
            var result = ""
            var index = 0
            while index < bytes.count {
                if bytes[index] == 0x3C, isFilteredTag(bytes, at: index) {
                    result += "&lt;"
                } else {
                    result.append(Character(Unicode.Scalar(bytes[index])))
                }
                index += 1
            }
            return result
        }

        private func isFilteredTag(_ bytes: [UInt8], at start: Int) -> Bool {
            guard start + 3 <= bytes.count else { return false }
            var index = start + 1
            if bytes[index] == 0x2F { index += 1 }
            for name in SpecHTMLRenderer.filteredTags {
                let expected = Array(name.utf8)
                var offset = 0
                while offset < expected.count, index + offset < bytes.count,
                      MarkdownBytes.lowercased(bytes[index + offset]) == expected[offset] {
                    offset += 1
                }
                guard offset == expected.count, index + offset < bytes.count else { continue }
                let after = bytes[index + offset]
                if MarkdownBytes.isWhitespace(after) || after == 0x3E { return true }
                if after == 0x2F, index + offset + 1 < bytes.count, bytes[index + offset + 1] == 0x3E { return true }
            }
            return false
        }

        /// `&`, `<`, `>` and `"` as entities; the single quote and the slash stay as they are.
        private func escape(_ text: String) -> String {
            var result = ""
            result.reserveCapacity(text.utf8.count)
            for character in text {
                switch character {
                case "&": result += "&amp;"
                case "<": result += "&lt;"
                case ">": result += "&gt;"
                case "\"": result += "&quot;"
                default: result.append(character)
                }
            }
            return result
        }

        /// A URL for an attribute, as cmark's `houdini_escape_href` writes it: letters,
        /// digits and `_~!*'(),%#@?=;:/+&$.-` stay (`&` and `'` as entities), the rest
        /// is percent-encoded.
        private func escapeHref(_ url: String) -> String {
            let hex = Array("0123456789ABCDEF".utf8)
            var result = ""
            result.reserveCapacity(url.utf8.count)
            for byte in url.utf8 {
                switch byte {
                case 0x26: result += "&amp;"
                case 0x27: result += "&#x27;"
                case 0x21, 0x23...0x25, 0x28...0x3B, 0x3D, 0x3F...0x5A, 0x5F, 0x61...0x7A, 0x7E:
                    result.append(Character(Unicode.Scalar(byte)))
                default:
                    result.append("%")
                    result.append(Character(Unicode.Scalar(hex[Int(byte >> 4)])))
                    result.append(Character(Unicode.Scalar(hex[Int(byte & 0xF)])))
                }
            }
            return result
        }

        /// Whether a URL starts with a scheme a renderer must not follow, as cmark
        /// reads it: `javascript:`, `vbscript:`, `file:` or `data:`, except a few image types.
        private func isDangerous(_ url: String) -> Bool {
            let lowered = url.lowercased()
            for scheme in ["javascript:", "vbscript:", "file:", "data:"] where lowered.hasPrefix(scheme) {
                for image in ["data:image/png", "data:image/gif", "data:image/jpeg", "data:image/webp"] where lowered.hasPrefix(image) {
                    return false
                }
                return true
            }
            return false
        }
    }
}
