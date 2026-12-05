internal enum DataFormatScanner {
    private static let tagTOMLBasicMultiline: UInt8 = 1
    private static let tagTOMLLiteralMultiline: UInt8 = 2
    private static let tagMarkdownFence: UInt8 = 3

    static func scanLine(
        _ line: String,
        language: SyntaxLanguage,
        state: LineLexerState
    ) -> (tokens: [SyntaxToken], nextState: LineLexerState) {
        switch language {
        case .toml:
            return scanTOML(line.utf8.span, state: state)
        case .json:
            return scanJSON(line.utf8.span, state: state)
        case .markdown:
            return scanMarkdown(line.utf8.span, state: state)
        default:
            return ([], state)
        }
    }

    private static func scanTOML(
        _ bytes: Span<UInt8>,
        state initialState: LineLexerState
    ) -> (tokens: [SyntaxToken], nextState: LineLexerState) {
        let count = bytes.count
        var state = initialState
        var tokens: [SyntaxToken] = []
        var i = 0

        if state.inMultilineString {
            let start = i
            if state.delimiterTag == tagTOMLBasicMultiline {
                i = scanTOMLTripleDouble(bytes, from: i, state: &state)
            } else if state.delimiterTag == tagTOMLLiteralMultiline {
                i = scanTOMLTripleSingle(bytes, from: i, state: &state)
            } else {
                i = count
            }
            if i > start {
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
            }
        }

        // Skip leading whitespace
        while i < count && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0D) {
            i += 1
        }

        if i < count && bytes[i] == 0x23 {
            tokens.append(SyntaxToken(byteRange: i..<count, kind: .comment))
            return (tokens, state)
        }

        // Table header: [table] or [[array_table]]
        if !state.inMultilineString && i < count && bytes[i] == 0x5B {
            let start = i
            let isArrayTable = i + 1 < count && bytes[i + 1] == 0x5B
            i += isArrayTable ? 2 : 1
            while i < count {
                if bytes[i] == 0x5D {
                    if isArrayTable {
                        if i + 1 < count && bytes[i + 1] == 0x5D {
                            i += 2
                            break
                        }
                    } else {
                        i += 1
                        break
                    }
                }
                i += 1
            }
            tokens.append(SyntaxToken(byteRange: start..<i, kind: .type))
        } else if !state.inMultilineString && i < count {
            // Check for key = value
            if let eqIndex = findTOMLEquals(bytes, from: i) {
                var keyEnd = eqIndex
                while keyEnd > i && (bytes[keyEnd - 1] == 0x20 || bytes[keyEnd - 1] == 0x09) {
                    keyEnd -= 1
                }
                if keyEnd > i {
                    tokens.append(SyntaxToken(byteRange: i..<keyEnd, kind: .attribute))
                }
                tokens.append(SyntaxToken(byteRange: eqIndex..<(eqIndex + 1), kind: .operator))
                i = eqIndex + 1
            }
        }

        while i < count {
            let b = bytes[i]

            if b == 0x20 || b == 0x09 || b == 0x0D {
                i += 1
                continue
            }

            if b == 0x23 {
                tokens.append(SyntaxToken(byteRange: i..<count, kind: .comment))
                return (tokens, state)
            }

            if b == 0x22 {
                if i + 2 < count && bytes[i + 1] == 0x22 && bytes[i + 2] == 0x22 {
                    let start = i
                    i += 3
                    state.inMultilineString = true
                    state.delimiterTag = tagTOMLBasicMultiline
                    i = scanTOMLTripleDouble(bytes, from: i, state: &state)
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                    continue
                }
                let start = i
                i += 1
                while i < count {
                    if bytes[i] == 0x5C {
                        i = min(count, i + 2)
                    } else if bytes[i] == 0x22 {
                        i += 1
                        break
                    } else {
                        i += 1
                    }
                }
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                continue
            }

            if b == 0x27 {
                if i + 2 < count && bytes[i + 1] == 0x27 && bytes[i + 2] == 0x27 {
                    let start = i
                    i += 3
                    state.inMultilineString = true
                    state.delimiterTag = tagTOMLLiteralMultiline
                    i = scanTOMLTripleSingle(bytes, from: i, state: &state)
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                    continue
                }
                let start = i
                i += 1
                while i < count && bytes[i] != 0x27 {
                    i += 1
                }
                if i < count {
                    i += 1
                }
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                continue
            }

            if isASCIIDigit(b)
                || ((b == 0x2D || b == 0x2B) && i + 1 < count && isASCIIDigit(bytes[i + 1]))
            {
                let start = i
                i = scanTOMLNumber(bytes, from: i)
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .number))
                continue
            }

            if isASCIIAlpha(b) {
                let start = i
                i += 1
                while i < count && (isASCIIAlpha(bytes[i]) || isASCIIDigit(bytes[i]) || bytes[i] == 0x5F) {
                    i += 1
                }
                if equalsASCII(bytes, range: start..<i, "true") || equalsASCII(bytes, range: start..<i, "false") {
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .keyword))
                }
                continue
            }

            if b == 0x3D {
                tokens.append(SyntaxToken(byteRange: i..<(i + 1), kind: .operator))
                i += 1
                continue
            }

            i += 1
        }

        return (tokens, state)
    }

    private static func scanJSON(
        _ bytes: Span<UInt8>,
        state: LineLexerState
    ) -> (tokens: [SyntaxToken], nextState: LineLexerState) {
        let count = bytes.count
        var tokens: [SyntaxToken] = []
        var i = 0

        while i < count {
            let b = bytes[i]

            if b == 0x20 || b == 0x09 || b == 0x0D {
                i += 1
                continue
            }

            if b == 0x22 {
                let start = i
                i += 1
                while i < count {
                    if bytes[i] == 0x5C {
                        i = min(count, i + 2)
                    } else if bytes[i] == 0x22 {
                        i += 1
                        break
                    } else {
                        i += 1
                    }
                }
                var probe = i
                while probe < count && (bytes[probe] == 0x20 || bytes[probe] == 0x09) {
                    probe += 1
                }
                let kind: SyntaxTokenKind = (probe < count && bytes[probe] == 0x3A) ? .attribute : .string
                tokens.append(SyntaxToken(byteRange: start..<i, kind: kind))
                continue
            }

            if isASCIIDigit(b) || (b == 0x2D && i + 1 < count && isASCIIDigit(bytes[i + 1])) {
                let start = i
                if b == 0x2D {
                    i += 1
                }
                while i < count && isASCIIDigit(bytes[i]) {
                    i += 1
                }
                if i + 1 < count && bytes[i] == 0x2E && isASCIIDigit(bytes[i + 1]) {
                    i += 1
                    while i < count && isASCIIDigit(bytes[i]) {
                        i += 1
                    }
                }
                if i < count && (bytes[i] == 0x65 || bytes[i] == 0x45) {
                    var probe = i + 1
                    if probe < count && (bytes[probe] == 0x2B || bytes[probe] == 0x2D) {
                        probe += 1
                    }
                    if probe < count && isASCIIDigit(bytes[probe]) {
                        i = probe
                        while i < count && isASCIIDigit(bytes[i]) {
                            i += 1
                        }
                    }
                }
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .number))
                continue
            }

            if isASCIIAlpha(b) {
                let start = i
                i += 1
                while i < count && isASCIIAlpha(bytes[i]) {
                    i += 1
                }
                if equalsASCII(bytes, range: start..<i, "true")
                    || equalsASCII(bytes, range: start..<i, "false")
                    || equalsASCII(bytes, range: start..<i, "null")
                {
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .keyword))
                }
                continue
            }

            if b == 0x3A {
                tokens.append(SyntaxToken(byteRange: i..<(i + 1), kind: .operator))
                i += 1
                continue
            }

            i += 1
        }

        return (tokens, state)
    }

    private static func scanMarkdown(
        _ bytes: Span<UInt8>,
        state initialState: LineLexerState
    ) -> (tokens: [SyntaxToken], nextState: LineLexerState) {
        let count = bytes.count
        var state = initialState
        var tokens: [SyntaxToken] = []

        var leading = 0
        while leading < count && (bytes[leading] == 0x20 || bytes[leading] == 0x09) {
            leading += 1
        }

        // Fenced code block delimiter (``` or more backticks)
        if leading < count && bytes[leading] == 0x60 {
            var tickEnd = leading
            while tickEnd < count && bytes[tickEnd] == 0x60 {
                tickEnd += 1
            }
            let tickCount = tickEnd - leading
            if tickCount >= 3 {
                if state.inMultilineString && state.delimiterTag == tagMarkdownFence {
                    var trailing = tickEnd
                    while trailing < count
                        && (bytes[trailing] == 0x20 || bytes[trailing] == 0x09 || bytes[trailing] == 0x0D)
                    {
                        trailing += 1
                    }
                    if tickCount >= Int(state.rawHashCount) && trailing == count {
                        state.inMultilineString = false
                        state.delimiterTag = 0
                        state.rawHashCount = 0
                        tokens.append(SyntaxToken(byteRange: 0..<count, kind: .preprocessor))
                        return (tokens, state)
                    }
                } else {
                    state.inMultilineString = true
                    state.delimiterTag = tagMarkdownFence
                    state.rawHashCount = UInt8(min(tickCount, 255))
                    tokens.append(SyntaxToken(byteRange: 0..<count, kind: .preprocessor))
                    return (tokens, state)
                }
            }
        }

        if state.inMultilineString && state.delimiterTag == tagMarkdownFence {
            if count > 0 {
                tokens.append(SyntaxToken(byteRange: 0..<count, kind: .string))
            }
            return (tokens, state)
        }

        // ATX heading: 1..6 '#' followed by space or end of line
        if leading < count && bytes[leading] == 0x23 {
            var hashEnd = leading
            while hashEnd < count && bytes[hashEnd] == 0x23 {
                hashEnd += 1
            }
            let hashCount = hashEnd - leading
            if hashCount <= 6 && (hashEnd == count || bytes[hashEnd] == 0x20 || bytes[hashEnd] == 0x09) {
                tokens.append(SyntaxToken(byteRange: leading..<count, kind: .keyword))
                return (tokens, state)
            }
        }

        // Inline elements: code spans (`...`), links ([text](url)), bold/italic (**...**, *...*, __...__)
        var i = 0
        while i < count {
            let b = bytes[i]

            // Inline code span `...`
            if b == 0x60 {
                let start = i
                var tickCount = 0
                while i < count && bytes[i] == 0x60 {
                    tickCount += 1
                    i += 1
                }
                var foundClose = false
                while i < count {
                    if bytes[i] == 0x60 {
                        var closeTicks = 0
                        while i < count && bytes[i] == 0x60 {
                            closeTicks += 1
                            i += 1
                        }
                        if closeTicks == tickCount {
                            foundClose = true
                            break
                        }
                    } else {
                        i += 1
                    }
                }
                if foundClose {
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                } else {
                    i = start + tickCount
                }
                continue
            }

            // Markdown link [label](url)
            if b == 0x5B {
                var closeBracket = i + 1
                while closeBracket < count && bytes[closeBracket] != 0x5D {
                    closeBracket += 1
                }
                if closeBracket + 1 < count && bytes[closeBracket] == 0x5D && bytes[closeBracket + 1] == 0x28 {
                    var closeParen = closeBracket + 2
                    while closeParen < count && bytes[closeParen] != 0x29 {
                        closeParen += 1
                    }
                    if closeParen < count && bytes[closeParen] == 0x29 {
                        tokens.append(SyntaxToken(byteRange: i..<(closeBracket + 1), kind: .function))
                        tokens.append(SyntaxToken(byteRange: (closeBracket + 1)..<(closeParen + 1), kind: .string))
                        i = closeParen + 1
                        continue
                    }
                }
            }

            // Bold or italic emphasis: **...**, __...__, *...*
            if b == 0x2A || b == 0x5F {
                let marker = b
                let isDouble = i + 1 < count && bytes[i + 1] == marker
                let delimLen = isDouble ? 2 : 1
                let contentStart = i + delimLen
                if contentStart < count && bytes[contentStart] != 0x20 && bytes[contentStart] != 0x09 {
                    var j = contentStart
                    var closeEnd: Int?
                    while j < count {
                        if isDouble {
                            if j + 1 < count && bytes[j] == marker && bytes[j + 1] == marker && j > contentStart {
                                closeEnd = j + 2
                                break
                            }
                        } else {
                            if bytes[j] == marker && j > contentStart {
                                closeEnd = j + 1
                                break
                            }
                        }
                        j += 1
                    }
                    if let end = closeEnd {
                        tokens.append(SyntaxToken(byteRange: i..<end, kind: .attribute))
                        i = end
                        continue
                    }
                }
            }

            i += 1
        }

        return (tokens, state)
    }

    private static func scanTOMLTripleDouble(
        _ bytes: Span<UInt8>,
        from start: Int,
        state: inout LineLexerState
    ) -> Int {
        let count = bytes.count
        var i = start
        while i < count {
            if bytes[i] == 0x5C {
                i = min(count, i + 2)
            } else if bytes[i] == 0x22 && i + 2 < count && bytes[i + 1] == 0x22 && bytes[i + 2] == 0x22 {
                i += 3
                state.inMultilineString = false
                state.delimiterTag = 0
                return i
            } else {
                i += 1
            }
        }
        return count
    }

    private static func scanTOMLTripleSingle(
        _ bytes: Span<UInt8>,
        from start: Int,
        state: inout LineLexerState
    ) -> Int {
        let count = bytes.count
        var i = start
        while i < count {
            if bytes[i] == 0x27 && i + 2 < count && bytes[i + 1] == 0x27 && bytes[i + 2] == 0x27 {
                i += 3
                state.inMultilineString = false
                state.delimiterTag = 0
                return i
            }
            i += 1
        }
        return count
    }

    private static func findTOMLEquals(_ bytes: Span<UInt8>, from start: Int) -> Int? {
        let count = bytes.count
        var i = start
        var inDouble = false
        var inSingle = false
        while i < count {
            let b = bytes[i]
            if inDouble {
                if b == 0x5C {
                    i = min(count, i + 2)
                    continue
                }
                if b == 0x22 { inDouble = false }
            } else if inSingle {
                if b == 0x27 { inSingle = false }
            } else {
                if b == 0x22 {
                    inDouble = true
                } else if b == 0x27 {
                    inSingle = true
                } else if b == 0x23 {
                    return nil
                } else if b == 0x3D {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    private static func scanTOMLNumber(_ bytes: Span<UInt8>, from start: Int) -> Int {
        let count = bytes.count
        var i = start
        if bytes[i] == 0x2D || bytes[i] == 0x2B {
            i += 1
        }
        if i + 1 < count && bytes[i] == 0x30 {
            let next = bytes[i + 1]
            if next == 0x78 || next == 0x58 {
                i += 2
                while i < count && (isHexDigit(bytes[i]) || bytes[i] == 0x5F) {
                    i += 1
                }
                return i
            } else if next == 0x62 || next == 0x42 {
                i += 2
                while i < count && (bytes[i] == 0x30 || bytes[i] == 0x31 || bytes[i] == 0x5F) {
                    i += 1
                }
                return i
            } else if next == 0x6F || next == 0x4F {
                i += 2
                while i < count && ((bytes[i] >= 0x30 && bytes[i] <= 0x37) || bytes[i] == 0x5F) {
                    i += 1
                }
                return i
            }
        }
        while i < count && (isASCIIDigit(bytes[i]) || bytes[i] == 0x5F) {
            i += 1
        }
        if i + 1 < count && bytes[i] == 0x2E && isASCIIDigit(bytes[i + 1]) {
            i += 1
            while i < count && (isASCIIDigit(bytes[i]) || bytes[i] == 0x5F) {
                i += 1
            }
        }
        if i < count && (bytes[i] == 0x65 || bytes[i] == 0x45) {
            var probe = i + 1
            if probe < count && (bytes[probe] == 0x2B || bytes[probe] == 0x2D) {
                probe += 1
            }
            if probe < count && isASCIIDigit(bytes[probe]) {
                i = probe
                while i < count && (isASCIIDigit(bytes[i]) || bytes[i] == 0x5F) {
                    i += 1
                }
            }
        }
        return i
    }

    private static func equalsASCII(_ bytes: Span<UInt8>, range: Range<Int>, _ literal: StaticString) -> Bool {
        guard range.count == literal.utf8CodeUnitCount else { return false }
        return literal.withUTF8Buffer { buf in
            for offset in 0..<range.count {
                if bytes[range.lowerBound + offset] != buf[offset] {
                    return false
                }
            }
            return true
        }
    }

    private static func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    private static func isASCIIDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    private static func isHexDigit(_ b: UInt8) -> Bool {
        isASCIIDigit(b) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
    }
}
