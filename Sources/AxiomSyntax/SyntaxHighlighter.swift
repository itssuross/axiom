import AxiomCore

public struct SyntaxHighlighter: Sendable {
    private struct CachedLine: Sendable {
        var lineText: String
        var incomingState: LineLexerState
        var outgoingState: LineLexerState
        var tokens: [SyntaxToken]
    }

    private var cachedRope: Rope?
    private var cachedLanguage: SyntaxLanguage = .plainText
    private var cachedLines: [CachedLine] = []
    public private(set) var lastLexedLineCount: Int = 0

    public private(set) var lastReadLineCount: Int = 0

    public init() {}

    public mutating func invalidate() {
        cachedLines.removeAll(keepingCapacity: true)
        cachedRope = nil
        lastLexedLineCount = 0
        lastReadLineCount = 0
    }

    public static func scanLine(
        _ line: String,
        language: SyntaxLanguage,
        state: LineLexerState = .initial
    ) -> (tokens: [SyntaxToken], nextState: LineLexerState) {
        switch language {
        case .swift, .rust, .c, .cpp:
            return CLikeScanner.scanLine(line, language: language, state: state)
        case .arm64Assembly:
            return AssemblyScanner.scanLine(line, state: state)
        case .toml, .json, .markdown:
            return DataFormatScanner.scanLine(line, language: language, state: state)
        case .plainText:
            return ([], state)
        }
    }

    public func scanLine(
        _ line: String,
        language: SyntaxLanguage,
        state: LineLexerState = .initial
    ) -> (tokens: [SyntaxToken], nextState: LineLexerState) {
        Self.scanLine(line, language: language, state: state)
    }

    public mutating func tokens(
        forVisibleLines visibleRange: Range<Int>,
        in rope: Rope,
        language: SyntaxLanguage
    ) -> [Int: [SyntaxToken]] {
        lastLexedLineCount = 0
        lastReadLineCount = 0

        if language != cachedLanguage {
            cachedLanguage = language
            cachedLines.removeAll(keepingCapacity: true)
        }

        let lineCount = rope.lineCount
        guard language != .plainText, lineCount > 0, !visibleRange.isEmpty else {
            return [:]
        }

        let clampedLower = max(0, min(visibleRange.lowerBound, lineCount))
        let clampedUpper = max(clampedLower, min(visibleRange.upperBound, lineCount))
        guard clampedLower < clampedUpper else {
            return [:]
        }

        if cachedLines.count > lineCount {
            cachedLines.removeLast(cachedLines.count - lineCount)
        }

        let unchanged = cachedRope?.sharesStorage(with: rope) == true
        let prefix = unchanged ? cachedLines.count : cachedRope?.sharedPrefixLineCount(with: rope) ?? 0
        let start = min(prefix, cachedLines.count, clampedUpper)
        if !unchanged, cachedLines.count > clampedUpper {
            cachedLines.removeLast(cachedLines.count - clampedUpper)
        }
        var state = start == 0 ? .initial : cachedLines[start - 1].outgoingState
        var lexed = 0

        for lineIndex in start..<clampedUpper {
            lastReadLineCount += 1
            let lineText = rope.line(at: lineIndex)

            if lineIndex < cachedLines.count {
                let cached = cachedLines[lineIndex]
                if cached.lineText.utf8.count == lineText.utf8.count
                    && cached.lineText.utf8.elementsEqual(lineText.utf8)
                    && cached.incomingState == state
                {
                    state = cached.outgoingState
                    continue
                }
                let result = Self.scanLine(lineText, language: language, state: state)
                cachedLines[lineIndex] = CachedLine(
                    lineText: lineText,
                    incomingState: state,
                    outgoingState: result.nextState,
                    tokens: result.tokens
                )
                state = result.nextState
                lexed += 1
            } else {
                let result = Self.scanLine(lineText, language: language, state: state)
                cachedLines.append(
                    CachedLine(
                        lineText: lineText,
                        incomingState: state,
                        outgoingState: result.nextState,
                        tokens: result.tokens
                    )
                )
                state = result.nextState
                lexed += 1
            }
        }

        cachedRope = rope
        lastLexedLineCount = lexed

        var result: [Int: [SyntaxToken]] = [:]
        result.reserveCapacity(clampedUpper - clampedLower)
        for lineIndex in clampedLower..<clampedUpper {
            result[lineIndex] = cachedLines[lineIndex].tokens
        }
        return result
    }
}
