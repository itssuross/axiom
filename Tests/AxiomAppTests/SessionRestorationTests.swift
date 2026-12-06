import AppKit
import AxiomApp
import AxiomCore
import Foundation
import XCTest

@MainActor
final class SessionRestorationTests: XCTestCase {
    private func makeTempDirectory(prefix: String = "axiom-session-restore") throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testLiveDividerPositionsRoundTripThroughSavedWindowSession() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "layout.txt")
        try "layout".write(to: file, atomically: true, encoding: .utf8)
        let store = WorkspaceSessionStore(baseDirectoryURL: root)
        let original = EditorWindowController(workspace: WorkspaceController(config: .default), sessionStore: store)
        let originalWindow = try XCTUnwrap(original.window)
        defer { originalWindow.close() }
        originalWindow.setContentSize(NSSize(width: 1_100, height: 800))
        try original.workspace.openFile(url: file)
        original.splitRight()
        try original.workspace.openFile(url: file)
        original.splitDown()
        try original.workspace.openFile(url: file)
        original.splitRight()
        try original.workspace.openFile(url: file)
        let originalView = try XCTUnwrap(originalWindow.contentView)
        originalView.layoutSubtreeIfNeeded()
        let originalVertical = try paneSplit(in: originalWindow, vertical: true)
        let originalHorizontal = try paneSplit(in: originalWindow, vertical: false)
        let originalNestedVertical = try paneSplit(in: originalWindow, vertical: true, index: 1)
        originalVertical.setPosition((originalVertical.bounds.width - originalVertical.dividerThickness) * 0.32, ofDividerAt: 0)
        originalView.layoutSubtreeIfNeeded()
        originalHorizontal.setPosition((originalHorizontal.bounds.height - originalHorizontal.dividerThickness) * 0.64, ofDividerAt: 0)
        originalView.layoutSubtreeIfNeeded()
        originalNestedVertical.setPosition(
            (originalNestedVertical.bounds.width - originalNestedVertical.dividerThickness) * 0.61,
            ofDividerAt: 0
        )
        originalView.layoutSubtreeIfNeeded()
        XCTAssertEqual(originalView.bounds.width, originalWindow.contentLayoutRect.width, accuracy: 1)
        XCTAssertLessThan(originalVertical.bounds.width, originalView.bounds.width)
        let savedNestedWidth = try XCTUnwrap(originalNestedVertical.arrangedSubviews.first).frame.width
        let savedWidth = try XCTUnwrap(originalVertical.arrangedSubviews.first).frame.width
        let savedHeight = try XCTUnwrap(originalHorizontal.arrangedSubviews.first).frame.height

        original.saveWorkspaceSessionNow()
        let snapshot = try XCTUnwrap(store.loadLastSession())
        let restored = EditorWindowController(workspace: WorkspaceController(config: .default), sessionStore: store)
        let restoredWindow = try XCTUnwrap(restored.window)
        defer { restoredWindow.close() }
        restoredWindow.setContentSize(originalView.bounds.size)
        restored.applyRestoredSession(snapshot)
        let restoredView = try XCTUnwrap(restoredWindow.contentView)
        restoredView.layoutSubtreeIfNeeded()
        let restoredVertical = try paneSplit(in: restoredWindow, vertical: true)
        let restoredHorizontal = try paneSplit(in: restoredWindow, vertical: false)
        let restoredNestedVertical = try paneSplit(in: restoredWindow, vertical: true, index: 1)
        XCTAssertEqual(
            try XCTUnwrap(restoredNestedVertical.arrangedSubviews.first).frame.width, savedNestedWidth, accuracy: 1
        )
        XCTAssertEqual(try XCTUnwrap(restoredVertical.arrangedSubviews.first).frame.width, savedWidth, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(restoredHorizontal.arrangedSubviews.first).frame.height, savedHeight, accuracy: 1)
    }

    private func paneSplit(in window: NSWindow, vertical: Bool, index: Int = 0) throws -> NSSplitView {
        func find(in controller: NSViewController, inEditor: Bool = false) -> [NSSplitView] {
            let inEditor = inEditor || controller is SplitContainerViewController
            let descendants = controller.children.flatMap { find(in: $0, inEditor: inEditor) }
            if inEditor, let split = controller as? NSSplitViewController, split.splitView.isVertical == vertical {
                return [split.splitView] + descendants
            }
            return descendants
        }
        let splits = find(in: try XCTUnwrap(window.contentViewController))
        return try XCTUnwrap(splits.dropFirst(index).first)
    }

    func testWorkspaceSnapshotAndRestoreNestedSplitsTabsCursorAndScroll() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appendingPathComponent("alpha.swift")
        let fileB = root.appendingPathComponent("beta.swift")
        let fileC = root.appendingPathComponent("gamma.swift")
        let multilineA = (0..<60).map { "let alphaLine\($0) = \($0)" }.joined(separator: "\n") + "\n"
        let multilineB = (0..<40).map { "let betaLine\($0) = \($0)" }.joined(separator: "\n") + "\n"
        let multilineC = (0..<30).map { "let gammaLine\($0) = \($0)" }.joined(separator: "\n") + "\n"
        try multilineA.write(to: fileA, atomically: true, encoding: .utf8)
        try multilineB.write(to: fileB, atomically: true, encoding: .utf8)
        try multilineC.write(to: fileC, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: fileA)
        workspace.newUntitledTab()
        try workspace.openFile(url: fileB)
        workspace.selectTab(at: 0)

        let tabA = workspace.activeEditor
        tabA.document.selections = .caret(at: 48)
        workspace.setScrollTopLine(25, for: tabA)

        let pane1ID = workspace.activePaneID
        let tabB = try XCTUnwrap(workspace.pane(for: pane1ID)?.tabs.first(where: { $0.fileURL?.standardizedFileURL == fileB.standardizedFileURL }))
        tabB.document.selections = .caret(at: 19)
        workspace.setScrollTopLine(12, for: tabB)

        _ = workspace.splitActivePane(orientation: .vertical)
        try workspace.openFile(url: fileC)
        let tabC = workspace.activeEditor
        tabC.document.selections = .caret(at: 33)
        workspace.setScrollTopLine(7, for: tabC)

        let snapshot = workspace.makeSessionSnapshot(
            sessionID: "session-nested",
            sidebarVisible: true,
            sidebarWidth: 255.0,
            terminalVisible: false,
            terminalHeight: 240.0
        )

        XCTAssertEqual(snapshot.workspaceRootPath, root.standardizedFileURL.path)
        guard case .split(.vertical, _, .pane(let leftTabs, let leftActive), .pane(let rightTabs, let rightActive)) = snapshot.rootSplit else {
            XCTFail("Expected vertical split snapshot, got \(snapshot.rootSplit)")
            return
        }
        // Ephemeral untitled scratch tab must be omitted from the persisted snapshot.
        XCTAssertEqual(leftTabs.count, 2)
        XCTAssertEqual(leftTabs.map(\.filePath), [fileA.standardizedFileURL.path, fileB.standardizedFileURL.path])
        XCTAssertEqual(leftActive, 0)
        XCTAssertEqual(leftTabs[0].cursorByteOffset, 48)
        XCTAssertEqual(leftTabs[0].scrollTopLine, 25)
        XCTAssertEqual(leftTabs[1].cursorByteOffset, 19)
        XCTAssertEqual(leftTabs[1].scrollTopLine, 12)
        XCTAssertEqual(rightTabs.count, 1)
        XCTAssertEqual(rightActive, 0)
        XCTAssertEqual(rightTabs[0].cursorByteOffset, 33)
        XCTAssertEqual(rightTabs[0].scrollTopLine, 7)

        let restored = WorkspaceController(config: .default)
        restored.restore(from: snapshot)

        XCTAssertEqual(restored.rootURL, root.standardizedFileURL)
        XCTAssertEqual(restored.panes.count, 2)
        guard case .split(_, .vertical, .leaf(let restoredLeftID), .leaf(let restoredRightID)) = restored.splitTree else {
            XCTFail("Expected restored vertical split tree, got \(restored.splitTree)")
            return
        }

        let restoredLeft = try XCTUnwrap(restored.pane(for: restoredLeftID))
        XCTAssertEqual(restoredLeft.tabs.count, 2)
        XCTAssertEqual(restoredLeft.activeTabIndex, 0)
        XCTAssertEqual(restoredLeft.tabs[0].fileURL, fileA.standardizedFileURL)
        XCTAssertEqual(restoredLeft.tabs[0].document.selections.primary.head, 48)
        XCTAssertEqual(restored.scrollTopLine(for: restoredLeft.tabs[0]), 25)
        XCTAssertEqual(restoredLeft.tabs[1].fileURL, fileB.standardizedFileURL)
        XCTAssertEqual(restoredLeft.tabs[1].document.selections.primary.head, 19)
        XCTAssertEqual(restored.scrollTopLine(for: restoredLeft.tabs[1]), 12)

        let restoredRight = try XCTUnwrap(restored.pane(for: restoredRightID))
        XCTAssertEqual(restoredRight.tabs.count, 1)
        XCTAssertEqual(restoredRight.activeTabIndex, 0)
        XCTAssertEqual(restoredRight.tabs[0].fileURL, fileC.standardizedFileURL)
        XCTAssertEqual(restoredRight.tabs[0].document.selections.primary.head, 33)
        XCTAssertEqual(restored.scrollTopLine(for: restoredRight.tabs[0]), 7)
    }

    func testRestoredCaretAlignsToScalarAndSavedLineStartsAtTop() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "sample.txt")
        let second = root.appending(path: "second.txt")
        let text = "🚀hello\n" + String(repeating: "line\n", count: 200)
        try text.write(to: file, atomically: true, encoding: .utf8)
        try text.write(to: second, atomically: true, encoding: .utf8)
        let snapshot = WorkspaceSessionSnapshot(
            sessionID: "utf8-and-scroll",
            workspaceRootPath: nil,
            sidebarVisible: false,
            sidebarWidth: 240,
            terminalVisible: false,
            terminalHeight: 240,
            rootSplit: .pane(tabs: [
                SessionTabState(filePath: file.path, cursorByteOffset: 2, scrollTopLine: 50),
                SessionTabState(filePath: second.path, cursorByteOffset: 3, scrollTopLine: 75),
            ], activeTabIndex: 0)
        )
        let controller = EditorWindowController(
            workspace: WorkspaceController(config: .default),
            sessionStore: WorkspaceSessionStore(baseDirectoryURL: root)
        )
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: window.frame.width, height: 480))

        controller.applyRestoredSession(snapshot)

        XCTAssertEqual(controller.editorView.controller.document.selections.primary.head, 0)
        let viewport = controller.editorView.viewport
        XCTAssertGreaterThan(viewport.viewportSize.height, 0)
        XCTAssertEqual(viewport.scrollOffset.y, viewport.topPadding + 50 * viewport.metrics.lineHeightPoints, accuracy: 0.001)
        XCTAssertTrue(viewport.visibleLineRange(lineCount: 201).contains(50))

        controller.selectNextTab(nil)
        XCTAssertEqual(controller.editorView.controller.document.selections.primary.head, 0)
        let secondViewport = controller.editorView.viewport
        XCTAssertEqual(secondViewport.scrollOffset.y,
                       secondViewport.topPadding + 75 * secondViewport.metrics.lineHeightPoints, accuracy: 0.001)
    }

    func testRestoreSkipsDeletedFilesAndFallsBackToEmptyPane() throws {
        let root = try makeTempDirectory(prefix: "axiom-session-missing")
        defer { try? FileManager.default.removeItem(at: root) }

        let survivingFile = root.appendingPathComponent("keep.swift")
        let deletedFile = root.appendingPathComponent("gone.swift")
        try "let keep = true\n".write(to: survivingFile, atomically: true, encoding: .utf8)
        try "let gone = false\n".write(to: deletedFile, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: survivingFile)
        _ = workspace.splitActivePane(orientation: .horizontal)
        try workspace.openFile(url: deletedFile)

        let snapshot = workspace.makeSessionSnapshot(
            sessionID: "session-deleted",
            sidebarVisible: true,
            sidebarWidth: 240.0,
            terminalVisible: false,
            terminalHeight: 240.0
        )

        // Delete one pane's file: restoration should collapse the dead branch to the surviving pane.
        try FileManager.default.removeItem(at: deletedFile)
        let partialRestore = WorkspaceController(config: .default)
        partialRestore.restore(from: snapshot)

        XCTAssertEqual(partialRestore.panes.count, 1)
        XCTAssertEqual(partialRestore.panes[0].tabs.count, 1)
        XCTAssertEqual(partialRestore.panes[0].activeEditor.fileURL, survivingFile.standardizedFileURL)
        if case .leaf(let paneID) = partialRestore.splitTree {
            XCTAssertEqual(paneID, partialRestore.panes[0].id)
        } else {
            XCTFail("Expected collapsed leaf split tree, got \(partialRestore.splitTree)")
        }

        // Delete the remaining file: restoration should fall back to a single empty untitled pane.
        try FileManager.default.removeItem(at: survivingFile)
        let emptyRestore = WorkspaceController(config: .default)
        emptyRestore.restore(from: snapshot)

        XCTAssertEqual(emptyRestore.panes.count, 1)
        XCTAssertEqual(emptyRestore.panes[0].tabs.count, 1)
        XCTAssertNil(emptyRestore.panes[0].activeEditor.fileURL)
        XCTAssertTrue(emptyRestore.panes[0].activeEditor.document.rope.isEmpty)
    }

    func testEditorWindowControllerSaveAndApplyRestoredSession() throws {
        let root = try makeTempDirectory(prefix: "axiom-window-session")
        let storeDir = try makeTempDirectory(prefix: "axiom-window-store")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: storeDir)
        }

        let fileA = root.appendingPathComponent("one.swift")
        let fileB = root.appendingPathComponent("two.swift")
        try "let one = 1\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "let two = 2\n".write(to: fileB, atomically: true, encoding: .utf8)

        let store = WorkspaceSessionStore(baseDirectoryURL: storeDir)
        let sourceWindow = EditorWindowController(
            workspace: WorkspaceController(config: .default),
            workspaceSessionID: "win-1",
            sessionStore: store
        )
        sourceWindow.openDirectory(at: root)
        sourceWindow.openFile(at: fileA)
        sourceWindow.splitRight()
        sourceWindow.openFile(at: fileB)
        sourceWindow.toggleSidebar()
        sourceWindow.saveWorkspaceSessionNow()

        let loaded = try XCTUnwrap(store.loadLastSession())
        XCTAssertEqual(loaded.sessionID, "win-1")
        XCTAssertFalse(loaded.sidebarVisible)
        XCTAssertFalse(loaded.terminalVisible)

        let restoredWindow = EditorWindowController(
            workspace: WorkspaceController(config: .default),
            sessionStore: store
        )
        restoredWindow.applyRestoredSession(loaded)

        XCTAssertEqual(restoredWindow.workspaceSessionID, "win-1")
        XCTAssertFalse(restoredWindow.isSidebarVisible)
        XCTAssertFalse(restoredWindow.isTerminalVisible)
        XCTAssertEqual(restoredWindow.workspace.panes.count, 2)
        XCTAssertEqual(restoredWindow.splitContainerViewController.orderedPaneIDs().count, 2)
    }

    func testClosingInitialPaneAndRestoringSessionReleasesInitialPaneAndEditorView() throws {
        let root = try makeTempDirectory(prefix: "axiom-pane-release")
        let storeDir = try makeTempDirectory(prefix: "axiom-pane-release-store")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: storeDir)
        }

        let fileA = root.appendingPathComponent("a.swift")
        try "let a = 1\n".write(to: fileA, atomically: true, encoding: .utf8)
        let store = WorkspaceSessionStore(baseDirectoryURL: storeDir)

        weak var closedPane: EditorPaneViewController?
        weak var closedEditor: EditorView?
        let closeWindow: EditorWindowController = autoreleasepool {
            let windowController = EditorWindowController(
                workspace: WorkspaceController(config: .default),
                sessionStore: store
            )
            windowController.suppressWelcomeView = true
            windowController.openFile(at: fileA)
            let initialPane = windowController.activePaneViewController
            closedPane = initialPane
            closedEditor = initialPane?.editorView
            let initialPaneID = windowController.workspace.activePaneID

            windowController.splitRight()
            windowController.workspace.focusPane(id: initialPaneID)
            windowController.closeActivePane(nil)
            return windowController
        }
        defer { closeWindow.window?.close() }
        XCTAssertNil(closedPane)
        XCTAssertNil(closedEditor)

        closeWindow.saveWorkspaceSessionNow()
        let snapshot = try XCTUnwrap(store.loadLastSession())

        weak var replacedPane: EditorPaneViewController?
        weak var replacedEditor: EditorView?
        let restoredWindow: EditorWindowController = autoreleasepool {
            let windowController = EditorWindowController(
                workspace: WorkspaceController(config: .default),
                sessionStore: store
            )
            windowController.suppressWelcomeView = true
            let initialPane = windowController.activePaneViewController
            replacedPane = initialPane
            replacedEditor = initialPane?.editorView
            windowController.applyRestoredSession(snapshot)
            return windowController
        }
        defer { restoredWindow.window?.close() }
        XCTAssertNil(replacedPane)
        XCTAssertNil(replacedEditor)
    }
}
