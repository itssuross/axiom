import Darwin
import Foundation

public enum WorkspaceFileOperationError: Error, Sendable, Equatable, LocalizedError {
    case invalidName
    case outsideWorkspaceRoot
    case alreadyExists
    case notFound

    public var errorDescription: String? {
        switch self {
        case .invalidName:
            return "The item name is invalid."
        case .outsideWorkspaceRoot:
            return "The target path is outside the workspace root."
        case .alreadyExists:
            return "An item with that name already exists."
        case .notFound:
            return "The target file or folder could not be found."
        }
    }
}

public struct WorkspaceFileOperations: Sendable {
    public static func createFile(
        named name: String,
        in directoryURL: URL,
        workspaceRoot: URL
    ) throws -> URL {
        try validateItemName(name)
        let standardizedDir = directoryURL.standardizedFileURL
        try validateDirectoryInsideWorkspace(standardizedDir, workspaceRoot: workspaceRoot)

        let targetURL = standardizedDir.appendingPathComponent(name, isDirectory: false).standardizedFileURL
        try validatePathInsideWorkspace(targetURL, workspaceRoot: workspaceRoot, allowRoot: false)

        if FileManager.default.fileExists(atPath: targetURL.path) {
            throw WorkspaceFileOperationError.alreadyExists
        }

        try Data().write(to: targetURL, options: .withoutOverwriting)
        return targetURL
    }

    public static func createDirectory(
        named name: String,
        in directoryURL: URL,
        workspaceRoot: URL
    ) throws -> URL {
        try validateItemName(name)
        let standardizedDir = directoryURL.standardizedFileURL
        try validateDirectoryInsideWorkspace(standardizedDir, workspaceRoot: workspaceRoot)

        let targetURL = standardizedDir.appendingPathComponent(name, isDirectory: true).standardizedFileURL
        try validatePathInsideWorkspace(targetURL, workspaceRoot: workspaceRoot, allowRoot: false)

        if FileManager.default.fileExists(atPath: targetURL.path) {
            throw WorkspaceFileOperationError.alreadyExists
        }

        try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: false)
        return targetURL
    }

    public static func renameItem(
        at itemURL: URL,
        to newName: String,
        workspaceRoot: URL
    ) throws -> URL {
        try validateItemName(newName)
        let standardizedSource = itemURL.standardizedFileURL
        try validatePathInsideWorkspace(standardizedSource, workspaceRoot: workspaceRoot, allowRoot: false, followFinalSymlink: false)

        let fileManager = FileManager.default
        guard entryExists(at: standardizedSource) else {
            throw WorkspaceFileOperationError.notFound
        }

        var isDirectory: ObjCBool = false
        fileManager.fileExists(atPath: standardizedSource.path, isDirectory: &isDirectory)
        let destinationURL = standardizedSource
            .deletingLastPathComponent()
            .appendingPathComponent(newName, isDirectory: isDirectory.boolValue)
            .standardizedFileURL
        try validatePathInsideWorkspace(destinationURL, workspaceRoot: workspaceRoot, allowRoot: false)

        if standardizedSource.path == destinationURL.path {
            throw WorkspaceFileOperationError.alreadyExists
        }

        let isCaseOnlyRename = standardizedSource.path.caseInsensitiveCompare(destinationURL.path) == .orderedSame
        if !isCaseOnlyRename && entryExists(at: destinationURL) {
            throw WorkspaceFileOperationError.alreadyExists
        }

        try fileManager.moveItem(at: standardizedSource, to: destinationURL)
        return destinationURL
    }

    @discardableResult
    public static func trashItem(
        at itemURL: URL,
        workspaceRoot: URL
    ) throws -> URL? {
        let standardizedItem = itemURL.standardizedFileURL
        try validatePathInsideWorkspace(standardizedItem, workspaceRoot: workspaceRoot, allowRoot: false, followFinalSymlink: false)

        let fileManager = FileManager.default
        guard entryExists(at: standardizedItem) else {
            throw WorkspaceFileOperationError.notFound
        }

        var resultingURL: NSURL?
        try fileManager.trashItem(at: standardizedItem, resultingItemURL: &resultingURL)
        return resultingURL as URL?
    }

    private static func validateItemName(_ name: String) throws {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains(":"),
              !name.contains("\0")
        else {
            throw WorkspaceFileOperationError.invalidName
        }
    }

    private static func validateDirectoryInsideWorkspace(_ directoryURL: URL, workspaceRoot: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            try validatePathInsideWorkspace(directoryURL, workspaceRoot: workspaceRoot, allowRoot: true)
            throw WorkspaceFileOperationError.notFound
        }
        try validatePathInsideWorkspace(directoryURL, workspaceRoot: workspaceRoot, allowRoot: true)
    }

    private static func entryExists(at url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    // Resolve symlinks on both workspaceRoot and the target path (or its parent for not-yet-created items)
    // so symlinked directories cannot escape the workspace root boundary.
    private static func validatePathInsideWorkspace(
        _ targetURL: URL,
        workspaceRoot: URL,
        allowRoot: Bool,
        followFinalSymlink: Bool = true
    ) throws {
        let resolvedRoot = workspaceRoot.standardizedFileURL.resolvingSymlinksInPath().path
        let rootPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"

        let resolvedTarget: String
        if followFinalSymlink && FileManager.default.fileExists(atPath: targetURL.path) {
            resolvedTarget = targetURL.standardizedFileURL.resolvingSymlinksInPath().path
        } else {
            let resolvedParent = targetURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            resolvedTarget = resolvedParent.appendingPathComponent(targetURL.lastPathComponent).standardizedFileURL.path
        }

        if resolvedTarget == resolvedRoot {
            if !allowRoot {
                throw WorkspaceFileOperationError.outsideWorkspaceRoot
            }
            return
        }

        guard resolvedTarget.hasPrefix(rootPrefix) else {
            throw WorkspaceFileOperationError.outsideWorkspaceRoot
        }
    }
}
