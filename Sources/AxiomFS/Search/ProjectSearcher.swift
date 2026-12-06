import Darwin
import Dispatch
import Foundation
import Synchronization

public enum ProjectSearchError: Error, Sendable, Equatable {
    case emptyPattern
    case invalidRegex(String)
}

public enum ProjectReplaceError: Error, Sendable, Equatable, LocalizedError {
    case staleResult(String)
    case replacementConflict(path: String, recoveryPath: String)

    public var errorDescription: String? {
        switch self {
        case .staleResult(let path):
            return "Search results for \(path) are stale. Run the search again before replacing."
        case .replacementConflict(let path, let recoveryPath):
            return "Concurrent saves changed \(path). A copy of the displaced file is at \(recoveryPath)."
        }
    }
}

public struct ProjectSearcher: Sendable {
    private static let previewContextBytes = 120
    private static let previewMatchBytes = 240

    private struct SearchAccumulator: Sendable {
        var results: [FileSearchResult?]
        var totalMatches: Int = 0
        var searchedFiles: Int = 0
        var isTruncated: Bool = false

        init(fileCount: Int) {
            self.results = Array(repeating: nil, count: fileCount)
        }
    }

    public static func search(
        query: ProjectSearchQuery,
        in index: ProjectIndex,
        maxFileBytes: Int = 16 * 1024 * 1024,
        cancellation: ProjectScanCancellation? = nil
    ) throws -> ProjectSearchReport {
        try search(query: query, in: index, maxFileBytes: maxFileBytes, cancellation: cancellation) { count, scan in
            let workers = min(count, ProcessInfo.processInfo.activeProcessorCount)
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                var index = worker
                while index < count, cancellation?.isCancelled != true {
                    scan(index)
                    index += workers
                }
            }
        }
    }

    static func search(
        query: ProjectSearchQuery,
        in index: ProjectIndex,
        maxFileBytes: Int = MappedFileScanner.defaultMaxFileBytes,
        cancellation: ProjectScanCancellation? = nil,
        perform: (Int, @Sendable (Int) -> Void) -> Void
    ) throws -> ProjectSearchReport {
        try cancellation?.check()
        guard !query.pattern.isEmpty else {
            throw ProjectSearchError.emptyPattern
        }

        if query.isRegex {
            do {
                _ = try MappedFileScanner.compileRegex(
                    pattern: query.pattern,
                    isCaseSensitive: query.isCaseSensitive
                )
            } catch {
                throw ProjectSearchError.invalidRegex(String(describing: error))
            }
        }

        let files = index.allFiles
        guard !files.isEmpty else {
            return ProjectSearchReport(
                query: query,
                fileResults: [],
                totalMatchCount: 0,
                searchedFileCount: 0,
                isTruncated: false
            )
        }

        let state = Mutex(SearchAccumulator(fileCount: files.count))

        perform(files.count) { idx in
            guard cancellation?.isCancelled != true else { return }
            let shouldSkip = state.withLock { acc -> Bool in
                if acc.totalMatches >= query.maxTotalMatches {
                    acc.isTruncated = true
                    return true
                }
                return false
            }
            if shouldSkip {
                return
            }

            let file = files[idx]
            let outcome = MappedFileScanner.scan(
                file: file,
                query: query,
                maxFileBytes: maxFileBytes,
                cancellation: cancellation
            )

            guard cancellation?.isCancelled != true else { return }
            state.withLock { acc in
                if outcome.wasSearched {
                    acc.searchedFiles += 1
                }
                if outcome.isTruncated {
                    acc.isTruncated = true
                }
                guard !outcome.matches.isEmpty else {
                    return
                }

                let remaining = max(0, query.maxTotalMatches - acc.totalMatches)
                if remaining == 0 {
                    acc.isTruncated = true
                    return
                }

                let acceptedMatches: [SearchMatch]
                if outcome.matches.count > remaining {
                    acceptedMatches = Array(outcome.matches.prefix(remaining))
                    acc.isTruncated = true
                } else {
                    acceptedMatches = outcome.matches
                }

                var result = FileSearchResult(
                    fileURL: file.url,
                    relativePath: file.relativePath,
                    matches: acceptedMatches
                )
                result.snapshot = outcome.snapshot
                acc.results[idx] = result
                acc.totalMatches += acceptedMatches.count
            }
        }

        try cancellation?.check()
        let finalState = state.withLock { $0 }
        let fileResults = finalState.results.compactMap { $0 }

        return ProjectSearchReport(
            query: query,
            fileResults: fileResults,
            totalMatchCount: finalState.totalMatches,
            searchedFileCount: finalState.searchedFiles,
            isTruncated: finalState.isTruncated
        )
    }

    public static func replaceAll(
        query: ProjectSearchQuery,
        replacement: String,
        in index: ProjectIndex,
        maxFileBytes: Int = 16 * 1024 * 1024
    ) throws -> ProjectReplaceReport {
        let report = try search(query: query, in: index, maxFileBytes: maxFileBytes)
        return try replaceAll(in: report, replacement: replacement)
    }

    public static func replaceAll(
        in report: ProjectSearchReport,
        replacement: String
    ) throws -> ProjectReplaceReport {
        try replaceAll(in: report, replacement: replacement, beforePublish: { _ in })
    }

    public static func previewReplacements(
        in report: ProjectSearchReport,
        replacement: String
    ) -> ProjectReplacePreview {
        let replacementPreview = previewPrefix(replacement.utf8, maxBytes: previewMatchBytes)
        var filePreviews: [FileReplacementPreview] = []
        filePreviews.reserveCapacity(report.fileResults.count)

        for result in report.fileResults where !result.matches.isEmpty {
            if let original = matchesSnapshot(for: result, at: result.fileURL) {
                var expandedReplacements: [String] = []
                expandedReplacements.reserveCapacity(result.matches.count)
                var siblingsByLine: [Int: [(match: SearchMatch, replacement: String)]] = [:]
                for match in result.matches {
                    let expanded = report.query.isRegex
                        ? expandRegexReplacement(
                            replacement, captures: match.captures, in: original, maxBytes: previewMatchBytes
                        )
                        : replacementPreview
                    expandedReplacements.append(expanded)
                    siblingsByLine[match.lineNumber, default: []].append((match, expanded))
                }

                var matchPreviews: [SearchMatchReplacementPreview] = []
                matchPreviews.reserveCapacity(result.matches.count)

                for (index, match) in result.matches.enumerated() {
                    let expanded = expandedReplacements[index]
                    let (beforeLine, afterLine) = buildPreviewLines(
                        for: match,
                        replacementText: expanded,
                        siblingMatches: siblingsByLine[match.lineNumber] ?? [(match, expanded)],
                        in: original
                    )
                    matchPreviews.append(
                        SearchMatchReplacementPreview(
                            match: match,
                            beforeLine: beforeLine,
                            afterLine: afterLine,
                            replacementText: expanded
                        )
                    )
                }

                filePreviews.append(
                    FileReplacementPreview(
                        result: result,
                        matches: matchPreviews,
                        isStale: false
                    )
                )
            } else {
                let staleMatches = result.matches.map { match in
                    let context = previewPrefix(
                        match.linePreview.utf8, maxBytes: 2 * previewContextBytes + previewMatchBytes
                    )
                    return SearchMatchReplacementPreview(
                        match: match,
                        beforeLine: context,
                        afterLine: context,
                        replacementText: replacementPreview
                    )
                }
                filePreviews.append(
                    FileReplacementPreview(
                        result: result,
                        matches: staleMatches,
                        isStale: true
                    )
                )
            }
        }

        return ProjectReplacePreview(
            report: report,
            replacement: replacement,
            files: filePreviews
        )
    }

    public static func applyReplacementPreview(
        _ preview: ProjectReplacePreview,
        includedMatchIDs: Set<String>
    ) throws -> ProjectReplaceReport {
        try applyReplacementPreview(preview, includedMatchIDs: includedMatchIDs, beforePublish: { _ in })
    }

    static func applyReplacementPreview(
        _ preview: ProjectReplacePreview,
        includedMatchIDs: Set<String>,
        beforePublish: (URL) throws -> Void
    ) throws -> ProjectReplaceReport {
        var filteredResults: [FileSearchResult] = []
        var totalMatches = 0

        for filePreview in preview.files {
            let selectedMatches = filePreview.result.matches.filter { includedMatchIDs.contains($0.id) }
            guard !selectedMatches.isEmpty else { continue }
            var filtered = FileSearchResult(
                fileURL: filePreview.result.fileURL,
                relativePath: filePreview.result.relativePath,
                matches: selectedMatches
            )
            filtered.snapshot = filePreview.result.snapshot
            filteredResults.append(filtered)
            totalMatches += selectedMatches.count
        }

        guard !filteredResults.isEmpty else {
            return ProjectReplaceReport(modifiedFileCount: 0, replacementCount: 0)
        }

        let filteredReport = ProjectSearchReport(
            query: preview.report.query,
            fileResults: filteredResults,
            totalMatchCount: totalMatches,
            searchedFileCount: preview.report.searchedFileCount,
            isTruncated: preview.report.isTruncated
        )
        return try replaceAll(
            in: filteredReport,
            replacement: preview.replacement,
            beforePublish: beforePublish
        )
    }

    private static func buildPreviewLines(
        for match: SearchMatch,
        replacementText: String,
        siblingMatches: [(match: SearchMatch, replacement: String)],
        in data: Data
    ) -> (before: String, after: String) {
        let count = data.count
        let lineStart = min(max(0, match.lineByteRange.lowerBound), count)
        let lineEnd = min(max(lineStart, match.lineByteRange.upperBound), count)
        let matchStart = min(max(lineStart, match.matchByteRange.lowerBound), count)
        let matchEnd = min(max(matchStart, match.matchByteRange.upperBound), count)

        func scalarBoundary(at offset: Int, limit: Int) -> Int {
            var boundary = offset
            while boundary < min(limit, offset + 3), data[boundary] & 0xC0 == 0x80 {
                boundary += 1
            }
            return boundary
        }

        let start = scalarBoundary(at: max(lineStart, matchStart - previewContextBytes), limit: matchStart)
        let suffixLimit = min(count, matchEnd + previewContextBytes)
        var end = matchEnd
        while end < suffixLimit && data[end] != 0x0A {
            end += 1
        }
        let endsAtCRLF = end + 1 < count && data[end] == 0x0D && data[end + 1] == 0x0A
        let hasMoreSuffix = end == suffixLimit && end < count
            && (end < lineEnd || (data[end] != 0x0A && !endsAtCRLF))
        if end > matchEnd && data[end - 1] == 0x0D && !hasMoreSuffix {
            end -= 1
        }
        end = scalarBoundary(at: end, limit: count)
        let matchPreviewEnd = scalarBoundary(at: min(matchEnd, matchStart + previewMatchBytes), limit: matchEnd)

        let prefix = (start > lineStart ? "…" : "") + String(decoding: data[start..<matchStart], as: UTF8.self)
        let suffix = String(decoding: data[matchEnd..<end], as: UTF8.self) + (hasMoreSuffix ? "…" : "")
        let before = String(decoding: data[matchStart..<matchPreviewEnd], as: UTF8.self)
            + (matchPreviewEnd < matchEnd ? "…" : "")
        let beforeLine = prefix + before + suffix

        let windowSiblings = siblingMatches.filter { entry in
            let lower = entry.match.matchByteRange.lowerBound
            let upper = entry.match.matchByteRange.upperBound
            return lower >= start && upper <= end && lower <= upper
        }
        if windowSiblings.count <= 1 {
            return (beforeLine, prefix + replacementText + suffix)
        }

        var combinedAfter = start > lineStart ? "…" : ""
        var cursor = start
        for entry in windowSiblings {
            let lower = entry.match.matchByteRange.lowerBound
            let upper = entry.match.matchByteRange.upperBound
            guard lower >= cursor else { continue }
            combinedAfter.append(String(decoding: data[cursor..<lower], as: UTF8.self))
            combinedAfter.append(entry.replacement)
            cursor = upper
        }
        combinedAfter.append(String(decoding: data[cursor..<end], as: UTF8.self))
        if hasMoreSuffix {
            combinedAfter.append("…")
        }
        let maxAfterBytes = 2 * previewContextBytes + previewMatchBytes
        let boundedAfter = combinedAfter.utf8.count > maxAfterBytes
            ? previewPrefix(combinedAfter.utf8, maxBytes: maxAfterBytes)
            : combinedAfter
        return (beforeLine, boundedAfter)
    }

    private static func previewPrefix<Bytes: Collection>(_ bytes: Bytes, maxBytes: Int) -> String
    where Bytes.Element == UInt8 {
        var output = ""
        _ = appendPreviewPrefix(bytes, maxBytes: maxBytes, to: &output)
        return output
    }

    private static func appendPreviewPrefix<Bytes: Collection>(
        _ bytes: Bytes, maxBytes: Int, to output: inout String
    ) -> Bool where Bytes.Element == UInt8 {
        var prefix = bytes.prefix(maxBytes)
        let truncated = prefix.endIndex != bytes.endIndex
        if truncated {
            while !prefix.isEmpty && bytes[prefix.endIndex] & 0xC0 == 0x80 {
                prefix = prefix.dropLast()
            }
        }
        output.append(String(decoding: prefix, as: UTF8.self))
        if truncated { output.append("…") }
        return truncated
    }

    static func replaceAll(
        in report: ProjectSearchReport,
        replacement: String,
        beforePublish: (URL) throws -> Void
    ) throws -> ProjectReplaceReport {
        for result in report.fileResults {
            _ = try verifiedSnapshot(for: result)
        }

        let literalReplacement = Data(replacement.utf8)
        var modifiedFileCount = 0
        var replacementCount = 0

        for result in report.fileResults where !result.matches.isEmpty {
            let original = try verifiedSnapshot(for: result)
            var updated = original
            var lastLowerBound = original.count
            for match in result.matches.reversed() {
                let range = match.matchByteRange
                guard range.lowerBound >= 0, range.upperBound <= lastLowerBound else {
                    throw ProjectReplaceError.staleResult(result.relativePath)
                }

                if report.query.isRegex {
                    let expanded = expandRegexReplacement(replacement, captures: match.captures, in: original)
                    updated.replaceSubrange(range, with: expanded.utf8)
                } else {
                    updated.replaceSubrange(range, with: literalReplacement)
                }
                lastLowerBound = range.lowerBound
            }

            try publishReplacement(updated, for: result, beforePublish: beforePublish)
            modifiedFileCount += 1
            replacementCount += result.matches.count
        }

        return ProjectReplaceReport(modifiedFileCount: modifiedFileCount, replacementCount: replacementCount)
    }

    private static func publishReplacement(
        _ updated: Data,
        for result: FileSearchResult,
        beforePublish: (URL) throws -> Void
    ) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var outcome: Result<Void, Error>?
        coordinator.coordinate(writingItemAt: result.fileURL, options: .forReplacing, error: &coordinationError) { url in
            outcome = Result {
                try exchangeReplacement(updated, at: url, for: result, beforePublish: beforePublish)
            }
        }
        if let coordinationError { throw coordinationError }
        try outcome?.get()
    }

    private static func exchangeReplacement(
        _ updated: Data,
        at url: URL,
        for result: FileSearchResult,
        beforePublish: (URL) throws -> Void
    ) throws {
        let staged = url.deletingLastPathComponent().appending(path: ".axiom-replace-\(UUID().uuidString)")
        let stale = ProjectReplaceError.staleResult(result.relativePath)
        let conflict = ProjectReplaceError.replacementConflict(path: result.relativePath, recoveryPath: staged.path)
        try updated.write(to: staged, options: .withoutOverwriting)
        var keepStaged = false
        defer {
            if !keepStaged { try? FileManager.default.removeItem(at: staged) }
        }

        var originalInfo = stat()
        var replacementInfo = stat()
        guard lstat(url.path, &originalInfo) == 0,
              lstat(staged.path, &replacementInfo) == 0
        else { throw stale }

        if (originalInfo.st_mode & S_IFMT) == S_IFREG {
            let flags = copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW_SRC)
            guard copyfile(url.path, staged.path, nil, flags) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            let timestamps = [
                timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                timespec(tv_sec: 0, tv_nsec: Int(UTIME_NOW)),
            ]
            guard utimensat(AT_FDCWD, staged.path, timestamps, 0) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        guard matchesSnapshot(for: result, at: url) != nil else { throw stale }
        try beforePublish(url)
        guard renamex_np(staged.path, url.path, UInt32(RENAME_SWAP)) == 0 else {
            let code = errno
            if code == ENOENT { throw stale }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }

        if isSameFile(at: staged, as: originalInfo), matchesSnapshot(for: result, at: staged) != nil { return }

        keepStaged = true
        guard isSameFile(at: url, as: replacementInfo),
              renamex_np(staged.path, url.path, UInt32(RENAME_SWAP)) == 0,
              isSameFile(at: staged, as: replacementInfo),
              MappedFileScanner.readSnapshot(at: staged, maxFileBytes: updated.count) == updated
        else { throw conflict }
        keepStaged = false
        throw stale
    }

    private static func isSameFile(at url: URL, as expected: stat) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_dev == expected.st_dev && info.st_ino == expected.st_ino
    }

    private static func verifiedSnapshot(for result: FileSearchResult) throws -> Data {
        guard let data = matchesSnapshot(for: result, at: result.fileURL) else {
            throw ProjectReplaceError.staleResult(result.relativePath)
        }
        return data
    }

    private static func matchesSnapshot(for result: FileSearchResult, at url: URL) -> Data? {
        guard let snapshot = result.snapshot,
              let data = MappedFileScanner.readSnapshot(at: url, maxFileBytes: snapshot.byteCount),
              SearchSnapshot(data) == snapshot
        else { return nil }
        return data
    }

    private static func expandRegexReplacement(
        _ template: String,
        captures: [SearchCapture],
        in data: Data,
        maxBytes: Int? = nil
    ) -> String {
        var output = ""
        var truncated = false

        func append<Bytes: Collection>(_ bytes: Bytes) where Bytes.Element == UInt8 {
            if let maxBytes {
                truncated = appendPreviewPrefix(bytes, maxBytes: maxBytes - output.utf8.count, to: &output)
            } else {
                output.append(String(decoding: bytes, as: UTF8.self))
            }
        }

        var index = template.startIndex
        while index < template.endIndex, !truncated {
            let ch = template[index]
            if ch != "$" {
                append(String(ch).utf8)
                index = template.index(after: index)
                continue
            }

            let nextIndex = template.index(after: index)
            guard nextIndex < template.endIndex else {
                append("$".utf8)
                break
            }

            let nextChar = template[nextIndex]
            if nextChar == "$" {
                append("$".utf8)
                index = template.index(after: nextIndex)
            } else if nextChar == "{" {
                let tokenStart = template.index(after: nextIndex)
                if let closeBrace = template[tokenStart...].firstIndex(of: "}") {
                    let token = String(template[tokenStart..<closeBrace])
                    if let groupIndex = Int(token), groupIndex >= 0, groupIndex < captures.count {
                        if let range = captures[groupIndex].byteRange {
                            append(data[range])
                        }
                    } else if let range = captures.first(where: { $0.name == token })?.byteRange {
                        append(data[range])
                    }
                    index = template.index(after: closeBrace)
                } else {
                    append("$".utf8)
                    index = nextIndex
                }
            } else if let firstDigit = nextChar.wholeNumberValue, nextChar.isASCII {
                var groupIndex = firstDigit
                var scan = template.index(after: nextIndex)
                while scan < template.endIndex,
                      template[scan].isASCII,
                      let digit = template[scan].wholeNumberValue {
                    let candidate = groupIndex * 10 + digit
                    if candidate < captures.count {
                        groupIndex = candidate
                        scan = template.index(after: scan)
                    } else {
                        break
                    }
                }
                if groupIndex < captures.count, let range = captures[groupIndex].byteRange {
                    append(data[range])
                }
                index = scan
            } else {
                append("$".utf8)
                index = nextIndex
            }
        }

        return output
    }
}
