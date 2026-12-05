import AppKit
import AxiomCore
import Foundation
import XCTest
@testable import AxiomApp

@MainActor
final class Pre1HardeningTests: XCTestCase {
    func testBinaryOpenPreservesUntitledBufferAndWorkspace() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "binary.dat")
        try Data([0x61, 0x00, 0x62]).write(to: url)
        let workspace = WorkspaceController(config: .default)
        let original = workspace.activeEditor
        var rejected: [URL] = []
        workspace.onBinaryFileRejected = { rejected.append($0) }

        XCTAssertFalse(try workspace.openFile(at: url))

        XCTAssertEqual(rejected, [url.standardizedFileURL])
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertTrue(workspace.activeEditor === original)
        XCTAssertNil(original.fileURL)
        XCTAssertTrue(original.document.rope.isEmpty)
        XCTAssertNil(workspace.rootURL)
    }

    func testWindowShowsBinaryNoticeAndPreservesActiveFile() throws {
        _ = NSApplication.shared
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = root.appending(path: "notes.txt")
        let binary = root.appending(path: "binary.dat")
        try Data("notes".utf8).write(to: text)
        try Data([0x61, 0x00, 0x62]).write(to: binary)
        let controller = EditorWindowController(
            workspace: WorkspaceController(config: .default),
            sessionStore: WorkspaceSessionStore(baseDirectoryURL: root.appending(path: "sessions"))
        )
        defer { controller.window?.close() }

        controller.openFile(at: text)
        controller.openFile(at: binary)

        XCTAssertEqual(controller.controller.fileURL, text.standardizedFileURL)
        XCTAssertEqual(controller.workspace.tabs.count, 1)
        XCTAssertEqual(controller.statusBarView.fileLabel.stringValue, "Cannot open binary file in text editor: binary.dat")
    }

    func testCleanExternalReloadClampsCaretAndScroll() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "notes.txt")
        try Data("one\ntwo\nthree".utf8).write(to: url)
        let workspace = WorkspaceController(config: .default)
        try workspace.openFile(url: url)
        let editor = workspace.activeEditor
        editor.document.selections = .caret(at: editor.document.rope.byteCount)
        workspace.setScrollTopLine(2, for: editor)

        try Data("漢".utf8).write(to: url, options: .atomic)
        workspace.handleExternalFileChanges(at: [url])

        XCTAssertTrue(workspace.activeEditor === editor)
        XCTAssertEqual(editor.document.rope.toString(), "漢")
        XCTAssertEqual(editor.document.selections.primary.head, 3)
        XCTAssertEqual(workspace.scrollTopLine(for: editor), 0)
        XCTAssertFalse(editor.document.isDirty)

        editor.document.selections = .caret(at: 3)
        try Data("🙂!".utf8).write(to: url, options: .atomic)
        workspace.handleExternalFileChanges(at: [url])
        XCTAssertEqual(editor.document.selections.primary.head, 0)
    }

    func testDirtyExternalConflictPreservesBufferUntilExplicitReload() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "notes.txt")
        try Data("original".utf8).write(to: url)
        let workspace = WorkspaceController(config: .default)
        try workspace.openFile(url: url)
        let editor = workspace.activeEditor
        editor.document.insertText("local ")
        var conflicts: [URL] = []
        workspace.onExternalConflictDetected = { conflicts.append($0) }

        try Data("external".utf8).write(to: url, options: .atomic)
        workspace.handleExternalFileChanges(at: [url, url])
        workspace.handleExternalFileChanges(at: [url])

        XCTAssertEqual(editor.document.rope.toString(), "local original")
        XCTAssertTrue(editor.document.isDirty)
        XCTAssertEqual(conflicts, [url.standardizedFileURL])

        workspace.reloadOpenFileFromDisk(at: url)

        XCTAssertEqual(editor.document.rope.toString(), "external")
        XCTAssertFalse(editor.document.isDirty)
        XCTAssertEqual(conflicts.count, 1)
    }

    func testInternalSaveUpdatesBaselineBeforeAnotherLocalEdit() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let originalURL = root.appending(path: "original.txt")
        let savedURL = root.appending(path: "saved.txt")
        try Data("original".utf8).write(to: originalURL)
        let workspace = WorkspaceController(config: .default)
        try workspace.openFile(url: originalURL)
        let editor = workspace.activeEditor
        var conflicts: [URL] = []
        workspace.onExternalConflictDetected = { conflicts.append($0) }
        editor.document.insertText("saved ")
        XCTAssertTrue(try workspace.writeDocument(editor))
        workspace.handleExternalFileChanges(at: [originalURL])
        XCTAssertFalse(editor.document.isDirty)

        XCTAssertTrue(try workspace.writeDocument(editor, as: savedURL))
        editor.document.insertText("edited ")
        workspace.handleExternalFileChanges(at: [originalURL, savedURL])
        XCTAssertTrue(conflicts.isEmpty)
        XCTAssertTrue(editor.document.isDirty)

        try Data("external".utf8).write(to: savedURL, options: .atomic)
        workspace.handleExternalFileChanges(at: [savedURL])
        XCTAssertEqual(conflicts, [savedURL.standardizedFileURL])
    }

    func testInternalSaveRefreshesCleanCopyInAnotherPane() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "notes.txt")
        try Data("original".utf8).write(to: url)
        let workspace = WorkspaceController(config: .default)
        try workspace.openFile(url: url)
        let cleanCopy = workspace.activeEditor
        workspace.splitActivePane()
        try workspace.openFile(url: url)
        let editedCopy = workspace.activeEditor
        editedCopy.document.insertText("saved ")

        XCTAssertTrue(try workspace.writeDocument(editedCopy))
        workspace.handleExternalFileChanges(at: [url])

        XCTAssertEqual(cleanCopy.document.rope.toString(), editedCopy.document.rope.toString())
        XCTAssertFalse(cleanCopy.document.isDirty)
    }

    func testBinaryReplacementCannotDiscardDirtyBuffer() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "notes.txt")
        try Data("original".utf8).write(to: url)
        let workspace = WorkspaceController(config: .default)
        try workspace.openFile(url: url)
        workspace.activeEditor.document.insertText("local ")
        var conflicts: [URL] = []
        var rejected: [URL] = []
        workspace.onExternalConflictDetected = { conflicts.append($0) }
        workspace.onBinaryFileRejected = { rejected.append($0) }

        try Data([0x00]).write(to: url, options: .atomic)
        workspace.handleExternalFileChanges(at: [url])
        workspace.handleExternalFileChanges(at: [url])
        workspace.reloadOpenFileFromDisk(at: url)

        XCTAssertEqual(conflicts, [url.standardizedFileURL])
        XCTAssertEqual(rejected, [url.standardizedFileURL])
        XCTAssertEqual(workspace.activeEditor.document.rope.toString(), "local original")
        XCTAssertTrue(workspace.activeEditor.document.isDirty)
    }

    func testWatcherReloadsOpenFilesInsideAndOutsideWorkspace() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appending(path: "project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let inside = project.appending(path: "inside.txt")
        let outside = root.appending(path: "outside.txt")
        try Data("before".utf8).write(to: inside)
        try Data("before".utf8).write(to: outside)
        let workspace = WorkspaceController(config: .default)
        try workspace.openDirectory(url: project)
        try workspace.openFile(url: inside)
        try workspace.openFile(url: outside)

        try Data("after".utf8).write(to: inside, options: .atomic)
        try Data("after".utf8).write(to: outside, options: .atomic)

        let deadline = ContinuousClock.now + .seconds(5)
        while workspace.allEditors.contains(where: { $0.document.rope.toString() != "after" }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(workspace.allEditors.map { $0.document.rope.toString() }, ["after", "after"])
        XCTAssertTrue(workspace.allEditors.allSatisfy { !$0.document.isDirty })
    }

    func testDefaultMainMenuHasNoShortcutCollisions() throws {
        _ = NSApplication.shared
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecentWorkspacesStore(fileURL: root.appending(path: "recent.json"))
        try store.recordWorkspace(at: root)
        let app = AppDelegate(keymapFileURL: root.appending(path: "keymap.toml"), recentWorkspacesStore: store)
        let menu = app.makeMainMenu()
        let collisions = app.findMenuShortcutCollisions(in: menu)
        XCTAssertTrue(collisions.isEmpty, "\\(collisions)")

        let fileMenu = try XCTUnwrap(menu.items.compactMap(\.submenu).first { $0.title == "File" })
        let recentMenu = try XCTUnwrap(fileMenu.item(withTitle: "Open Recent")?.submenu)
        let recent = try XCTUnwrap(recentMenu.items.first)
        recent.keyEquivalent = "q"
        recent.keyEquivalentModifierMask = .command
        XCTAssertTrue(app.findMenuShortcutCollisions(in: menu).isEmpty)

        let duplicate = fileMenu.addItem(withTitle: "Duplicate Quit", action: nil, keyEquivalent: "q")
        duplicate.keyEquivalentModifierMask = .command
        let injectedCollisions = app.findMenuShortcutCollisions(in: menu)
        XCTAssertEqual(injectedCollisions.map(\.shortcut), ["⌘q"])
        XCTAssertEqual(injectedCollisions.map(\.titles), [["Duplicate Quit", "Quit Axiom"]])
    }

    private func makeTemporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }
}
