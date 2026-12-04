public struct Selection: Sendable, Equatable, Hashable {
    public let anchor: Int
    public let head: Int

    public init(anchor: Int, head: Int) {
        self.anchor = anchor
        self.head = head
    }

    public var start: Int {
        min(anchor, head)
    }

    public var end: Int {
        max(anchor, head)
    }

    public var range: Range<Int> {
        start..<end
    }

    public var isCaret: Bool {
        anchor == head
    }

    public var isReversed: Bool {
        head < anchor
    }

    public static func caret(at offset: Int) -> Selection {
        Selection(anchor: offset, head: offset)
    }

    public func clamped(to maxByteOffset: Int) -> Selection {
        let upper = max(0, maxByteOffset)
        return Selection(
            anchor: min(max(anchor, 0), upper),
            head: min(max(head, 0), upper)
        )
    }
}
