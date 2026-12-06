import AxiomCore

public struct SyntaxHighlighter: Sendable {
    private struct CachedLine: Sendable {
        var lineText: String
        var incomingState: LineLexerState
        var outgoingState: LineLexerState
        var tokens: [SyntaxToken]
    }

    private struct CachedSuffix: Sendable {
        let start: Int
        let lines: ArraySlice<CachedLine>

        func remaining(from line: Int) -> ArraySlice<CachedLine>? {
            let offset = line - start
            guard (0..<lines.count).contains(offset) else { return nil }
            return lines.dropFirst(offset)
        }

        func shifted(by delta: Int, startingAt minimum: Int) -> CachedSuffix? {
            let start = max(start + delta, minimum)
            guard let remaining = remaining(from: start - delta) else { return nil }
            return CachedSuffix(start: start, lines: remaining)
        }
    }

    private var cachedRope: Rope?
    private var cachedLanguage: SyntaxLanguage = .plainText
    private var cachedLines: [CachedLine] = []
    private var deferredSuffix: CachedSuffix?
    public private(set) var lastLexedLineCount: Int = 0

    public private(set) var lastReadLineCount: Int = 0

    public init() {}

    public mutating func invalidate() {
        cachedLines.removeAll(keepingCapacity: true)
        deferredSuffix = nil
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
            deferredSuffix = nil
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

        if let previous = cachedRope, !cachedLines.isEmpty, !previous.sharesStorage(with: rope) {
            revalidate(in: rope, previous: previous, through: clampedUpper)
        }

        extendCache(in: rope, through: clampedUpper)
        cachedRope = rope

        var result: [Int: [SyntaxToken]] = [:]
        result.reserveCapacity(clampedUpper - clampedLower)
        for lineIndex in clampedLower..<clampedUpper {
            result[lineIndex] = cachedLines[lineIndex].tokens
        }
        return result
    }

    private mutating func extendCache(in rope: Rope, through upper: Int) {
        while cachedLines.count < upper {
            let range = cachedLines.count..<upper
            var texts = rope.lines(in: range)
            var state = cachedLines.last?.outgoingState ?? .initial
            for index in range {
                if let remaining = deferredSuffix?.remaining(from: index),
                   remaining.first?.incomingState == state {
                    cachedLines.append(contentsOf: remaining)
                    deferredSuffix = nil
                    break
                }
                let text = texts.next()!
                lastReadLineCount += 1
                let line = lex(text, incomingState: state)
                cachedLines.append(line)
                state = line.outgoingState
            }
        }
        if let deferredSuffix, cachedLines.count >= deferredSuffix.start,
           deferredSuffix.remaining(from: cachedLines.count) == nil {
            self.deferredSuffix = nil
        }
    }

    private mutating func revalidate(in rope: Rope, previous: Rope, through upper: Int) {
        let start = min(previous.sharedPrefixLineCount(with: rope), cachedLines.count)
        let suffixStart = rope.lineCount - previous.sharedSuffixLineCount(with: rope)
        let lineDelta = rope.lineCount - previous.lineCount
        let end = max(start, upper)
        deferredSuffix = deferredSuffix?.shifted(by: lineDelta, startingAt: suffixStart)
        var texts = rope.lines(in: start..<end)
        var state = start == 0 ? .initial : cachedLines[start - 1].outgoingState
        var replacements: [CachedLine] = []

        for index in start...end {
            let inSuffix = index >= suffixStart
            let oldIndex = inSuffix ? index - lineDelta : index
            let cached = cachedLines.indices.contains(oldIndex) ? cachedLines[oldIndex] : nil
            if inSuffix, let cached, cached.incomingState == state {
                cachedLines.replaceSubrange(start..<oldIndex, with: replacements)
                return
            }
            guard let text = texts.next() else { break }
            lastReadLineCount += 1
            let line: CachedLine
            if let cached, cached.incomingState == state, cached.lineText.utf8.elementsEqual(text.utf8) {
                line = cached
            } else {
                line = lex(text, incomingState: state)
            }
            replacements.append(line)
            state = line.outgoingState
        }
        let firstReusable = max(end, suffixStart)
        let oldFirstReusable = firstReusable - lineDelta
        if deferredSuffix == nil, cachedLines.indices.contains(oldFirstReusable) {
            deferredSuffix = CachedSuffix(start: firstReusable, lines: cachedLines[oldFirstReusable...])
        }
        cachedLines.replaceSubrange(start..., with: replacements)
    }

    private mutating func lex(_ text: String, incomingState: LineLexerState) -> CachedLine {
        let result = Self.scanLine(text, language: cachedLanguage, state: incomingState)
        lastLexedLineCount += 1
        return CachedLine(
            lineText: text,
            incomingState: incomingState,
            outgoingState: result.nextState,
            tokens: result.tokens
        )
    }

}
