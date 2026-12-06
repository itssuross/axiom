public struct Rope: Sendable, Equatable {
    internal private(set) var root: RopeNode

    public init() {
        self.root = .empty
    }

    public init(_ string: String) {
        self.root = RopeNode.fromUTF8(Array(string.utf8))
    }

    public var summary: TextSummary {
        root.summary
    }

    public var isEmpty: Bool {
        root.isEmpty
    }

    public var byteCount: Int {
        root.summary.byteCount
    }

    public var newlineCount: Int {
        root.summary.newlineCount
    }

    public var lineCount: Int {
        root.summary.newlineCount + 1
    }

    public var utf16Count: Int {
        root.summary.utf16Count
    }

    public mutating func replace(byteRange: Range<Int>, with text: String) {
        precondition(
            byteRange.lowerBound >= 0 && byteRange.upperBound <= byteCount,
            "Byte range out of bounds"
        )
        precondition(
            root.isUTF8Boundary(atByteOffset: byteRange.lowerBound)
                && root.isUTF8Boundary(atByteOffset: byteRange.upperBound),
            "Byte range must align to UTF-8 scalar boundaries"
        )
        if byteRange.isEmpty && text.isEmpty {
            return
        }
        let (prefix, rest) = root.split(atByteOffset: byteRange.lowerBound)
        let (_, suffix) = rest.split(atByteOffset: byteRange.count)
        let inserted = RopeNode.fromUTF8(Array(text.utf8))
        root = RopeNode.concat(RopeNode.concat(prefix, inserted), suffix)
    }

    public mutating func insert(_ text: String, atByteOffset offset: Int) {
        replace(byteRange: offset..<offset, with: text)
    }

    public mutating func delete(byteRange: Range<Int>) {
        replace(byteRange: byteRange, with: "")
    }

    public func slice(byteRange: Range<Int>) -> String {
        precondition(
            byteRange.lowerBound >= 0 && byteRange.upperBound <= byteCount,
            "Byte range out of bounds"
        )
        precondition(
            root.isUTF8Boundary(atByteOffset: byteRange.lowerBound)
                && root.isUTF8Boundary(atByteOffset: byteRange.upperBound),
            "Byte range must align to UTF-8 scalar boundaries"
        )
        if byteRange.isEmpty {
            return ""
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(byteRange.count)
        root.appendBytes(in: byteRange, to: &bytes)
        return String(decoding: bytes, as: UTF8.self)
    }

    // Includes the trailing '\n' byte when present so ranges partition 0..<byteCount.
    public func lineByteRange(at lineIndex: Int) -> Range<Int> {
        precondition(lineIndex >= 0 && lineIndex < lineCount, "Line index out of bounds")
        let start = root.lineStartByteOffset(forLine: lineIndex)
        let end = lineIndex < newlineCount ? root.lineStartByteOffset(forLine: lineIndex + 1) : byteCount
        return start..<end
    }

    public func line(at lineIndex: Int) -> String {
        let range = lineByteRange(at: lineIndex)
        let end = lineIndex < newlineCount ? range.upperBound - 1 : range.upperBound
        return slice(byteRange: range.lowerBound..<end)
    }

    public func toString() -> String {
        slice(byteRange: 0..<byteCount)
    }

    public func point(forByteOffset offset: Int) -> TextPoint {
        precondition(offset >= 0 && offset <= byteCount, "Byte offset out of bounds")
        precondition(
            root.isUTF8Boundary(atByteOffset: offset),
            "Byte offset must align to a UTF-8 scalar boundary"
        )
        let line = root.newlineCount(beforeByteOffset: offset)
        let lineStart = root.lineStartByteOffset(forLine: line)
        return TextPoint(line: line, utf8Column: offset - lineStart)
    }

    public func byteOffset(for point: TextPoint) -> Int {
        precondition(point.line >= 0 && point.line < lineCount, "Line index out of bounds")
        precondition(point.utf8Column >= 0, "Column must be non-negative")
        let range = lineByteRange(at: point.line)
        let maxColumn = range.count - (point.line < newlineCount ? 1 : 0)
        let clampedColumn = min(point.utf8Column, maxColumn)
        let offset = range.lowerBound + clampedColumn
        precondition(
            root.isUTF8Boundary(atByteOffset: offset),
            "Column must align to a UTF-8 scalar boundary"
        )
        return offset
    }

    public func utf16Offset(forByteOffset offset: Int) -> Int {
        root.utf16Offset(forByteOffset: offset)
    }

    public func byteOffset(forUTF16Offset offset: Int) -> Int {
        root.byteOffset(forUTF16Offset: offset)
    }

    public func sharesStorage(with other: Rope) -> Bool {
        root === other.root
    }

    public func sharedPrefixLineCount(with other: Rope) -> Int {
        var left = [root]
        var right = [other.root]
        var lines = 0

        while let lhs = left.last, let rhs = right.last {
            if lhs === rhs {
                left.removeLast()
                right.removeLast()
                lines += lhs.summary.newlineCount
                continue
            }
            if lhs.height == 0 && rhs.height == 0 {
                break
            }
            if lhs.height >= rhs.height, case .branch(let children) = lhs.content {
                left.removeLast()
                left.append(contentsOf: children.reversed())
            }
            if rhs.height >= lhs.height, case .branch(let children) = rhs.content {
                right.removeLast()
                right.append(contentsOf: children.reversed())
            }
        }
        return lines
    }

    public static func == (lhs: Rope, rhs: Rope) -> Bool {
        RopeNode.contentEquals(lhs.root, rhs.root)
    }
}
