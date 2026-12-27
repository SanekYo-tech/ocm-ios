/// A node of the tree the inline parser builds. The nodes of one text container form
/// a doubly linked list of siblings inside every container, the shape cmark spells
/// out: a link gathers the nodes between its brackets, and emphasis processing splices
/// its nodes in between a text node's neighbours. Once the container is parsed, the
/// tree is turned into `[MarkdownInline]`.
final class MarkdownInlineNode {
    enum Kind {
        case root
        case text, code, html, softBreak, hardBreak, footnote
        case emphasis, strong, strikethrough, link, image
    }

    /// A text node becomes a strikethrough node when its tildes are matched.
    var kind: Kind
    /// The content of a text, code, HTML or footnote node: its label, for a footnote.
    var literal: [UInt8]
    /// The destination and title of a link or an image, still as bytes.
    var url: [UInt8] = []
    var title: [UInt8]? = nil

    // Forward pointers own what they point at, back pointers do not: the tree has no
    // reference cycles and is freed with the parser's root.
    var firstChild: MarkdownInlineNode?
    unowned var lastChild: MarkdownInlineNode?
    var next: MarkdownInlineNode?
    unowned var previous: MarkdownInlineNode?
    unowned var parent: MarkdownInlineNode?

    init(kind: Kind, literal: [UInt8] = []) {
        self.kind = kind
        self.literal = literal
    }

    /// Adds the node at the end of this node's children, taking it out of whatever
    /// list it was in.
    func append(_ child: MarkdownInlineNode) {
        child.unlink()
        if let last = lastChild {
            last.next = child
        } else {
            firstChild = child
        }
        child.previous = lastChild
        child.parent = self
        lastChild = child
    }

    /// Puts the node right before `target` in its list.
    func insert(before target: MarkdownInlineNode) {
        unlink()
        previous = target.previous
        if let previous {
            previous.next = self
        } else {
            target.parent?.firstChild = self
        }
        next = target
        target.previous = self
        parent = target.parent
    }

    /// Takes the node out of its list, closing the gap, and forgets its neighbours.
    func unlink() {
        if let previous {
            previous.next = next
        } else {
            parent?.firstChild = next
        }
        if let next {
            next.previous = previous
        } else {
            parent?.lastChild = previous
        }
        next = nil
        previous = nil
        parent = nil
    }
}

/// An entry of the delimiter stack: a run of `*`, `_` or `~` that may open or close
/// emphasis, and the text node that holds it. The node shrinks as the run is consumed.
final class MarkdownDelimiter {
    let character: UInt8
    let canOpen: Bool
    let canClose: Bool
    /// The position just after the run.
    let position: Int
    let node: MarkdownInlineNode
    /// The stack owns its entries downwards; `next` points up towards its top.
    var previous: MarkdownDelimiter?
    unowned var next: MarkdownDelimiter?

    var length: Int { node.literal.count }

    init(character: UInt8, canOpen: Bool, canClose: Bool, position: Int, node: MarkdownInlineNode) {
        self.character = character
        self.canOpen = canOpen
        self.canClose = canClose
        self.position = position
        self.node = node
    }
}

/// An entry of the bracket stack: a `[` or `![` whose `]` has not been seen yet.
final class MarkdownBracket {
    /// The text node holding the bracket.
    let node: MarkdownInlineNode
    /// The position just after the bracket.
    let position: Int
    let image: Bool
    /// Whether another bracket was opened after this one.
    var bracketAfter = false
    let previous: MarkdownBracket?

    init(node: MarkdownInlineNode, position: Int, image: Bool, previous: MarkdownBracket?) {
        self.node = node
        self.position = position
        self.image = image
        self.previous = previous
    }
}
