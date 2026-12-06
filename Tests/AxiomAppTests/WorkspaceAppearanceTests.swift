import AppKit
import AxiomCore
import AxiomRender
import QuartzCore
import XCTest
@testable import AxiomApp

@MainActor
final class WorkspaceAppearanceTests: XCTestCase {
    func testUnifiedToolbarAndWorkspaceGlassHierarchy() throws {
        let workspace = WorkspaceController(config: AxiomConfig(theme: "axiom-dark"))
        let controller = EditorWindowController(workspace: workspace)
        controller.suppressWelcomeView = true
        let window = try XCTUnwrap(controller.window)
        let root = try XCTUnwrap(window.contentView)
        let container = try XCTUnwrap(root.subviews.compactMap { $0 as? NSGlassEffectContainerView }.first)
        let content = try XCTUnwrap(container.contentView)
        let pane = try XCTUnwrap(controller.activePaneViewController)
        pane.showFindBar()
        content.layoutSubtreeIfNeeded()

        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertEqual(window.toolbarStyle, .unified)
        let sidebarItem = try XCTUnwrap(window.toolbar?.items.first { $0.label == "Toggle Sidebar" })
        let action = try XCTUnwrap(sidebarItem.action)
        let wasSidebarVisible = controller.isSidebarVisible
        XCTAssertTrue(NSApplication.shared.sendAction(action, to: sidebarItem.target, from: sidebarItem))
        XCTAssertEqual(controller.isSidebarVisible, !wasSidebarVisible)

        let sidebar = try XCTUnwrap(controller.sidebarContainerViewController.view as? NSGlassEffectView)
        XCTAssertTrue(sidebar.isDescendant(of: content))
        let buttons = descendants(of: sidebar).compactMap { $0 as? NSButton }
        for label in ["Explorer", "Search", "Git"] {
            let button = try XCTUnwrap(buttons.first { $0.toolTip == label })
            XCTAssertNotNil(button.image)
            XCTAssertEqual(button.accessibilityLabel(), label)
        }
        for bar in [pane.tabBarView, pane.statusBarView, pane.findReplaceBarView] as [NSView] {
            let glass = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSGlassEffectView }.first)
            XCTAssertTrue(glass.isDescendant(of: content))
            XCTAssertNotNil(glass.contentView)
            XCTAssertTrue(descendants(of: glass).allSatisfy { !($0 is NSGlassEffectView) })
        }
        XCTAssertGreaterThan(pane.findReplaceBarView.frame.height, 0)
        XCTAssertTrue((pane.editorView.layer as? CAMetalLayer)?.isOpaque == true)
        XCTAssertTrue((controller.terminalPanelController.terminalView.layer as? CAMetalLayer)?.isOpaque == true)
    }

    func testSystemAppearanceRefreshesAutomaticThemesButKeepsExplicitThemes() async throws {
        let app = NSApplication.shared
        let savedAppearance = app.appearance
        defer { app.appearance = savedAppearance }
        app.appearance = NSAppearance(named: .aqua)
        let automatic = WorkspaceController(config: AxiomConfig(theme: "auto"))
        let explicit = WorkspaceController(config: AxiomConfig(theme: "axiom-light"))

        XCTAssertEqual(automatic.theme, .axiomLight)
        app.appearance = NSAppearance(named: .darkAqua)
        try await waitUntil { automatic.theme == .axiomDark }
        XCTAssertEqual(automatic.activeEditor.theme, .axiomDark)
        XCTAssertEqual(explicit.theme, .axiomLight)
    }

    func testAtomicThemeAndConfigWritesRefreshOpenPanesTerminalAndGlass() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let configDirectory = root.appending(path: "config")
        let configURL = configDirectory.appending(path: "config.toml")
        let themesDirectory = configDirectory.appending(path: "themes")
        let themeURL = themesDirectory.appending(path: "paper.toml")
        let delegate = AppDelegate(
            sessionStore: WorkspaceSessionStore(baseDirectoryURL: root.appending(path: "sessions")),
            configFileURL: configURL,
            keymapFileURL: configDirectory.appending(path: "keymap.toml")
        )
        let controller = delegate.openWindow(url: nil)
        defer { controller.window?.close() }
        controller.suppressWelcomeView = true
        controller.splitRight()

        let workspace = controller.workspace
        let previousUpdate = workspace.onWorkspaceChanged
        var notifications = 0
        workspace.onWorkspaceChanged = {
            previousUpdate?()
            notifications += 1
        }
        try FileManager.default.createDirectory(at: themesDirectory, withIntermediateDirectories: true)
        try writeTheme(to: themeURL, accent: "#AABBCC", tint: "#11223344")
        try AxiomConfig(theme: "paper").serializedTOML().write(to: configURL, atomically: true, encoding: .utf8)
        try await waitUntil { workspace.theme.uiAccent == RGBAColor(hex: "#AABBCC") }
        let firstNotifications = notifications
        XCTAssertGreaterThan(firstNotifications, 0)

        try writeTheme(to: themeURL, accent: "#785634", tint: "#55667788")
        try await waitUntil { workspace.theme.uiAccent == RGBAColor(hex: "#785634") }
        XCTAssertGreaterThan(notifications, firstNotifications)
        XCTAssertEqual(workspace.allEditors.count, 2)
        XCTAssertTrue(workspace.allEditors.allSatisfy { $0.theme == workspace.theme })
        XCTAssertEqual(controller.terminalPanelController.terminalView.theme, workspace.theme)
        let sidebar = try XCTUnwrap(controller.sidebarContainerViewController.view as? NSGlassEffectView)
        let tint = try XCTUnwrap(workspace.theme.chromeTint)
        XCTAssertEqual(sidebar.tintColor, NSColor(themeColor: tint))

        try FileManager.default.removeItem(at: themeURL)
        try await waitUntil { workspace.theme == .axiomDark }
        try AxiomConfig(theme: "axiom-light").serializedTOML().write(to: configURL, atomically: true, encoding: .utf8)
        try await waitUntil { workspace.theme == .axiomLight }
        XCTAssertEqual(controller.window?.appearance?.name, .aqua)
    }

    func testEditorAndTerminalRecoverAfterNilMetalDrawable() async throws {
        let frame = NSRect(x: 0, y: 0, width: 320, height: 180)

        let editor = EditorView(controller: EditorController(config: .default), frame: frame)
        let editorWindow = NSWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        editorWindow.isReleasedWhenClosed = false
        editorWindow.contentView = editor
        defer { editorWindow.close() }

        var editorAttempts = 0
        editor.nextDrawableProvider = { layer in
            editorAttempts += 1
            return editorAttempts <= 2 ? nil : layer.nextDrawable()
        }
        editor.layout()
        XCTAssertGreaterThanOrEqual(editorAttempts, 1)
        XCTAssertTrue(editor.hasPendingRender)
        try await waitUntil { editorAttempts >= 3 && !editor.hasPendingRender }

        let terminal = TerminalView(theme: .axiomDark, config: .default, frame: frame)
        let terminalWindow = NSWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        terminalWindow.isReleasedWhenClosed = false
        terminalWindow.contentView = terminal
        defer { terminalWindow.close() }

        var terminalAttempts = 0
        terminal.nextDrawableProvider = { layer in
            terminalAttempts += 1
            return terminalAttempts <= 2 ? nil : layer.nextDrawable()
        }
        terminal.layout()
        XCTAssertGreaterThanOrEqual(terminalAttempts, 1)
        XCTAssertTrue(terminal.hasPendingRender)
        try await waitUntil { terminalAttempts >= 3 && !terminal.hasPendingRender }
    }

    private func writeTheme(to url: URL, accent: String, tint: String) throws {
        try """
            [theme]
            is_dark = false
            [colors]
            ui_accent = "\(accent)"
            chrome_tint = "\(tint)"
            """.write(to: url, atomically: true, encoding: .utf8)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition())
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
