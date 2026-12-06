import AppKit
@testable import AxiomApp
import AxiomCore
import AxiomTerminal
import XCTest

@MainActor
final class EditorWindowFocusAndConfigurationTests: XCTestCase {
    func testCyclingAndClosingTabsKeepsTheEditorFocused() throws {
        try withEditorWindow { controller, window, root in
            let firstFile = root.appending(path: "first.txt")
            let secondFile = root.appending(path: "second.txt")
            try Data("one".utf8).write(to: firstFile)
            try Data("two".utf8).write(to: secondFile)
            controller.openFile(at: firstFile)
            controller.openFile(at: secondFile)
            let second = controller.editorView
            XCTAssertTrue(window.makeFirstResponder(second))
            controller.selectNextTab(nil)
            XCTAssertFalse(controller.editorView === second)
            XCTAssertTrue(window.firstResponder === controller.editorView)
            controller.selectPreviousTab(nil)
            XCTAssertTrue(window.firstResponder === second)
            controller.closeCurrentTab(nil)
            XCTAssertFalse(controller.editorView === second)
            XCTAssertTrue(window.firstResponder === controller.editorView)
            controller.closeCurrentTab(nil)
            XCTAssertNil(controller.editorView.controller.fileURL)
            XCTAssertTrue(window.firstResponder === controller.editorView)
        }
    }

    func testReloadedAppearanceReachesBothPanesAndCachedTabs() throws {
        try withEditorWindow { controller, _, root in
            controller.newTab(nil)
            controller.editorView.zoomIn()
            controller.splitRight()
            let leftID = try XCTUnwrap(controller.splitContainerViewController.orderedPaneIDs().first)
            let left = try XCTUnwrap(controller.splitContainerViewController.paneViewController(for: leftID))

            let configURL = root.appending(path: "config.toml")
            var config = AxiomConfig.default
            config.fontFamily = "Menlo"
            config.fontSize = 19
            config.lineHeightMultiplier = 1.8
            config.showLineNumbers = false
            config.highlightCurrentLine = false
            try config.serializedTOML().write(to: configURL, atomically: true, encoding: .utf8)
            controller.workspace.reloadConfiguration(configURL: configURL)

            @MainActor func check(_ editor: EditorView) {
                XCTAssertEqual(editor.viewport.metrics.fontFamily, "Menlo")
                XCTAssertEqual(editor.viewport.metrics.pointSize, 19)
                XCTAssertEqual(editor.viewport.metrics.lineHeightMultiplier, 1.8)
                XCTAssertFalse(editor.viewport.showLineNumbers)
                XCTAssertFalse(editor.viewport.highlightCurrentLine)
                editor.zoomIn()
                editor.resetZoom()
                XCTAssertEqual(editor.viewport.metrics.pointSize, 19)
            }
            check(left.editorView)
            check(controller.editorView)
            left.focusEditor()
            controller.selectPreviousTab(nil)
            check(controller.editorView)
        }
    }

    func testEditorMenuAndCommandsRequireEditorFocusAndControlJReachesThePTY() throws {
        try withEditorWindow { controller, window, _ in
            let editor = controller.editorView
            let original = "first\nsecond"
            editor.controller.document.insertText(original)
            editor.controller.document.selections = .caret(at: 0)

            let join = NSMenuItem(title: "Join Lines", action: #selector(EditorWindowController.joinLines(_:)), keyEquivalent: "")
            let undo = NSMenuItem(title: "Undo", action: #selector(EditorWindowController.undo(_:)), keyEquivalent: "")
            controller.showFindInFile()
            let textResponder = try XCTUnwrap(window.firstResponder as? NSTextView)
            XCTAssertTrue(textResponder.isFieldEditor)
            XCTAssertFalse(controller.validateMenuItem(join))
            XCTAssertFalse(controller.validateMenuItem(undo))
            controller.joinLines(nil)
            controller.undo(nil)
            XCTAssertFalse(controller.executeCommand(id: "editor.joinLines"))
            XCTAssertEqual(editor.controller.document.rope.toString(), original)

            controller.showTerminal()
            let terminal = controller.terminalPanelController.terminalView
            XCTAssertTrue(window.makeFirstResponder(terminal))
            XCTAssertFalse(controller.validateMenuItem(join))
            XCTAssertFalse(controller.validateMenuItem(undo))
            controller.joinLines(nil)
            XCTAssertFalse(controller.executeCommand(id: "editor.joinLines"))

            let session = PTYSession(executable: "/bin/sh", shellArgs: ["-c", "IFS= read -r line && printf 'received\\n'"])
            let received = expectation(description: "Terminal receives newline")
            session.onExit = { code in
                XCTAssertEqual(code, 0)
                received.fulfill()
            }
            terminal.session = session
            defer { session.terminate() }
            try session.start()
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\n",
                charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38
            ))
            XCTAssertTrue(terminal.performKeyEquivalent(with: event))
            wait(for: [received], timeout: 3)
            XCTAssertEqual(editor.controller.document.rope.toString(), original)

            XCTAssertTrue(window.makeFirstResponder(editor))
            XCTAssertTrue(controller.validateMenuItem(join))
            XCTAssertTrue(controller.executeCommand(id: "editor.joinLines"))
            XCTAssertEqual(editor.controller.document.rope.toString(), "first second")
        }
    }

    func testUnfocusedSplitPaneDoesNotBlinkOrShowCaretAfterSplitOrReload() throws {
        try withEditorWindow { controller, window, _ in
            let leftEditor = controller.editorView
            XCTAssertTrue(window.makeFirstResponder(leftEditor))
            XCTAssertTrue(leftEditor.isCursorVisible)
            XCTAssertTrue(leftEditor.isCursorBlinkActive)

            controller.splitRight()
            let rightEditor = controller.editorView
            XCTAssertFalse(leftEditor === rightEditor)
            XCTAssertTrue(window.firstResponder === rightEditor)
            XCTAssertTrue(rightEditor.isCursorVisible)
            XCTAssertTrue(rightEditor.isCursorBlinkActive)
            XCTAssertFalse(leftEditor.isCursorVisible)
            XCTAssertFalse(leftEditor.isCursorBlinkActive)

            leftEditor.reloadFromController()
            rightEditor.reloadFromController()
            XCTAssertFalse(leftEditor.isCursorVisible)
            XCTAssertFalse(leftEditor.isCursorBlinkActive)
            XCTAssertTrue(rightEditor.isCursorVisible)
            XCTAssertTrue(rightEditor.isCursorBlinkActive)

            XCTAssertTrue(window.makeFirstResponder(leftEditor))
            XCTAssertTrue(leftEditor.isCursorVisible)
            XCTAssertTrue(leftEditor.isCursorBlinkActive)
            XCTAssertFalse(rightEditor.isCursorVisible)
            XCTAssertFalse(rightEditor.isCursorBlinkActive)
        }
    }

    private func withEditorWindow(
        _ body: (EditorWindowController, NSWindow, URL) throws -> Void
    ) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = EditorWindowController(
            workspace: WorkspaceController(config: .default),
            sessionStore: WorkspaceSessionStore(baseDirectoryURL: root)
        )
        controller.suppressWelcomeView = true
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        try body(controller, window, root)
    }
}
