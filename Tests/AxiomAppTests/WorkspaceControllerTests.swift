@testable import AxiomApp
import AxiomCore
import AxiomFS
import AxiomRender
import Foundation
import Synchronization
import XCTest

@MainActor
final class WorkspaceControllerTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("axiom-workspace-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testOpenDirectoryScansProjectIndex() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try "print(1)\n".write(to: srcDir.appendingPathComponent("Main.swift"), atomically: true, encoding: .utf8)
        try "# Readme\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openDirectory(url: root)

        XCTAssertEqual(workspace.rootURL, root.standardizedFileURL)
        let index = try XCTUnwrap(workspace.projectIndex)
        let paths = index.allFiles.map(\.relativePath)
        XCTAssertTrue(paths.contains("README.md"))
        XCTAssertTrue(paths.contains("Sources/Main.swift"))
    }

    func testOpenFileReplacesInitialCleanUntitledTabAndDeduplicates() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appendingPathComponent("a.swift")
        let fileB = root.appendingPathComponent("b.swift")
        try "let a = 1\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "let b = 2\n".write(to: fileB, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertNil(workspace.activeEditor.fileURL)

        try workspace.openFile(url: fileA)
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertEqual(workspace.activeTabIndex, 0)
        XCTAssertEqual(workspace.activeEditor.fileURL, fileA.standardizedFileURL)
        XCTAssertEqual(workspace.rootURL, root.standardizedFileURL)

        try workspace.openFile(url: fileB)
        XCTAssertEqual(workspace.tabs.count, 2)
        XCTAssertEqual(workspace.activeTabIndex, 1)
        XCTAssertEqual(workspace.activeEditor.fileURL, fileB.standardizedFileURL)

        // Opening an already-open file selects its existing tab instead of duplicating.
        try workspace.openFile(url: fileA)
        XCTAssertEqual(workspace.tabs.count, 2)
        XCTAssertEqual(workspace.activeTabIndex, 0)
        XCTAssertEqual(workspace.activeEditor.fileURL, fileA.standardizedFileURL)
    }

    func testOpenFileAppendsWhenInitialUntitledTabIsDirty() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appendingPathComponent("a.swift")
        try "let a = 1\n".write(to: fileA, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        workspace.activeEditor.document.insertText("unsaved draft")

        try workspace.openFile(url: fileA)
        XCTAssertEqual(workspace.tabs.count, 2)
        XCTAssertEqual(workspace.activeTabIndex, 1)
        XCTAssertEqual(workspace.tabs[0].document.rope.toString(), "unsaved draft")
        XCTAssertEqual(workspace.activeEditor.fileURL, fileA.standardizedFileURL)
    }

    func testTabNavigationAndClosingBehavior() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appendingPathComponent("a.txt")
        let fileB = root.appendingPathComponent("b.txt")
        try "A".write(to: fileA, atomically: true, encoding: .utf8)
        try "B".write(to: fileB, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openFile(url: fileA)
        try workspace.openFile(url: fileB)
        workspace.newUntitledTab()

        XCTAssertEqual(workspace.tabs.count, 3)
        XCTAssertEqual(workspace.activeTabIndex, 2)

        workspace.selectNextTab()
        XCTAssertEqual(workspace.activeTabIndex, 0)

        workspace.selectPreviousTab()
        XCTAssertEqual(workspace.activeTabIndex, 2)

        // Closing a tab before active shifts activeTabIndex left.
        workspace.closeTab(at: 0)
        XCTAssertEqual(workspace.tabs.count, 2)
        XCTAssertEqual(workspace.activeTabIndex, 1)

        // Closing the active last tab clamps to the new end.
        workspace.closeTab(at: 1)
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertEqual(workspace.activeTabIndex, 0)
        XCTAssertEqual(workspace.activeEditor.fileURL, fileB.standardizedFileURL)

        // Closing the final remaining tab resets to a fresh clean untitled tab.
        workspace.closeTab(at: 0)
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertEqual(workspace.activeTabIndex, 0)
        XCTAssertNil(workspace.activeEditor.fileURL)
        XCTAssertTrue(workspace.activeEditor.document.rope.isEmpty)
        XCTAssertFalse(workspace.activeEditor.document.isDirty)
    }

    func testToggleThemePropagatesAcrossAllTabs() {
        let workspace = WorkspaceController(config: .default)
        workspace.newUntitledTab()
        XCTAssertEqual(workspace.theme, .axiomDark)
        XCTAssertTrue(workspace.tabs.allSatisfy { $0.theme == .axiomDark })

        workspace.toggleTheme()
        XCTAssertEqual(workspace.theme, .axiomLight)
        XCTAssertEqual(workspace.config.theme, "axiom-light")
        XCTAssertTrue(workspace.tabs.allSatisfy { $0.theme == .axiomLight })

        // New tabs inherit the toggled theme.
        workspace.newUntitledTab()
        XCTAssertEqual(workspace.activeEditor.theme, .axiomLight)

        workspace.toggleTheme()
        XCTAssertEqual(workspace.theme, .axiomDark)
        XCTAssertTrue(workspace.tabs.allSatisfy { $0.theme == .axiomDark })
    }

    func testDirectoryRefreshPublishesOnlyLatestScanAndCoalescesPendingRequests() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try "old".write(to: root.appending(path: "old.txt"), atomically: true, encoding: .utf8)
        let older = try DirectoryScanner.scan(rootURL: root)
        try "new".write(to: root.appending(path: "new.txt"), atomically: true, encoding: .utf8)
        let newest = try DirectoryScanner.scan(rootURL: root)

        let workspace = WorkspaceController(config: .default)
        let firstCanFinish = DispatchSemaphore(value: 0)
        let skippedRuns = Atomic(false)
        let cancelledFirstScan = Atomic(false)
        var published: [[String]] = []
        workspace.onWorkspaceChanged = { [weak workspace] in
            if let paths = workspace?.projectIndex?.allFiles.map(\.relativePath) {
                published.append(paths)
            }
        }

        workspace.scheduleDirectoryRefresh { cancellation in
            _ = firstCanFinish.wait(timeout: .now() + .seconds(3))
            cancelledFirstScan.store(cancellation.isCancelled, ordering: .relaxed)
            return older
        }
        workspace.scheduleDirectoryRefresh { _ in
            skippedRuns.store(true, ordering: .relaxed)
            return older
        }
        workspace.scheduleDirectoryRefresh { _ in newest }
        firstCanFinish.signal()

        let deadline = ContinuousClock.now + .seconds(3)
        while published.isEmpty && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertTrue(cancelledFirstScan.load(ordering: .relaxed))
        XCTAssertFalse(skippedRuns.load(ordering: .relaxed))
        XCTAssertEqual(published, [newest.allFiles.map(\.relativePath)])
        XCTAssertEqual(workspace.projectIndex, newest)
    }

    func testLiveFSEventsRefreshUpdatesProjectIndex() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let initialFile = root.appendingPathComponent("initial.txt")
        try "start".write(to: initialFile, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openDirectory(url: root)
        XCTAssertEqual(workspace.projectIndex?.allFiles.map(\.relativePath), ["initial.txt"])

        let expectation = expectation(description: "FSEvents refreshes project index with newly created file")
        var fulfilled = false
        workspace.onWorkspaceChanged = { [weak workspace] in
            guard !fulfilled,
                  let paths = workspace?.projectIndex?.allFiles.map(\.relativePath),
                  paths.contains("live_created.swift")
            else {
                return
            }
            fulfilled = true
            expectation.fulfill()
        }

        let createdFile = root.appendingPathComponent("live_created.swift")
        try "let live = true\n".write(to: createdFile, atomically: true, encoding: .utf8)

        wait(for: [expectation], timeout: 5.0)
        XCTAssertTrue(workspace.projectIndex?.allFiles.contains { $0.relativePath == "live_created.swift" } == true)
    }
}
