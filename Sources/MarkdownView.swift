import Foundation
import SwiftUI
import MarkdownKit

/// An answer as Markdown, block by block: a heading, a list, a table, a quote and a code
/// block each get a view of their own, and a paragraph keeps the line breaks its author wrote.
struct MarkdownView: View {
    let blocks: [MarkdownBlock]
    /// The last block is still being written: it is shown as plain text until the next one
    /// begins, so half-written markup never flashes.
    let streaming: Bool

    init(text: String, streaming: Bool = false) {
        // Blocks are numbered as they stand: while an answer streams, a finished block keeps
        // its number, so its view is not rebuilt for every delta.
        self.blocks = MarkdownDocument.parse(text)
        self.streaming = streaming
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The block that is still growing is the last one of a streaming answer.
            let liveIndex = streaming ? blocks.count - 1 : -1
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                MarkdownBlockView(block: block, live: index == liveIndex)
            }
        }
    }
}

/// One block. Equatable on its content, so an unchanged block is not laid out again while
/// the answer grows.
struct MarkdownBlockView: View, Equatable {
    let block: MarkdownBlock
    /// Still being written.
    let live: Bool

    static func == (left: MarkdownBlockView, right: MarkdownBlockView) -> Bool {
        left.live == right.live && left.block == right.block
    }

    @ViewBuilder
    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(live ? MarkdownInlineText.plain(text) : MarkdownInlineText.attributed(text))
                .font(MarkdownInlineText.headingFont(level))
                .foregroundStyle(level > 3 ? OCTheme.muted : OCTheme.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .paragraph(let text):
            MarkdownParagraph(text: text, live: live)
        case .list(let items, let ordered, let start, let loose):
            MarkdownListView(items: items, ordered: ordered, start: start, loose: loose, live: live)
        case .code(let language, let code):
            CodeBlockView(code: code, language: language)
        case .quote(let inner):
            MarkdownQuote(blocks: inner, live: live)
        case .rule:
            Divider().overlay(OCTheme.line)
        case .table(let head, let align, let rows):
            MarkdownTableView(head: head, align: align, rows: rows)
        case .html(let text):
            Text(text)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(OCTheme.muted)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .footnoteDefinition(let label, let inner):
            HStack(alignment: .top, spacing: 8) {
                Text(label)
                    .font(.caption.monospaced())
                    .foregroundStyle(OCTheme.muted)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(inner.enumerated()), id: \.offset) { _, child in
                        MarkdownBlockView(block: child, live: false)
                    }
                }
            }
        }
    }
}

struct MarkdownParagraph: View, Equatable {
    let text: [MarkdownInline]
    let live: Bool

    static func == (left: MarkdownParagraph, right: MarkdownParagraph) -> Bool {
        left.live == right.live && left.text == right.text
    }

    var body: some View {
        Text(live ? MarkdownInlineText.plain(text) : MarkdownInlineText.attributed(text))
            .font(.subheadline)
            .lineSpacing(3)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MarkdownListView: View, Equatable {
    let items: [MarkdownItem]
    let ordered: Bool
    let start: Int
    let loose: Bool
    let live: Bool

    static func == (left: MarkdownListView, right: MarkdownListView) -> Bool {
        left.live == right.live && left.ordered == right.ordered && left.start == right.start
            && left.loose == right.loose && left.items == right.items
    }

    var body: some View {
        VStack(alignment: .leading, spacing: loose ? 9 : 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                MarkdownItemView(item: item,
                                 number: ordered ? start + index : nil,
                                 live: live && index == items.count - 1)
            }
        }
    }
}

/// A list item: a marker or a checkbox, then its text with everything nested under it.
/// A nested block sits under the text, not under the marker: that is the indentation.
struct MarkdownItemView: View, Equatable {
    let item: MarkdownItem
    /// The number of an ordered item; nil for a bullet.
    let number: Int?
    let live: Bool

    static func == (left: MarkdownItemView, right: MarkdownItemView) -> Bool {
        left.live == right.live && left.number == right.number && left.item == right.item
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            marker
            VStack(alignment: .leading, spacing: 6) {
                Text(live ? MarkdownInlineText.plain(item.text) : MarkdownInlineText.attributed(item.text))
                    .font(.subheadline)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                let last = item.children.count - 1
                ForEach(Array(item.children.enumerated()), id: \.offset) { index, child in
                    MarkdownBlockView(block: child, live: live && index == last)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var marker: some View {
        if let checked = item.checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.footnote)
                .foregroundStyle(checked ? OCTheme.green : OCTheme.muted)
                .accessibilityLabel(checked ? "отмечено" : "не отмечено")
        } else if let number {
            Text("\(number).")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(OCTheme.muted)
                .frame(minWidth: 22, alignment: .trailing)
        } else {
            Text("•")
                .font(.subheadline)
                .foregroundStyle(OCTheme.muted)
                .frame(minWidth: 12, alignment: .leading)
        }
    }
}

struct MarkdownQuote: View, Equatable {
    let blocks: [MarkdownBlock]
    let live: Bool

    static func == (left: MarkdownQuote, right: MarkdownQuote) -> Bool {
        left.live == right.live && left.blocks == right.blocks
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(OCTheme.accent.opacity(0.7))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 10) {
                let last = blocks.count - 1
                ForEach(Array(blocks.enumerated()), id: \.offset) { index, inner in
                    MarkdownBlockView(block: inner, live: live && index == last)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A table stays a table: a header row, a rule, one row per line, each column aligned as its
/// delimiter row asks. Wide tables scroll sideways rather than squeezing their cells.
struct MarkdownTableView: View, Equatable {
    let head: [[MarkdownInline]]
    let align: [MarkdownTableAlign]
    let rows: [[[MarkdownInline]]]

    static func == (left: MarkdownTableView, right: MarkdownTableView) -> Bool {
        left.head == right.head && left.align == right.align && left.rows == right.rows
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(head.enumerated()), id: \.offset) { column, content in
                        cell(content, column: column)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(OCTheme.muted)
                    }
                }
                Divider()
                    .gridCellUnsizedAxes(.horizontal)
                    .overlay(OCTheme.line)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { column, content in
                            cell(content, column: column).font(.footnote)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(OCTheme.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(OCTheme.line, lineWidth: 0.7)
        )
    }

    private func cell(_ content: [MarkdownInline], column: Int) -> some View {
        Text(MarkdownInlineText.attributed(content))
            .frame(minWidth: 40, alignment: alignment(column))
            .padding(.vertical, 5)
            .textSelection(.enabled)
    }

    private func alignment(_ column: Int) -> Alignment {
        guard column < align.count else { return .leading }
        switch align[column] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

/// Inline Markdown to the text SwiftUI shows: emphasis, code, links and the rest, with the
/// line breaks kept. Parsed text is cached, so a long answer is not converted again for every
/// delta while it streams.
enum MarkdownInlineText {
    private static let cache: NSCache<NSString, MarkdownTextCacheEntry> = {
        let cache = NSCache<NSString, MarkdownTextCacheEntry>()
        cache.countLimit = 2000
        return cache
    }()

    static func attributed(_ nodes: [MarkdownInline]) -> AttributedString {
        let key = String(nodes.hashValue) as NSString
        if let cached = cache.object(forKey: key) { return cached.attributedString }
        let result = render(nodes)
        cache.setObject(MarkdownTextCacheEntry(result), forKey: key)
        return result
    }

    /// The text without markup: what a block shows while it is still being written.
    static func plain(_ nodes: [MarkdownInline]) -> AttributedString {
        var result = AttributedString()
        for node in nodes {
            switch node {
            case .text(let text): result += AttributedString(text)
            case .softBreak, .hardBreak: result += AttributedString("\n")
            case .code(let code): result += AttributedString(code)
            case .emphasis(let inner), .strong(let inner), .strikethrough(let inner):
                result += plain(inner)
            case .link(let text, _, _): result += plain(text)
            case .image(let alt, _, _): result += AttributedString(alt)
            case .html(let text): result += AttributedString(text)
            case .footnoteReference(let label): result += AttributedString("[" + label + "]")
            }
        }
        return result
    }

    private static func render(_ nodes: [MarkdownInline]) -> AttributedString {
        var result = AttributedString()
        for node in nodes {
            switch node {
            case .text(let text):
                result += AttributedString(text)
            case .code(let code):
                var piece = AttributedString(code)
                applying(.code, to: &piece)
                result += piece
            case .emphasis(let inner):
                var piece = render(inner)
                applying(.emphasized, to: &piece)
                result += piece
            case .strong(let inner):
                var piece = render(inner)
                applying(.stronglyEmphasized, to: &piece)
                result += piece
            case .strikethrough(let inner):
                var piece = render(inner)
                applying(.strikethrough, to: &piece)
                result += piece
            case .link(let text, let url, _):
                var piece = render(text)
                if let target = URL(string: url) { piece.link = target }
                result += piece
            case .image(let alt, _, _):
                // Pictures are not fetched into the chat; the alternative text stands in.
                var piece = AttributedString(alt)
                piece.foregroundColor = OCTheme.muted
                result += piece
            case .softBreak, .hardBreak:
                result += AttributedString("\n")
            case .html(let text):
                var piece = AttributedString(text)
                piece.foregroundColor = OCTheme.muted
                result += piece
            case .footnoteReference(let label):
                var piece = AttributedString("[" + label + "]")
                piece.font = .caption
                piece.baselineOffset = 3
                piece.foregroundColor = OCTheme.muted
                result += piece
            }
        }
        return result
    }

    /// Adds an intent to every run, keeping what the run already has (code inside emphasis
    /// stays code and becomes emphasised).
    private static func applying(_ intent: InlinePresentationIntent, to piece: inout AttributedString) {
        for run in piece.runs {
            var current = run.inlinePresentationIntent ?? []
            current.insert(intent)
            piece[run.range].inlinePresentationIntent = current
        }
    }

    static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .title3.weight(.semibold)
        case 2: return .headline
        case 3: return .subheadline.weight(.bold)
        default: return .subheadline.weight(.semibold)
        }
    }
}

/// A box: NSCache holds classes only.
private final class MarkdownTextCacheEntry: NSObject {
    let attributedString: AttributedString

    init(_ attributedString: AttributedString) {
        self.attributedString = attributedString
    }
}
