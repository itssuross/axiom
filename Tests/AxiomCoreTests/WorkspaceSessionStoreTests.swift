import Foundation
import XCTest
@testable import AxiomCore

final class WorkspaceSessionStoreTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("axiom-session-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testConfigWorkspaceRestoreSessionTOMLParsing() throws {
        XCTAssertEqual(AxiomConfig.default.restoreSession, .auto)

        let autoConfig = try AxiomConfig.load(fromTOML: """
        [workspace]
        restore_session = "auto"
        """)
        XCTAssertEqual(autoConfig.restoreSession, .auto)

        let alwaysConfig = try AxiomConfig.load(fromTOML: """
        [workspace]
        restore_session = "always"
        """)
        XCTAssertEqual(alwaysConfig.restoreSession, .always)

        let neverConfig = try AxiomConfig.load(fromTOML: """
        [workspace]
        restore_session = "never"
        """)
        XCTAssertEqual(neverConfig.restoreSession, .never)

        let trueBoolConfig = try AxiomConfig.load(fromTOML: """
        [workspace]
        restore_session = true
        """)
        XCTAssertEqual(trueBoolConfig.restoreSession, .always)

        let falseBoolConfig = try AxiomConfig.load(fromTOML: """
        [workspace]
        restore_session = false
        """)
        XCTAssertEqual(falseBoolConfig.restoreSession, .never)

        let invalidFallback = try AxiomConfig.load(fromTOML: """
        [workspace]
        restore_session = "unexpected"
        """)
        XCTAssertEqual(invalidFallback.restoreSession, .auto)
    }

    func testShouldRestoreOnColdLaunchTruthTable() {
        XCTAssertTrue(WorkspaceSessionStore.shouldRestoreOnColdLaunch(mode: .always, systemKeepsWindows: true))
        XCTAssertTrue(WorkspaceSessionStore.shouldRestoreOnColdLaunch(mode: .always, systemKeepsWindows: false))

        XCTAssertFalse(WorkspaceSessionStore.shouldRestoreOnColdLaunch(mode: .never, systemKeepsWindows: true))
        XCTAssertFalse(WorkspaceSessionStore.shouldRestoreOnColdLaunch(mode: .never, systemKeepsWindows: false))

        XCTAssertTrue(WorkspaceSessionStore.shouldRestoreOnColdLaunch(mode: .auto, systemKeepsWindows: true))
        XCTAssertFalse(WorkspaceSessionStore.shouldRestoreOnColdLaunch(mode: .auto, systemKeepsWindows: false))
    }

    func testAtomicRoundTripNestedSplitTreePersistence() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = WorkspaceSessionStore(baseDirectoryURL: dir)
        let nestedRoot: SessionSplitNode = .split(
            axis: .vertical,
            ratio: 0.45,
            first: .pane(
                tabs: [
                    SessionTabState(filePath: "/tmp/project/Sources/Main.swift", cursorByteOffset: 128, scrollTopLine: 14),
                    SessionTabState(filePath: "/tmp/project/Sources/Helper.swift", cursorByteOffset: 42, scrollTopLine: 3),
                ],
                activeTabIndex: 1
            ),
            second: .split(
                axis: .horizontal,
                ratio: 0.6,
                first: .pane(
                    tabs: [
                        SessionTabState(filePath: "/tmp/project/README.md", cursorByteOffset: 0, scrollTopLine: 0),
                    ],
                    activeTabIndex: 0
                ),
                second: .pane(
                    tabs: [
                        SessionTabState(filePath: "/tmp/project/Package.swift", cursorByteOffset: 310, scrollTopLine: 22),
                    ],
                    activeTabIndex: 0
                )
            )
        )

        let snapshot = WorkspaceSessionSnapshot(
            sessionID: "window-alpha",
            workspaceRootPath: "/tmp/project",
            sidebarVisible: true,
            sidebarWidth: 260.0,
            terminalVisible: true,
            terminalHeight: 220.0,
            rootSplit: nestedRoot,
            updatedAtISO8601: "2026-12-05T19:00:00Z"
        )

        try store.save(snapshot)

        let byID = store.loadSession(id: "window-alpha")
        let last = store.loadLastSession()

        XCTAssertEqual(byID, snapshot)
        XCTAssertEqual(last, snapshot)
    }

    func testGracefulHandlingOfCorruptAndIncompatibleSchemaJSON() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = WorkspaceSessionStore(baseDirectoryURL: dir)
        XCTAssertNil(store.loadLastSession())
        XCTAssertNil(store.loadSession(id: "missing"))

        let corruptURL = dir.appending(path: "corrupt.json")
        try Data("{not valid json".utf8).write(to: corruptURL, options: .atomic)
        XCTAssertNil(store.loadSession(id: "corrupt"))

        let lastURL = dir.appending(path: WorkspaceSessionStore.lastSessionFileName)
        try Data("truncated".utf8).write(to: lastURL, options: .atomic)
        XCTAssertNil(store.loadLastSession())

        let futureSnapshot = WorkspaceSessionSnapshot(
            schemaVersion: 99,
            sessionID: "future",
            workspaceRootPath: nil,
            sidebarVisible: true,
            sidebarWidth: 240,
            terminalVisible: false,
            terminalHeight: 240,
            rootSplit: .pane(tabs: [], activeTabIndex: 0),
            updatedAtISO8601: "2026-12-05T19:00:00Z"
        )
        try store.save(futureSnapshot)
        XCTAssertNil(store.loadSession(id: "future"))
        XCTAssertNil(store.loadLastSession())
    }
}
