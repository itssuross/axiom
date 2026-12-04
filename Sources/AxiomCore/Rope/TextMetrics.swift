public struct TextSummary: Sendable, Equatable {
    public let byteCount: Int
    public let newlineCount: Int
    public let utf16Count: Int

    public static let zero = TextSummary(byteCount: 0, newlineCount: 0, utf16Count: 0)

    public init(byteCount: Int, newlineCount: Int, utf16Count: Int) {
        self.byteCount = byteCount
        self.newlineCount = newlineCount
        self.utf16Count = utf16Count
    }

    public init(utf8Bytes: ArraySlice<UInt8>) {
        var newlines = 0
        var utf16 = 0
        for byte in utf8Bytes {
            if byte == 0x0A {
                newlines += 1
            }
            if (byte & 0xC0) != 0x80 {
                utf16 += byte >= 0xF0 ? 2 : 1
            }
        }
        self.byteCount = utf8Bytes.count
        self.newlineCount = newlines
        self.utf16Count = utf16
    }

    public init(utf8Bytes: [UInt8]) {
        self.init(utf8Bytes: utf8Bytes[...])
    }

    public static func + (lhs: TextSummary, rhs: TextSummary) -> TextSummary {
        TextSummary(
            byteCount: lhs.byteCount + rhs.byteCount,
            newlineCount: lhs.newlineCount + rhs.newlineCount,
            utf16Count: lhs.utf16Count + rhs.utf16Count
        )
    }

    public static func - (lhs: TextSummary, rhs: TextSummary) -> TextSummary {
        TextSummary(
            byteCount: lhs.byteCount - rhs.byteCount,
            newlineCount: lhs.newlineCount - rhs.newlineCount,
            utf16Count: lhs.utf16Count - rhs.utf16Count
        )
    }
}

public struct TextPoint: Sendable, Equatable, Comparable, Hashable {
    public let line: Int
    public let utf8Column: Int

    public static let zero = TextPoint(line: 0, utf8Column: 0)

    public init(line: Int, utf8Column: Int) {
        self.line = line
        self.utf8Column = utf8Column
    }

    public static func < (lhs: TextPoint, rhs: TextPoint) -> Bool {
        if lhs.line != rhs.line {
            return lhs.line < rhs.line
        }
        return lhs.utf8Column < rhs.utf8Column
    }
}
