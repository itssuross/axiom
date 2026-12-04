import Foundation

public enum FileNodeKind: Sendable, Equatable, Hashable {
    case file
    case directory
    case symlink
}

public struct FileNode: Sendable, Equatable, Identifiable {
    public var id: String { relativePath }
    public let name: String
    public let relativePath: String
    public let url: URL
    public let kind: FileNodeKind
    public let children: [FileNode]

    public init(
        name: String,
        relativePath: String,
        url: URL,
        kind: FileNodeKind,
        children: [FileNode] = []
    ) {
        self.name = name
        self.relativePath = relativePath
        self.url = url
        self.kind = kind
        self.children = children
    }

    public static func sortOrder(_ lhs: FileNode, _ rhs: FileNode) -> Bool {
        let lhsIsDir = lhs.kind == .directory
        let rhsIsDir = rhs.kind == .directory
        if lhsIsDir != rhsIsDir {
            return lhsIsDir
        }
        switch lhs.name.localizedStandardCompare(rhs.name) {
        case .orderedAscending:
            return true
        case .orderedDescending:
            return false
        case .orderedSame:
            return lhs.name < rhs.name
        }
    }
}

public struct ProjectIndex: Sendable, Equatable {
    public let rootURL: URL
    public let rootNode: FileNode
    public let allFiles: [FileNode]

    public init(rootURL: URL, rootNode: FileNode, allFiles: [FileNode]) {
        self.rootURL = rootURL
        self.rootNode = rootNode
        self.allFiles = allFiles
    }
}
