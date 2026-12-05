import Foundation

public struct SessionTabState: Codable, Sendable, Equatable {
    public var filePath: String
    public var cursorByteOffset: Int
    public var scrollTopLine: Int

    public init(filePath: String, cursorByteOffset: Int = 0, scrollTopLine: Int = 0) {
        self.filePath = filePath
        self.cursorByteOffset = max(0, cursorByteOffset)
        self.scrollTopLine = max(0, scrollTopLine)
    }
}

public enum SessionSplitAxis: String, Codable, Sendable, Equatable {
    case horizontal
    case vertical
}

public indirect enum SessionSplitNode: Codable, Sendable, Equatable {
    case pane(tabs: [SessionTabState], activeTabIndex: Int)
    case split(axis: SessionSplitAxis, ratio: Double, first: SessionSplitNode, second: SessionSplitNode)
}

public struct WorkspaceSessionSnapshot: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var sessionID: String
    public var workspaceRootPath: String?
    public var sidebarVisible: Bool
    public var sidebarWidth: Double
    public var terminalVisible: Bool
    public var terminalHeight: Double
    public var rootSplit: SessionSplitNode
    public var updatedAtISO8601: String

    public init(
        schemaVersion: Int = WorkspaceSessionSnapshot.currentSchemaVersion,
        sessionID: String,
        workspaceRootPath: String?,
        sidebarVisible: Bool,
        sidebarWidth: Double,
        terminalVisible: Bool,
        terminalHeight: Double,
        rootSplit: SessionSplitNode,
        updatedAtISO8601: String = Date.now.ISO8601Format()
    ) {
        self.schemaVersion = schemaVersion
        self.sessionID = sessionID
        self.workspaceRootPath = workspaceRootPath
        self.sidebarVisible = sidebarVisible
        self.sidebarWidth = sidebarWidth
        self.terminalVisible = terminalVisible
        self.terminalHeight = terminalHeight
        self.rootSplit = rootSplit
        self.updatedAtISO8601 = updatedAtISO8601
    }
}

public struct WorkspaceSessionStore: Sendable {
    public static let lastSessionFileName = "last-session.json"

    public static var defaultBaseDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Axiom/sessions", directoryHint: .isDirectory)
    }

    public let baseDirectoryURL: URL

    public init(baseDirectoryURL: URL = WorkspaceSessionStore.defaultBaseDirectoryURL) {
        self.baseDirectoryURL = baseDirectoryURL
    }

    public func save(_ snapshot: WorkspaceSessionSnapshot) throws {
        try FileManager.default.createDirectory(
            at: baseDirectoryURL,
            withIntermediateDirectories: true
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)

        let sessionURL = sessionFileURL(for: snapshot.sessionID)
        try data.write(to: sessionURL, options: .atomic)

        let lastURL = baseDirectoryURL.appending(path: Self.lastSessionFileName)
        try data.write(to: lastURL, options: .atomic)
    }

    public func loadSession(id: String) -> WorkspaceSessionSnapshot? {
        loadSnapshot(from: sessionFileURL(for: id))
    }

    public func loadLastSession() -> WorkspaceSessionSnapshot? {
        loadSnapshot(from: baseDirectoryURL.appending(path: Self.lastSessionFileName))
    }

    // macOS stores "Close windows when quitting an application" inverted as NSQuitAlwaysKeepsWindows:
    // true keeps windows across launches, while false/absent closes them on quit.
    public static func shouldRestoreOnColdLaunch(
        mode: WorkspaceSessionMode,
        systemKeepsWindows: Bool = (UserDefaults.standard.object(forKey: "NSQuitAlwaysKeepsWindows") as? Bool ?? false)
    ) -> Bool {
        switch mode {
        case .always:
            return true
        case .never:
            return false
        case .auto:
            return systemKeepsWindows
        }
    }

    private func sessionFileURL(for sessionID: String) -> URL {
        let sanitized = sessionID
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let fileName = sanitized.isEmpty ? "session" : sanitized
        return baseDirectoryURL.appending(path: "\(fileName).json")
    }

    private func loadSnapshot(from url: URL) -> WorkspaceSessionSnapshot? {
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(WorkspaceSessionSnapshot.self, from: data),
              snapshot.schemaVersion == WorkspaceSessionSnapshot.currentSchemaVersion
        else {
            return nil
        }
        return snapshot
    }
}
