import Foundation

public enum GitFileStatus: String, Sendable, Equatable, Hashable {
    case modified = "M"
    case added = "A"
    case deleted = "D"
    case renamed = "R"
    case copied = "C"
    case untracked = "?"
    case conflicted = "U"

    public var badgeText: String {
        rawValue
    }
}

public enum GitLineStatus: Sendable, Equatable, Hashable {
    case added
    case modified
    case deletedBelow
    case deletedAbove
}

public struct GitRepositoryStatus: Sendable, Equatable {
    public let repositoryRoot: URL
    public let branchName: String?
    public let fileStatuses: [String: GitFileStatus]

    public init(
        repositoryRoot: URL,
        branchName: String?,
        fileStatuses: [String: GitFileStatus]
    ) {
        self.repositoryRoot = repositoryRoot
        self.branchName = branchName
        self.fileStatuses = fileStatuses
    }

    public func status(forRelativePath relativePath: String, isDirectory: Bool) -> GitFileStatus? {
        let normalized = Self.normalizePath(relativePath)
        if !isDirectory {
            return fileStatuses[normalized]
        }

        if normalized.isEmpty {
            return fileStatuses.isEmpty ? nil : .modified
        }

        let prefix = normalized + "/"
        for path in fileStatuses.keys where path.hasPrefix(prefix) {
            return .modified
        }
        return nil
    }

    private static func normalizePath(_ path: String) -> String {
        var trimmed = path
        while trimmed.hasPrefix("/") {
            trimmed.removeFirst()
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }
}


public struct GitDiffHunk: Sendable, Equatable {
    public let oldStart: Int
    public let oldCount: Int
    public let newStart: Int
    public let newCount: Int
    public let header: String
    public let lines: [String]
    let fileHeader: [String]

    public var markerLines: Range<Int> {
        let start = max(0, newStart - 1)
        return start..<(start + max(1, newCount))
    }

    public var preview: String { ([header] + lines).joined(separator: "\n") }

    public var oldText: String { text(for: "-") }
    public var newText: String { text(for: "+") }

    private func text(for side: Character) -> String {
        var result = ""
        var previousIncluded = false
        for line in lines {
            if line.hasPrefix("\\") {
                if previousIncluded, result.utf8.last == 10 {
                    result = String(decoding: result.utf8.dropLast(), as: UTF8.self)
                }
                continue
            }
            previousIncluded = line.first == side || line.first == " "
            if previousIncluded { result += line.dropFirst() + "\n" }
        }
        return result
    }

    func patch(reverse: Bool) -> String {
        let oldLine = reverse ? newStart + (newCount == 0 ? 1 : oldCount == 0 ? -1 : 0) : oldStart
        let newLine = reverse ? newStart : oldStart + (oldCount == 0 ? 1 : newCount == 0 ? -1 : 0)
        let range = "@@ -\(oldLine),\(oldCount) +\(newLine),\(newCount) @@"
        return (fileHeader + [range] + lines + [""]).joined(separator: "\n")
    }
}
