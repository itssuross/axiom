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
