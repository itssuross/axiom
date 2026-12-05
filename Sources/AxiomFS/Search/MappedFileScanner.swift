import Darwin
import Foundation

struct MappedScanOutcome: Sendable {
    let matches: [SearchMatch]
    let wasSearched: Bool
    let isTruncated: Bool
}

struct MappedFileScanner: Sendable {
    static let defaultMaxFileBytes = 16 * 1024 * 1024
    private static let binaryProbeLimit = 8192

    static func scan(
        file: FileNode,
        query: ProjectSearchQuery,
        maxFileBytes: Int = defaultMaxFileBytes,
        maxMatches: Int? = nil
    ) -> MappedScanOutcome {
        guard !query.pattern.isEmpty else {
            return MappedScanOutcome(matches: [], wasSearched: false, isTruncated: false)
        }

        let matchLimit = min(query.maxMatchesPerFile, maxMatches ?? query.maxMatchesPerFile)
        guard matchLimit > 0 else {
            return MappedScanOutcome(matches: [], wasSearched: false, isTruncated: false)
        }

        let fd = open(file.url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            return MappedScanOutcome(matches: [], wasSearched: false, isTruncated: false)
        }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            close(fd)
            return MappedScanOutcome(matches: [], wasSearched: false, isTruncated: false)
        }

        guard (st.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            return MappedScanOutcome(matches: [], wasSearched: false, isTruncated: false)
        }

        if st.st_size <= 0 {
            close(fd)
            return MappedScanOutcome(matches: [], wasSearched: true, isTruncated: false)
        }

        guard st.st_size <= Int64(maxFileBytes) else {
            close(fd)
            return MappedScanOutcome(matches: [], wasSearched: false, isTruncated: false)
        }

        let size = Int(st.st_size)
        // fd may be closed immediately after mmap; the mapping remains valid until munmap.
        let mapped = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0)
        close(fd)

        guard let mapped, mapped != MAP_FAILED else {
            return MappedScanOutcome(matches: [], wasSearched: false, isTruncated: false)
        }
        defer { munmap(mapped, size) }

        let rawBuffer = UnsafeRawBufferPointer(start: mapped, count: size)
        if containsBinaryNull(rawBuffer) {
            return MappedScanOutcome(matches: [], wasSearched: false, isTruncated: false)
        }

        let bytes = rawBuffer.bindMemory(to: UInt8.self)
        if query.isRegex {
            return scanRegex(file: file, bytes: bytes, query: query, matchLimit: matchLimit)
        } else {
            return scanLiteral(file: file, bytes: bytes, query: query, matchLimit: matchLimit)
        }
    }

    private static func containsBinaryNull(_ buffer: UnsafeRawBufferPointer) -> Bool {
        let probeLength = min(buffer.count, binaryProbeLimit)
        guard probeLength > 0, let baseAddress = buffer.baseAddress else { return false }
        return memchr(baseAddress, 0, probeLength) != nil
    }

    private static func scanLiteral(
        file: FileNode,
        bytes: UnsafeBufferPointer<UInt8>,
        query: ProjectSearchQuery,
        matchLimit: Int
    ) -> MappedScanOutcome {
        let patternBytes = Array(query.pattern.utf8)
        let isASCIIPattern = patternBytes.allSatisfy { $0 < 0x80 }

        if isASCIIPattern || query.isCaseSensitive {
            return scanLiteralBytes(
                file: file,
                bytes: bytes,
                patternBytes: patternBytes,
                isCaseSensitive: query.isCaseSensitive,
                isWholeWord: query.isWholeWord,
                matchLimit: matchLimit
            )
        }

        return scanUnicodeCaseInsensitiveLiteral(
            file: file,
            bytes: bytes,
            query: query,
            matchLimit: matchLimit
        )
    }

    private static func scanLiteralBytes(
        file: FileNode,
        bytes: UnsafeBufferPointer<UInt8>,
        patternBytes: [UInt8],
        isCaseSensitive: Bool,
        isWholeWord: Bool,
        matchLimit: Int
    ) -> MappedScanOutcome {
        let count = bytes.count
        let needleLength = patternBytes.count
        guard needleLength > 0, needleLength <= count, let baseAddress = bytes.baseAddress else {
            return MappedScanOutcome(matches: [], wasSearched: true, isTruncated: false)
        }

        let needle: [UInt8] = isCaseSensitive
            ? patternBytes
            : patternBytes.map(asciiLower)
        let firstByte = needle[0]
        let maxStart = count - needleLength

        var matches: [SearchMatch] = []
        var lineTracker = LineTracker(bytes: bytes)
        var pos = 0
        var truncated = false

        while pos <= maxStart {
            if isCaseSensitive {
                let remaining = maxStart - pos + 1
                guard let hit = memchr(baseAddress.advanced(by: pos), Int32(firstByte), remaining) else {
                    break
                }
                pos = baseAddress.distance(to: hit.assumingMemoryBound(to: UInt8.self))
            } else {
                while pos <= maxStart && asciiLower(bytes[pos]) != firstByte {
                    pos += 1
                }
                if pos > maxStart {
                    break
                }
            }

            var matched = true
            var j = 1
            if isCaseSensitive {
                while j < needleLength {
                    if bytes[pos + j] != needle[j] {
                        matched = false
                        break
                    }
                    j += 1
                }
            } else {
                while j < needleLength {
                    if asciiLower(bytes[pos + j]) != needle[j] {
                        matched = false
                        break
                    }
                    j += 1
                }
            }

            let matchEnd = pos + needleLength
            if matched,
               isUTF8ScalarBoundary(bytes, at: pos),
               isUTF8ScalarBoundary(bytes, at: matchEnd),
               (!isWholeWord || isWholeWordBoundary(bytes, start: pos, end: matchEnd)) {
                if matches.count >= matchLimit {
                    truncated = true
                    break
                }
                matches.append(
                    lineTracker.makeMatch(
                        file: file,
                        matchStart: pos,
                        matchEnd: matchEnd
                    )
                )
                pos = matchEnd
            } else {
                pos += 1
            }
        }

        return MappedScanOutcome(matches: matches, wasSearched: true, isTruncated: truncated)
    }

    private static func scanUnicodeCaseInsensitiveLiteral(
        file: FileNode,
        bytes: UnsafeBufferPointer<UInt8>,
        query: ProjectSearchQuery,
        matchLimit: Int
    ) -> MappedScanOutcome {
        guard let content = String(bytes: bytes, encoding: .utf8) else {
            return MappedScanOutcome(matches: [], wasSearched: true, isTruncated: false)
        }

        var matches: [SearchMatch] = []
        var lineTracker = LineTracker(bytes: bytes)
        var searchStart = content.startIndex
        var truncated = false

        while searchStart < content.endIndex,
              let range = content.range(
                  of: query.pattern,
                  options: [.caseInsensitive, .literal],
                  range: searchStart..<content.endIndex
              ) {
            let matchStart = content.utf8.distance(from: content.startIndex, to: range.lowerBound)
            let matchEnd = content.utf8.distance(from: content.startIndex, to: range.upperBound)

            if !query.isWholeWord || isWholeWordBoundary(bytes, start: matchStart, end: matchEnd) {
                if matches.count >= matchLimit {
                    truncated = true
                    break
                }
                matches.append(
                    lineTracker.makeMatch(
                        file: file,
                        matchStart: matchStart,
                        matchEnd: matchEnd
                    )
                )
                searchStart = range.upperBound > range.lowerBound
                    ? range.upperBound
                    : content.unicodeScalars.index(after: range.lowerBound)
            } else {
                searchStart = content.unicodeScalars.index(after: range.lowerBound)
            }
        }

        return MappedScanOutcome(matches: matches, wasSearched: true, isTruncated: truncated)
    }

    private static func scanRegex(
        file: FileNode,
        bytes: UnsafeBufferPointer<UInt8>,
        query: ProjectSearchQuery,
        matchLimit: Int
    ) -> MappedScanOutcome {
        guard let content = String(bytes: bytes, encoding: .utf8),
              let regex = try? compileRegex(pattern: query.pattern, isCaseSensitive: query.isCaseSensitive) else {
            return MappedScanOutcome(matches: [], wasSearched: true, isTruncated: false)
        }

        var matches: [SearchMatch] = []
        var lineTracker = LineTracker(bytes: bytes)
        var searchStart = content.startIndex
        var truncated = false

        while searchStart <= content.endIndex,
              let match = content[searchStart...].firstMatch(of: regex) {
            let range = match.range
            let matchStart = content.utf8.distance(from: content.startIndex, to: range.lowerBound)
            let matchEnd = content.utf8.distance(from: content.startIndex, to: range.upperBound)

            if !query.isWholeWord || isWholeWordBoundary(bytes, start: matchStart, end: matchEnd) {
                if matches.count >= matchLimit {
                    truncated = true
                    break
                }
                matches.append(
                    lineTracker.makeMatch(
                        file: file,
                        matchStart: matchStart,
                        matchEnd: matchEnd
                    )
                )
                if range.upperBound > range.lowerBound {
                    searchStart = range.upperBound
                } else if range.lowerBound < content.endIndex {
                    searchStart = content.unicodeScalars.index(after: range.lowerBound)
                } else {
                    break
                }
            } else if range.lowerBound < content.endIndex {
                searchStart = content.unicodeScalars.index(after: range.lowerBound)
            } else {
                break
            }
        }

        return MappedScanOutcome(matches: matches, wasSearched: true, isTruncated: truncated)
    }

    static func compileRegex(
        pattern: String,
        isCaseSensitive: Bool
    ) throws -> Regex<AnyRegexOutput> {
        var regex = try Regex(pattern).anchorsMatchLineEndings()
        if !isCaseSensitive {
            regex = regex.ignoresCase()
        }
        return regex
    }

    private struct LineTracker {
        let bytes: UnsafeBufferPointer<UInt8>
        private var scannedOffset: Int = 0
        private var lineNumber: Int = 1
        private var lineStart: Int = 0
        private var cachedLineStart: Int = -1
        private var cachedLineEnd: Int = -1
        private var cachedPreview: String = ""

        init(bytes: UnsafeBufferPointer<UInt8>) {
            self.bytes = bytes
        }

        mutating func makeMatch(
            file: FileNode,
            matchStart: Int,
            matchEnd: Int
        ) -> SearchMatch {
            while scannedOffset < matchStart {
                if bytes[scannedOffset] == 0x0A {
                    lineNumber += 1
                    lineStart = scannedOffset + 1
                }
                scannedOffset += 1
            }

            let lineEnd: Int
            let preview: String
            if cachedLineStart == lineStart {
                lineEnd = cachedLineEnd
                preview = cachedPreview
            } else {
                var end = matchStart
                while end < bytes.count && bytes[end] != 0x0A {
                    end += 1
                }
                let trimmedEnd = (end > lineStart && bytes[end - 1] == 0x0D) ? (end - 1) : end
                lineEnd = trimmedEnd
                preview = String(decoding: bytes[lineStart..<trimmedEnd], as: UTF8.self)
                cachedLineStart = lineStart
                cachedLineEnd = trimmedEnd
                cachedPreview = preview
            }

            let column = utf8ScalarCount(bytes, from: lineStart, to: matchStart) + 1
            return SearchMatch(
                fileURL: file.url,
                relativePath: file.relativePath,
                lineNumber: lineNumber,
                column: column,
                lineByteRange: lineStart..<lineEnd,
                matchByteRange: matchStart..<matchEnd,
                linePreview: preview
            )
        }
    }

    @inline(__always)
    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
    }

    // In UTF-8, continuation bytes have top two bits 10 (0x80...0xBF).
    @inline(__always)
    private static func isUTF8ScalarBoundary(_ bytes: UnsafeBufferPointer<UInt8>, at offset: Int) -> Bool {
        offset == 0 || offset == bytes.count || (bytes[offset] & 0xC0) != 0x80
    }

    private static func utf8ScalarCount(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) -> Int {
        var count = 0
        var i = start
        while i < end {
            if (bytes[i] & 0xC0) != 0x80 {
                count += 1
            }
            i += 1
        }
        return count
    }

    private static func isWholeWordBoundary(
        _ bytes: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int
    ) -> Bool {
        if start > 0, let prev = scalarBefore(bytes, offset: start), isWordScalar(prev) {
            return false
        }
        if end < bytes.count, let next = scalarAt(bytes, offset: end), isWordScalar(next) {
            return false
        }
        return true
    }

    private static func isWordScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if v < 0x80 {
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || v == 0x5F
                || (v >= 0x61 && v <= 0x7A)
        }
        return scalar.properties.isAlphabetic || scalar.properties.isXIDContinue
    }

    private static func scalarBefore(_ bytes: UnsafeBufferPointer<UInt8>, offset: Int) -> UnicodeScalar? {
        let lastByte = bytes[offset - 1]
        if lastByte < 0x80 {
            return UnicodeScalar(lastByte)
        }
        var start = offset - 1
        let lowerBound = max(0, offset - 4)
        while start > lowerBound && (bytes[start] & 0xC0) == 0x80 {
            start -= 1
        }
        return decodeScalar(bytes, from: start, end: offset)
    }

    private static func scalarAt(_ bytes: UnsafeBufferPointer<UInt8>, offset: Int) -> UnicodeScalar? {
        let firstByte = bytes[offset]
        if firstByte < 0x80 {
            return UnicodeScalar(firstByte)
        }
        let end = min(bytes.count, offset + 4)
        return decodeScalar(bytes, from: offset, end: end)
    }

    private static func decodeScalar(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        end: Int
    ) -> UnicodeScalar? {
        var decoder = UTF8()
        var iterator = bytes[start..<end].makeIterator()
        switch decoder.decode(&iterator) {
        case .scalarValue(let scalar):
            return scalar
        case .emptyInput, .error:
            return nil
        }
    }
}
