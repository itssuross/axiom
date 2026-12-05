import AppKit
import AxiomCore
import Foundation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowControllers: [EditorWindowController] = []
    private let initialDirectoryURL: URL?
    private let initialFileURLs: [URL]
    public var sessionStore: WorkspaceSessionStore

    public init(
        initialDirectoryURL: URL? = nil,
        initialFileURLs: [URL] = [],
        sessionStore: WorkspaceSessionStore = WorkspaceSessionStore()
    ) {
        self.initialDirectoryURL = initialDirectoryURL
        self.initialFileURLs = initialFileURLs
        self.sessionStore = sessionStore
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()

        if let initialDirectoryURL {
            let windowController = openWindow(url: nil)
            windowController.openDirectory(at: initialDirectoryURL)
            for fileURL in initialFileURLs {
                windowController.openFile(at: fileURL)
            }
        } else if !initialFileURLs.isEmpty {
            let windowController = openWindow(url: nil)
            for url in initialFileURLs {
                windowController.openURL(url)
            }
        } else {
            let config = EditorController.loadDefaultConfig()
            if WorkspaceSessionStore.shouldRestoreOnColdLaunch(mode: config.restoreSession),
               let snapshot = sessionStore.loadLastSession()
            {
                let windowController = openWindow(url: nil)
                windowController.applyRestoredSession(snapshot)
            } else {
                openWindow(url: nil)
            }
        }

        NSApp.activate()
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                openWindow(url: url)
            } else if let existing = activeWindowController() {
                existing.openFile(at: url)
                existing.window?.makeKeyAndOrderFront(nil)
            } else {
                openWindow(url: url)
            }
        }
        NSApp.activate()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openWindow(url: nil)
        }
        return true
    }

    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        for controller in windowControllers {
            controller.saveWorkspaceSessionNow()
            controller.terminalPanelController.shutdownAllSessions()
            controller.workspace.shutdownLSP()
        }
    }

    @objc public func newWindow(_ sender: Any?) {
        openWindow(url: nil)
    }

    @objc public func newDocument(_ sender: Any?) {
        openWindow(url: nil)
    }

    @objc public func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            openWindow(url: url)
        }
    }

    @discardableResult
    public func openWindow(url: URL?) -> EditorWindowController {
        let windowController = EditorWindowController(sessionStore: sessionStore)
        windowController.onWindowWillClose = { [weak self] closed in
            self?.windowControllers.removeAll { $0 === closed }
        }
        windowControllers.append(windowController)

        if let url {
            windowController.openURL(url)
        }
        windowController.showWindow(nil)
        if let window = windowController.window {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(windowController.editorView)
        }
        return windowController
    }

    private func activeWindowController() -> EditorWindowController? {
        if let keyWindow = NSApp.keyWindow,
           let match = windowControllers.first(where: { $0.window === keyWindow })
        {
            return match
        }
        return windowControllers.last
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Axiom")
        appMenu.addItem(
            withTitle: "About Axiom",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit Axiom",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New Tab", action: #selector(EditorWindowController.newTab(_:)), keyEquivalent: "n")
        let newWindowItem = NSMenuItem(
            title: "New Window",
            action: #selector(newWindow(_:)),
            keyEquivalent: "N"
        )
        newWindowItem.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(newWindowItem)
        fileMenu.addItem(withTitle: "Open…", action: #selector(EditorWindowController.openDocument(_:)), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "Quick Open…", action: #selector(EditorWindowController.showQuickOpen(_:)), keyEquivalent: "p")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Save", action: #selector(EditorWindowController.saveDocument(_:)), keyEquivalent: "s")
        let saveAsItem = NSMenuItem(
            title: "Save As…",
            action: #selector(EditorWindowController.saveDocumentAs(_:)),
            keyEquivalent: "S"
        )
        saveAsItem.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(saveAsItem)
        fileMenu.addItem(.separator())
        fileMenu.addItem(
            withTitle: "Close Tab",
            action: #selector(EditorWindowController.closeCurrentTab(_:)),
            keyEquivalent: "w"
        )
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: #selector(EditorWindowController.undo(_:)), keyEquivalent: "z")
        let redoItem = NSMenuItem(
            title: "Redo",
            action: #selector(EditorWindowController.redo(_:)),
            keyEquivalent: "Z"
        )
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(EditorView.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(EditorView.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(EditorView.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(
            withTitle: "Select Next Occurrence",
            action: #selector(EditorWindowController.selectNextOccurrence(_:)),
            keyEquivalent: "d"
        )
        let selectAllOccurrencesItem = NSMenuItem(
            title: "Select All Occurrences",
            action: #selector(EditorWindowController.selectAllOccurrences(_:)),
            keyEquivalent: "L"
        )
        selectAllOccurrencesItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(selectAllOccurrencesItem)
        editMenu.addItem(.separator())
        editMenu.addItem(
            withTitle: "Toggle Line Comment",
            action: #selector(EditorWindowController.toggleLineComment(_:)),
            keyEquivalent: "/"
        )
        let moveLineUpItem = NSMenuItem(
            title: "Move Line Up",
            action: #selector(EditorWindowController.moveSelectedLinesUp(_:)),
            keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!)
        )
        moveLineUpItem.keyEquivalentModifierMask = [.option]
        editMenu.addItem(moveLineUpItem)
        let moveLineDownItem = NSMenuItem(
            title: "Move Line Down",
            action: #selector(EditorWindowController.moveSelectedLinesDown(_:)),
            keyEquivalent: String(UnicodeScalar(NSDownArrowFunctionKey)!)
        )
        moveLineDownItem.keyEquivalentModifierMask = [.option]
        editMenu.addItem(moveLineDownItem)
        let duplicateLineDownItem = NSMenuItem(
            title: "Duplicate Line Down",
            action: #selector(EditorWindowController.duplicateSelectedLinesDown(_:)),
            keyEquivalent: String(UnicodeScalar(NSDownArrowFunctionKey)!)
        )
        duplicateLineDownItem.keyEquivalentModifierMask = [.option, .shift]
        editMenu.addItem(duplicateLineDownItem)
        editMenu.addItem(.separator())
        editMenu.addItem(
            withTitle: "Find…",
            action: #selector(EditorWindowController.showFindInFile(_:)),
            keyEquivalent: "f"
        )
        let replaceItem = NSMenuItem(
            title: "Replace…",
            action: #selector(EditorWindowController.showReplaceInFile(_:)),
            keyEquivalent: "f"
        )
        replaceItem.keyEquivalentModifierMask = [.command, .option]
        editMenu.addItem(replaceItem)
        editMenu.addItem(
            withTitle: "Find Next",
            action: #selector(EditorWindowController.findNextInFile(_:)),
            keyEquivalent: "g"
        )
        let findPreviousItem = NSMenuItem(
            title: "Find Previous",
            action: #selector(EditorWindowController.findPreviousInFile(_:)),
            keyEquivalent: "G"
        )
        findPreviousItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(findPreviousItem)
        let findInProjectItem = NSMenuItem(
            title: "Find in Project…",
            action: #selector(EditorWindowController.showProjectSearch(_:)),
            keyEquivalent: "F"
        )
        findInProjectItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(findInProjectItem)
        editMenu.addItem(.separator())
        let completeItem = NSMenuItem(
            title: "Complete",
            action: #selector(EditorWindowController.triggerCompletion(_:)),
            keyEquivalent: " "
        )
        completeItem.keyEquivalentModifierMask = [.control]
        editMenu.addItem(completeItem)
        let quickFixItem = NSMenuItem(
            title: "Quick Fix / Code Actions…",
            action: #selector(EditorWindowController.showCodeActions(_:)),
            keyEquivalent: "."
        )
        quickFixItem.keyEquivalentModifierMask = [.command]
        editMenu.addItem(quickFixItem)
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let navigateMenuItem = NSMenuItem()
        let navigateMenu = NSMenu(title: "Navigate")
        let showHoverItem = NSMenuItem(
            title: "Show Hover",
            action: #selector(EditorWindowController.showHover(_:)),
            keyEquivalent: String(UnicodeScalar(NSF1FunctionKey)!)
        )
        showHoverItem.keyEquivalentModifierMask = []
        navigateMenu.addItem(showHoverItem)
        let goToDefinitionItem = NSMenuItem(
            title: "Go to Definition",
            action: #selector(EditorWindowController.goToDefinition(_:)),
            keyEquivalent: String(UnicodeScalar(NSF12FunctionKey)!)
        )
        goToDefinitionItem.keyEquivalentModifierMask = []
        navigateMenu.addItem(goToDefinitionItem)
        navigateMenu.addItem(.separator())
        let goToDocumentSymbolItem = NSMenuItem(
            title: "Go to Symbol in Editor…",
            action: #selector(EditorWindowController.showDocumentSymbols(_:)),
            keyEquivalent: "O"
        )
        goToDocumentSymbolItem.keyEquivalentModifierMask = [.command, .shift]
        navigateMenu.addItem(goToDocumentSymbolItem)
        let goToWorkspaceSymbolItem = NSMenuItem(
            title: "Go to Symbol in Workspace…",
            action: #selector(EditorWindowController.showWorkspaceSymbols(_:)),
            keyEquivalent: "t"
        )
        goToWorkspaceSymbolItem.keyEquivalentModifierMask = [.command]
        navigateMenu.addItem(goToWorkspaceSymbolItem)
        navigateMenu.addItem(.separator())
        let nextDiagnosticItem = NSMenuItem(
            title: "Next Diagnostic",
            action: #selector(EditorWindowController.jumpToNextDiagnostic(_:)),
            keyEquivalent: String(UnicodeScalar(NSF8FunctionKey)!)
        )
        nextDiagnosticItem.keyEquivalentModifierMask = []
        navigateMenu.addItem(nextDiagnosticItem)
        let previousDiagnosticItem = NSMenuItem(
            title: "Previous Diagnostic",
            action: #selector(EditorWindowController.jumpToPreviousDiagnostic(_:)),
            keyEquivalent: String(UnicodeScalar(NSF8FunctionKey)!)
        )
        previousDiagnosticItem.keyEquivalentModifierMask = [.shift]
        navigateMenu.addItem(previousDiagnosticItem)
        navigateMenuItem.submenu = navigateMenu
        mainMenu.addItem(navigateMenuItem)

        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(
            withTitle: "Explorer",
            action: #selector(EditorWindowController.showExplorerSidebar(_:)),
            keyEquivalent: "1"
        )
        viewMenu.addItem(
            withTitle: "Search",
            action: #selector(EditorWindowController.showProjectSearch(_:)),
            keyEquivalent: ""
        )
        viewMenu.addItem(
            withTitle: "Toggle Sidebar",
            action: #selector(EditorWindowController.toggleSidebar(_:)),
            keyEquivalent: "b"
        )
        viewMenu.addItem(.separator())
        viewMenu.addItem(
            withTitle: "Split Right",
            action: #selector(EditorWindowController.splitRight(_:)),
            keyEquivalent: "\\"
        )
        let splitDownItem = NSMenuItem(
            title: "Split Down",
            action: #selector(EditorWindowController.splitDown(_:)),
            keyEquivalent: "\\"
        )
        splitDownItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(splitDownItem)
        let closePaneItem = NSMenuItem(
            title: "Close Pane",
            action: #selector(EditorWindowController.closeActivePane(_:)),
            keyEquivalent: "W"
        )
        closePaneItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(closePaneItem)
        let focusNextPaneItem = NSMenuItem(
            title: "Focus Next Pane",
            action: #selector(EditorWindowController.focusNextPane(_:)),
            keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!)
        )
        focusNextPaneItem.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(focusNextPaneItem)
        let focusPreviousPaneItem = NSMenuItem(
            title: "Focus Previous Pane",
            action: #selector(EditorWindowController.focusPreviousPane(_:)),
            keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        )
        focusPreviousPaneItem.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(focusPreviousPaneItem)
        viewMenu.addItem(.separator())
        let nextTabItem = NSMenuItem(
            title: "Next Tab",
            action: #selector(EditorWindowController.selectNextTab(_:)),
            keyEquivalent: "]"
        )
        nextTabItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(nextTabItem)
        let prevTabItem = NSMenuItem(
            title: "Previous Tab",
            action: #selector(EditorWindowController.selectPreviousTab(_:)),
            keyEquivalent: "["
        )
        prevTabItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(prevTabItem)
        viewMenu.addItem(.separator())
        let toggleThemeItem = NSMenuItem(
            title: "Toggle Theme",
            action: #selector(EditorWindowController.toggleTheme(_:)),
            keyEquivalent: "T"
        )
        toggleThemeItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(toggleThemeItem)
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Zoom In", action: #selector(EditorWindowController.zoomIn(_:)), keyEquivalent: "=")
        viewMenu.addItem(withTitle: "Zoom Out", action: #selector(EditorWindowController.zoomOut(_:)), keyEquivalent: "-")
        viewMenu.addItem(withTitle: "Actual Size", action: #selector(EditorWindowController.resetZoom(_:)), keyEquivalent: "0")
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        let terminalMenuItem = NSMenuItem()
        let terminalMenu = NSMenu(title: "Terminal")
        terminalMenu.addItem(
            withTitle: "Toggle Terminal",
            action: #selector(EditorWindowController.toggleTerminal(_:)),
            keyEquivalent: "j"
        )
        let toggleTerminalAlternateItem = NSMenuItem(
            title: "Toggle Terminal",
            action: #selector(EditorWindowController.toggleTerminal(_:)),
            keyEquivalent: "`"
        )
        toggleTerminalAlternateItem.keyEquivalentModifierMask = [.control]
        toggleTerminalAlternateItem.isAlternate = true
        terminalMenu.addItem(toggleTerminalAlternateItem)
        let newTerminalItem = NSMenuItem(
            title: "New Terminal",
            action: #selector(EditorWindowController.newTerminalTab(_:)),
            keyEquivalent: "`"
        )
        newTerminalItem.keyEquivalentModifierMask = [.control, .shift]
        terminalMenu.addItem(newTerminalItem)
        terminalMenu.addItem(
            withTitle: "Close Terminal",
            action: #selector(EditorWindowController.closeTerminalTab(_:)),
            keyEquivalent: ""
        )
        terminalMenu.addItem(.separator())
        terminalMenu.addItem(
            withTitle: "Clear Terminal",
            action: #selector(TerminalView.clearTerminal(_:)),
            keyEquivalent: "k"
        )
        terminalMenuItem.submenu = terminalMenu
        mainMenu.addItem(terminalMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
