import AppKit
@testable import AxiomApp
import AxiomCore
import Foundation
import XCTest

@MainActor
final class GoToLineAndTabWorkflowTests: XCTestCase {
    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("axiom-tab-workflow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testSaveHygienePreservesLineEndingsAndRemainsOneUndoStep() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("mixed.txt")
        let original = "é \t\r\nsecond \t\nlast \t"
        try original.write(to: url, atomically: true, encoding: .utf8)
        let workspace = WorkspaceController(config: AxiomConfig(
            trimTrailingWhitespace: true,
            insertFinalNewline: true
        ))
        try workspace.openFile(url: url)
        let editor = workspace.activeEditor
        let originalSelection = SelectionSet(
            [.caret(at: 3), Selection(anchor: 8, head: original.utf8.count)],
            primaryIndex: 1
        )
        editor.document.selections = originalSelection

        let didSave = try await workspace.saveActiveDocument()
        XCTAssertTrue(didSave)
        XCTAssertEqual(try Data(contentsOf: url), Data("é\r\nsecond\nlast\n".utf8))
        XCTAssertFalse(editor.document.isDirty)
        XCTAssertEqual(editor.document.selections, SelectionSet(
            [.caret(at: 2), Selection(anchor: 6, head: 15)],
            primaryIndex: 1
        ))

        _ = try await workspace.saveActiveDocument()
        XCTAssertTrue(editor.document.undo())
        XCTAssertEqual(editor.document.selections, originalSelection)
        XCTAssertEqual(editor.document.rope.toString(), original)
        XCTAssertTrue(editor.document.isDirty)
        XCTAssertFalse(editor.document.undo())
        XCTAssertTrue(editor.document.redo())
        XCTAssertFalse(editor.document.isDirty)
    }


    func testFinalNewlinePreservesCRLF() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("crlf.txt")
        try Data("a\r\nb".utf8).write(to: url)
        let workspace = WorkspaceController(config: AxiomConfig(insertFinalNewline: true))
        try workspace.openFile(url: url)

        let saved = try await workspace.saveActiveDocument()
        XCTAssertTrue(saved)
        XCTAssertEqual(try Data(contentsOf: url), Data("a\r\nb\r\n".utf8))
        XCTAssertTrue(workspace.activeEditor.document.undo())
        XCTAssertEqual(workspace.activeEditor.document.rope.toString(), "a\r\nb")
    }

    func testSaveOptionsApplyIndependentlyAndLeaveEmptyFilesEmpty() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = WorkspaceController(config: AxiomConfig(insertFinalNewline: true))
        let emptyURL = directory.appendingPathComponent("empty.txt")
        try Data().write(to: emptyURL)
        try workspace.openFile(url: emptyURL)
        _ = try await workspace.saveActiveDocument()
        XCTAssertEqual(try Data(contentsOf: emptyURL), Data())
        XCTAssertFalse(workspace.activeEditor.document.undo())

        let url = directory.appendingPathComponent("spaces.txt")
        try "  leading \t\nend \t".write(to: url, atomically: true, encoding: .utf8)
        try workspace.openFile(url: url)
        _ = try await workspace.saveActiveDocument()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "  leading \t\nend \t\n")

        workspace.config = AxiomConfig(trimTrailingWhitespace: true)
        XCTAssertTrue(workspace.activeEditor.document.undo())
        _ = try await workspace.saveActiveDocument()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "  leading\nend")
    }

    func testEditorSettingsLoadPersistApplyExternalConfigAndReset() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let configURL = directory.appendingPathComponent("config.toml")
        let initial = AxiomConfig(trimTrailingWhitespace: true, insertFinalNewline: false)
        try initial.serializedTOML().write(to: configURL, atomically: true, encoding: .utf8)

        let settings = SettingsWindowController(configFileURL: configURL, themesDirectory: directory)
        settings.selectPane(.editor)
        XCTAssertEqual(settings.trimTrailingWhitespaceCheckbox.state, .on)
        XCTAssertEqual(settings.insertFinalNewlineCheckbox.state, .off)

        var updates: [AxiomConfig] = []
        settings.onConfigChanged = { updates.append($0) }
        for (checkbox, state) in [
            (settings.trimTrailingWhitespaceCheckbox, NSControl.StateValue.off),
            (settings.insertFinalNewlineCheckbox, NSControl.StateValue.on),
        ] {
            checkbox.state = state
            let action = try XCTUnwrap(checkbox.action)
            let target = try XCTUnwrap(checkbox.target)
            XCTAssertTrue(NSApplication.shared.sendAction(action, to: target, from: checkbox))
        }

        let fromDisk = EditorController.loadDefaultConfig(from: configURL)
        XCTAssertFalse(fromDisk.trimTrailingWhitespace)
        XCTAssertTrue(fromDisk.insertFinalNewline)
        XCTAssertEqual(updates.count, 2)
        XCTAssertEqual(updates.last, fromDisk)

        settings.applyExternalConfig(initial)
        XCTAssertEqual(settings.trimTrailingWhitespaceCheckbox.state, .on)
        XCTAssertEqual(settings.insertFinalNewlineCheckbox.state, .off)
        XCTAssertEqual(updates.count, 2)
        XCTAssertEqual(EditorController.loadDefaultConfig(from: configURL), fromDisk)

        settings.resetToDefaults()
        XCTAssertEqual(settings.trimTrailingWhitespaceCheckbox.state, .off)
        XCTAssertEqual(settings.insertFinalNewlineCheckbox.state, .off)
        XCTAssertEqual(EditorController.loadDefaultConfig(from: configURL), .default)
    }

    func testGoToLineParsesAndClampsLineAndColumn() {
        let rope = Rope("one\r\nsecond\n")
        let lineOnly = GoToLinePanelController.parseLocation("2", in: rope)
        XCTAssertEqual(lineOnly?.line, 1)
        XCTAssertEqual(lineOnly?.column, 0)
        let lineAndColumn = GoToLinePanelController.parseLocation(" 2:5 ", in: rope)
        XCTAssertEqual(lineAndColumn?.line, 1)
        XCTAssertEqual(lineAndColumn?.column, 4)
        let belowFirst = GoToLinePanelController.parseLocation("\(Int.min):0", in: rope)
        XCTAssertEqual(belowFirst?.line, 0)
        XCTAssertEqual(belowFirst?.column, 0)
        let aboveLast = GoToLinePanelController.parseLocation("\(Int.max):\(Int.max)", in: rope)
        XCTAssertEqual(aboveLast?.line, 2)
        XCTAssertEqual(aboveLast?.column, 0)
        XCTAssertEqual(GoToLinePanelController.parseLocation("1:999", in: rope)?.column, 3)
        XCTAssertEqual(GoToLinePanelController.parseLocation("99:99", in: Rope())?.line, 0)
        for invalid in ["", "abc", "2:", ":5", "2:5:1"] {
            XCTAssertNil(GoToLinePanelController.parseLocation(invalid, in: rope))
        }
    }

    func testGoToLineReturnJumpsAndEscapeDismisses() {
        _ = NSApplication.shared
        let panel = GoToLinePanelController()
        let field = NSTextField(string: "")
        let fieldEditor = NSTextView()
        let rope = Rope("one\nsecond")
        var jumps: [TextPoint] = []
        panel.onJumpToLocation = { jumps.append(TextPoint(line: $0, utf8Column: $1)) }
        defer { panel.dismiss() }

        panel.present(in: rope, relativeTo: nil)
        XCTAssertTrue(panel.isPresented)
        fieldEditor.string = "2:3"
        XCTAssertTrue(panel.control(field, textView: fieldEditor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(jumps, [TextPoint(line: 1, utf8Column: 2)])
        XCTAssertFalse(panel.isPresented)

        panel.present(in: rope, relativeTo: nil)
        XCTAssertTrue(panel.isPresented)
        XCTAssertTrue(panel.control(field, textView: fieldEditor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertFalse(panel.isPresented)
        XCTAssertEqual(jumps.count, 1)
    }

    func testReopenRestoresFileCaretAndScrollAndSkipsMissingFile() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keptURL = directory.appendingPathComponent("kept.txt")
        let deletedURL = directory.appendingPathComponent("deleted.txt")
        try "first\nélan\nthird\nfourth".write(to: keptURL, atomically: true, encoding: .utf8)
        try Data().write(to: deletedURL)
        let workspace = WorkspaceController(config: .default)
        try workspace.openFile(url: keptURL)
        let offset = workspace.activeEditor.document.rope.byteOffset(for: TextPoint(line: 2, utf8Column: 2))
        workspace.activeEditor.document.selections = .caret(at: offset)
        workspace.setScrollTopLine(2, for: workspace.activeEditor)
        workspace.closeTab(at: 0)

        try workspace.openFile(url: deletedURL)
        workspace.closeTab(at: 0)
        try FileManager.default.removeItem(at: deletedURL)

        XCTAssertTrue(workspace.reopenLastClosedTab())
        XCTAssertEqual(workspace.activeEditor.fileURL, keptURL)
        XCTAssertEqual(workspace.activeEditor.document.selections, .caret(at: offset))
        XCTAssertEqual(workspace.scrollTopLine(for: workspace.activeEditor), 2)
        XCTAssertFalse(workspace.reopenLastClosedTab())
    }

    func testReopenClampsCaretToUTF8BoundaryAfterExternalEdit() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("edited.txt")
        try "ab\nc\nd".write(to: url, atomically: true, encoding: .utf8)
        let workspace = WorkspaceController(config: .default)
        try workspace.openFile(url: url)
        workspace.activeEditor.document.selections = .caret(at: 1)
        workspace.setScrollTopLine(2, for: workspace.activeEditor)
        workspace.closeTab(at: 0)
        try "é".write(to: url, atomically: true, encoding: .utf8)

        XCTAssertTrue(workspace.reopenLastClosedTab())
        XCTAssertEqual(workspace.activeEditor.document.selections, .caret(at: 0))
        XCTAssertEqual(workspace.scrollTopLine(for: workspace.activeEditor), 0)
    }

    func testNumberedTabsAndBulkCloseApplyOnlyToActivePane() throws {
        let workspace = WorkspaceController(config: .default)
        let otherPane = workspace.activePaneID
        let otherEditor = workspace.activeEditor
        workspace.splitActivePane()
        for _ in 1..<11 { workspace.newUntitledTab() }
        let originalTabs = workspace.tabs

        for index in 1...8 {
            workspace.selectTab(atOneBasedIndex: index)
            XCTAssertTrue(workspace.activeEditor === originalTabs[index - 1])
        }
        workspace.selectTab(atOneBasedIndex: 9)
        XCTAssertTrue(workspace.activeEditor === originalTabs[10])
        for invalidIndex in [Int.min, 0, 10] {
            workspace.selectTab(atOneBasedIndex: invalidIndex)
            XCTAssertTrue(workspace.activeEditor === originalTabs[10])
        }

        let kept = originalTabs[2]
        let keptID = try XCTUnwrap(workspace.tabID(for: kept))
        workspace.closeTabsToRight(of: keptID)
        XCTAssertEqual(workspace.tabs.map(ObjectIdentifier.init), originalTabs.prefix(3).map(ObjectIdentifier.init))
        XCTAssertTrue(workspace.activeEditor === kept)
        workspace.selectTab(atOneBasedIndex: 8)
        XCTAssertTrue(workspace.activeEditor === kept)
        workspace.closeOtherTabs(keeping: keptID)
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertTrue(workspace.activeEditor === kept)
        XCTAssertTrue(workspace.pane(for: otherPane)?.activeEditor === otherEditor)
        XCTAssertFalse(workspace.reopenLastClosedTab())
    }

    func testDirtyCloseCancelSaveAndDiscardThroughWindowAndTabActions() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("dirty.txt")
        try Data().write(to: url)
        let workspace = WorkspaceController(config: AxiomConfig(
            trimTrailingWhitespace: true,
            insertFinalNewline: true
        ))
        try workspace.openFile(url: url)
        let windowController = EditorWindowController(
            workspace: workspace,
            sessionStore: WorkspaceSessionStore(baseDirectoryURL: directory.appendingPathComponent("sessions"))
        )
        let window = try XCTUnwrap(windowController.window)
        let dirty = workspace.activeEditor
        dirty.document.insertText("edited \t")
        dirty.notifyStateChanged()

        windowController.dirtyCloseDecision = { editor in
            XCTAssertTrue(editor === dirty)
            return .cancel
        }
        windowController.closeActiveTab()
        XCTAssertTrue(workspace.activeEditor === dirty)
        XCTAssertFalse(windowController.windowShouldClose(window))

        windowController.dirtyCloseDecision = { _ in .save }
        windowController.closeActiveTab()
        XCTAssertFalse(workspace.activeEditor === dirty)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "edited\n")
        XCTAssertTrue(windowController.reopenLastClosedTab())

        workspace.newUntitledTab()
        let untitled = workspace.activeEditor
        untitled.document.insertText("unsaved")
        windowController.dirtyCloseDecision = { editor in
            XCTAssertTrue(editor === untitled)
            return .cancel
        }
        windowController.tabBarView.onCloseTabsToRight?(0)
        XCTAssertEqual(workspace.tabs.count, 2)
        windowController.dirtyCloseDecision = { _ in .discard }
        windowController.tabBarView.onCloseOtherTabs?(0)
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertEqual(workspace.activeEditor.fileURL, url)
        XCTAssertTrue(windowController.windowShouldClose(window))
        window.close()
    }

    func testReopenedTabRestoresActualViewportAfterSwitchingAway() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("long.txt")
        try String(repeating: "sample\n", count: 300).write(to: url, atomically: true, encoding: .utf8)
        let workspace = WorkspaceController(config: .default)
        try workspace.openFile(url: url)
        let windowController = EditorWindowController(
            workspace: workspace,
            sessionStore: WorkspaceSessionStore(baseDirectoryURL: directory.appendingPathComponent("sessions"))
        )
        let window = try XCTUnwrap(windowController.window)
        defer { window.close() }
        window.contentView?.layoutSubtreeIfNeeded()
        let editorView = windowController.editorView
        editorView.layoutSubtreeIfNeeded()
        let rope = workspace.activeEditor.document.rope
        let bottom = rope.byteCount
        let offset = rope.lineByteRange(at: 50).lowerBound
        editorView.reveal(byteRange: bottom..<bottom)
        editorView.reveal(byteRange: offset..<offset, select: true)
        let previousScrollY = editorView.viewport.scrollOffset.y
        XCTAssertGreaterThan(previousScrollY, 0)

        windowController.newTab(nil)
        windowController.closeTab(at: 0)
        XCTAssertTrue(windowController.reopenLastClosedTab())
        XCTAssertEqual(workspace.activeEditor.fileURL, url)
        XCTAssertEqual(workspace.activeEditor.document.selections, .caret(at: offset))
        XCTAssertEqual(windowController.editorView.viewport.scrollOffset.y, previousScrollY, accuracy: 0.5)
    }

    func testMenuBindingsAreUniqueAndTaggedByCommandID() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = AppDelegate(keymapFileURL: directory.appendingPathComponent("keymap.toml"))
        let menuItems = app.makeMainMenu().items.flatMap { $0.submenu?.items ?? [] }
        let shortcuts = menuItems.filter { !$0.keyEquivalent.isEmpty }
        let strokes = shortcuts.map { "\($0.keyEquivalent.lowercased()):\($0.keyEquivalentModifierMask.rawValue)" }
        XCTAssertEqual(strokes.count, Set(strokes).count)

        let newBindings = [
            ("navigation.goToLine", "Cmd+L", 0),
            ("file.reopenClosedTab", "Cmd+Shift+T", 0),
        ] + (1...9).map { ("view.selectTab\($0)", "Cmd+\($0)", $0) }

        for (id, shortcut, tag) in newBindings {
            let item = try XCTUnwrap(shortcuts.first(where: { $0.representedObject as? String == id }))
            let binding = try XCTUnwrap(KeystrokeBinding.parse(shortcut))
            let equivalent = CommandRegistry.menuKeyEquivalent(for: binding)
            XCTAssertEqual(item.tag, tag)
            XCTAssertEqual(item.keyEquivalent, equivalent.keyEquivalent)
            XCTAssertEqual(item.keyEquivalentModifierMask, equivalent.modifierMask)
        }
    }
}
