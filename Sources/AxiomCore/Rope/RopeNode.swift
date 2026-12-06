import Synchronization

package final class RopeLineWidthMeasurer: Sendable {
    fileprivate let measure: @Sendable (String) -> Int

    package init(measure: @escaping @Sendable (String) -> Int) {
        self.measure = measure
    }

    package func maximum(in rope: Rope) -> Int {
        rope.root.maximumLineWidth(using: self)
    }
}

internal final class RopeNode: Sendable {
    internal enum Content: Sendable {
        case leaf([UInt8])
        case branch([RopeNode])
    }

    internal static let maxLeafBytes = 1024
    internal static let minLeafBytes = 256
    internal static let minChildren = 4
    internal static let maxChildren = 8

    internal static let empty = RopeNode(leaf: [], summary: .zero)

    private struct LineWidths: Sendable {
        var firstNewline: Int?
        var lastNewline: Int?
        var interiorMaximum = 0
    }

    private struct CachedLineWidths: Sendable {
        let measurer: RopeLineWidthMeasurer
        var widths: LineWidths?
        var leadingWidth: Int?
        var trailingWidth: Int?
    }

    private enum LineEdge {
        case leading
        case trailing
    }

    private let lineWidthsCache = Mutex<CachedLineWidths?>(nil)

    internal let height: Int
    internal let summary: TextSummary
    internal let content: Content

    internal var isEmpty: Bool {
        summary.byteCount == 0
    }

    internal var isUnderfilled: Bool {
        switch content {
        case .leaf(let bytes):
            return bytes.count < Self.minLeafBytes
        case .branch(let children):
            return children.count < Self.minChildren
        }
    }

    internal init(leaf bytes: [UInt8]) {
        self.height = 0
        self.summary = TextSummary(utf8Bytes: bytes)
        self.content = .leaf(bytes)
    }

    internal init(leaf bytes: [UInt8], summary: TextSummary) {
        self.height = 0
        self.summary = summary
        self.content = .leaf(bytes)
    }

    internal init(children: [RopeNode]) {
        precondition(!children.isEmpty, "Branch node must have at least one child")
        self.height = children[0].height + 1
        var total = TextSummary.zero
        for child in children {
            total = total + child.summary
        }
        self.summary = total
        self.content = .branch(children)
    }

    internal static func isUTF8Boundary(_ bytes: [UInt8], at offset: Int) -> Bool {
        if offset == 0 || offset == bytes.count {
            return true
        }
        if offset < 0 || offset > bytes.count {
            return false
        }
        return (bytes[offset] & 0xC0) != 0x80
    }

    // Adjusts a candidate byte index onto a UTF-8 scalar boundary without producing an empty prefix.
    private static func utf8SplitIndex(_ bytes: ArraySlice<UInt8>, near target: Int) -> Int {
        var index = target
        while index > bytes.startIndex && (bytes[index] & 0xC0) == 0x80 {
            index -= 1
        }
        if index == bytes.startIndex {
            index = target
            while index < bytes.endIndex && (bytes[index] & 0xC0) == 0x80 {
                index += 1
            }
        }
        return index
    }

    internal static func fromUTF8(_ bytes: [UInt8]) -> RopeNode {
        guard !bytes.isEmpty else {
            return .empty
        }

        var leaves: [RopeNode] = []
        leaves.reserveCapacity((bytes.count / maxLeafBytes) + 1)

        var start = 0
        while start < bytes.count {
            let remaining = bytes.count - start
            if remaining <= maxLeafBytes {
                leaves.append(RopeNode(leaf: Array(bytes[start..<bytes.count])))
                break
            }

            let desiredLen = remaining < maxLeafBytes + minLeafBytes ? remaining / 2 : maxLeafBytes
            let slice = bytes[start..<bytes.count]
            let splitAt = utf8SplitIndex(slice, near: start + desiredLen)
            leaves.append(RopeNode(leaf: Array(bytes[start..<splitAt])))
            start = splitAt
        }

        var level = leaves
        while level.count > 1 {
            var parents: [RopeNode] = []
            parents.reserveCapacity((level.count / maxChildren) + 1)

            var index = 0
            while index < level.count {
                let remaining = level.count - index
                let chunkSize: Int
                if remaining <= maxChildren {
                    chunkSize = remaining
                } else if remaining < maxChildren + minChildren {
                    chunkSize = remaining / 2
                } else {
                    chunkSize = maxChildren
                }
                parents.append(RopeNode(children: Array(level[index..<(index + chunkSize)])))
                index += chunkSize
            }
            level = parents
        }

        return level[0]
    }

    internal static func concat(_ left: RopeNode, _ right: RopeNode) -> RopeNode {
        if left.isEmpty {
            return right
        }
        if right.isEmpty {
            return left
        }
        let merged = concatNodes(left, right)
        if merged.count == 1 {
            return merged[0]
        }
        return RopeNode(children: merged)
    }

    // Returns 1 or 2 nodes of height max(left.height, right.height) preserving B-Tree balance.
    private static func concatNodes(_ left: RopeNode, _ right: RopeNode) -> [RopeNode] {
        if left.height == right.height {
            switch (left.content, right.content) {
            case (.leaf(let leftBytes), .leaf(let rightBytes)):
                let totalCount = leftBytes.count + rightBytes.count
                if totalCount <= maxLeafBytes {
                    var combined: [UInt8] = []
                    combined.reserveCapacity(totalCount)
                    combined.append(contentsOf: leftBytes)
                    combined.append(contentsOf: rightBytes)
                    return [RopeNode(leaf: combined, summary: left.summary + right.summary)]
                }
                if leftBytes.count < minLeafBytes || rightBytes.count < minLeafBytes {
                    var combined: [UInt8] = []
                    combined.reserveCapacity(totalCount)
                    combined.append(contentsOf: leftBytes)
                    combined.append(contentsOf: rightBytes)
                    let splitAt = utf8SplitIndex(combined[...], near: totalCount / 2)
                    return [
                        RopeNode(leaf: Array(combined[0..<splitAt])),
                        RopeNode(leaf: Array(combined[splitAt..<totalCount])),
                    ]
                }
                return [left, right]

            case (.branch(let leftChildren), .branch(let rightChildren)):
                var combined: [RopeNode] = []
                combined.reserveCapacity(leftChildren.count + rightChildren.count)
                if leftChildren.last!.isUnderfilled || rightChildren.first!.isUnderfilled {
                    combined.append(contentsOf: leftChildren.dropLast())
                    combined.append(contentsOf: concatNodes(leftChildren.last!, rightChildren.first!))
                    combined.append(contentsOf: rightChildren.dropFirst())
                } else {
                    combined.append(contentsOf: leftChildren)
                    combined.append(contentsOf: rightChildren)
                }
                return packBranches(combined)

            default:
                preconditionFailure("Nodes of equal height must have matching kind")
            }
        }

        if left.height > right.height {
            guard case .branch(let leftChildren) = left.content else {
                preconditionFailure("Branch expected for height > 0")
            }
            let merged = concatNodes(leftChildren.last!, right)
            var combined: [RopeNode] = []
            combined.reserveCapacity(leftChildren.count - 1 + merged.count)
            combined.append(contentsOf: leftChildren.dropLast())
            combined.append(contentsOf: merged)
            return packBranches(combined)
        } else {
            guard case .branch(let rightChildren) = right.content else {
                preconditionFailure("Branch expected for height > 0")
            }
            let merged = concatNodes(left, rightChildren.first!)
            var combined: [RopeNode] = []
            combined.reserveCapacity(merged.count + rightChildren.count - 1)
            combined.append(contentsOf: merged)
            combined.append(contentsOf: rightChildren.dropFirst())
            return packBranches(combined)
        }
    }

    private static func packBranches(_ children: [RopeNode]) -> [RopeNode] {
        if children.count <= maxChildren {
            return [RopeNode(children: children)]
        }
        let mid = children.count / 2
        return [
            RopeNode(children: Array(children[0..<mid])),
            RopeNode(children: Array(children[mid..<children.count])),
        ]
    }

    private static func nodeFromSlice(_ children: ArraySlice<RopeNode>) -> RopeNode {
        if children.isEmpty {
            return .empty
        }
        if children.count == 1 {
            return children[children.startIndex]
        }
        return RopeNode(children: Array(children))
    }

    internal func split(atByteOffset offset: Int) -> (RopeNode, RopeNode) {
        precondition(offset >= 0 && offset <= summary.byteCount, "Byte offset out of bounds")
        if offset == 0 {
            return (.empty, self)
        }
        if offset == summary.byteCount {
            return (self, .empty)
        }

        switch content {
        case .leaf(let bytes):
            precondition(Self.isUTF8Boundary(bytes, at: offset), "Byte offset must lie on a UTF-8 scalar boundary")
            return (
                RopeNode(leaf: Array(bytes[0..<offset])),
                RopeNode(leaf: Array(bytes[offset..<bytes.count]))
            )

        case .branch(let children):
            var remaining = offset
            for i in 0..<children.count {
                let child = children[i]
                let childBytes = child.summary.byteCount
                if remaining < childBytes {
                    let (midLeft, midRight) = child.split(atByteOffset: remaining)
                    let leftPrefix = Self.nodeFromSlice(children[0..<i])
                    let rightSuffix = Self.nodeFromSlice(children[(i + 1)..<children.count])
                    return (
                        Self.concat(leftPrefix, midLeft),
                        Self.concat(midRight, rightSuffix)
                    )
                }
                remaining -= childBytes
                if remaining == 0 {
                    return (
                        Self.nodeFromSlice(children[0...i]),
                        Self.nodeFromSlice(children[(i + 1)..<children.count])
                    )
                }
            }
            preconditionFailure("Byte offset out of bounds")
        }
    }

    internal func isUTF8Boundary(atByteOffset offset: Int) -> Bool {
        if offset == 0 || offset == summary.byteCount {
            return true
        }
        if offset < 0 || offset > summary.byteCount {
            return false
        }

        var node = self
        var remaining = offset
        while true {
            switch node.content {
            case .leaf(let bytes):
                return Self.isUTF8Boundary(bytes, at: remaining)
            case .branch(let children):
                var descended = false
                for child in children {
                    let childBytes = child.summary.byteCount
                    if remaining < childBytes {
                        node = child
                        descended = true
                        break
                    }
                    remaining -= childBytes
                    if remaining == 0 {
                        return true
                    }
                }
                if !descended {
                    return false
                }
            }
        }
    }

    internal func appendBytes(in range: Range<Int>, to buffer: inout [UInt8]) {
        guard !range.isEmpty else {
            return
        }
        switch content {
        case .leaf(let bytes):
            buffer.append(contentsOf: bytes[range])
        case .branch(let children):
            var cursor = 0
            for child in children {
                let childEnd = cursor + child.summary.byteCount
                if range.lowerBound < childEnd && range.upperBound > cursor {
                    let localStart = max(range.lowerBound, cursor) - cursor
                    let localEnd = min(range.upperBound, childEnd) - cursor
                    child.appendBytes(in: localStart..<localEnd, to: &buffer)
                }
                cursor = childEnd
                if cursor >= range.upperBound {
                    break
                }
            }
        }
    }

    fileprivate func maximumLineWidth(using measurer: RopeLineWidthMeasurer) -> Int {
        let widths = lineWidths(using: measurer)
        let length = summary.byteCount
        guard let firstNewline = widths.firstNewline, let lastNewline = widths.lastNewline else {
            return measureEdge(.leading, byteCount: length, using: measurer)
        }
        return max(
            widths.interiorMaximum,
            measureEdge(.leading, byteCount: firstNewline, using: measurer),
            measureEdge(.trailing, byteCount: length - lastNewline - 1, using: measurer)
        )
    }

    private func lineWidths(using measurer: RopeLineWidthMeasurer) -> LineWidths {
        guard summary.newlineCount > 0 else { return LineWidths() }
        if let cached = lineWidthsCache.withLock({ $0?.measurer === measurer ? $0?.widths : nil }) {
            return cached
        }

        var widths = LineWidths()
        switch content {
        case .leaf(let bytes):
            for index in bytes.indices where bytes[index] == 0x0A {
                if let last = widths.lastNewline {
                    let line = String(decoding: bytes[(last + 1)..<index], as: UTF8.self)
                    widths.interiorMaximum = max(widths.interiorMaximum, measurer.measure(line))
                } else {
                    widths.firstNewline = index
                }
                widths.lastNewline = index
            }
        case .branch(let children):
            var offset = 0
            for child in children {
                let childWidths = child.lineWidths(using: measurer)
                if let first = childWidths.firstNewline, let last = childWidths.lastNewline {
                    if let previous = widths.lastNewline {
                        let width = measureLine(in: (previous + 1)..<(offset + first), using: measurer)
                        widths.interiorMaximum = max(widths.interiorMaximum, width)
                    } else {
                        widths.firstNewline = offset + first
                    }
                    widths.lastNewline = offset + last
                    widths.interiorMaximum = max(widths.interiorMaximum, childWidths.interiorMaximum)
                }
                offset += child.summary.byteCount
            }
        }

        lineWidthsCache.withLock {
            if $0?.measurer !== measurer { $0 = CachedLineWidths(measurer: measurer) }
            $0?.widths = widths
        }
        return widths
    }

    private func measureEdge(_ edge: LineEdge, byteCount: Int, using measurer: RopeLineWidthMeasurer) -> Int {
        guard byteCount > 0 else { return 0 }

        if case .branch(let children) = content {
            let child = edge == .leading ? children[0] : children[children.count - 1]
            if byteCount <= child.summary.byteCount {
                return child.measureEdge(edge, byteCount: byteCount, using: measurer)
            }
        }

        if let cached = lineWidthsCache.withLock({ cache -> Int? in
            guard cache?.measurer === measurer else { return nil }
            return edge == .leading ? cache?.leadingWidth : cache?.trailingWidth
        }) {
            return cached
        }

        let end = summary.byteCount
        let range = edge == .leading ? 0..<byteCount : (end - byteCount)..<end
        let width = measureLine(in: range, using: measurer)
        lineWidthsCache.withLock {
            if $0?.measurer !== measurer { $0 = CachedLineWidths(measurer: measurer) }
            if edge == .leading {
                $0?.leadingWidth = width
            } else {
                $0?.trailingWidth = width
            }
        }
        return width
    }

    private func measureLine(in range: Range<Int>, using measurer: RopeLineWidthMeasurer) -> Int {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(range.count)
        appendBytes(in: range, to: &bytes)
        return measurer.measure(String(decoding: bytes, as: UTF8.self))
    }

    internal func newlineCount(beforeByteOffset offset: Int) -> Int {
        precondition(offset >= 0 && offset <= summary.byteCount, "Byte offset out of bounds")
        if offset == 0 {
            return 0
        }
        if offset == summary.byteCount {
            return summary.newlineCount
        }

        var node = self
        var remaining = offset
        var newlines = 0
        while true {
            switch node.content {
            case .leaf(let bytes):
                for i in 0..<remaining {
                    if bytes[i] == 0x0A {
                        newlines += 1
                    }
                }
                return newlines
            case .branch(let children):
                var descended = false
                for child in children {
                    let childBytes = child.summary.byteCount
                    if remaining >= childBytes {
                        newlines += child.summary.newlineCount
                        remaining -= childBytes
                        if remaining == 0 {
                            return newlines
                        }
                    } else {
                        node = child
                        descended = true
                        break
                    }
                }
                if !descended {
                    return newlines
                }
            }
        }
    }

    internal func lineStartByteOffset(forLine lineIndex: Int) -> Int {
        precondition(lineIndex >= 0 && lineIndex <= summary.newlineCount, "Line index out of bounds")
        if lineIndex == 0 {
            return 0
        }

        var node = self
        var newlinesToSkip = lineIndex
        var byteOffset = 0
        while true {
            switch node.content {
            case .leaf(let bytes):
                for i in 0..<bytes.count {
                    if bytes[i] == 0x0A {
                        newlinesToSkip -= 1
                        if newlinesToSkip == 0 {
                            return byteOffset + i + 1
                        }
                    }
                }
                preconditionFailure("Line index out of bounds")
            case .branch(let children):
                var descended = false
                for child in children {
                    if newlinesToSkip > child.summary.newlineCount {
                        byteOffset += child.summary.byteCount
                        newlinesToSkip -= child.summary.newlineCount
                    } else {
                        node = child
                        descended = true
                        break
                    }
                }
                if !descended {
                    preconditionFailure("Line index out of bounds")
                }
            }
        }
    }

    internal func utf16Offset(forByteOffset offset: Int) -> Int {
        precondition(offset >= 0 && offset <= summary.byteCount, "Byte offset out of bounds")
        if offset == 0 {
            return 0
        }
        if offset == summary.byteCount {
            return summary.utf16Count
        }

        var node = self
        var remaining = offset
        var utf16 = 0
        while true {
            switch node.content {
            case .leaf(let bytes):
                precondition(Self.isUTF8Boundary(bytes, at: remaining), "Byte offset must lie on a UTF-8 scalar boundary")
                return utf16 + TextSummary(utf8Bytes: bytes[0..<remaining]).utf16Count
            case .branch(let children):
                var descended = false
                for child in children {
                    let childBytes = child.summary.byteCount
                    if remaining >= childBytes {
                        utf16 += child.summary.utf16Count
                        remaining -= childBytes
                        if remaining == 0 {
                            return utf16
                        }
                    } else {
                        node = child
                        descended = true
                        break
                    }
                }
                if !descended {
                    return utf16
                }
            }
        }
    }

    internal func byteOffset(forUTF16Offset offset: Int, roundingUp: Bool = false) -> Int {
        precondition(offset >= 0 && offset <= summary.utf16Count, "UTF-16 offset out of bounds")
        if offset == 0 {
            return 0
        }
        if offset == summary.utf16Count {
            return summary.byteCount
        }

        var node = self
        var remaining = offset
        var byteOffset = 0
        while true {
            switch node.content {
            case .leaf(let bytes):
                var index = 0
                while remaining > 0 && index < bytes.count {
                    let lead = bytes[index]
                    let scalarBytes: Int
                    let scalarUTF16: Int
                    if lead < 0x80 {
                        scalarBytes = 1
                        scalarUTF16 = 1
                    } else if lead < 0xE0 {
                        scalarBytes = 2
                        scalarUTF16 = 1
                    } else if lead < 0xF0 {
                        scalarBytes = 3
                        scalarUTF16 = 1
                    } else {
                        scalarBytes = 4
                        scalarUTF16 = 2
                    }
                    if remaining < scalarUTF16 {
                        if roundingUp { index += scalarBytes }
                        break
                    }
                    remaining -= scalarUTF16
                    index += scalarBytes
                }
                return byteOffset + index
            case .branch(let children):
                var descended = false
                for child in children {
                    let childUTF16 = child.summary.utf16Count
                    if remaining >= childUTF16 {
                        byteOffset += child.summary.byteCount
                        remaining -= childUTF16
                        if remaining == 0 {
                            return byteOffset
                        }
                    } else {
                        node = child
                        descended = true
                        break
                    }
                }
                if !descended {
                    return byteOffset
                }
            }
        }
    }

    internal func byte(at offset: Int) -> UInt8 {
        switch content {
        case .leaf(let bytes):
            return bytes[offset]
        case .branch(let children):
            var remaining = offset
            for child in children {
                if remaining < child.summary.byteCount {
                    return child.byte(at: remaining)
                }
                remaining -= child.summary.byteCount
            }
            preconditionFailure("Byte offset out of bounds")
        }
    }

    internal struct LeafIterator: Sendable {
        private var stack: [(nodes: [RopeNode], index: Int)] = []

        init(_ root: RopeNode) {
            if !root.isEmpty {
                stack.append(([root], 0))
            }
        }

        init(_ root: RopeNode, atLine line: Int) {
            var node = root
            var newlines = line
            while case .branch(let children) = node.content {
                var index = 0
                while newlines > children[index].summary.newlineCount {
                    newlines -= children[index].summary.newlineCount
                    index += 1
                }
                if index + 1 < children.count {
                    stack.append((children, index + 1))
                }
                node = children[index]
            }
            stack.append(([node], 0))
            lineStart = 0
            if newlines > 0, case .leaf(let bytes) = node.content {
                for index in bytes.indices where bytes[index] == 0x0A {
                    newlines -= 1
                    if newlines == 0 {
                        lineStart = index + 1
                        break
                    }
                }
            }
        }

        private(set) var lineStart = 0

        mutating func next() -> [UInt8]? {
            while let top = stack.popLast() {
                if top.index >= top.nodes.count {
                    continue
                }
                let node = top.nodes[top.index]
                if top.index + 1 < top.nodes.count {
                    stack.append((top.nodes, top.index + 1))
                }
                switch node.content {
                case .leaf(let bytes):
                    if !bytes.isEmpty {
                        return bytes
                    }
                case .branch(let children):
                    stack.append((children, 0))
                }
            }
            return nil
        }
    }

    internal static func contentEquals(_ lhs: RopeNode, _ rhs: RopeNode) -> Bool {
        if lhs === rhs {
            return true
        }
        if lhs.summary != rhs.summary {
            return false
        }
        if lhs.isEmpty {
            return true
        }

        var leftIter = LeafIterator(lhs)
        var rightIter = LeafIterator(rhs)
        var leftChunk = leftIter.next()
        var rightChunk = rightIter.next()
        var leftPos = 0
        var rightPos = 0

        while let lc = leftChunk, let rc = rightChunk {
            let len = min(lc.count - leftPos, rc.count - rightPos)
            if lc[leftPos..<(leftPos + len)] != rc[rightPos..<(rightPos + len)] {
                return false
            }
            leftPos += len
            rightPos += len
            if leftPos == lc.count {
                leftChunk = leftIter.next()
                leftPos = 0
            }
            if rightPos == rc.count {
                rightChunk = rightIter.next()
                rightPos = 0
            }
        }

        return leftChunk == nil && rightChunk == nil
    }
}
