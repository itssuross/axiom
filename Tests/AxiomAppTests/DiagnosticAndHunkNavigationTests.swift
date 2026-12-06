import AppKit
import AxiomCore
import AxiomLSP
import XCTest
@testable import AxiomApp

@MainActor
final class DiagnosticAndHunkNavigationTests: XCTestCase {
    func testDiagnosticNavigationSortsAndWrapsUsingUTF16Positions() {
        let workspace = WorkspaceController(config: .default)
        let editor = makeEditor(in: workspace, text: "🦀abc\nsecond\nlast")
        editor.diagnostics = [
            diagnostic(line: 2, character: 1),
            diagnostic(line: 0, character: 4),
            diagnostic(line: 0, character: 2),
            diagnostic(line: 30, character: 0),
        ]

        for expectedOffset in [4, 6, 16, 4] {
            workspace.jumpToNextDiagnostic(in: editor)
            XCTAssertEqual(editor.controller.document.selections, .caret(at: expectedOffset))
        }
        for expectedOffset in [16, 6, 4] {
            workspace.jumpToPreviousDiagnostic(in: editor)
            XCTAssertEqual(editor.controller.document.selections, .caret(at: expectedOffset))
        }
    }

    func testGitHunkNavigationVisitsEachGutterMarkerAndWraps() {
        let workspace = WorkspaceController(config: .default)
        let editor = makeEditor(in: workspace, text: "a\nb\nc\nd\ne\nf\ng")
        editor.gitLineStatuses = [
            6: .deletedBelow,
            3: .added,
            0: .deletedAbove,
            2: .modified,
            40: .modified,
        ]

        for expectedOffset in [4, 6, 12, 0] {
            workspace.jumpToNextGitHunk(in: editor)
            XCTAssertEqual(editor.controller.document.selections, .caret(at: expectedOffset))
        }
        for expectedOffset in [12, 6, 4, 0] {
            workspace.jumpToPreviousGitHunk(in: editor)
            XCTAssertEqual(editor.controller.document.selections, .caret(at: expectedOffset))
        }
    }

    func testNavigationWithoutMarkersPreservesSelection() {
        let workspace = WorkspaceController(config: .default)
        let editor = makeEditor(in: workspace, text: "abc")
        let selection = SelectionSet([Selection(anchor: 2, head: 1)])
        editor.controller.document.selections = selection

        workspace.jumpToNextDiagnostic(in: editor)
        workspace.jumpToPreviousDiagnostic(in: editor)
        workspace.jumpToNextGitHunk(in: editor)
        workspace.jumpToPreviousGitHunk(in: editor)

        XCTAssertEqual(editor.controller.document.selections, selection)
    }

    func testEditingAndNavigationCommandsHaveUniqueMenuShortcuts() throws {
        let app = AppDelegate(keymapFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("keymap.toml"))
        let menu = app.makeMainMenu()
        let menuItems = menu.items.flatMap { $0.submenu?.items ?? [] }
        let bindings = menuItems.filter { !$0.keyEquivalent.isEmpty }.map {
            "\($0.keyEquivalent.lowercased())-\($0.keyEquivalentModifierMask.rawValue)"
        }
        XCTAssertEqual(bindings.count, Set(bindings).count)

        let commands = [
            ("editor.moveLineUp", "Option+Up", "Edit"),
            ("editor.moveLineDown", "Option+Down", "Edit"),
            ("editor.duplicateLine", "Cmd+Shift+D", "Edit"),
            ("editor.deleteLine", "Cmd+Shift+K", "Edit"),
            ("editor.joinLines", "Ctrl+J", "Edit"),
            ("editor.indentLines", "Cmd+]", "Edit"),
            ("editor.outdentLines", "Cmd+[", "Edit"),
            ("navigation.nextDiagnostic", "F8", "Navigation"),
            ("navigation.previousDiagnostic", "Shift+F8", "Navigation"),
            ("navigation.nextGitHunk", "Option+F8", "Navigation"),
            ("navigation.previousGitHunk", "Option+Shift+F8", "Navigation"),
        ]
        for (id, chord, menuTitle) in commands {
            let binding = try XCTUnwrap(KeystrokeBinding.parse(chord))
            let descriptor = try XCTUnwrap(app.commandRegistry.command(withID: id))
            XCTAssertEqual(descriptor.defaultBinding, binding)
            XCTAssertEqual(descriptor.activeBinding, binding)

            let submenu = try XCTUnwrap(menu.items.compactMap(\.submenu).first { $0.title == menuTitle })
            let item = try XCTUnwrap(submenu.items.first { $0.representedObject as? String == id })
            let equivalent = CommandRegistry.menuKeyEquivalent(for: binding)
            XCTAssertEqual(item.keyEquivalent, equivalent.keyEquivalent)
            XCTAssertEqual(item.keyEquivalentModifierMask, equivalent.modifierMask)
            XCTAssertNotNil(item.action)
        }
    }

    func testExistingMoveKeymapOverridesResolveToCanonicalCommands() throws {
        let legacy = try XCTUnwrap(KeystrokeBinding.parse("Ctrl+Up"))
        let modern = try XCTUnwrap(KeystrokeBinding.parse("Ctrl+Shift+Up"))
        let registry = CommandRegistry(keymap: KeymapConfig(bindingsByCommandID: ["edit.moveLineUp": legacy]))
        XCTAssertEqual(registry.activeBinding(for: "editor.moveLineUp"), legacy)
        XCTAssertEqual(registry.allCommands().filter { $0.title == "Move Line Up" }.count, 1)

        registry.applyKeymap(KeymapConfig(bindingsByCommandID: [
            "edit.moveLineUp": legacy,
            "editor.moveLineUp": modern,
        ]))
        XCTAssertEqual(registry.activeBinding(for: "editor.moveLineUp"), modern)
    }

    func testEditorTabIndentsMultipleSelectedLinesAndBacktabOutdents() {
        let workspace = WorkspaceController(config: AxiomConfig(tabWidth: 2))
        let editor = makeEditor(in: workspace, text: "a\nb\nc")
        editor.controller.document.selections = SelectionSet([Selection(anchor: 0, head: 3)])

        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(editor.controller.document.rope.toString(), "  a\n  b\nc")
        editor.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        XCTAssertEqual(editor.controller.document.rope.toString(), "a\nb\nc")

        editor.controller.document.selections = .caret(at: 1)
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(editor.controller.document.rope.toString(), "a  \nb\nc")
    }

    func testEditorHandlesLineEditingKeyEvents() throws {
        let workspace = WorkspaceController(config: AxiomConfig(tabWidth: 2))
        let editor = makeEditor(in: workspace, text: "a\n  b\nc")
        editor.controller.document.selections = .caret(at: 4)
        let up = try XCTUnwrap(UnicodeScalar(NSUpArrowFunctionKey)).description
        let down = try XCTUnwrap(UnicodeScalar(NSDownArrowFunctionKey)).description

        try press(up, flags: [.option, .numericPad, .function], keyCode: 126, in: editor)
        XCTAssertEqual(editor.controller.document.rope.toString(), "  b\na\nc")
        try press(down, flags: [.option, .numericPad, .function], keyCode: 125, in: editor)
        XCTAssertEqual(editor.controller.document.rope.toString(), "a\n  b\nc")
        try press("]", flags: .command, keyCode: 30, in: editor)
        XCTAssertEqual(editor.controller.document.rope.toString(), "a\n    b\nc")
        try press("[", flags: .command, keyCode: 33, in: editor)
        XCTAssertEqual(editor.controller.document.rope.toString(), "a\n  b\nc")
        try press("D", flags: [.command, .shift], keyCode: 2, in: editor)
        XCTAssertEqual(editor.controller.document.rope.toString(), "a\n  b\n  b\nc")
        try press("K", flags: [.command, .shift], keyCode: 40, in: editor)
        XCTAssertEqual(editor.controller.document.rope.toString(), "a\n  b\nc")

        editor.controller.document.selections = .caret(at: 0)
        try press("j", characters: "\n", flags: .control, keyCode: 38, in: editor)
        XCTAssertEqual(editor.controller.document.rope.toString(), "a b\nc")
    }

    func testMoveOverrideAppliesInNewTabAndCommandStillExecutes() throws {
        let workspace = WorkspaceController(config: .default)
        let registry = CommandRegistry(keymap: KeymapConfig(bindingsByCommandID: [
            "editor.moveLineUp": try XCTUnwrap(KeystrokeBinding.parse("Ctrl+Up")),
        ]))
        let window = EditorWindowController(workspace: workspace, commandRegistry: registry)
        window.newTab(nil)
        let editor = window.editorView
        editor.controller.document.insertText("a\nb")
        editor.controller.document.selections = .caret(at: 2)

        let up = try XCTUnwrap(UnicodeScalar(NSUpArrowFunctionKey)).description
        try press(up, flags: [.option, .numericPad, .function], keyCode: 126, in: editor)
        XCTAssertEqual(editor.controller.document.rope.toString(), "a\nb")
        editor.controller.document.selections = .caret(at: 2)
        XCTAssertTrue(window.executeCommand(id: "editor.moveLineUp"))
        XCTAssertEqual(editor.controller.document.rope.toString(), "b\na")
    }

    func testInlineDiagnosticsRevealAllLineDiagnosticsAndRespectSettingsToggle() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "axiom-inline-diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let configURL = dir.appending(path: "config.toml")

        let settings = SettingsWindowController(configFileURL: configURL, fallbackConfig: .default)
        defer { settings.window?.close() }
        XCTAssertEqual(settings.showInlineDiagnosticsCheckbox.state, .on)
        settings.showInlineDiagnosticsCheckbox.state = .off
        _ = settings.showInlineDiagnosticsCheckbox.sendAction(
            settings.showInlineDiagnosticsCheckbox.action,
            to: settings.showInlineDiagnosticsCheckbox.target
        )
        XCTAssertFalse(settings.currentConfig.showInlineDiagnostics)

        let workspace = WorkspaceController(config: .default)
        let windowController = EditorWindowController(workspace: workspace)
        windowController.suppressWelcomeView = true
        defer { windowController.window?.close() }
        let pane = try XCTUnwrap(windowController.activePaneViewController)
        pane.editorView.controller.document.insertText("let value = brokenCall()")
        pane.editorView.controller.document.selections = .caret(at: 4)

        let longError = String(repeating: "cannot convert value of type Int to expected argument type String ", count: 3)
        let secondaryWarning = "result of call to brokenCall is unused"
        let lineDiagnostics = [
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 0, character: 12), end: LSPPosition(line: 0, character: 22)),
                severity: .warning,
                source: "swiftc",
                message: secondaryWarning
            ),
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 0, character: 4), end: LSPPosition(line: 0, character: 9)),
                severity: .error,
                source: "sourcekit",
                message: longError
            ),
        ]
        pane.editorView.diagnostics = lineDiagnostics

        let ordered = pane.editorView.diagnostics(onLine: 0)
        XCTAssertEqual(ordered.map(\.severity), [.error, .warning])
        let formatted = EditorWindowController.formatLineDiagnostics(ordered)
        XCTAssertTrue(formatted.contains("[Error (sourcekit)] \(longError)"))
        XCTAssertTrue(formatted.contains("[Warning (swiftc)] \(secondaryWarning)"))
        XCTAssertNotNil(pane.editorView.inlineDiagnosticRect(forLine: 0))

        // Editable text and selection remain untouched.
        XCTAssertEqual(pane.editorView.controller.document.rope.toString(), "let value = brokenCall()")
        XCTAssertEqual(pane.editorView.controller.document.selections, .caret(at: 4))
        XCTAssertTrue(windowController.executeCommand(id: "lsp.showLineDiagnostics"))
        XCTAssertEqual(pane.editorView.controller.document.selections, .caret(at: 4))

        // Disabling inline diagnostics clears inline rect while keeping Problems/navigation data intact.
        pane.editorView.controller.config.showInlineDiagnostics = false
        XCTAssertNil(pane.editorView.inlineDiagnosticRect(forLine: 0))
        XCTAssertEqual(pane.editorView.diagnostics(onLine: 0).count, 2)
    }

    func testInlineDiagnosticHitRectClipsAtGutterAndSupportsLongLinesAndWideText() throws {
        let workspace = WorkspaceController(config: .default)
        let longLine = String(repeating: "a", count: 160)
        let editor = makeEditor(in: workspace, text: "let x = 1\n\(longLine)\nlet y = 2")
        editor.frame = NSRect(x: 0, y: 0, width: 380, height: 220)
        editor.layout()

        editor.diagnostics = [
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 0, character: 4), end: LSPPosition(line: 0, character: 5)),
                severity: .warning,
                message: "Short line warning message"
            ),
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 1, character: 10), end: LSPPosition(line: 1, character: 12)),
                severity: .error,
                message: "Long line error"
            ),
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 2, character: 4), end: LSPPosition(line: 2, character: 5)),
                severity: .error,
                message: "漢字🚀寬字元"
            ),
        ]

        let gutterWidth = editor.viewport.gutterWidth(lineCount: 3)
        let longLineRect = try XCTUnwrap(editor.inlineDiagnosticRect(forLine: 1))
        XCTAssertGreaterThanOrEqual(longLineRect.minX, gutterWidth)
        XCTAssertLessThan(longLineRect.maxX, editor.bounds.width)

        let wideRect = try XCTUnwrap(editor.inlineDiagnosticRect(forLine: 2))
        XCTAssertGreaterThan(wideRect.width, CGFloat("漢字🚀寬字元".count) * editor.viewport.metrics.cellWidthPoints)

        let horizontal = try XCTUnwrap(editor.subviews.compactMap { $0 as? NSScroller }
            .first { $0.bounds.width > $0.bounds.height })
        horizontal.doubleValue = 0.25
        XCTAssertTrue(horizontal.sendAction(horizontal.action, to: horizontal.target))
        if let scrolledRect = editor.inlineDiagnosticRect(forLine: 0) {
            XCTAssertGreaterThanOrEqual(scrolledRect.minX, gutterWidth)
            XCTAssertFalse(scrolledRect.contains(NSPoint(x: gutterWidth * 0.5, y: scrolledRect.midY)))
        }
    }

    private func press(
        _ key: String,
        characters: String? = nil,
        flags: NSEvent.ModifierFlags,
        keyCode: UInt16,
        in editor: EditorView
    ) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: editor.window?.windowNumber ?? 0,
            context: nil,
            characters: characters ?? key,
            charactersIgnoringModifiers: key,
            isARepeat: false,
            keyCode: keyCode
        ))
        editor.keyDown(with: event)
    }

    private func makeEditor(in workspace: WorkspaceController, text: String) -> EditorView {
        let controller = workspace.activeEditor
        controller.document.insertText(text)
        controller.document.selections = .caret(at: 0)
        return EditorView(controller: controller, frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    }

    private func diagnostic(line: Int, character: Int) -> LSPDiagnostic {
        LSPDiagnostic(
            range: LSPRange(
                start: LSPPosition(line: line, character: character),
                end: LSPPosition(line: line, character: character + 1)
            ),
            severity: .warning,
            message: "Diagnostic"
        )
    }
}
