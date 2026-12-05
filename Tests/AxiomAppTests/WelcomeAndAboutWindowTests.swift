import AppKit
import AxiomCore
import XCTest
@testable import AxiomApp

@MainActor
final class WelcomeAndAboutWindowTests: XCTestCase {
    func testWelcomeCentersEmptyRecentWorkspacesPlaceholder() throws {
        try withTemporaryDirectory { root in
            let store = RecentWorkspacesStore(fileURL: root.appending(path: "recent.json"))
            let welcome = WelcomeViewController(recentWorkspacesStore: store)
            let view = welcome.view
            view.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
            view.layoutSubtreeIfNeeded()
            let placeholder = try XCTUnwrap(descendants(of: view).compactMap { $0 as? NSTextField }
                .first { $0.stringValue == "No Recent Workspaces" })
            let scrollView = try XCTUnwrap(welcome.recentTableView.enclosingScrollView)

            XCTAssertFalse(placeholder.isHidden)
            XCTAssertTrue(welcome.recentTableView.isHidden)
            let placeholderCenter = placeholder.convert(NSPoint(x: placeholder.bounds.midX, y: placeholder.bounds.midY), to: scrollView)
            XCTAssertEqual(placeholderCenter.x, scrollView.bounds.midX, accuracy: 1)
            XCTAssertEqual(placeholderCenter.y, scrollView.bounds.midY, accuracy: 1)

            try store.recordWorkspace(at: try makeFolder("Project", in: root))
            welcome.reloadRecentWorkspaces()

            XCTAssertTrue(placeholder.isHidden)
            XCTAssertFalse(welcome.recentTableView.isHidden)
            XCTAssertEqual(welcome.recentTableView.numberOfRows, 1)

            try store.clear()
            welcome.reloadRecentWorkspaces()
            XCTAssertFalse(placeholder.isHidden)
            XCTAssertTrue(welcome.recentTableView.isHidden)
        }
    }

    func testWelcomeListsRecentWorkspacesAndOpensSelectionWithReturn() throws {
        try withTemporaryDirectory { root in
            let store = RecentWorkspacesStore(fileURL: root.appending(path: "recent.json"))
            let first = try makeFolder("First", in: root)
            let second = try makeFolder("Second", in: root)
            try store.recordWorkspace(at: first)
            try store.recordWorkspace(at: second)

            let welcome = WelcomeViewController(recentWorkspacesStore: store)
            var opened: [URL] = []
            welcome.onOpenRecentWorkspace = { opened.append($0) }
            _ = welcome.view
            let table = welcome.recentTableView
            XCTAssertEqual(welcome.recentEntries.map(\.name), ["Second", "First"])
            XCTAssertEqual(table.numberOfRows, 2)
            XCTAssertNotNil(table.doubleAction)

            let enter = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            ))
            table.keyDown(with: enter)
            XCTAssertTrue(opened.isEmpty)
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            table.keyDown(with: enter)
            XCTAssertEqual(opened.map(\.path), [second.standardizedFileURL.path])
        }
    }

    func testWelcomeVisibilityWhenOpeningFileOrFolder() throws {
        try withTemporaryDirectory { root in
            let folder = try makeFolder("Project", in: root)
            let file = folder.appending(path: "README.md")
            try Data("# Project".utf8).write(to: file)
            let store = RecentWorkspacesStore(fileURL: root.appending(path: "recent.json"))

            let fileWindow = makeEditorWindow(in: root)
            defer { fileWindow.window?.close() }
            fileWindow.recentWorkspacesStore = store
            XCTAssertNotNil(fileWindow.welcomeViewController?.view.superview)
            fileWindow.openFile(at: file)
            XCTAssertNil(fileWindow.welcomeViewController)
            XCTAssertEqual(fileWindow.controller.fileURL, file.standardizedFileURL)
            XCTAssertTrue(store.loadEntries().isEmpty)

            let folderWindow = makeEditorWindow(in: root)
            defer { folderWindow.window?.close() }
            folderWindow.recentWorkspacesStore = store
            var opened: URL?
            folderWindow.onWorkspaceOpened = { opened = $0 }
            XCTAssertNotNil(folderWindow.welcomeViewController?.view.superview)
            folderWindow.openWorkspaceFolder(at: folder)
            XCTAssertNil(folderWindow.welcomeViewController)
            XCTAssertEqual(opened, folder)
            XCTAssertEqual(store.loadEntries().map(\.path), [folder.standardizedFileURL.path])
        }
    }

    func testWelcomeHidesAfterTypingAndCanBeSuppressed() throws {
        try withTemporaryDirectory { root in
            let controller = makeEditorWindow(in: root)
            defer { controller.window?.close() }
            XCTAssertNotNil(controller.welcomeViewController)
            controller.suppressWelcomeView = true
            XCTAssertNil(controller.welcomeViewController)
            controller.suppressWelcomeView = false
            XCTAssertNotNil(controller.welcomeViewController)

            controller.editorView.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertEqual(controller.controller.document.rope.toString(), "Hello")
            XCTAssertTrue(controller.controller.document.isDirty)
            XCTAssertNil(controller.welcomeViewController)
        }
    }

    func testWelcomeNewFileUsesExistingUntitledBuffer() throws {
        try withTemporaryDirectory { root in
            let controller = makeEditorWindow(in: root)
            defer { controller.window?.close() }
            let original = controller.controller
            let welcome = try XCTUnwrap(controller.welcomeViewController)
            welcome.onNewFile?()
            XCTAssertNil(controller.welcomeViewController)
            XCTAssertEqual(controller.workspace.tabs.count, 1)
            XCTAssertTrue(controller.controller === original)
        }
    }

    func testAboutDisplaysCurrentVersionAndRepositoryButton() throws {
        _ = NSApplication.shared
        let controller = AboutAxiomWindowController()
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        defer { window.close() }
        XCTAssertEqual(window.title, "About Axiom")
        XCTAssertFalse(window.styleMask.contains(.resizable))
        let views = descendants(of: content)
        let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(labels.contains("Version \(AxiomVersion.current)"))
        XCTAssertTrue(labels.contains("MIT License"))
        XCTAssertTrue(views.contains { ($0 as? NSImageView)?.image != nil })
        XCTAssertTrue(views.contains { ($0 as? NSButton)?.title == "Open GitHub Repository" })
    }

    func testAppDelegateUpdatesOpenRecentAndClearsWelcomeLists() throws {
        try withTemporaryDirectory { root in
            let store = RecentWorkspacesStore(fileURL: root.appending(path: "recent.json"))
            let app = makeAppDelegate(in: root, store: store)
            let first = try makeFolder("First", in: root)
            let second = try makeFolder("Second", in: root)
            let deleted = try makeFolder("Deleted", in: root)
            try store.recordWorkspace(at: first)

            let menu = app.makeMainMenu()
            let recent = try openRecentMenu(in: menu)
            XCTAssertEqual(recent.items.filter { !$0.isSeparatorItem }.map(\.title), ["First", "Clear Menu"])
            try store.recordWorkspace(at: second)
            try store.recordWorkspace(at: deleted)
            try FileManager.default.removeItem(at: deleted)

            recent.delegate?.menuNeedsUpdate?(recent)
            XCTAssertEqual(recent.items.filter { !$0.isSeparatorItem }.map(\.title), ["Second", "First", "Clear Menu"])
            XCTAssertEqual((recent.items.first?.representedObject as? URL)?.path, second.standardizedFileURL.path)
            let window = app.openWindow(url: nil)
            defer { window.window?.close() }
            XCTAssertEqual(window.welcomeViewController?.recentEntries.map(\.name), ["Second", "First"])

            try sendAction(for: XCTUnwrap(recent.items.last))
            XCTAssertTrue(store.loadEntries(pruningMissing: false).isEmpty)
            XCTAssertEqual(window.welcomeViewController?.recentEntries, [])
            recent.delegate?.menuNeedsUpdate?(recent)
            XCTAssertEqual(recent.items.map(\.title), ["Clear Menu"])
            XCTAssertEqual(recent.items.last?.isEnabled, false)
        }
    }

    func testOpenRecentReusesPristineWindowAndPreservesOpenWorkspace() throws {
        try withTemporaryDirectory { root in
            let store = RecentWorkspacesStore(fileURL: root.appending(path: "recent.json"))
            let app = makeAppDelegate(in: root, store: store)
            let first = try makeFolder("First", in: root)
            let second = try makeFolder("Second", in: root)
            try store.recordWorkspace(at: first)
            try store.recordWorkspace(at: second)
            let recent = try openRecentMenu(in: app.makeMainMenu())
            let pristine = app.openWindow(url: nil)
            defer { pristine.window?.close() }

            try sendAction(for: XCTUnwrap(recent.item(withTitle: "First")))
            XCTAssertEqual(pristine.workspace.rootURL?.path, first.standardizedFileURL.path)
            XCTAssertNil(pristine.welcomeViewController)
            try sendAction(for: XCTUnwrap(recent.item(withTitle: "Second")))
            let opened = NSApplication.shared.windows.compactMap { $0.windowController as? EditorWindowController }
                .first { $0.workspace.rootURL?.path == second.standardizedFileURL.path }
            defer { opened?.window?.close() }
            XCTAssertNotNil(opened)
            XCTAssertEqual(pristine.workspace.rootURL?.path, first.standardizedFileURL.path)
        }
    }

    private func openRecentMenu(in mainMenu: NSMenu) throws -> NSMenu {
        let fileMenu = mainMenu.items.compactMap(\.submenu).first { $0.title == "File" }
        return try XCTUnwrap(fileMenu?.item(withTitle: "Open Recent")?.submenu)
    }

    private func sendAction(for item: NSMenuItem) throws {
        let action = try XCTUnwrap(item.action)
        XCTAssertTrue(NSApplication.shared.sendAction(action, to: item.target, from: item))
    }

    private func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }

    private func makeEditorWindow(in root: URL) -> EditorWindowController {
        _ = NSApplication.shared
        return EditorWindowController(
            workspace: WorkspaceController(config: .default),
            sessionStore: WorkspaceSessionStore(baseDirectoryURL: root.appending(path: UUID().uuidString))
        )
    }

    private func makeAppDelegate(in root: URL, store: RecentWorkspacesStore) -> AppDelegate {
        _ = NSApplication.shared
        return AppDelegate(
            sessionStore: WorkspaceSessionStore(baseDirectoryURL: root.appending(path: "sessions")),
            configFileURL: root.appending(path: "config.toml"),
            keymapFileURL: root.appending(path: "keymap.toml"),
            recentWorkspacesStore: store
        )
    }

    private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func makeFolder(_ name: String, in root: URL) throws -> URL {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }
}
