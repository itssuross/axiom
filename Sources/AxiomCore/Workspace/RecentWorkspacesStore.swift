import Foundation
import Synchronization

public struct RecentWorkspaceEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let lastOpenedISO8601: String
}

public struct RecentWorkspacesStore: Sendable {
    public static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Axiom/recent-workspaces.json")
    }

    private static let writeLock = Mutex(())
    private let fileURL: URL
    private let maxEntries: Int

    public init(fileURL: URL = RecentWorkspacesStore.defaultFileURL, maxEntries: Int = 10) {
        self.fileURL = fileURL
        self.maxEntries = max(0, maxEntries)
    }

    public func loadEntries(pruningMissing: Bool = true) -> [RecentWorkspaceEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([RecentWorkspaceEntry].self, from: data)
        else {
            return []
        }
        guard pruningMissing else { return entries }
        return entries.filter { entry in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: entry.path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }
    }

    public func recordWorkspace(at url: URL, openedAt: Date = Date()) throws {
        let standardized = url.standardizedFileURL
        let path = standardized.path
        let entry = RecentWorkspaceEntry(
            path: path,
            name: standardized.lastPathComponent.isEmpty ? path : standardized.lastPathComponent,
            lastOpenedISO8601: openedAt.ISO8601Format()
        )
        try Self.writeLock.withLock { _ in
            var entries = loadEntries(pruningMissing: false)
            entries.removeAll { URL(fileURLWithPath: $0.path).standardizedFileURL.path == path }
            entries.insert(entry, at: 0)
            try write(Array(entries.prefix(maxEntries)))
        }
    }

    public func clear() throws {
        try Self.writeLock.withLock { _ in
            try write([])
        }
    }

    private func write(_ entries: [RecentWorkspaceEntry]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
    }
}
