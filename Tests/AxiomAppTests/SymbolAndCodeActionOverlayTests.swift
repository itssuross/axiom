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

    func testWorkspaceEditRejectsStaleDocumentVersionAndAppliesMatchingVersion() async throws {
        let root = try makeTempDirectory(prefix: "axiom-versioned-edit")
        defer { try? FileManager.default.removeItem(at: root) }

        let seenMarker = root.appendingPathComponent("rename-seen")
        let releaseMarker = root.appendingPathComponent("rename-release")
        let serverURL = try writeMockVersionedRenameServer(
            in: root,
            seenMarker: seenMarker,
            releaseMarker: releaseMarker
        )

        let fileURL = root.appendingPathComponent("rename.swift")
        try "let oldName = 1\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let config = AxiomConfig(lspServers: ["swift": [serverURL.path]])
        let workspace = WorkspaceController(config: config)
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: fileURL)

        XCTAssertEqual(workspace.documentVersion(for: fileURL), 1)
        for _ in 0..<50 {
            if await workspace.lspManager.documentVersion(for: fileURL) == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        let staleRenameTask = Task {
            await workspace.lspManager.rename(for: fileURL, line: 0, character: 4, newName: "staleRename")
        }

        var sawRequest = false
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: seenMarker.path) {
                sawRequest = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(sawRequest)

        workspace.activeEditor.document.selections = .caret(at: 0)
        workspace.activeEditor.document.insertText("/*x*/  ")
        let editedText = workspace.activeEditor.document.rope.toString()
        XCTAssertEqual(editedText, "/*x*/  let oldName = 1\n")
        workspace.notifyDocumentChanged(url: fileURL, text: editedText)
        XCTAssertEqual(workspace.documentVersion(for: fileURL), 2)

        try Data("go".utf8).write(to: releaseMarker)

        let rawStaleEdit = await staleRenameTask.value
        let staleEdit = try XCTUnwrap(rawStaleEdit)
        XCTAssertEqual(staleEdit.documentChanges.count, 1)
        XCTAssertEqual(staleEdit.documentChanges[0].version, 1)

        XCTAssertFalse(workspace.applyWorkspaceEdit(staleEdit))
        XCTAssertEqual(workspace.activeEditor.document.rope.toString(), editedText)
        XCTAssertEqual(workspace.documentVersion(for: fileURL), 2)

        let rawFreshEdit = await workspace.lspManager.rename(
            for: fileURL,
            line: 0,
            character: 11,
            newName: "freshRename"
        )
        let freshEdit = try XCTUnwrap(rawFreshEdit)
        XCTAssertEqual(freshEdit.documentChanges.count, 1)
        XCTAssertEqual(freshEdit.documentChanges[0].version, 2)

        XCTAssertTrue(workspace.applyWorkspaceEdit(freshEdit))
        XCTAssertEqual(workspace.activeEditor.document.rope.toString(), "/*x*/  let freshRename = 1\n")
        XCTAssertEqual(workspace.documentVersion(for: fileURL), 3)

        workspace.notifyDocumentClosed(url: fileURL)
        XCTAssertNil(workspace.documentVersion(for: fileURL))
        workspace.notifyDocumentOpened(
            url: fileURL, language: .swift, text: workspace.activeEditor.document.rope.toString()
        )
        XCTAssertEqual(workspace.documentVersion(for: fileURL), 4)
        XCTAssertFalse(workspace.applyWorkspaceEdit(staleEdit))
        for _ in 0..<50 {
            if await workspace.lspManager.documentVersion(for: fileURL) == 4 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let reopenedVersion = await workspace.lspManager.documentVersion(for: fileURL)
        XCTAssertEqual(reopenedVersion, 4)

        await workspace.lspManager.shutdownAll()
    }

    private func writeMockVersionedRenameServer(
        in directory: URL,
        seenMarker: URL,
        releaseMarker: URL
    ) throws -> URL {
        let scriptURL = directory.appendingPathComponent("mock-versioned-rename-lsp.py")
        let script = """
        #!/usr/bin/env python3
        import json
        import os
        import sys
        import time

        SEEN = \(String(reflecting: seenMarker.path))
        RELEASE = \(String(reflecting: releaseMarker.path))

        def read_message():
            headers = {}
            while True:
                line = sys.stdin.buffer.readline()
                if not line:
                    return None
                if line in (b"\\r\\n", b"\\n"):
                    break
                decoded = line.decode("utf-8", errors="replace").strip()
                if ":" in decoded:
                    k, v = decoded.split(":", 1)
                    headers[k.strip().lower()] = v.strip()
            length = int(headers.get("content-length", "0"))
            if length <= 0:
                return None
            body = sys.stdin.buffer.read(length)
            return json.loads(body.decode("utf-8"))

        def send_message(payload):
            data = json.dumps(payload).encode("utf-8")
            header = f"Content-Length: {len(data)}\\r\\n\\r\\n".encode("utf-8")
            sys.stdout.buffer.write(header + data)
            sys.stdout.buffer.flush()

        while True:
            msg = read_message()
            if msg is None:
                break
            method = msg.get("method")
            msg_id = msg.get("id")
            params = msg.get("params") or {}
            if method == "initialize":
                send_message({
                    "jsonrpc": "2.0",
                    "id": msg_id,
                    "result": {
                        "capabilities": {
                            "textDocumentSync": 1,
                            "renameProvider": True
                        }
                    }
                })
            elif method == "textDocument/rename":
                uri = params.get("textDocument", {}).get("uri", "")
                new_name = params.get("newName", "")
                if new_name == "staleRename":
                    with open(SEEN, "w", encoding="utf-8") as handle:
                        handle.write("seen")
                    deadline = time.monotonic() + 5.0
                    while not os.path.exists(RELEASE) and time.monotonic() < deadline:
                        time.sleep(0.01)
                    send_message({
                        "jsonrpc": "2.0",
                        "id": msg_id,
                        "result": {
                            "documentChanges": [
                                {
                                    "textDocument": {"uri": uri, "version": 1},
                                    "edits": [
                                        {
                                            "range": {
                                                "start": {"line": 0, "character": 4},
                                                "end": {"line": 0, "character": 11}
                                            },
                                            "newText": new_name
                                        }
                                    ]
                                }
                            ]
                        }
                    })
                else:
                    send_message({
                        "jsonrpc": "2.0",
                        "id": msg_id,
                        "result": {
                            "documentChanges": [
                                {
                                    "textDocument": {"uri": uri, "version": 2},
                                    "edits": [
                                        {
                                            "range": {
                                                "start": {"line": 0, "character": 11},
                                                "end": {"line": 0, "character": 18}
                                            },
                                            "newText": new_name
                                        }
                                    ]
                                }
                            ]
                        }
                    })
            elif method == "shutdown":
                send_message({"jsonrpc": "2.0", "id": msg_id, "result": None})
            elif method == "exit":
                break
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        return scriptURL
    }
}
