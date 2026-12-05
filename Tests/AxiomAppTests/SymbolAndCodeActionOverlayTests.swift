import AppKit
import AxiomApp
import AxiomCore
import AxiomLSP
import Foundation
import XCTest

@MainActor
final class SymbolAndCodeActionOverlayTests: XCTestCase {
    private func makeTempDirectory(prefix: String = "axiom-overlays") throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testApplyWorkspaceEditReverseOrderAndSingleStepUndoRedo() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("sample.swift")
        let original = "let a = 1\nlet b = 2\nlet c = 3\n"
        try original.write(to: fileURL, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: fileURL)

        let uri = LSPURI.fromFileURL(fileURL)
        let workspaceEdit = LSPWorkspaceEdit(changesByURI: [
            uri: [
                LSPTextEdit(
                    range: LSPRange(
                        start: LSPPosition(line: 0, character: 4),
                        end: LSPPosition(line: 0, character: 5)
                    ),
                    newText: "alpha"
                ),
                LSPTextEdit(
                    range: LSPRange(
                        start: LSPPosition(line: 1, character: 4),
                        end: LSPPosition(line: 1, character: 5)
                    ),
                    newText: "betaValue"
                ),
                LSPTextEdit(
                    range: LSPRange(
                        start: LSPPosition(line: 2, character: 8),
                        end: LSPPosition(line: 2, character: 9)
                    ),
                    newText: "300"
                ),
            ]
        ])

        workspace.applyWorkspaceEdit(workspaceEdit)

        let expected = "let alpha = 1\nlet betaValue = 2\nlet c = 300\n"
        XCTAssertEqual(workspace.activeEditor.document.rope.toString(), expected)
        XCTAssertTrue(workspace.activeEditor.document.isDirty)

        XCTAssertTrue(workspace.activeEditor.document.undo())
        XCTAssertEqual(workspace.activeEditor.document.rope.toString(), original)
        XCTAssertFalse(workspace.activeEditor.document.isDirty)

        XCTAssertTrue(workspace.activeEditor.document.redo())
        XCTAssertEqual(workspace.activeEditor.document.rope.toString(), expected)
        XCTAssertTrue(workspace.activeEditor.document.isDirty)
    }

    func testCurrentLSPSelectionRangeDiagnosticsAtCaretAndRevealLineCharacter() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("diag.swift")
        try "let first = 1\nlet second = 2\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: fileURL)

        let editorView = EditorView(controller: workspace.activeEditor, frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        editorView.reveal(line: 1, character: 6)

        let selectionRange = workspace.currentLSPSelectionRange(in: editorView)
        XCTAssertEqual(selectionRange.start, LSPPosition(line: 1, character: 6))
        XCTAssertEqual(selectionRange.end, LSPPosition(line: 1, character: 6))

        let matchingDiagnostic = LSPDiagnostic(
            range: LSPRange(
                start: LSPPosition(line: 1, character: 4),
                end: LSPPosition(line: 1, character: 10)
            ),
            severity: .warning,
            message: "Unused variable 'second'"
        )
        let otherLineDiagnostic = LSPDiagnostic(
            range: LSPRange(
                start: LSPPosition(line: 0, character: 4),
                end: LSPPosition(line: 0, character: 9)
            ),
            severity: .error,
            message: "Other line issue"
        )
        editorView.diagnostics = [matchingDiagnostic, otherLineDiagnostic]

        let atCaret = workspace.diagnosticsAtPrimaryCaret(in: editorView)
        XCTAssertEqual(atCaret, [matchingDiagnostic])
    }

    func testSymbolPaletteFuzzyFilteringKeyboardBoundsAndReturnSelection() {
        var selectedResult: SymbolPalettePanelController.SelectionResult?
        var dismissCount = 0

        let controller = SymbolPalettePanelController { result in
            selectedResult = result
        }
        controller.onDismiss = {
            dismissCount += 1
        }

        XCTAssertTrue(controller.panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(controller.panel.styleMask.contains(.borderless))
        XCTAssertTrue(controller.panel.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(controller.panel.canBecomeKey)
        XCTAssertFalse(controller.panel.canBecomeMain)

        let symbols = [
            LSPDocumentSymbol(
                name: "WorkspaceController",
                kind: .class,
                range: LSPRange(start: LSPPosition(line: 10, character: 0), end: LSPPosition(line: 90, character: 1)),
                selectionRange: LSPRange(start: LSPPosition(line: 10, character: 6), end: LSPPosition(line: 10, character: 25)),
                depth: 0
            ),
            LSPDocumentSymbol(
                name: "applyWorkspaceEdit",
                kind: .method,
                range: LSPRange(start: LSPPosition(line: 24, character: 4), end: LSPPosition(line: 42, character: 5)),
                selectionRange: LSPRange(start: LSPPosition(line: 24, character: 9), end: LSPPosition(line: 24, character: 27)),
                depth: 1
            ),
            LSPDocumentSymbol(
                name: "openFile",
                kind: .method,
                range: LSPRange(start: LSPPosition(line: 50, character: 4), end: LSPPosition(line: 65, character: 5)),
                selectionRange: LSPRange(start: LSPPosition(line: 50, character: 9), end: LSPPosition(line: 50, character: 17)),
                depth: 1
            ),
        ]

        controller.configure(mode: .documentSymbols(symbols))
        XCTAssertEqual(controller.displayedRowCount, 3)
        XCTAssertEqual(controller.selectedRowIndex, 0)

        let dummyTextView = NSTextView()
        XCTAssertTrue(controller.control(controller.searchField, textView: dummyTextView, doCommandBy: #selector(NSResponder.moveUp(_:))))
        XCTAssertEqual(controller.selectedRowIndex, 0)

        XCTAssertTrue(controller.control(controller.searchField, textView: dummyTextView, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertEqual(controller.selectedRowIndex, 1)

        XCTAssertTrue(controller.control(controller.searchField, textView: dummyTextView, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertTrue(controller.control(controller.searchField, textView: dummyTextView, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertEqual(controller.selectedRowIndex, 2)

        controller.updateQuery("awe")
        XCTAssertEqual(controller.displayedSymbolNames, ["applyWorkspaceEdit"])
        XCTAssertEqual(controller.selectedRowIndex, 0)

        XCTAssertTrue(controller.control(controller.searchField, textView: dummyTextView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(selectedResult, .documentSymbol(symbols[1]))

        XCTAssertTrue(controller.control(controller.searchField, textView: dummyTextView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertGreaterThanOrEqual(dismissCount, 1)
    }

    func testCodeActionPopoverSelectionEmptyStateAndEscapeDismissal() {
        var chosenAction: LSPCodeAction?
        var dismissCount = 0

        let controller = CodeActionPopoverController { action in
            chosenAction = action
        }
        controller.onDismiss = {
            dismissCount += 1
        }

        controller.configure(actions: [])
        XCTAssertEqual(controller.actions.count, 0)
        XCTAssertEqual(controller.emptyStateMessage, "No code actions available")

        let firstAction = LSPCodeAction(title: "Remove unused variable", kind: "quickfix", isPreferred: false)
        let preferredAction = LSPCodeAction(title: "Replace with '_'", kind: "quickfix", isPreferred: true)
        controller.configure(actions: [firstAction, preferredAction])

        XCTAssertEqual(controller.selectedRowIndex, 1)

        controller.moveSelection(delta: -1)
        XCTAssertEqual(controller.selectedRowIndex, 0)

        controller.moveSelection(delta: -1)
        XCTAssertEqual(controller.selectedRowIndex, 0)

        controller.moveSelection(delta: 1)
        XCTAssertEqual(controller.selectedRowIndex, 1)

        controller.confirmSelection()
        XCTAssertEqual(chosenAction, preferredAction)

        let anchorWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        anchorWindow.isReleasedWhenClosed = false
        defer { anchorWindow.close() }
        anchorWindow.makeKeyAndOrderFront(nil)
        let anchor = anchorWindow.contentView!
        controller.show(actions: [firstAction], relativeTo: anchor.bounds, of: anchor)
        XCTAssertTrue(controller.isShown)
        let priorDismissCount = dismissCount
        controller.cancelOperation(nil)
        XCTAssertEqual(dismissCount, priorDismissCount + 1)
        XCTAssertFalse(controller.isShown)
    }
}
