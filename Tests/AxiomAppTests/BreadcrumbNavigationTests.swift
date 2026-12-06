import AppKit
import AxiomCore
import AxiomFS
import AxiomLSP
import AxiomRender
import XCTest
@testable import AxiomApp

@MainActor
final class BreadcrumbNavigationTests: XCTestCase {
    func testSplitPaneBreadcrumbsAndPaletteShareOneDelayedSymbolRequest() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "axiom-shared-symbols-\(UUID().uuidString)")
        let root = base.appending(path: "workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let source = base.appending(path: "MockServer.swift")
        let binary = base.appending(path: "mock-server")
        let record = base.appending(path: "requests")
        let release = base.appending(path: "release")
        try Self.delayedSymbolServer.write(to: source, atomically: true, encoding: .utf8)
        try Data().write(to: record)

        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        compiler.arguments = ["-warnings-as-errors", source.path, "-o", binary.path]
        try compiler.run()
        compiler.waitUntilExit()
        XCTAssertEqual(compiler.terminationStatus, 0)

        let file = root.appending(path: "Shared.swift")
        try "struct Shared {}\n".write(to: file, atomically: true, encoding: .utf8)
        let config = try AxiomConfig.load(fromTOML: "[lsp]\nswift = \"\(binary.path)\"")
        let workspace = WorkspaceController(config: config)
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: file)

        workspace.notifyDocumentChanged(url: file, text: "struct Intermediate {}")
        workspace.notifyDocumentChanged(url: file, text: "struct Shared {}")

        let windowController = EditorWindowController(workspace: workspace)
        windowController.suppressWelcomeView = true
        defer {
            try? Data().write(to: release)
            windowController.window?.close()
            workspace.shutdownLSP()
        }
        let firstPane = try XCTUnwrap(windowController.activePaneViewController)
        let version = try XCTUnwrap(workspace.documentVersion(for: file))
        for _ in 0..<200 where (try Data(contentsOf: record)).isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(try String(contentsOf: record, encoding: .utf8), "request\n")

        windowController.splitRight()
        try workspace.openFile(url: file)
        let secondPane = try XCTUnwrap(windowController.activePaneViewController)
        XCTAssertFalse(firstPane === secondPane)
        XCTAssertEqual(workspace.documentVersion(for: file), version)
        let existingPanels = Set(NSApp.windows.filter { $0 is SymbolPalettePanel }.map(ObjectIdentifier.init))
        windowController.showDocumentSymbols()
        XCTAssertTrue(firstPane.documentSymbols.isEmpty)
        XCTAssertTrue(secondPane.documentSymbols.isEmpty)
        try Data().write(to: release)

        func paletteAppeared() -> Bool {
            NSApp.windows.contains { $0 is SymbolPalettePanel && $0.isVisible && !existingPanels.contains(ObjectIdentifier($0)) }
        }
        for _ in 0..<200 {
            if !firstPane.documentSymbols.isEmpty && !secondPane.documentSymbols.isEmpty && paletteAppeared() { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(firstPane.documentSymbols.map(\.name), ["Shared"])
        XCTAssertEqual(secondPane.documentSymbols.map(\.name), ["Shared"])
        XCTAssertTrue(paletteAppeared())
        XCTAssertEqual(try String(contentsOf: record, encoding: .utf8), "request\n")
        await workspace.lspManager.shutdownAll()
    }

    private static let delayedSymbolServer = #"""
    import Foundation

    let input = FileHandle.standardInput
    let output = FileHandle.standardOutput
    let directory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let record = try FileHandle(forWritingTo: directory.appending(path: "requests"))
    let release = directory.appending(path: "release")

    func readMessage() throws -> [String: Any]? {
        var header = Data()
        let terminator = Data([13, 10, 13, 10])
        while header.suffix(4) != terminator {
            guard let byte = try input.read(upToCount: 1), !byte.isEmpty else { return nil }
            header.append(byte)
        }
        let text = String(decoding: header, as: UTF8.self)
        guard let length = Int(text.dropFirst("Content-Length: ".count).trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }
        return try JSONSerialization.jsonObject(with: input.readData(ofLength: length)) as? [String: Any]
    }

    func send(_ result: Any, to id: Any) throws {
        let payload = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])
        try output.write(contentsOf: Data("Content-Length: \(payload.count)\r\n\r\n".utf8) + payload)
    }

    var versions: [Int] = []
    var text = ""
    while let message = try readMessage() {
        let method = message["method"] as? String
        let id = message["id"] ?? 0
        switch method {
        case "initialize":
            try send(["capabilities": ["textDocumentSync": 1, "documentSymbolProvider": true]], to: id)
        case "textDocument/didOpen", "textDocument/didChange":
            if let params = message["params"] as? [String: Any],
               let document = params["textDocument"] as? [String: Any],
               let version = document["version"] as? Int {
                versions.append(version)
                let changes = params["contentChanges"] as? [[String: Any]]
                text = document["text"] as? String ?? changes?.last?["text"] as? String ?? ""
            }
        case "textDocument/documentSymbol":
            try record.write(contentsOf: Data("request\n".utf8))
            for _ in 0..<500 where !FileManager.default.fileExists(atPath: release.path) {
                Thread.sleep(forTimeInterval: 0.01)
            }
            let position = ["line": 0, "character": 0]
            let range = ["start": position, "end": position]
            let name = versions == [1, 2, 3] && text == "struct Shared {}" ? "Shared" : "OutOfOrder"
            try send([["name": name, "kind": 23, "range": range, "selectionRange": range]], to: id)
        case "shutdown":
            try send(NSNull(), to: id)
        case "exit":
            exit(0)
        default:
            break
        }
    }
    """#

    func testBreadcrumbsShowNestedSymbolsAndUpdateOnCaretAndTabSwitch() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "axiom-breadcrumb-\(UUID().uuidString)")
        let srcDir = root.appending(path: "Sources")
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let alphaURL = srcDir.appending(path: "Alpha.swift")
        let betaURL = srcDir.appending(path: "Beta.swift")
        let alphaSource = """
        struct Alpha {
            func first() {
                let x = 1
            }

            func second() {
                let y = 2
            }
        }
        """
        try alphaSource.write(to: alphaURL, atomically: true, encoding: .utf8)
        try "let beta = 42\n".write(to: betaURL, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: alphaURL)

        let windowController = EditorWindowController(workspace: workspace)
        windowController.suppressWelcomeView = true
        defer { windowController.window?.close() }
        let pane = try XCTUnwrap(windowController.activePaneViewController)

        let outer = LSPDocumentSymbol(
            name: "Alpha",
            kind: .struct,
            range: LSPRange(start: LSPPosition(line: 0, character: 0), end: LSPPosition(line: 8, character: 1)),
            selectionRange: LSPRange(start: LSPPosition(line: 0, character: 7), end: LSPPosition(line: 0, character: 12)),
            depth: 0
        )
        let firstFn = LSPDocumentSymbol(
            name: "first",
            kind: .method,
            range: LSPRange(start: LSPPosition(line: 1, character: 4), end: LSPPosition(line: 3, character: 5)),
            selectionRange: LSPRange(start: LSPPosition(line: 1, character: 9), end: LSPPosition(line: 1, character: 14)),
            containerName: "Alpha",
            depth: 1
        )
        let secondFn = LSPDocumentSymbol(
            name: "second",
            kind: .method,
            range: LSPRange(start: LSPPosition(line: 5, character: 4), end: LSPPosition(line: 7, character: 5)),
            selectionRange: LSPRange(start: LSPPosition(line: 5, character: 9), end: LSPPosition(line: 5, character: 15)),
            containerName: "Alpha",
            depth: 1
        )

        let alphaVersion = workspace.documentVersion(for: alphaURL)
        XCTAssertTrue(pane.applyDocumentSymbols([outer, firstFn, secondFn], for: alphaURL, version: alphaVersion))

        let line2Offset = pane.editorView.controller.document.rope.byteOffset(for: TextPoint(line: 2, utf8Column: 8))
        pane.editorView.controller.document.selections = .caret(at: line2Offset)
        pane.syncMetadata()
        XCTAssertEqual(
            pane.breadcrumbBarView.displayedSegments.map(\.title),
            ["Sources", "Alpha.swift", "Alpha", "first"]
        )

        let line6Offset = pane.editorView.controller.document.rope.byteOffset(for: TextPoint(line: 6, utf8Column: 8))
        pane.editorView.controller.document.selections = .caret(at: line6Offset)
        pane.syncMetadata()
        XCTAssertEqual(
            pane.breadcrumbBarView.displayedSegments.map(\.title),
            ["Sources", "Alpha.swift", "Alpha", "second"]
        )

        // Parent symbol breadcrumb menu offers Go to Alpha and child symbols first/second.
        let outerIndex = try XCTUnwrap(pane.breadcrumbBarView.displayedSegments.firstIndex { $0.title == "Alpha" })
        let items = pane.breadcrumbBarView.menuItems(forSegmentAt: outerIndex)
        XCTAssertTrue(items.contains { $0.title == "Go to Alpha" })
        let firstChildItem = try XCTUnwrap(items.first { $0.title.hasPrefix("first") })
        let action = try XCTUnwrap(firstChildItem.action)
        XCTAssertTrue(NSApplication.shared.sendAction(action, to: firstChildItem.target, from: firstChildItem))
        let jumpedPoint = pane.editorView.controller.document.rope.point(
            forByteOffset: pane.editorView.controller.document.selections.primary.head
        )
        XCTAssertEqual(jumpedPoint.line, 1)

        // Switching tabs clears stale symbols while keeping file-path navigation usable.
        try workspace.openFile(url: betaURL)
        XCTAssertEqual(
            pane.breadcrumbBarView.displayedSegments.map(\.title),
            ["Sources", "Beta.swift"]
        )

        // Stale symbol response for previous document or old version is rejected.
        XCTAssertFalse(pane.applyDocumentSymbols([outer, firstFn], for: alphaURL, version: alphaVersion))
        let betaVersion = workspace.documentVersion(for: betaURL)
        XCTAssertFalse(pane.applyDocumentSymbols([outer], for: betaURL, version: (betaVersion ?? 0) + 99))
        XCTAssertEqual(
            pane.breadcrumbBarView.displayedSegments.map(\.title),
            ["Sources", "Beta.swift"]
        )

        // File navigation works from directory breadcrumb even with zero symbols.
        let dirMenuItems = pane.breadcrumbBarView.menuItems(forSegmentAt: 0)
        let alphaMenuItem = try XCTUnwrap(dirMenuItems.first { $0.title == "Alpha.swift" })
        let fileAction = try XCTUnwrap(alphaMenuItem.action)
        XCTAssertTrue(NSApplication.shared.sendAction(fileAction, to: alphaMenuItem.target, from: alphaMenuItem))
        XCTAssertEqual(workspace.activeEditor.fileURL?.standardizedFileURL, alphaURL.standardizedFileURL)
    }

    func testAsyncDocumentSymbolResponseRejectsStaleVersionAfterEdit() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "axiom-breadcrumb-async-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appending(path: "Sample.swift")
        try "struct Sample {\n    func run() {}\n}\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: fileURL)

        let windowController = EditorWindowController(workspace: workspace)
        windowController.suppressWelcomeView = true
        defer { windowController.window?.close() }
        let pane = try XCTUnwrap(windowController.activePaneViewController)

        let staleSymbol = LSPDocumentSymbol(
            name: "StaleSymbol",
            kind: .struct,
            range: LSPRange(start: LSPPosition(line: 0, character: 0), end: LSPPosition(line: 2, character: 1)),
            selectionRange: LSPRange(start: LSPPosition(line: 0, character: 7), end: LSPPosition(line: 0, character: 13)),
            depth: 0
        )

        pane.documentSymbolsProvider = { _ in
            try? await Task.sleep(for: .milliseconds(40))
            return [staleSymbol]
        }
        pane.refreshDocumentSymbols()

        // Mutate document version before async response completes.
        workspace.notifyDocumentChanged(url: fileURL, text: "struct Sample {\n    func updated() {}\n}\n")
        try await Task.sleep(for: .milliseconds(80))

        XCTAssertTrue(pane.documentSymbols.isEmpty)
        XCTAssertEqual(pane.breadcrumbBarView.displayedSegments.map(\.title), ["Sample.swift"])
    }

    func testCaretMovesSkipTabBarRebuildLargeMenusBoundItemsAndNarrowPaneRevealsTrailingSymbol() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "axiom-breadcrumb-perf-\(UUID().uuidString)")
        let deepDir = root
            .appending(path: "Packages")
            .appending(path: "CoreEngine")
            .appending(path: "Implementation")
            .appending(path: "Subsystems")
        try FileManager.default.createDirectory(at: deepDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = deepDir.appending(path: "VeryLongModuleControllerFile.swift")
        let source = """
        struct VeryLongOuterContainerTypeName {
            func deeplyNestedActiveSymbolMethodName() {
                let alpha = 1
                let beta = 2
            }
        }
        """
        try source.write(to: fileURL, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: fileURL)

        let windowController = EditorWindowController(workspace: workspace)
        windowController.suppressWelcomeView = true
        defer { windowController.window?.close() }
        let pane = try XCTUnwrap(windowController.activePaneViewController)

        var symbols: [LSPDocumentSymbol] = [
            LSPDocumentSymbol(
                name: "VeryLongOuterContainerTypeName",
                kind: .struct,
                range: LSPRange(start: LSPPosition(line: 0, character: 0), end: LSPPosition(line: 5, character: 1)),
                selectionRange: LSPRange(start: LSPPosition(line: 0, character: 7), end: LSPPosition(line: 0, character: 37)),
                depth: 0
            ),
            LSPDocumentSymbol(
                name: "deeplyNestedActiveSymbolMethodName",
                kind: .method,
                range: LSPRange(start: LSPPosition(line: 1, character: 4), end: LSPPosition(line: 4, character: 5)),
                selectionRange: LSPRange(start: LSPPosition(line: 1, character: 9), end: LSPPosition(line: 1, character: 43)),
                containerName: "VeryLongOuterContainerTypeName",
                depth: 1
            ),
        ]
        for i in 0..<260 {
            let line = 10 + i
            symbols.append(LSPDocumentSymbol(
                name: "Symbol\(i)",
                kind: .function,
                range: LSPRange(start: LSPPosition(line: line, character: 0), end: LSPPosition(line: line, character: 12)),
                selectionRange: LSPRange(start: LSPPosition(line: line, character: 5), end: LSPPosition(line: line, character: 10)),
                depth: 0
            ))
        }

        let version = workspace.documentVersion(for: fileURL)
        XCTAssertTrue(pane.applyDocumentSymbols(symbols, for: fileURL, version: version))

        let baselineTabRebuilds = pane.tabBarView.rebuildCount
        for line in 2...3 {
            let offset = pane.editorView.controller.document.rope.byteOffset(for: TextPoint(line: line, utf8Column: 8))
            pane.editorView.controller.document.selections = .caret(at: offset)
            pane.syncMetadata()
        }
        XCTAssertEqual(pane.tabBarView.rebuildCount, baselineTabRebuilds)

        pane.breadcrumbBarView.frame = NSRect(x: 0, y: 0, width: 220, height: BreadcrumbBarView.height)
        pane.breadcrumbBarView.layoutSubtreeIfNeeded()
        let lastFrame = try XCTUnwrap(pane.breadcrumbBarView.lastSegmentFrame)
        let visibleRect = pane.breadcrumbBarView.visibleBreadcrumbRect
        XCTAssertGreaterThan(visibleRect.minX, 0)
        XCTAssertTrue(visibleRect.intersects(lastFrame))
        XCTAssertLessThanOrEqual(lastFrame.maxX, visibleRect.maxX + 1.0)

        let fileIndex = try XCTUnwrap(
            pane.breadcrumbBarView.displayedSegments.firstIndex { $0.title == "VeryLongModuleControllerFile.swift" }
        )
        let menuItems = pane.breadcrumbBarView.menuItems(forSegmentAt: fileIndex)
        XCTAssertTrue(menuItems.contains { !$0.isEnabled && $0.title.contains("more") })
        XCTAssertLessThanOrEqual(menuItems.count, BreadcrumbBarView.maxMenuItems + 10)
    }
}
