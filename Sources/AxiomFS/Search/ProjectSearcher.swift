import Dispatch
import Foundation
import Synchronization

public enum ProjectSearchError: Error, Sendable, Equatable {
    case emptyPattern
    case invalidRegex(String)
}

public struct ProjectSearcher: Sendable {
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
        maxFileBytes: Int = 16 * 1024 * 1024
    ) throws -> ProjectSearchReport {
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

        DispatchQueue.concurrentPerform(iterations: files.count) { idx in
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
                maxFileBytes: maxFileBytes
            )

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

                acc.results[idx] = FileSearchResult(
                    fileURL: file.url,
                    relativePath: file.relativePath,
                    matches: acceptedMatches
                )
                acc.totalMatches += acceptedMatches.count
            }
        }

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
        guard !report.fileResults.isEmpty else {
            return ProjectReplaceReport(modifiedFileCount: 0, replacementCount: 0)
        }

        let compiledRegex: Regex<AnyRegexOutput>? = query.isRegex
            ? try MappedFileScanner.compileRegex(
                pattern: query.pattern,
                isCaseSensitive: query.isCaseSensitive
            )
            : nil
        let literalReplacementData = Data(replacement.utf8)

        var modifiedFileCount = 0
        var totalReplacementCount = 0

        for fileResult in report.fileResults {
            var data = try Data(contentsOf: fileResult.fileURL)
            let originalContent: String? = compiledRegex != nil
                ? String(bytes: data, encoding: .utf8)
                : nil

            var lastLowerBound = data.count
            var fileReplacements = 0

            for match in fileResult.matches.reversed() {
                let range = match.matchByteRange
                guard range.lowerBound >= 0,
                      range.upperBound <= lastLowerBound else {
                    continue
                }

                if let regex = compiledRegex, let content = originalContent {
                    let startIdx = content.utf8.index(content.startIndex, offsetBy: range.lowerBound)
                    let endIdx = content.utf8.index(content.startIndex, offsetBy: range.upperBound)
                    let expanded: String
                    if let regexMatch = content[startIdx..<endIdx].wholeMatch(of: regex)
                        ?? content[startIdx...].firstMatch(of: regex) {
                        expanded = expandRegexReplacement(replacement, match: regexMatch)
                    } else {
                        expanded = replacement
                    }
                    data.replaceSubrange(range, with: Data(expanded.utf8))
                } else {
                    data.replaceSubrange(range, with: literalReplacementData)
                }

                lastLowerBound = range.lowerBound
                fileReplacements += 1
            }

            if fileReplacements > 0 {
                try data.write(to: fileResult.fileURL, options: .atomic)
                modifiedFileCount += 1
                totalReplacementCount += fileReplacements
            }
        }

        return ProjectReplaceReport(
            modifiedFileCount: modifiedFileCount,
            replacementCount: totalReplacementCount
        )
    }

    private static func expandRegexReplacement(
        _ template: String,
        match: Regex<AnyRegexOutput>.Match
    ) -> String {
        var output = ""
        output.reserveCapacity(template.count)

        var index = template.startIndex
        while index < template.endIndex {
            let ch = template[index]
            if ch != "$" {
                output.append(ch)
                index = template.index(after: index)
                continue
            }

            let nextIndex = template.index(after: index)
            guard nextIndex < template.endIndex else {
                output.append("$")
                break
            }

            let nextChar = template[nextIndex]
            if nextChar == "$" {
                output.append("$")
                index = template.index(after: nextIndex)
            } else if nextChar == "{" {
                let tokenStart = template.index(after: nextIndex)
                if let closeBrace = template[tokenStart...].firstIndex(of: "}") {
                    let token = String(template[tokenStart..<closeBrace])
                    if let groupIndex = Int(token), groupIndex >= 0, groupIndex < match.output.count {
                        if let sub = match.output[groupIndex].substring {
                            output.append(contentsOf: sub)
                        }
                    } else if let named = match.output[token]?.substring {
                        output.append(contentsOf: named)
                    }
                    index = template.index(after: closeBrace)
                } else {
                    output.append("$")
                    index = nextIndex
                }
            } else if let firstDigit = nextChar.wholeNumberValue, nextChar.isASCII {
                var groupIndex = firstDigit
                var scan = template.index(after: nextIndex)
                while scan < template.endIndex,
                      template[scan].isASCII,
                      let digit = template[scan].wholeNumberValue {
                    let candidate = groupIndex * 10 + digit
                    if candidate < match.output.count {
                        groupIndex = candidate
                        scan = template.index(after: scan)
                    } else {
                        break
                    }
                }
                if groupIndex < match.output.count, let sub = match.output[groupIndex].substring {
                    output.append(contentsOf: sub)
                }
                index = scan
            } else {
                output.append("$")
                index = nextIndex
            }
        }

        return output
    }
}
