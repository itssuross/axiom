import AppKit
import AxiomApp
import AxiomCore
import AxiomLSP
import Foundation
import XCTest

@MainActor
final class CommandPaletteAndRefactoringTests: XCTestCase {
    private func makeTempDirectory(prefix: String = "axiom-m92") throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeMockFormattingLSPServer(in directory: URL) throws -> URL {
        let scriptURL = directory.appendingPathComponent("mock-format-lsp.py")
        let script = """
        #!/usr/bin/env python3
        import json
        import sys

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
            if method == "initialize":
                send_message({
                    "jsonrpc": "2.0",
                    "id": msg_id,
                    "result": {
                        "capabilities": {
                            "textDocumentSync": 1,
                            "documentFormattingProvider": True
                        }
                    }
                })
            elif method == "textDocument/formatting":
                options = msg.get("params", {}).get("options", {})
                tab_size = options.get("tabSize", 4)
                insert_spaces = options.get("insertSpaces", True)
                indent = (" " * tab_size) if insert_spaces else "\\t"
                send_message({
                    "jsonrpc": "2.0",
                    "id": msg_id,
                    "result": [
                        {
                            "range": {
                                "start": {"line": 0, "character": 0},
                                "end": {"line": 0, "character": 11}
                            },
                            "newText": f"{indent}let formatted = 1"
                        }
                    ]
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

    func testCommandRegistryAppliesDefaultAndKeymapOverridesToMenuItems() {
        let keymap = KeymapConfig.load(fromTOML: """
        [bindings]
        "workbench.commandPalette" = "Cmd+Shift+K"
        "lsp.renameSymbol" = "Cmd+Option+R"
        "lsp.findReferences" = "Shift+F12"
        """)
        let registry = CommandRegistry(keymap: keymap)

        XCTAssertEqual(registry.activeBinding(for: "workbench.commandPalette"), KeystrokeBinding.parse("Cmd+Shift+K"))
        XCTAssertEqual(registry.activeBinding(for: "lsp.renameSymbol"), KeystrokeBinding.parse("Cmd+Option+R"))
        XCTAssertEqual(registry.activeBinding(for: "lsp.findReferences"), KeystrokeBinding.parse("Shift+F12"))
        XCTAssertEqual(registry.activeBinding(for: "editor.formatDocument"), KeystrokeBinding.parse("Option+Shift+F"))

        let rootMenu = NSMenu()
        let subMenu = NSMenu(title: "Test")
        let paletteItem = NSMenuItem(title: "Command Palette…", action: nil, keyEquivalent: "")
        paletteItem.representedObject = "workbench.commandPalette"
        let renameItem = NSMenuItem(title: "Rename Symbol…", action: nil, keyEquivalent: "")
        renameItem.representedObject = "lsp.renameSymbol"
        let referencesItem = NSMenuItem(title: "Find All References", action: nil, keyEquivalent: "")
        referencesItem.representedObject = "lsp.findReferences"
        let formatItem = NSMenuItem(title: "Format Document", action: nil, keyEquivalent: "")
        formatItem.representedObject = "editor.formatDocument"
        subMenu.addItem(paletteItem)
        subMenu.addItem(renameItem)
        subMenu.addItem(referencesItem)
        subMenu.addItem(formatItem)

        let holder = NSMenuItem()
        holder.submenu = subMenu
        rootMenu.addItem(holder)

        registry.applyBindings(to: rootMenu)

        XCTAssertEqual(paletteItem.keyEquivalent, "k")
        XCTAssertEqual(paletteItem.keyEquivalentModifierMask, [.command, .shift])

        XCTAssertEqual(renameItem.keyEquivalent, "r")
        XCTAssertEqual(renameItem.keyEquivalentModifierMask, [.command, .option])

        XCTAssertEqual(referencesItem.keyEquivalent, String(UnicodeScalar(NSF12FunctionKey)!))
        XCTAssertEqual(referencesItem.keyEquivalentModifierMask, [.shift])

        XCTAssertEqual(formatItem.keyEquivalent, "f")
        XCTAssertEqual(formatItem.keyEquivalentModifierMask, [.option, .shift])

        registry.applyKeymap(.empty)
        registry.applyBindings(to: rootMenu)

        XCTAssertEqual(renameItem.keyEquivalent, String(UnicodeScalar(NSF2FunctionKey)!))
        XCTAssertEqual(renameItem.keyEquivalentModifierMask, [])
    }

    func testCommandPaletteFuzzyFilteringShortcutDisplayAndKeyboardExecution() {
        let keymap = KeymapConfig.load(fromTOML: """
        [bindings]
        "lsp.renameSymbol" = "Cmd+Option+R"
        """)
        let registry = CommandRegistry(keymap: keymap)

        var executedCommandID: String?
        var dismissCount = 0
        let palette = CommandPaletteController { commandID in
            executedCommandID = commandID
        }
        palette.onDismiss = {
            dismissCount += 1
        }

        XCTAssertTrue(palette.panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(palette.panel.styleMask.contains(.borderless))
        XCTAssertTrue(palette.panel.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(palette.panel.canBecomeKey)

        palette.configure(commands: registry.allCommands())
        XCTAssertGreaterThan(palette.displayedRowCount, 10)
        XCTAssertEqual(palette.selectedRowIndex, 0)

        let dummyTextView = NSTextView()
        XCTAssertTrue(palette.control(palette.searchField, textView: dummyTextView, doCommandBy: #selector(NSResponder.moveUp(_:))))
        XCTAssertEqual(palette.selectedRowIndex, 0)

        XCTAssertTrue(palette.control(palette.searchField, textView: dummyTextView, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertEqual(palette.selectedRowIndex, 1)

        palette.updateQuery("rename symbol")
        XCTAssertEqual(palette.displayedCommandIDs.first, "lsp.renameSymbol")
        XCTAssertEqual(palette.filteredCommands.first?.activeBinding?.displayString, "⌥⌘R")

        let cell = palette.tableView(palette.tableView, viewFor: nil, row: 0)
        let shortcutLabel = cell?.viewWithTag(3) as? NSTextField
        XCTAssertEqual(shortcutLabel?.stringValue, "⌥⌘R")

        XCTAssertTrue(palette.control(palette.searchField, textView: dummyTextView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(executedCommandID, "lsp.renameSymbol")

        let priorDismiss = dismissCount
        XCTAssertTrue(palette.control(palette.searchField, textView: dummyTextView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(dismissCount, priorDismiss + 1)
    }

    func testRenameSymbolPopoverConfirmEmptyGuardAndEscapeDismissal() {
        var confirmedNames: [String] = []
        var dismissCount = 0

        let popover = RenameSymbolPopoverController { newName in
            confirmedNames.append(newName)
        }
        popover.onDismiss = {
            dismissCount += 1
        }

        popover.configure(initialName: "oldSymbol")
        XCTAssertEqual(popover.nameField.stringValue, "oldSymbol")

        let dummyTextView = NSTextView()
        popover.nameField.stringValue = "  renamedSymbol  "
        XCTAssertTrue(popover.control(popover.nameField, textView: dummyTextView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(confirmedNames, ["renamedSymbol"])

        popover.nameField.stringValue = "   "
        XCTAssertTrue(popover.control(popover.nameField, textView: dummyTextView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(confirmedNames, ["renamedSymbol"])

        let anchorWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        anchorWindow.isReleasedWhenClosed = false
        defer { anchorWindow.close() }
        anchorWindow.makeKeyAndOrderFront(nil)
        let anchor = anchorWindow.contentView!
        popover.show(initialName: "oldSymbol", relativeTo: anchor.bounds, of: anchor)
        XCTAssertTrue(popover.isShown)
        let priorDismiss = dismissCount
        XCTAssertTrue(popover.control(popover.nameField, textView: dummyTextView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(dismissCount, priorDismiss + 1)
    }

    func testReferencesPaletteDisplaysRelativePathsLinePreviewsFiltersAndSelects() throws {
        let root = try makeTempDirectory(prefix: "axiom-refs")
        defer { try? FileManager.default.removeItem(at: root) }

        let sourcesDir = root.appendingPathComponent("Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: sourcesDir, withIntermediateDirectories: true)

        let alphaURL = sourcesDir.appendingPathComponent("Alpha.swift")
        let betaURL = sourcesDir.appendingPathComponent("Beta.swift")
        try "struct Alpha {\n    let targetValue = 42\n}\n".write(to: alphaURL, atomically: true, encoding: .utf8)
        try "func useAlpha() {\n    print(targetValue)\n}\n".write(to: betaURL, atomically: true, encoding: .utf8)

        let loc1 = LSPLocation(
            uri: LSPURI.fromFileURL(alphaURL),
            range: LSPRange(start: LSPPosition(line: 1, character: 8), end: LSPPosition(line: 1, character: 19))
        )
        let loc2 = LSPLocation(
            uri: LSPURI.fromFileURL(betaURL),
            range: LSPRange(start: LSPPosition(line: 1, character: 10), end: LSPPosition(line: 1, character: 21))
        )

        var selectedLocation: LSPLocation?
        let palette = ReferencesPaletteController { location in
            selectedLocation = location
        }

        palette.configure(locations: [loc1, loc2], workspaceRootURL: root)
        XCTAssertEqual(palette.displayedRowCount, 2)
        XCTAssertEqual(palette.filteredEntries[0].relativePath, "Sources/Alpha.swift")
        XCTAssertEqual(palette.filteredEntries[0].lineNumber, 2)
        XCTAssertEqual(palette.filteredEntries[0].columnNumber, 9)
        XCTAssertEqual(palette.filteredEntries[0].preview, "let targetValue = 42")

        XCTAssertEqual(palette.filteredEntries[1].relativePath, "Sources/Beta.swift")
        XCTAssertEqual(palette.filteredEntries[1].preview, "print(targetValue)")

        palette.updateQuery("Beta")
        XCTAssertEqual(palette.displayedRowCount, 1)
        XCTAssertEqual(palette.filteredEntries[0].location, loc2)

        let dummyTextView = NSTextView()
        XCTAssertTrue(palette.control(palette.searchField, textView: dummyTextView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(selectedLocation, loc2)
    }

    func testWorkspaceFormatActiveDocumentFormatOnSaveAndSettingsSync() async throws {
        let root = try makeTempDirectory(prefix: "axiom-format")
        defer { try? FileManager.default.removeItem(at: root) }

        let mockServerURL = try writeMockFormattingLSPServer(in: root)
        let configURL = root.appendingPathComponent("config.toml")
        let settings = SettingsWindowController(configFileURL: configURL, themesDirectory: root)
        XCTAssertEqual(settings.formatOnSaveCheckbox.state, .off)

        settings.formatOnSaveCheckbox.state = .on
        settings.formatOnSaveCheckbox.sendAction(settings.formatOnSaveCheckbox.action, to: settings.formatOnSaveCheckbox.target)
        XCTAssertTrue(settings.currentConfig.formatOnSave)

        let persisted = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertTrue(persisted.contains("format_on_save = true"))

        let fileURL = root.appendingPathComponent("Main.swift")
        let original = "let raw = 1\n"
        try original.write(to: fileURL, atomically: true, encoding: .utf8)

        let config = AxiomConfig(
            tabWidth: 2,
            insertSpaces: true,
            formatOnSave: true,
            lspServers: ["swift": [mockServerURL.path]]
        )
        let workspace = WorkspaceController(config: config)
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: fileURL)

        await workspace.lspManager.documentOpened(
            url: fileURL,
            language: .swift,
            text: workspace.activeEditor.document.rope.toString()
        )

        await workspace.formatActiveDocument()
        XCTAssertEqual(workspace.activeEditor.document.rope.toString(), "  let formatted = 1\n")
        XCTAssertTrue(workspace.activeEditor.document.isDirty)

        XCTAssertTrue(workspace.activeEditor.document.undo())
        XCTAssertEqual(workspace.activeEditor.document.rope.toString(), original)

        let didSave = try await workspace.saveActiveDocument()
        XCTAssertTrue(didSave)
        XCTAssertEqual(workspace.activeEditor.document.rope.toString(), "  let formatted = 1\n")
        XCTAssertFalse(workspace.activeEditor.document.isDirty)

        let diskText = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertEqual(diskText, "  let formatted = 1\n")

        await workspace.lspManager.shutdownAll()
    }
}
