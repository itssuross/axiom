import Foundation

public struct TextRange: Sendable, Equatable, Hashable {
    public let start: TextPoint
    public let end: TextPoint

    public init(start: TextPoint, end: TextPoint) {
        self.start = start
        self.end = end
    }
}

public struct BufferSearchOptions: Sendable, Equatable {
    public var isCaseSensitive: Bool
    public var isWholeWord: Bool
    public var isRegex: Bool

    public init(
        isCaseSensitive: Bool = false,
        isWholeWord: Bool = false,
        isRegex: Bool = false
    ) {
        self.isCaseSensitive = isCaseSensitive
        self.isWholeWord = isWholeWord
        self.isRegex = isRegex
    }
}

public struct BufferMatch: Sendable, Equatable {
    public let byteRange: Range<Int>
    public let textRange: TextRange
    let captures: [String]?

    public init(byteRange: Range<Int>, textRange: TextRange) {
        self.init(byteRange: byteRange, textRange: textRange, captures: nil)
    }

    init(byteRange: Range<Int>, textRange: TextRange, captures: [String]?) {
        self.captures = captures
        self.byteRange = byteRange
        self.textRange = textRange
    }
}

public enum BufferSearchError: Error, Sendable, Equatable {
    case invalidRegex(String)
}

public struct BufferSearcher: Sendable {
    public static func findAll(
        pattern: String,
        in rope: Rope,
        options: BufferSearchOptions = BufferSearchOptions()
    ) throws -> [BufferMatch] {
        guard !pattern.isEmpty else {
            return []
        }

        let text = rope.toString()
        guard !text.isEmpty else {
            return []
        }

        let matches: [(range: Range<String.Index>, captures: [String]?)]
        if options.isRegex {
            matches = try findRegexMatches(pattern: pattern, in: text, options: options)
        } else {
            matches = findLiteralMatches(pattern: pattern, in: text, options: options).map { ($0, nil) }
        }

        var results: [BufferMatch] = []
        results.reserveCapacity(matches.count)

        for (range, captures) in matches {
            let lowerByte = text.utf8.distance(from: text.startIndex, to: range.lowerBound)
            let upperByte = text.utf8.distance(from: text.startIndex, to: range.upperBound)
            let byteRange = lowerByte..<upperByte
            let textRange = TextRange(
                start: rope.point(forByteOffset: lowerByte),
                end: rope.point(forByteOffset: upperByte)
            )
            results.append(BufferMatch(byteRange: byteRange, textRange: textRange, captures: captures))
        }

        return results
    }

    public static func nextMatch(
        pattern: String,
        in rope: Rope,
        from byteOffset: Int,
        options: BufferSearchOptions = BufferSearchOptions(),
        wrapAround: Bool = true
    ) throws -> (match: BufferMatch, index: Int, totalCount: Int)? {
        let matches = try findAll(pattern: pattern, in: rope, options: options)
        guard !matches.isEmpty else {
            return nil
        }

        if let index = matches.firstIndex(where: { $0.byteRange.lowerBound >= byteOffset }) {
            return (matches[index], index, matches.count)
        }

        if wrapAround {
            return (matches[0], 0, matches.count)
        }

        return nil
    }

    public static func previousMatch(
        pattern: String,
        in rope: Rope,
        before byteOffset: Int,
        options: BufferSearchOptions = BufferSearchOptions(),
        wrapAround: Bool = true
    ) throws -> (match: BufferMatch, index: Int, totalCount: Int)? {
        let matches = try findAll(pattern: pattern, in: rope, options: options)
        guard !matches.isEmpty else {
            return nil
        }

        if let index = matches.lastIndex(where: { $0.byteRange.lowerBound < byteOffset }) {
            return (matches[index], index, matches.count)
        }

        if wrapAround {
            let lastIndex = matches.count - 1
            return (matches[lastIndex], lastIndex, matches.count)
        }

        return nil
    }

    private static func findLiteralMatches(
        pattern: String,
        in text: String,
        options: BufferSearchOptions
    ) -> [Range<String.Index>] {
        let compareOptions: String.CompareOptions = options.isCaseSensitive ? [] : [.caseInsensitive]
        var results: [Range<String.Index>] = []
        var searchStart = text.startIndex

        while searchStart < text.endIndex,
            let range = text.range(of: pattern, options: compareOptions, range: searchStart..<text.endIndex)
        {
            if !options.isWholeWord || isWholeWordMatch(range, in: text) {
                results.append(range)
                searchStart = range.upperBound
            } else {
                searchStart = text.unicodeScalars.index(after: range.lowerBound)
            }
        }

        return results
    }

    private static func findRegexMatches(
        pattern: String,
        in text: String,
        options: BufferSearchOptions
    ) throws -> [(range: Range<String.Index>, captures: [String]?)] {
        let regex: Regex<AnyRegexOutput>
        do {
            var compiled = try Regex(pattern)
            if !options.isCaseSensitive {
                compiled = compiled.ignoresCase()
            }
            regex = compiled
        } catch {
            throw BufferSearchError.invalidRegex(String(describing: error))
        }

        var results: [(range: Range<String.Index>, captures: [String]?)] = []
        for match in text.matches(of: regex) {
            let range = match.range
            if !options.isWholeWord || isWholeWordMatch(range, in: text) {
                results.append((range, match.output.map { $0.substring.map(String.init) ?? "" }))
            }
        }
        return results
    }

    private static func isWholeWordMatch(_ range: Range<String.Index>, in text: String) -> Bool {
        let scalars = text.unicodeScalars
        if range.lowerBound > scalars.startIndex {
            let beforeIndex = scalars.index(before: range.lowerBound)
            if isWordScalar(scalars[beforeIndex]) {
                return false
            }
        }
        if range.upperBound < scalars.endIndex {
            if isWordScalar(scalars[range.upperBound]) {
                return false
            }
        }
        return true
    }

    internal static func isWordScalar(_ scalar: UnicodeScalar) -> Bool {
        if scalar == "_" {
            return true
        }
        if scalar.value >= 0x30 && scalar.value <= 0x39 {
            return true
        }
        if scalar.properties.isAlphabetic {
            return true
        }
        return scalar.properties.generalCategory == .decimalNumber
    }
}
