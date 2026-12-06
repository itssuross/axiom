internal enum CLikeScanner {
    // delimiterTag values for LineLexerState.inMultilineString
    private static let tagTripleQuote: UInt8 = 1
    private static let tagRustRawString: UInt8 = 2
    private static let tagCppRawString: UInt8 = 3
    private static let tagRustString: UInt8 = 4

    static func scanLine(
        _ line: String,
        language: SyntaxLanguage,
        state: LineLexerState
    ) -> (tokens: [SyntaxToken], nextState: LineLexerState) {
        scanBytes(line.utf8.span, language: language, state: state)
    }

    private static func scanBytes(
        _ bytes: Span<UInt8>,
        language: SyntaxLanguage,
        state initialState: LineLexerState
    ) -> (tokens: [SyntaxToken], nextState: LineLexerState) {
        let count = bytes.count
        var state = initialState
        var tokens: [SyntaxToken] = []
        var i = 0
        var seenNonWhitespace = false
        var afterInclude = false

        let supportsNestedComments = (language == .swift || language == .rust)
        let supportsLineSplicing = language == .c || language == .cpp
        let lineEnd = count > 0 && bytes[count - 1] == 0x0D ? count - 1 : count
        let splicesNextLine = supportsLineSplicing && lineEnd > 0 && bytes[lineEnd - 1] == 0x5C

        if supportsLineSplicing && state.continuesLineComment {
            state.continuesLineComment = splicesNextLine
            if count > 0 {
                tokens.append(SyntaxToken(byteRange: 0..<count, kind: .comment))
            }
            return (tokens, state)
        }

        if state.blockCommentDepth > 0 {
            let start = i
            while i < count {
                if supportsNestedComments && i + 1 < count && bytes[i] == 0x2F && bytes[i + 1] == 0x2A {
                    state.blockCommentDepth += 1
                    i += 2
                } else if i + 1 < count && bytes[i] == 0x2A && bytes[i + 1] == 0x2F {
                    state.blockCommentDepth -= 1
                    i += 2
                    if state.blockCommentDepth == 0 {
                        break
                    }
                } else {
                    i += 1
                }
            }
            if i > start {
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .comment))
            }
        } else if state.inMultilineString {
            let start = i
            if state.delimiterTag == tagTripleQuote {
                i = scanTripleQuoteContinuation(bytes, from: i, state: &state)
            } else if state.delimiterTag == tagRustRawString {
                i = scanRustRawContinuation(bytes, from: i, state: &state)
            } else if state.delimiterTag == tagCppRawString {
                i = scanCppRawContinuation(bytes, from: i, state: &state)
            } else if state.delimiterTag == tagRustString {
                i = scanRustStringContinuation(bytes, from: i, state: &state)
            } else {
                i = count
            }
            if i > start {
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
            }
        }

        while i < count {
            let b = bytes[i]

            if b == 0x20 || b == 0x09 || b == 0x0D {
                i += 1
                continue
            }

            let isFirstNonWhitespace = !seenNonWhitespace
            seenNonWhitespace = true

            // Line comment //
            if b == 0x2F && i + 1 < count && bytes[i + 1] == 0x2F {
                tokens.append(SyntaxToken(byteRange: i..<count, kind: .comment))
                state.continuesLineComment = splicesNextLine
                return (tokens, state)
            }

            // Block comment /* ... */
            if b == 0x2F && i + 1 < count && bytes[i + 1] == 0x2A {
                let start = i
                i += 2
                state.blockCommentDepth = 1
                while i < count && state.blockCommentDepth > 0 {
                    if supportsNestedComments && i + 1 < count && bytes[i] == 0x2F && bytes[i + 1] == 0x2A {
                        state.blockCommentDepth += 1
                        i += 2
                    } else if i + 1 < count && bytes[i] == 0x2A && bytes[i + 1] == 0x2F {
                        state.blockCommentDepth -= 1
                        i += 2
                    } else {
                        i += 1
                    }
                }
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .comment))
                continue
            }

            // C/C++ preprocessor directive
            if b == 0x23 && isFirstNonWhitespace && (language == .c || language == .cpp) {
                let start = i
                i += 1
                while i < count && (bytes[i] == 0x20 || bytes[i] == 0x09) {
                    i += 1
                }
                let wordStart = i
                while i < count && isIdentContinue(bytes[i]) {
                    i += 1
                }
                if equalsASCII(bytes, range: wordStart..<i, "include") {
                    afterInclude = true
                }
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .preprocessor))
                continue
            }

            // Angle-bracket header path after #include
            if afterInclude && b == 0x3C {
                let start = i
                i += 1
                while i < count && bytes[i] != 0x3E {
                    i += 1
                }
                if i < count {
                    i += 1
                }
                afterInclude = false
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                continue
            }

            // Swift @attribute
            if b == 0x40 && language == .swift {
                let start = i
                i += 1
                while i < count && isIdentContinue(bytes[i]) {
                    i += 1
                }
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .attribute))
                continue
            }

            if b == 0x23 && language == .swift {
                var probe = i
                while probe < count && bytes[probe] == 0x23 {
                    probe += 1
                }
                if probe < count && bytes[probe] == 0x22 {
                    let hashCount = probe - i
                    let start = i
                    if probe + 2 < count && bytes[probe + 1] == 0x22 && bytes[probe + 2] == 0x22 {
                        i = probe + 3
                        state.inMultilineString = true
                        state.delimiterTag = tagTripleQuote
                        state.rawHashCount = UInt8(min(hashCount, 255))
                        state.rawDelimiter = ""
                        i = scanTripleQuoteContinuation(bytes, from: i, state: &state)
                        tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                        continue
                    }
                    i = scanSwiftSingleLineRawString(bytes, from: probe + 1, hashCount: hashCount)
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                    continue
                }
                if i + 1 < count && isIdentStart(bytes[i + 1]) {
                    let start = i
                    i += 1
                    while i < count && isIdentContinue(bytes[i]) {
                        i += 1
                    }
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .attribute))
                    continue
                }
            }

            // Rust #[...] or #![...] attribute
            if b == 0x23 && language == .rust {
                var probe = i + 1
                if probe < count && bytes[probe] == 0x21 {
                    probe += 1
                }
                if probe < count && bytes[probe] == 0x5B {
                    let start = i
                    i = probe + 1
                    var depth = 1
                    while i < count && depth > 0 {
                        if bytes[i] == 0x5B {
                            depth += 1
                        } else if bytes[i] == 0x5D {
                            depth -= 1
                        }
                        i += 1
                    }
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .attribute))
                    continue
                }
            }

            // Triple-quoted multiline string """..."""
            if b == 0x22 && (language == .swift || language == .cpp)
                && i + 2 < count && bytes[i + 1] == 0x22 && bytes[i + 2] == 0x22
            {
                let start = i
                i += 3
                state.inMultilineString = true
                state.delimiterTag = tagTripleQuote
                state.rawHashCount = 0
                i = scanTripleQuoteContinuation(bytes, from: i, state: &state)
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                continue
            }

            // Rust raw string r#"..."# or br#"..."#
            if language == .rust && (b == 0x72 || (b == 0x62 && i + 1 < count && bytes[i + 1] == 0x72)) {
                let prefixEnd = b == 0x72 ? i + 1 : i + 2
                var probe = prefixEnd
                while probe < count && bytes[probe] == 0x23 {
                    probe += 1
                }
                if probe < count && bytes[probe] == 0x22 {
                    let hashCount = probe - prefixEnd
                    let start = i
                    i = probe + 1
                    state.inMultilineString = true
                    state.delimiterTag = tagRustRawString
                    state.rawHashCount = UInt8(min(hashCount, 255))
                    i = scanRustRawContinuation(bytes, from: i, state: &state)
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                    continue
                }
            }

            if language == .cpp, let quoteIndex = matchCppRawStringQuote(bytes, from: i) {
                let delimStart = quoteIndex + 1
                var probe = delimStart
                while probe < count && probe - delimStart <= 16 {
                    let ch = bytes[probe]
                    if ch == 0x28 {
                        break
                    }
                    if ch == 0x29 || ch == 0x5C || ch == 0x20 || ch == 0x09
                        || ch == 0x0D || ch == 0x0A || ch == 0x0B || ch == 0x0C
                    {
                        probe = count
                        break
                    }
                    probe += 1
                }
                if probe < count && probe - delimStart <= 16 && bytes[probe] == 0x28 {
                    let delimiter = asciiWord(bytes, range: delimStart..<probe)
                    let start = i
                    i = probe + 1
                    state.inMultilineString = true
                    state.delimiterTag = tagCppRawString
                    state.rawHashCount = 0
                    state.rawDelimiter = delimiter
                    i = scanCppRawContinuation(bytes, from: i, state: &state)
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                    continue
                }
            }

            if b == 0x22 {
                let start = i
                i += 1
                var closed = false
                while i < count {
                    if bytes[i] == 0x5C {
                        i = min(count, i + 2)
                    } else if bytes[i] == 0x22 {
                        i += 1
                        closed = true
                        break
                    } else {
                        i += 1
                    }
                }
                if !closed && language == .rust {
                    state.inMultilineString = true
                    state.delimiterTag = tagRustString
                    state.rawHashCount = 0
                    state.rawDelimiter = ""
                }
                afterInclude = false
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                continue
            }

            // Single-quoted char literal or Rust lifetime
            if b == 0x27 {
                if language == .rust {
                    if let charEnd = matchRustCharLiteralEnd(bytes, from: i) {
                        tokens.append(SyntaxToken(byteRange: i..<charEnd, kind: .string))
                        i = charEnd
                        continue
                    }
                    if i + 1 < count && isIdentStart(bytes[i + 1]) {
                        let start = i
                        i += 1
                        while i < count && isIdentContinue(bytes[i]) {
                            i += 1
                        }
                        tokens.append(SyntaxToken(byteRange: start..<i, kind: .attribute))
                        continue
                    }
                } else if language == .c || language == .cpp {
                    let start = i
                    i += 1
                    while i < count {
                        if bytes[i] == 0x5C {
                            i = min(count, i + 2)
                        } else if bytes[i] == 0x27 {
                            i += 1
                            break
                        } else {
                            i += 1
                        }
                    }
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .string))
                    continue
                }
            }

            // Numeric literal
            if isASCIIDigit(b) {
                let start = i
                i = scanNumber(bytes, from: i)
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .number))
                continue
            }

            // Identifier, keyword, type, macro, or function call
            if isIdentStart(b) {
                let start = i
                i += 1
                while i < count && isIdentContinue(bytes[i]) {
                    i += 1
                }

                // Rust macro invocation: ident!
                if language == .rust && i < count && bytes[i] == 0x21
                    && !(i + 1 < count && bytes[i + 1] == 0x3D)
                {
                    i += 1
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .attribute))
                    continue
                }

                if isKeyword(bytes, range: start..<i, language: language) {
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .keyword))
                } else if isBuiltinType(bytes, range: start..<i, language: language) {
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .type))
                } else if nextNonSpaceByte(bytes, from: i) == 0x28 {
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .function))
                } else if isPascalCaseType(bytes, range: start..<i) {
                    tokens.append(SyntaxToken(byteRange: start..<i, kind: .type))
                }
                continue
            }

            // Operators
            if isOperatorByte(b) {
                let start = i
                i += 1
                while i < count && isOperatorByte(bytes[i]) {
                    if bytes[i] == 0x2F && i + 1 < count && (bytes[i + 1] == 0x2F || bytes[i + 1] == 0x2A) {
                        break
                    }
                    i += 1
                }
                tokens.append(SyntaxToken(byteRange: start..<i, kind: .operator))
                continue
            }

            i += 1
        }

        return (tokens, state)
    }

    private static func scanTripleQuoteContinuation(
        _ bytes: Span<UInt8>,
        from start: Int,
        state: inout LineLexerState
    ) -> Int {
        let count = bytes.count
        let neededHashes = Int(state.rawHashCount)
        var i = start
        while i < count {
            if bytes[i] == 0x5C {
                if neededHashes == 0 {
                    i = min(count, i + 2)
                } else if matchesHashes(bytes, from: i + 1, count: neededHashes) {
                    i = min(count, i + 1 + neededHashes + 1)
                } else {
                    i += 1
                }
            } else if bytes[i] == 0x22 && i + 2 < count && bytes[i + 1] == 0x22 && bytes[i + 2] == 0x22
                && matchesHashes(bytes, from: i + 3, count: neededHashes)
            {
                i += 3 + neededHashes
                state.inMultilineString = false
                state.delimiterTag = 0
                state.rawHashCount = 0
                return i
            } else {
                i += 1
            }
        }
        return count
    }

    private static func scanSwiftSingleLineRawString(
        _ bytes: Span<UInt8>,
        from start: Int,
        hashCount: Int
    ) -> Int {
        let count = bytes.count
        var i = start
        while i < count {
            if bytes[i] == 0x5C && matchesHashes(bytes, from: i + 1, count: hashCount) {
                i = min(count, i + 1 + hashCount + 1)
            } else if bytes[i] == 0x22 && matchesHashes(bytes, from: i + 1, count: hashCount) {
                return i + 1 + hashCount
            } else {
                i += 1
            }
        }
        return count
    }

    private static func matchesHashes(
        _ bytes: Span<UInt8>,
        from start: Int,
        count hashCount: Int
    ) -> Bool {
        guard start + hashCount <= bytes.count else { return false }
        for offset in 0..<hashCount {
            if bytes[start + offset] != 0x23 {
                return false
            }
        }
        return true
    }

    private static func matchCppRawStringQuote(_ bytes: Span<UInt8>, from start: Int) -> Int? {
        let count = bytes.count
        let b = bytes[start]
        if b == 0x52 {
            if start + 1 < count && bytes[start + 1] == 0x22 {
                return start + 1
            }
            return nil
        }
        if b == 0x4C || b == 0x55 {
            if start + 2 < count && bytes[start + 1] == 0x52 && bytes[start + 2] == 0x22 {
                return start + 2
            }
            return nil
        }
        if b == 0x75 {
            if start + 2 < count && bytes[start + 1] == 0x52 && bytes[start + 2] == 0x22 {
                return start + 2
            }
            if start + 3 < count && bytes[start + 1] == 0x38
                && bytes[start + 2] == 0x52 && bytes[start + 3] == 0x22
            {
                return start + 3
            }
            return nil
        }
        return nil
    }

    private static func scanCppRawContinuation(
        _ bytes: Span<UInt8>,
        from start: Int,
        state: inout LineLexerState
    ) -> Int {
        let count = bytes.count
        let delimBytes = Array(state.rawDelimiter.utf8)
        let delimLen = delimBytes.count
        var i = start
        while i < count {
            if bytes[i] == 0x29 && i + 1 + delimLen < count && bytes[i + 1 + delimLen] == 0x22 {
                var matched = true
                for offset in 0..<delimLen {
                    if bytes[i + 1 + offset] != delimBytes[offset] {
                        matched = false
                        break
                    }
                }
                if matched {
                    state.inMultilineString = false
                    state.delimiterTag = 0
                    state.rawHashCount = 0
                    state.rawDelimiter = ""
                    return i + 2 + delimLen
                }
            }
            i += 1
        }
        return count
    }

    private static func scanRustStringContinuation(
        _ bytes: Span<UInt8>,
        from start: Int,
        state: inout LineLexerState
    ) -> Int {
        let count = bytes.count
        var i = start
        while i < count {
            if bytes[i] == 0x5C {
                i = min(count, i + 2)
            } else if bytes[i] == 0x22 {
                i += 1
                state.inMultilineString = false
                state.delimiterTag = 0
                state.rawHashCount = 0
                return i
            } else {
                i += 1
            }
        }
        return count
    }

    private static func scanRustRawContinuation(
        _ bytes: Span<UInt8>,
        from start: Int,
        state: inout LineLexerState
    ) -> Int {
        let count = bytes.count
        let neededHashes = Int(state.rawHashCount)
        var i = start
        while i < count {
            if bytes[i] == 0x22 {
                var matched = 0
                while matched < neededHashes && i + 1 + matched < count && bytes[i + 1 + matched] == 0x23 {
                    matched += 1
                }
                if matched == neededHashes {
                    state.inMultilineString = false
                    state.delimiterTag = 0
                    state.rawHashCount = 0
                    return i + 1 + neededHashes
                }
            }
            i += 1
        }
        return count
    }

    private static func matchRustCharLiteralEnd(_ bytes: Span<UInt8>, from start: Int) -> Int? {
        let count = bytes.count
        let i = start + 1
        guard i < count else { return nil }

        if bytes[i] == 0x5C {
            var j = i + 1
            guard j < count else { return nil }
            if bytes[j] == 0x75 && j + 1 < count && bytes[j + 1] == 0x7B {
                j += 2
                while j < count && bytes[j] != 0x7D && bytes[j] != 0x27 {
                    j += 1
                }
                if j < count && bytes[j] == 0x7D && j + 1 < count && bytes[j + 1] == 0x27 {
                    return j + 2
                }
                return nil
            }
            while j < count && bytes[j] != 0x27 && j - i <= 5 {
                j += 1
            }
            if j < count && bytes[j] == 0x27 {
                return j + 1
            }
            return nil
        }

        // Single UTF-8 scalar followed immediately by closing quote
        let lead = bytes[i]
        let scalarLen: Int
        if lead < 0x80 {
            scalarLen = 1
        } else if (lead & 0xE0) == 0xC0 {
            scalarLen = 2
        } else if (lead & 0xF0) == 0xE0 {
            scalarLen = 3
        } else if (lead & 0xF8) == 0xF0 {
            scalarLen = 4
        } else {
            return nil
        }

        let closeIndex = i + scalarLen
        if closeIndex < count && bytes[closeIndex] == 0x27 {
            return closeIndex + 1
        }
        return nil
    }

    private static func scanNumber(_ bytes: Span<UInt8>, from start: Int) -> Int {
        let count = bytes.count
        var i = start

        if bytes[i] == 0x30 && i + 1 < count {
            let next = bytes[i + 1]
            if next == 0x78 || next == 0x58 {
                i += 2
                while i < count && (isHexDigit(bytes[i]) || bytes[i] == 0x5F) {
                    i += 1
                }
                if i < count && (bytes[i] == 0x70 || bytes[i] == 0x50) {
                    i += 1
                    if i < count && (bytes[i] == 0x2B || bytes[i] == 0x2D) {
                        i += 1
                    }
                    while i < count && (isASCIIDigit(bytes[i]) || bytes[i] == 0x5F) {
                        i += 1
                    }
                }
                while i < count && isIdentContinue(bytes[i]) {
                    i += 1
                }
                return i
            } else if next == 0x62 || next == 0x42 {
                i += 2
                while i < count && (bytes[i] == 0x30 || bytes[i] == 0x31 || bytes[i] == 0x5F) {
                    i += 1
                }
                while i < count && isIdentContinue(bytes[i]) {
                    i += 1
                }
                return i
            } else if next == 0x6F || next == 0x4F {
                i += 2
                while i < count && ((bytes[i] >= 0x30 && bytes[i] <= 0x37) || bytes[i] == 0x5F) {
                    i += 1
                }
                while i < count && isIdentContinue(bytes[i]) {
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

        while i < count && isIdentContinue(bytes[i]) {
            i += 1
        }
        return i
    }

    private static func nextNonSpaceByte(_ bytes: Span<UInt8>, from start: Int) -> UInt8? {
        var i = start
        while i < bytes.count {
            let b = bytes[i]
            if b != 0x20 && b != 0x09 {
                return b
            }
            i += 1
        }
        return nil
    }

    private static func isPascalCaseType(_ bytes: Span<UInt8>, range: Range<Int>) -> Bool {
        guard range.count >= 2 else { return false }
        let first = bytes[range.lowerBound]
        guard first >= 0x41 && first <= 0x5A else { return false }
        for idx in (range.lowerBound + 1)..<range.upperBound {
            let b = bytes[idx]
            if b >= 0x61 && b <= 0x7A {
                return true
            }
        }
        return false
    }

    private static func isKeyword(_ bytes: Span<UInt8>, range: Range<Int>, language: SyntaxLanguage) -> Bool {
        let word = asciiWord(bytes, range: range)
        switch language {
        case .swift:
            return swiftKeywords.contains(word)
        case .rust:
            return rustKeywords.contains(word)
        case .c:
            return cKeywords.contains(word)
        case .cpp:
            return cppKeywords.contains(word)
        default:
            return false
        }
    }

    private static func isBuiltinType(_ bytes: Span<UInt8>, range: Range<Int>, language: SyntaxLanguage) -> Bool {
        let word = asciiWord(bytes, range: range)
        switch language {
        case .swift:
            return swiftTypes.contains(word)
        case .rust:
            return rustTypes.contains(word)
        case .c:
            return cTypes.contains(word)
        case .cpp:
            return cppTypes.contains(word)
        default:
            return false
        }
    }

    private static func asciiWord(_ bytes: Span<UInt8>, range: Range<Int>) -> String {
        var buffer: [UInt8] = []
        buffer.reserveCapacity(range.count)
        for idx in range {
            buffer.append(bytes[idx])
        }
        return String(decoding: buffer, as: UTF8.self)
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

    private static func isASCIIDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    private static func isHexDigit(_ b: UInt8) -> Bool {
        isASCIIDigit(b) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
    }

    private static func isIdentStart(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F
    }

    private static func isIdentContinue(_ b: UInt8) -> Bool {
        isIdentStart(b) || isASCIIDigit(b)
    }

    private static func isOperatorByte(_ b: UInt8) -> Bool {
        switch b {
        case 0x21, 0x25, 0x26, 0x2A, 0x2B, 0x2D, 0x2F,
            0x3A, 0x3C, 0x3D, 0x3E, 0x3F, 0x5E, 0x7C, 0x7E:
            return true
        default:
            return false
        }
    }

    private static let swiftKeywords: Set<String> = [
        "actor", "as", "associatedtype", "async", "await", "borrowing", "break", "case", "catch",
        "class", "consuming", "continue", "default", "defer", "deinit", "do", "else", "enum",
        "extension", "fallthrough", "false", "fileprivate", "for", "func", "guard", "if", "import",
        "in", "indirect", "infix", "init", "inout", "internal", "is", "isolated", "let", "macro",
        "mutating", "nil", "nonisolated", "nonmutating", "open", "operator", "override", "package",
        "postfix", "prefix", "private", "protocol", "public", "repeat", "rethrows", "return",
        "self", "sending", "some", "static", "struct", "subscript", "super", "switch", "throw",
        "throws", "true", "try", "typealias", "var", "weak", "where", "while", "any",
    ]

    private static let swiftTypes: Set<String> = [
        "Any", "AnyObject", "Array", "Bool", "Character", "Dictionary", "Double", "Error",
        "Float", "Float16", "Int", "Int8", "Int16", "Int32", "Int64", "Never", "Optional",
        "Range", "Result", "Self", "Sendable", "Set", "Span", "StaticString", "String",
        "Substring", "Task", "UInt", "UInt8", "UInt16", "UInt32", "UInt64", "UTF8Span", "Void",
    ]

    private static let rustKeywords: Set<String> = [
        "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum",
        "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod",
        "move", "mut", "pub", "ref", "return", "self", "static", "struct", "super", "trait",
        "true", "type", "unsafe", "use", "where", "while",
    ]

    private static let rustTypes: Set<String> = [
        "bool", "char", "f32", "f64", "i8", "i16", "i32", "i64", "i128", "isize",
        "str", "u8", "u16", "u32", "u64", "u128", "usize", "Box", "Option", "Result",
        "Self", "String", "Vec", "Arc", "Rc", "Pin", "Slice",
    ]

    private static let cKeywords: Set<String> = [
        "auto", "break", "case", "const", "continue", "default", "do", "else", "enum", "extern",
        "for", "goto", "if", "inline", "register", "restrict", "return", "sizeof", "static",
        "struct", "switch", "typedef", "union", "volatile", "while", "_Alignas", "_Alignof",
        "_Atomic", "_Bool", "_Generic", "_Noreturn", "_Static_assert", "_Thread_local",
        "true", "false", "NULL",
    ]

    private static let cTypes: Set<String> = [
        "void", "char", "short", "int", "long", "float", "double", "signed", "unsigned",
        "bool", "size_t", "ssize_t", "ptrdiff_t", "intptr_t", "uintptr_t",
        "int8_t", "int16_t", "int32_t", "int64_t",
        "uint8_t", "uint16_t", "uint32_t", "uint64_t",
    ]

    private static let cppKeywords: Set<String> = cKeywords.union([
        "alignas", "alignof", "and", "and_eq", "asm", "bitand", "bitor", "catch", "class",
        "co_await", "co_return", "co_yield", "compl", "concept", "consteval", "constexpr",
        "constinit", "const_cast", "decltype", "delete", "dynamic_cast", "explicit", "export",
        "friend", "mutable", "namespace", "new", "noexcept", "not", "not_eq", "nullptr",
        "operator", "or", "or_eq", "private", "protected", "public", "reinterpret_cast",
        "requires", "static_assert", "static_cast", "template", "this", "thread_local",
        "throw", "try", "typeid", "typename", "using", "virtual", "xor", "xor_eq",
        "override", "final",
    ])

    private static let cppTypes: Set<String> = cTypes.union([
        "char8_t", "char16_t", "char32_t", "wchar_t", "string", "string_view",
        "vector", "array", "map", "unordered_map", "set", "optional", "variant", "span",
        "unique_ptr", "shared_ptr", "weak_ptr",
    ])
}
