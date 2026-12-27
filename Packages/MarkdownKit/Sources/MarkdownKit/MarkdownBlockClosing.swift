/// Ending blocks: closing the ones a line did not continue, adding new ones under the
/// right parent, and stripping what only mattered while a block was open.
extension MarkdownBlockParser {
    private func canContain(_ parent: MarkdownNode.Kind, _ child: MarkdownNode.Kind) -> Bool {
        switch parent {
        case .document, .blockQuote, .item, .footnoteDefinition: true
        case .list: child == .item
        default: false
        }
    }

    /// Closes the blocks the line did not continue, then adds the block as a child of
    /// `parent`, closing `parent` too if it cannot hold the block (a heading cannot go
    /// into a list, only into an item).
    func addChild(_ kind: MarkdownNode.Kind, to parent: MarkdownNode) -> MarkdownNode {
        if !openedThisLine {
            // the blocks the line did not continue end here, before the first new one
            closeUnmatched()
            openedThisLine = true
        }
        var target = parent
        while !canContain(target.kind, kind) {
            closeTip()
            target = tip
        }
        let node = MarkdownNode(kind: kind, line: lineNumber)
        target.children.append(node)
        stack.append(node)
        return node
    }

    func closeUnmatched() {
        guard matchedDepth < stack.count, stack[matchedDepth] === lastMatched else { return }
        while stack.count > matchedDepth + 1 { closeTip() }
    }

    func closeTip() {
        let node = stack.removeLast()
        finalize(node, parent: tip)
    }

    /// Ends a block: strips what only mattered while it was open.
    func finalize(_ node: MarkdownNode, parent: MarkdownNode) {
        switch node.kind {
        case .paragraph:
            if !resolveReferenceLinkDefinitions(node), let last = parent.children.last, last === node {
                parent.children.removeLast()
            }
        case .code:
            var code = node.codeData ?? MarkdownCodeData(fenced: false)
            if code.fenced {
                let newline = node.content.firstIndex(of: 0x0A) ?? node.content.count
                code.info = Array(MarkdownBytes.trim(node.content[0..<newline]))
                node.content = Array(node.content.dropFirst(Swift.min(newline + 1, node.content.count)))
            } else {
                node.content = MarkdownBytes.trimTrailingBlankLines(node.content)
            }
            node.codeData = code
        case .list:
            if var data = node.listData {
                data.tight = MarkdownLists.isTight(node)
                node.listData = data
            }
        default:
            break
        }
    }

    /// Reads the link reference definitions off the start of a paragraph. Returns whether
    /// any text is left after them.
    func resolveReferenceLinkDefinitions(_ paragraph: MarkdownNode) -> Bool {
        var position = 0
        let content = paragraph.content
        while position < content.count, content[position] == 0x5B,
              let parsed = MarkdownLinkReferenceParser.parse(content, from: position) {
            if references[parsed.label] == nil { references[parsed.label] = parsed.reference }
            position += parsed.consumed
        }
        if position > 0 { paragraph.content.removeFirst(position) }
        return !MarkdownBytes.isBlank(paragraph.content)
    }
}
