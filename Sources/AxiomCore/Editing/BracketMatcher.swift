public struct BracketPairMatch: Sendable, Equatable {
    public let openByteOffset: Int
    public let closeByteOffset: Int
    public let openPoint: TextPoint
    public let closePoint: TextPoint

    public init(
        openByteOffset: Int,
        closeByteOffset: Int,
        openPoint: TextPoint,
        closePoint: TextPoint
    ) {
        self.openByteOffset = openByteOffset
        self.closeByteOffset = closeByteOffset
        self.openPoint = openPoint
        self.closePoint = closePoint
    }
}

public struct BracketMatcher: Sendable {
    private static let openParen: UInt8 = 0x28
    private static let closeParen: UInt8 = 0x29
    private static let openBracket: UInt8 = 0x5B
    private static let closeBracket: UInt8 = 0x5D
    private static let openBrace: UInt8 = 0x7B
    private static let closeBrace: UInt8 = 0x7D
    private static let doubleQuote: UInt8 = 0x22
    private static let singleQuote: UInt8 = 0x27
    private static let backslash: UInt8 = 0x5C
    private static let slash: UInt8 = 0x2F
    private static let newline: UInt8 = 0x0A

    public static func findMatchingBrackets(
        in rope: Rope,
        caretByteOffset: Int,
        maxScanBytes: Int = 65_536
    ) -> BracketPairMatch? {
        guard !rope.isEmpty, maxScanBytes > 0 else {
            return nil
        }

        let totalBytes = rope.byteCount
        let caret = min(max(caretByteOffset, 0), totalBytes)

        let rawStart = max(0, caret - maxScanBytes)
        let snappedStart = snapBackwardToUTF8Boundary(rawStart, in: rope)
        let windowStart = rope.lineByteRange(at: rope.point(forByteOffset: snappedStart).line).lowerBound
        let windowEnd = snapForwardToUTF8Boundary(min(totalBytes, caret + maxScanBytes), in: rope)

        guard windowStart < windowEnd else {
            return nil
        }

        let bytes = Array(rope.slice(byteRange: windowStart..<windowEnd).utf8)
        let isCode = computeCodeMask(bytes)

        var candidates: [Int] = []
        if caret > windowStart {
            candidates.append(caret - 1 - windowStart)
        }
        if caret < windowEnd {
            candidates.append(caret - windowStart)
        }

        for index in candidates {
            guard isCode[index] else {
                continue
            }
            if let match = matchBracket(
                at: index,
                in: bytes,
                isCode: isCode,
                windowStart: windowStart,
                maxScanBytes: maxScanBytes,
                rope: rope
            ) {
                return match
            }
        }

        return nil
    }

    public static func closingPair(for openingCharacter: Character) -> Character? {
        switch openingCharacter {
        case "(": return ")"
        case "[": return "]"
        case "{": return "}"
        case "\"": return "\""
        case "'": return "'"
        default: return nil
        }
    }

    public static func isClosingDelimiter(_ character: Character) -> Bool {
        switch character {
        case ")", "]", "}", "\"", "'":
            return true
        default:
            return false
        }
    }

    private static func matchBracket(
        at index: Int,
        in bytes: [UInt8],
        isCode: [Bool],
        windowStart: Int,
        maxScanBytes: Int,
        rope: Rope
    ) -> BracketPairMatch? {
        let byte = bytes[index]
        if let closing = closingByte(forOpening: byte) {
            let limit = min(bytes.count, index + maxScanBytes + 1)
            var depth = 1
            var i = index + 1
            while i < limit {
                if isCode[i] {
                    if bytes[i] == byte {
                        depth += 1
                    } else if bytes[i] == closing {
                        depth -= 1
                        if depth == 0 {
                            let openOffset = windowStart + index
                            let closeOffset = windowStart + i
                            return BracketPairMatch(
                                openByteOffset: openOffset,
                                closeByteOffset: closeOffset,
                                openPoint: rope.point(forByteOffset: openOffset),
                                closePoint: rope.point(forByteOffset: closeOffset)
                            )
                        }
                    }
                }
                i += 1
            }
            return nil
        }

        if let opening = openingByte(forClosing: byte) {
            let lowerLimit = max(0, index - maxScanBytes)
            var depth = 1
            var i = index - 1
            while i >= lowerLimit {
                if isCode[i] {
                    if bytes[i] == byte {
                        depth += 1
                    } else if bytes[i] == opening {
                        depth -= 1
                        if depth == 0 {
                            let openOffset = windowStart + i
                            let closeOffset = windowStart + index
                            return BracketPairMatch(
                                openByteOffset: openOffset,
                                closeByteOffset: closeOffset,
                                openPoint: rope.point(forByteOffset: openOffset),
                                closePoint: rope.point(forByteOffset: closeOffset)
                            )
                        }
                    }
                }
                i -= 1
            }
            return nil
        }

        return nil
    }

    private static func closingByte(forOpening byte: UInt8) -> UInt8? {
        switch byte {
        case openParen: return closeParen
        case openBracket: return closeBracket
        case openBrace: return closeBrace
        default: return nil
        }
    }

    private static func openingByte(forClosing byte: UInt8) -> UInt8? {
        switch byte {
        case closeParen: return openParen
        case closeBracket: return openBracket
        case closeBrace: return openBrace
        default: return nil
        }
    }

    // Forward lexical pass marks bytes outside "..." / '...' literals and // comments
    // so both forward and backward bracket scans ignore non-code delimiters consistently.
    private static func computeCodeMask(_ bytes: [UInt8]) -> [Bool] {
        var mask = Array(repeating: true, count: bytes.count)
        var inDoubleQuote = false
        var inSingleQuote = false
        var inLineComment = false
        var escaped = false

        var i = 0
        while i < bytes.count {
            let byte = bytes[i]

            if inLineComment {
                mask[i] = false
                if byte == newline {
                    inLineComment = false
                }
                i += 1
                continue
            }

            if inDoubleQuote {
                mask[i] = false
                if escaped {
                    escaped = false
                } else if byte == backslash {
                    escaped = true
                } else if byte == doubleQuote || byte == newline {
                    inDoubleQuote = false
                }
                i += 1
                continue
            }

            if inSingleQuote {
                mask[i] = false
                if escaped {
                    escaped = false
                } else if byte == backslash {
                    escaped = true
                } else if byte == singleQuote || byte == newline {
                    inSingleQuote = false
                }
                i += 1
                continue
            }

            if byte == slash, i + 1 < bytes.count, bytes[i + 1] == slash {
                mask[i] = false
                mask[i + 1] = false
                inLineComment = true
                i += 2
                continue
            }

            if byte == doubleQuote {
                mask[i] = false
                inDoubleQuote = true
                i += 1
                continue
            }

            if byte == singleQuote {
                mask[i] = false
                inSingleQuote = true
                i += 1
                continue
            }

            i += 1
        }

        return mask
    }

    private static func snapBackwardToUTF8Boundary(_ offset: Int, in rope: Rope) -> Int {
        var candidate = min(max(offset, 0), rope.byteCount)
        while candidate > 0 && !rope.root.isUTF8Boundary(atByteOffset: candidate) {
            candidate -= 1
        }
        return candidate
    }

    private static func snapForwardToUTF8Boundary(_ offset: Int, in rope: Rope) -> Int {
        let maxOffset = rope.byteCount
        var candidate = min(max(offset, 0), maxOffset)
        while candidate < maxOffset && !rope.root.isUTF8Boundary(atByteOffset: candidate) {
            candidate += 1
        }
        return candidate
    }
}
