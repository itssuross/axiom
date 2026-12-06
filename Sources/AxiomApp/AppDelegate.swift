import AppKit
import AxiomCore
import AxiomFS
import Darwin
import Foundation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var windowControllers: [EditorWindowController] = []
    public private(set) var settingsWindowController: SettingsWindowController?
    private var aboutWindowController: AboutAxiomWindowController?
    private let recentWorkspacesStore: RecentWorkspacesStore
    public let commandRegistry: CommandRegistry
    private let initialDirectoryURL: URL?
    private let initialFileURLs: [URL]
    private let configFileURL: URL
    private let themesDirectory: URL
    private let keymapFileURL: URL
    private var configWatcher: FileSystemWatcher?
    private var lastSyncedConfig: AxiomConfig?
    public var sessionStore: WorkspaceSessionStore

    public init(
        initialDirectoryURL: URL? = nil,
        initialFileURLs: [URL] = [],
        sessionStore: WorkspaceSessionStore = WorkspaceSessionStore(),
        configFileURL: URL = AxiomConfig.defaultConfigURL,
        keymapFileURL: URL = KeymapConfig.defaultKeymapURL,
        recentWorkspacesStore: RecentWorkspacesStore = RecentWorkspacesStore()
    ) {
        self.initialDirectoryURL = initialDirectoryURL
        self.initialFileURLs = initialFileURLs
        self.sessionStore = sessionStore
        self.recentWorkspacesStore = recentWorkspacesStore
        self.configFileURL = configFileURL
        self.themesDirectory = configFileURL.deletingLastPathComponent().appending(path: "themes")
        self.keymapFileURL = keymapFileURL
        self.commandRegistry = CommandRegistry(keymap: KeymapConfig.loadFromDisk(at: keymapFileURL))
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        startConfigWatcherIfNeeded()

        if let initialDirectoryURL {
            let windowController = openWindow(url: nil)
            windowController.openWorkspaceFolder(at: initialDirectoryURL)
            for fileURL in initialFileURLs {
                windowController.openFile(at: fileURL)
            }
        } else if !initialFileURLs.isEmpty {
            let windowController = openWindow(url: nil)
            for url in initialFileURLs {
                windowController.openURL(url)
            }
        } else {
            let config = EditorController.loadDefaultConfig(from: configFileURL)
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
        configWatcher?.stop()
        configWatcher = nil
        for controller in windowControllers {
            controller.saveWorkspaceSessionNow()
            controller.terminalPanelController.shutdownAllSessions()
            controller.workspace.shutdownLSP()
        }
    }

    @objc public func showAbout(_ sender: Any?) {
        let controller = aboutWindowController ?? AboutAxiomWindowController()
        aboutWindowController = controller
        controller.showWindow(sender)
        controller.window?.makeKeyAndOrderFront(sender)
    }

    @objc public func showSettings(_ sender: Any?) {
        let controller: SettingsWindowController
        if let existing = settingsWindowController {
            existing.reloadFromDisk()
            controller = existing
        } else {
            let created = SettingsWindowController(configFileURL: configFileURL, themesDirectory: themesDirectory)
            created.onConfigChanged = { [weak self] updatedConfig in
                self?.applyConfigFromSettings(updatedConfig)
            }
            created.onOpenConfigFile = { [weak self] url in
                self?.openConfigFile(at: url)
            }
            settingsWindowController = created
            controller = created
        }
        startConfigWatcherIfNeeded()
        controller.showWindow(sender)
        controller.window?.makeKeyAndOrderFront(sender)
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
        startConfigWatcherIfNeeded()
        let windowController = EditorWindowController(
            workspace: WorkspaceController(
                config: EditorController.loadDefaultConfig(from: configFileURL),
                themesDirectory: themesDirectory
            ),
            sessionStore: sessionStore,
            commandRegistry: commandRegistry
        )
        windowController.recentWorkspacesStore = recentWorkspacesStore
        windowController.onWorkspaceOpened = { [weak self] _ in
            self?.refreshWelcomeRecentWorkspaces()
        }
        windowController.onRequestShowAbout = { [weak self] in
            self?.showAbout(nil)
        }
        windowController.onRequestClearRecentWorkspaces = { [weak self] in
            self?.clearRecentWorkspaces(nil)
        }
        windowController.onRequestShowSettings = { [weak self] in
            self?.showSettings(nil)
        }
        windowController.onRequestNewWindow = { [weak self] in
            self?.newWindow(nil)
        }
        let existingWorkspaceChanged = windowController.workspace.onWorkspaceChanged
        windowController.workspace.onWorkspaceChanged = { [weak self, weak windowController] in
            existingWorkspaceChanged?()
            guard let self, let windowController else { return }
            let updatedConfig = windowController.workspace.config
            if self.lastSyncedConfig != updatedConfig {
                self.lastSyncedConfig = updatedConfig
                self.settingsWindowController?.applyExternalConfig(updatedConfig)
            }
        }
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

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let entries = recentWorkspacesStore.loadEntries()
        let names = Dictionary(grouping: entries, by: \.name)
        for entry in entries {
            let url = URL(fileURLWithPath: entry.path, isDirectory: true)
            let title = (names[entry.name]?.count ?? 0) > 1 ? entry.path : entry.name
            let item = NSMenuItem(title: title, action: #selector(openRecentWorkspace(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = entry.path
            menu.addItem(item)
        }
        if !entries.isEmpty {
            menu.addItem(.separator())
        }
        let clear = makeCommandMenuItem(
            title: "Clear Menu",
            action: #selector(clearRecentWorkspaces(_:)),
            commandID: "file.clearRecentWorkspaces",
            target: self
        )
        clear.isEnabled = !recentWorkspacesStore.loadEntries(pruningMissing: false).isEmpty
        menu.addItem(clear)
        commandRegistry.applyBindings(to: menu)
    }

    @objc private func openRecentWorkspace(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            refreshWelcomeRecentWorkspaces()
            return
        }

        let controller: EditorWindowController
        if let active = activeWindowController(), active.isPristineEmpty {
            controller = active
        } else {
            controller = openWindow(url: nil)
        }
        controller.openWorkspaceFolder(at: url)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func clearRecentWorkspaces(_ sender: Any?) {
        do {
            try recentWorkspacesStore.clear()
            refreshWelcomeRecentWorkspaces()
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Unable to Clear Recent Workspaces"
            alert.runModal()
        }
    }

    private func refreshWelcomeRecentWorkspaces() {
        for controller in windowControllers {
            controller.welcomeViewController?.reloadRecentWorkspaces()
        }
    }

    private func applyConfigFromSettings(_ updatedConfig: AxiomConfig) {
        lastSyncedConfig = updatedConfig
        startConfigWatcherIfNeeded()
        for controller in windowControllers {
            controller.workspace.reloadConfiguration(configURL: configFileURL)
        }
    }

    private func openConfigFile(at url: URL) {
        startConfigWatcherIfNeeded()
        if let existing = activeWindowController() {
            existing.openFile(at: url)
            existing.window?.makeKeyAndOrderFront(nil)
        } else {
            openWindow(url: url)
        }
    }

    private func startConfigWatcherIfNeeded() {
        guard configWatcher == nil else { return }
        let configPath = Self.canonicalWatchPath(configFileURL)
        let keymapPath = Self.canonicalWatchPath(keymapFileURL)
        let themePath = Self.canonicalWatchPath(themesDirectory)
        var watchRoot = configFileURL.deletingLastPathComponent().deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: watchRoot.path), watchRoot.path != "/" {
            watchRoot.deleteLastPathComponent()
        }
        let watcher = FileSystemWatcher(rootURL: watchRoot) { [weak self] batch in
            let configurationChanged = batch.requiresFullRescan || batch.changedPaths.contains { path in
                path == configPath || path == themePath || configPath.hasPrefix(path + "/")
                    || (path.hasPrefix(themePath + "/") && path.hasSuffix(".toml"))
            }
            let keymapChanged = batch.requiresFullRescan || batch.changedPaths.contains(keymapPath)
            guard configurationChanged || keymapChanged else { return }
            Task { @MainActor in
                guard let self else { return }
                if configurationChanged {
                    self.handleConfigFileChangedOnDisk()
                }
                if keymapChanged {
                    self.commandRegistry.applyKeymap(KeymapConfig.loadFromDisk(at: self.keymapFileURL))
                    if let mainMenu = NSApp?.mainMenu {
                        self.commandRegistry.applyBindings(to: mainMenu)
                    }
                }
            }
        }
        watcher.start()
        configWatcher = watcher
    }

    private static func canonicalWatchPath(_ url: URL) -> String {
        let standardized = url.standardizedFileURL
        return standardized.withUnsafeFileSystemRepresentation { path in
            if let path, let resolved = realpath(path, nil) {
                defer { free(resolved) }
                return String(cString: resolved)
            }
            guard standardized.path != "/" else { return "/" }
            let parent = canonicalWatchPath(standardized.deletingLastPathComponent())
            return URL(fileURLWithPath: parent).appending(path: standardized.lastPathComponent).path
        }
    }

    private func handleConfigFileChangedOnDisk() {
        let updatedConfig = EditorController.loadDefaultConfig(from: configFileURL)
        lastSyncedConfig = updatedConfig
        settingsWindowController?.applyExternalConfig(updatedConfig)
        for controller in windowControllers {
            controller.workspace.reloadConfiguration(configURL: configFileURL)
        }
    }

    private func activeWindowController() -> EditorWindowController? {
        if let keyWindow = NSApp?.keyWindow ?? NSApp?.mainWindow,
           let match = windowControllers.first(where: { $0.window === keyWindow })
        {
            return match
        }
        return windowControllers.last
    }

    private func makeCommandMenuItem(
        title: String,
        action: Selector,
        commandID: String,
        target: AnyObject? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.representedObject = commandID
        item.target = target
        return item
    }

    func findMenuShortcutCollisions(in menu: NSMenu) -> [(shortcut: String, titles: [String])] {
        struct Shortcut: Hashable {
            let key: String
            let modifierMask: UInt

            var displayName: String {
                let flags = NSEvent.ModifierFlags(rawValue: modifierMask)
                let modifiers: [(NSEvent.ModifierFlags, String)] = [
                    (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
                ]
                let prefix = modifiers.filter { flags.contains($0.0) }.map(\.1).joined()
                if key.unicodeScalars.count == 1,
                   let scalar = key.unicodeScalars.first,
                   (NSF1FunctionKey...NSF20FunctionKey).contains(Int(scalar.value)) {
                    return prefix + "F\(Int(scalar.value) - NSF1FunctionKey + 1)"
                }
                return prefix + key
            }
        }

        var titlesByShortcut: [Shortcut: [String]] = [:]
        func collect(from menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu {
                    collect(from: submenu)
                }
                guard !item.isSeparatorItem, !item.keyEquivalent.isEmpty,
                      item.action != #selector(openRecentWorkspace(_:))
                else { continue }
                let shortcut = Shortcut(key: item.keyEquivalent, modifierMask: item.keyEquivalentModifierMask.rawValue)
                titlesByShortcut[shortcut, default: []].append(item.title)
            }
        }

        collect(from: menu)
        return titlesByShortcut.compactMap { shortcut, titles in
            titles.count > 1 ? (shortcut: shortcut.displayName, titles: titles.sorted()) : nil
        }.sorted { $0.shortcut < $1.shortcut }
    }

    func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Axiom")
        appMenu.addItem(
            makeCommandMenuItem(
                title: "About Axiom",
                action: #selector(showAbout(_:)),
                commandID: "app.about",
                target: self
            )
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            makeCommandMenuItem(
                title: "Settings…",
                action: #selector(showSettings(_:)),
                commandID: "app.settings",
                target: self
            )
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
        fileMenu.addItem(makeCommandMenuItem(title: "New Tab", action: #selector(EditorWindowController.newTab(_:)), commandID: "file.newTab"))
        fileMenu.addItem(makeCommandMenuItem(title: "New Window", action: #selector(newWindow(_:)), commandID: "file.newWindow", target: self))
        fileMenu.addItem(makeCommandMenuItem(title: "Open…", action: #selector(EditorWindowController.openDocument(_:)), commandID: "file.open"))
        let openRecentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let openRecentMenu = NSMenu(title: "Open Recent")
        openRecentMenu.autoenablesItems = false
        openRecentMenu.delegate = self
        menuNeedsUpdate(openRecentMenu)
        openRecentItem.submenu = openRecentMenu
        fileMenu.addItem(openRecentItem)
        fileMenu.addItem(makeCommandMenuItem(title: "Quick Open…", action: #selector(EditorWindowController.showQuickOpen(_:)), commandID: "navigation.quickOpen"))
        fileMenu.addItem(.separator())
        fileMenu.addItem(makeCommandMenuItem(title: "Save", action: #selector(EditorWindowController.saveDocument(_:)), commandID: "file.save"))
        fileMenu.addItem(makeCommandMenuItem(title: "Save As…", action: #selector(EditorWindowController.saveDocumentAs(_:)), commandID: "file.saveAs"))
        fileMenu.addItem(.separator())
        fileMenu.addItem(makeCommandMenuItem(title: "Close Tab", action: #selector(EditorWindowController.closeCurrentTab(_:)), commandID: "file.closeTab"))
        fileMenu.addItem(makeCommandMenuItem(title: "Reopen Closed Tab", action: #selector(EditorWindowController.reopenLastClosedTab(_:)), commandID: "file.reopenClosedTab"))
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(makeCommandMenuItem(title: "Undo", action: #selector(EditorWindowController.undo(_:)), commandID: "edit.undo"))
        editMenu.addItem(makeCommandMenuItem(title: "Redo", action: #selector(EditorWindowController.redo(_:)), commandID: "edit.redo"))
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(EditorView.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(EditorView.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(EditorView.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(makeCommandMenuItem(title: "Select Next Occurrence", action: #selector(EditorWindowController.selectNextOccurrence(_:)), commandID: "selection.selectNextOccurrence"))
        editMenu.addItem(makeCommandMenuItem(title: "Select All Occurrences", action: #selector(EditorWindowController.selectAllOccurrences(_:)), commandID: "selection.selectAllOccurrences"))
        editMenu.addItem(.separator())
        editMenu.addItem(makeCommandMenuItem(title: "Toggle Line Comment", action: #selector(EditorWindowController.toggleLineComment(_:)), commandID: "edit.toggleLineComment"))
        editMenu.addItem(makeCommandMenuItem(title: "Move Line Up", action: #selector(EditorWindowController.moveSelectedLinesUp(_:)), commandID: "editor.moveLineUp"))
        editMenu.addItem(makeCommandMenuItem(title: "Move Line Down", action: #selector(EditorWindowController.moveSelectedLinesDown(_:)), commandID: "editor.moveLineDown"))
        editMenu.addItem(makeCommandMenuItem(title: "Duplicate Line Down", action: #selector(EditorWindowController.duplicateSelectedLinesDown(_:)), commandID: "edit.duplicateLineDown"))
        editMenu.addItem(makeCommandMenuItem(title: "Duplicate Line or Selection", action: #selector(EditorWindowController.duplicateSelectionOrLine(_:)), commandID: "editor.duplicateLine"))
        editMenu.addItem(makeCommandMenuItem(title: "Delete Line", action: #selector(EditorWindowController.deleteSelectedLines(_:)), commandID: "editor.deleteLine"))
        editMenu.addItem(makeCommandMenuItem(title: "Join Lines", action: #selector(EditorWindowController.joinLines(_:)), commandID: "editor.joinLines"))
        editMenu.addItem(makeCommandMenuItem(title: "Indent Lines", action: #selector(EditorWindowController.indentSelectedLines(_:)), commandID: "editor.indentLines"))
        editMenu.addItem(makeCommandMenuItem(title: "Outdent Lines", action: #selector(EditorWindowController.outdentSelectedLines(_:)), commandID: "editor.outdentLines"))
        editMenu.addItem(makeCommandMenuItem(title: "Format Document", action: #selector(EditorWindowController.formatDocument(_:)), commandID: "editor.formatDocument"))
        editMenu.addItem(.separator())
        editMenu.addItem(makeCommandMenuItem(title: "Find…", action: #selector(EditorWindowController.showFindInFile(_:)), commandID: "edit.find"))
        editMenu.addItem(makeCommandMenuItem(title: "Replace…", action: #selector(EditorWindowController.showReplaceInFile(_:)), commandID: "edit.replace"))
        editMenu.addItem(makeCommandMenuItem(title: "Find Next", action: #selector(EditorWindowController.findNextInFile(_:)), commandID: "edit.findNext"))
        editMenu.addItem(makeCommandMenuItem(title: "Find Previous", action: #selector(EditorWindowController.findPreviousInFile(_:)), commandID: "edit.findPrevious"))
        editMenu.addItem(makeCommandMenuItem(title: "Find in Project…", action: #selector(EditorWindowController.showProjectSearch(_:)), commandID: "edit.findInProject"))
        editMenu.addItem(.separator())
        editMenu.addItem(makeCommandMenuItem(title: "Complete", action: #selector(EditorWindowController.triggerCompletion(_:)), commandID: "lsp.triggerCompletion"))
        editMenu.addItem(makeCommandMenuItem(title: "Quick Fix / Code Actions…", action: #selector(EditorWindowController.showCodeActions(_:)), commandID: "lsp.codeActions"))
        editMenu.addItem(makeCommandMenuItem(title: "Rename Symbol…", action: #selector(EditorWindowController.renameSymbolAtCaret(_:)), commandID: "lsp.renameSymbol"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let navigationMenuItem = NSMenuItem()
        let navigationMenu = NSMenu(title: "Navigation")
        navigationMenu.addItem(makeCommandMenuItem(title: "Go to Line…", action: #selector(EditorWindowController.showGoToLine(_:)), commandID: "navigation.goToLine"))
        navigationMenu.addItem(.separator())
        navigationMenu.addItem(makeCommandMenuItem(title: "Show Hover", action: #selector(EditorWindowController.showHover(_:)), commandID: "lsp.showHover"))
        navigationMenu.addItem(makeCommandMenuItem(title: "Go to Definition", action: #selector(EditorWindowController.goToDefinition(_:)), commandID: "lsp.goToDefinition"))
        navigationMenu.addItem(makeCommandMenuItem(title: "Find All References", action: #selector(EditorWindowController.findReferencesAtCaret(_:)), commandID: "lsp.findReferences"))
        navigationMenu.addItem(.separator())
        navigationMenu.addItem(makeCommandMenuItem(title: "Go to Symbol in Editor…", action: #selector(EditorWindowController.showDocumentSymbols(_:)), commandID: "lsp.documentSymbols"))
        navigationMenu.addItem(makeCommandMenuItem(title: "Go to Symbol in Workspace…", action: #selector(EditorWindowController.showWorkspaceSymbols(_:)), commandID: "lsp.workspaceSymbols"))
        navigationMenu.addItem(.separator())
        navigationMenu.addItem(makeCommandMenuItem(title: "Next Diagnostic", action: #selector(EditorWindowController.jumpToNextDiagnostic(_:)), commandID: "navigation.nextDiagnostic"))
        navigationMenu.addItem(makeCommandMenuItem(title: "Previous Diagnostic", action: #selector(EditorWindowController.jumpToPreviousDiagnostic(_:)), commandID: "navigation.previousDiagnostic"))
        navigationMenu.addItem(.separator())
        navigationMenu.addItem(makeCommandMenuItem(title: "Next Git Hunk", action: #selector(EditorWindowController.jumpToNextGitHunk(_:)), commandID: "navigation.nextGitHunk"))
        navigationMenu.addItem(makeCommandMenuItem(title: "Previous Git Hunk", action: #selector(EditorWindowController.jumpToPreviousGitHunk(_:)), commandID: "navigation.previousGitHunk"))
        navigationMenuItem.submenu = navigationMenu
        mainMenu.addItem(navigationMenuItem)

        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(makeCommandMenuItem(title: "Command Palette…", action: #selector(EditorWindowController.showCommandPalette(_:)), commandID: "workbench.commandPalette"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeCommandMenuItem(title: "Explorer", action: #selector(EditorWindowController.showExplorerSidebar(_:)), commandID: "view.explorer"))
        viewMenu.addItem(makeCommandMenuItem(title: "Search", action: #selector(EditorWindowController.showProjectSearch(_:)), commandID: "view.search"))
        viewMenu.addItem(makeCommandMenuItem(title: "Source Control", action: #selector(EditorWindowController.showSourceControl(_:)), commandID: "view.sourceControl"))
        viewMenu.addItem(makeCommandMenuItem(title: "Problems", action: #selector(EditorWindowController.toggleProblemsPanel(_:)), commandID: "view.problems"))
        viewMenu.addItem(makeCommandMenuItem(title: "Toggle Sidebar", action: #selector(EditorWindowController.toggleSidebar(_:)), commandID: "view.toggleSidebar"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeCommandMenuItem(title: "Split Right", action: #selector(EditorWindowController.splitRight(_:)), commandID: "view.splitRight"))
        viewMenu.addItem(makeCommandMenuItem(title: "Split Down", action: #selector(EditorWindowController.splitDown(_:)), commandID: "view.splitDown"))
        viewMenu.addItem(makeCommandMenuItem(title: "Close Pane", action: #selector(EditorWindowController.closeActivePane(_:)), commandID: "view.closePane"))
        viewMenu.addItem(makeCommandMenuItem(title: "Focus Next Pane", action: #selector(EditorWindowController.focusNextPane(_:)), commandID: "view.focusNextPane"))
        viewMenu.addItem(makeCommandMenuItem(title: "Focus Previous Pane", action: #selector(EditorWindowController.focusPreviousPane(_:)), commandID: "view.focusPreviousPane"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeCommandMenuItem(title: "Next Tab", action: #selector(EditorWindowController.selectNextTab(_:)), commandID: "view.nextTab"))
        viewMenu.addItem(makeCommandMenuItem(title: "Previous Tab", action: #selector(EditorWindowController.selectPreviousTab(_:)), commandID: "view.previousTab"))
        for index in 1...9 {
            let item = makeCommandMenuItem(
                title: "Select Tab \(index)",
                action: #selector(EditorWindowController.selectNumberedTab(_:)),
                commandID: "view.selectTab\(index)"
            )
            item.tag = index
            viewMenu.addItem(item)
        }
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeCommandMenuItem(title: "Toggle Theme", action: #selector(EditorWindowController.toggleTheme(_:)), commandID: "view.toggleTheme"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeCommandMenuItem(title: "Zoom In", action: #selector(EditorWindowController.zoomIn(_:)), commandID: "view.zoomIn"))
        viewMenu.addItem(makeCommandMenuItem(title: "Zoom Out", action: #selector(EditorWindowController.zoomOut(_:)), commandID: "view.zoomOut"))
        viewMenu.addItem(makeCommandMenuItem(title: "Actual Size", action: #selector(EditorWindowController.resetZoom(_:)), commandID: "view.resetZoom"))
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        let terminalMenuItem = NSMenuItem()
        let terminalMenu = NSMenu(title: "Terminal")
        terminalMenu.addItem(makeCommandMenuItem(title: "Toggle Terminal", action: #selector(EditorWindowController.toggleTerminal(_:)), commandID: "terminal.toggle"))
        let toggleTerminalAlternateItem = NSMenuItem(
            title: "Toggle Terminal",
            action: #selector(EditorWindowController.toggleTerminal(_:)),
            keyEquivalent: "`"
        )
        toggleTerminalAlternateItem.keyEquivalentModifierMask = [.control]
        toggleTerminalAlternateItem.isAlternate = true
        terminalMenu.addItem(toggleTerminalAlternateItem)
        terminalMenu.addItem(makeCommandMenuItem(title: "New Terminal", action: #selector(EditorWindowController.newTerminalTab(_:)), commandID: "terminal.newTab"))
        terminalMenu.addItem(makeCommandMenuItem(title: "Close Terminal", action: #selector(EditorWindowController.closeTerminalTab(_:)), commandID: "terminal.closeTab"))
        terminalMenu.addItem(.separator())
        terminalMenu.addItem(makeCommandMenuItem(title: "Clear Terminal", action: #selector(TerminalView.clearTerminal(_:)), commandID: "terminal.clear"))
        terminalMenu.addItem(
            makeCommandMenuItem(
                title: "Clear Terminal Scrollback",
                action: #selector(EditorWindowController.clearTerminalScrollback(_:)),
                commandID: "terminal.clearScrollback"
            )
        )
        terminalMenu.addItem(.separator())
        terminalMenu.addItem(makeCommandMenuItem(title: "Run Build Task", action: #selector(EditorWindowController.runBuildTask(_:)), commandID: "tasks.runBuild"))
        terminalMenu.addItem(makeCommandMenuItem(title: "Run Test Task", action: #selector(EditorWindowController.runTestTask(_:)), commandID: "tasks.runTest"))
        terminalMenuItem.submenu = terminalMenu
        mainMenu.addItem(terminalMenuItem)

        commandRegistry.applyBindings(to: mainMenu)
        return mainMenu
    }
}
