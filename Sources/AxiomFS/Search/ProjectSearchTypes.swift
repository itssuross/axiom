import CryptoKit
import Foundation

public struct ProjectSearchQuery: Sendable, Equatable {
    public let pattern: String
    public let isCaseSensitive: Bool
    public let isWholeWord: Bool
    public let isRegex: Bool
    public let maxMatchesPerFile: Int
    public let maxTotalMatches: Int

    public init(
        pattern: String,
        isCaseSensitive: Bool = false,
        isWholeWord: Bool = false,
        isRegex: Bool = false,
        maxMatchesPerFile: Int = 500,
        maxTotalMatches: Int = 10_000
    ) {
        self.pattern = pattern
        self.isCaseSensitive = isCaseSensitive
        self.isWholeWord = isWholeWord
        self.isRegex = isRegex
        self.maxMatchesPerFile = maxMatchesPerFile
        self.maxTotalMatches = maxTotalMatches
    }
}

struct SearchCapture: Sendable, Equatable {
    let name: String?
    let byteRange: Range<Int>?
}

struct SearchSnapshot: Sendable, Equatable {
    let byteCount: Int
    let digest: SHA256.Digest

    init(_ data: Data) {
        byteCount = data.count
        digest = SHA256.hash(data: data)
    }
}

public struct SearchMatch: Sendable, Equatable, Identifiable {
    public var id: String { "\(relativePath):\(lineNumber):\(column)" }
    public let fileURL: URL
    public let relativePath: String
    public let lineNumber: Int
    public let column: Int
    public let lineByteRange: Range<Int>
    public let matchByteRange: Range<Int>
    public let linePreview: String
    var captures: [SearchCapture] = []

    public init(
        fileURL: URL,
        relativePath: String,
        lineNumber: Int,
        column: Int,
        lineByteRange: Range<Int>,
        matchByteRange: Range<Int>,
        linePreview: String
    ) {
        self.fileURL = fileURL
        self.relativePath = relativePath
        self.lineNumber = lineNumber
        self.column = column
        self.lineByteRange = lineByteRange
        self.matchByteRange = matchByteRange
        self.linePreview = linePreview
    }
}

public struct FileSearchResult: Sendable, Equatable, Identifiable {
    public var id: String { relativePath }
    public let fileURL: URL
    public let relativePath: String
    public let matches: [SearchMatch]
    var snapshot: SearchSnapshot?

    public init(
        fileURL: URL,
        relativePath: String,
        matches: [SearchMatch]
    ) {
        self.fileURL = fileURL
        self.relativePath = relativePath
        self.matches = matches
    }
}

public struct ProjectSearchReport: Sendable, Equatable {
    public let query: ProjectSearchQuery
    public let fileResults: [FileSearchResult]
    public let totalMatchCount: Int
    public let searchedFileCount: Int
    public let isTruncated: Bool

    public init(
        query: ProjectSearchQuery,
        fileResults: [FileSearchResult],
        totalMatchCount: Int,
        searchedFileCount: Int,
        isTruncated: Bool
    ) {
        self.query = query
        self.fileResults = fileResults
        self.totalMatchCount = totalMatchCount
        self.searchedFileCount = searchedFileCount
        self.isTruncated = isTruncated
    }
}

public struct ProjectReplaceReport: Sendable, Equatable {
    public let modifiedFileCount: Int
    public let replacementCount: Int

    public init(modifiedFileCount: Int, replacementCount: Int) {
        self.modifiedFileCount = modifiedFileCount
        self.replacementCount = replacementCount
    }
}
