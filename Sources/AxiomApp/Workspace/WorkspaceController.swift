import AxiomCore
import AxiomFS
import AxiomLSP
import AxiomRender
import AxiomSyntax
import Dispatch
import Foundation

@MainActor
public struct EditorPaneState: Identifiable {
    public let id: UUID
    public var tabs: [EditorController]
    public var activeTabIndex: Int

    public var activeEditor: EditorController {
        tabs[activeTabIndex]
    }

    public init(id: UUID = UUID(), tabs: [EditorController], activeTabIndex: Int = 0) {
        self.id = id
        self.tabs = tabs
        self.activeTabIndex = activeTabIndex
    }
}

@MainActor
public final class WorkspaceController {
    private static let gitQueue = DispatchQueue(label: "axiom.workspace.git", qos: .utility)

    public private(set) var rootURL: URL?
    public private(set) var projectIndex: ProjectIndex?
    public private(set) var panes: [EditorPaneState]
    public private(set) var activePaneID: UUID
    public private(set) var lspManager: LSPWorkspaceManager
    public private(set) var diagnosticsByURL: [URL: [LSPDiagnostic]] = [:]
    public private(set) var gitStatus: GitRepositoryStatus?
    public private(set) var gitLineStatusesByURL: [URL: [Int: GitLineStatus]] = [:]
    public var config: AxiomConfig
    public var theme: EditorTheme
    public var onWorkspaceChanged: (() -> Void)?
    public var onActiveTabChanged: (() -> Void)?

    private var watcher: FileSystemWatcher?
    private var configWatcher: FileSystemWatcher?
    private var watchGeneration: UInt64 = 0
    private var lspGeneration: UInt64 = 0
    private var gitGeneration: UInt64 = 0
    private var gitRefreshInFlightCount: Int = 0
    private var lastGitRefreshCompletedAt: ContinuousClock.Instant?

    private var activePaneIndex: Int {
        panes.firstIndex(where: { $0.id == activePaneID }) ?? 0
    }

    public var activePane: EditorPaneState {
        panes[activePaneIndex]
    }

    public var tabs: [EditorController] {
        activePane.tabs
    }

    public var activeTabIndex: Int {
        activePane.activeTabIndex
    }

    public var activeEditor: EditorController {
        activePane.activeEditor
    }

    public var allEditors: [EditorController] {
        panes.flatMap(\.tabs)
    }

    public init(config: AxiomConfig = EditorController.loadDefaultConfig()) {
        self.config = config
        self.theme = EditorTheme.resolve(named: config.theme)
        let initialRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL
        self.lspManager = LSPWorkspaceManager(rootURL: initialRoot, config: config)
        let initialTab = EditorController(config: config)
        initialTab.theme = self.theme
        let initialPane = EditorPaneState(tabs: [initialTab], activeTabIndex: 0)
        self.panes = [initialPane]
        self.activePaneID = initialPane.id
        attachLSPDiagnosticsHandler(to: lspManager, generation: lspGeneration)
        startConfigWatcher()
    }

    public func pane(for id: UUID) -> EditorPaneState? {
        panes.first(where: { $0.id == id })
    }

    @discardableResult
    public func splitActivePane() -> UUID {
        let newPane = EditorPaneState(tabs: [makeEditorController()], activeTabIndex: 0)
        panes.append(newPane)
        activePaneID = newPane.id
        onWorkspaceChanged?()
        onActiveTabChanged?()
        return newPane.id
    }

    public func focusPane(id: UUID) {
        guard panes.contains(where: { $0.id == id }), activePaneID != id else { return }
        activePaneID = id
        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func focusNextPane() {
        guard panes.count > 1 else { return }
        let nextIndex = (activePaneIndex + 1) % panes.count
        activePaneID = panes[nextIndex].id
        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func focusPreviousPane() {
        guard panes.count > 1 else { return }
        let prevIndex = (activePaneIndex - 1 + panes.count) % panes.count
        activePaneID = panes[prevIndex].id
        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func closePane(id: UUID) {
        guard panes.count > 1,
              let index = panes.firstIndex(where: { $0.id == id })
        else {
            return
        }

        let closedPane = panes.remove(at: index)
        if activePaneID == id {
            let nextIndex = min(index, panes.count - 1)
            activePaneID = panes[nextIndex].id
        }

        for tab in closedPane.tabs {
            if let closedURL = tab.fileURL {
                notifyDocumentClosedIfUnused(url: closedURL)
            }
        }

        refreshGitState()
        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func openDirectory(url: URL) throws {
        let standardized = url.standardizedFileURL
        let index = try DirectoryScanner.scan(rootURL: standardized)

        watcher?.stop()
        watchGeneration &+= 1
        let generation = watchGeneration

        rootURL = standardized
        projectIndex = index
        replaceLSPManager(rootURL: standardized)

        let newWatcher = FileSystemWatcher(rootURL: standardized) { [weak self] batch in
            let hasWorkspaceFileChange = batch.requiresFullRescan || batch.changedPaths.contains { path in
                !path.contains("/.git/") && !path.hasSuffix("/.git")
            }
            let hasExplicitGitStateChange = batch.changedPaths.contains { path in
                guard path.contains("/.git/") else { return false }
                if path.hasSuffix(".lock") { return false }
                return path.hasSuffix("/.git/HEAD")
                    || path.contains("/.git/refs/")
                    || path.hasSuffix("/.git/packed-refs")
                    || path.hasSuffix("/.git/MERGE_HEAD")
                    || path.hasSuffix("/.git/REBASE_HEAD")
                    || path.hasSuffix("/.git/CHERRY_PICK_HEAD")
            }
            let hasGitIndexChange = batch.changedPaths.contains { path in
                path.hasSuffix("/.git/index")
            }
            guard hasWorkspaceFileChange || hasExplicitGitStateChange || hasGitIndexChange,
                  let controller = self
            else {
                return
            }

            if hasWorkspaceFileChange {
                DispatchQueue.global(qos: .userInitiated).async { [weak controller] in
                    guard let updated = try? DirectoryScanner.scan(rootURL: standardized) else {
                        return
                    }
                    guard let controller else { return }
                    Task { @MainActor in
                        guard controller.watchGeneration == generation else { return }
                        controller.projectIndex = updated
                        controller.refreshGitState()
                        controller.onWorkspaceChanged?()
                    }
                }
            } else {
                Task { @MainActor [weak controller] in
                    guard let controller, controller.watchGeneration == generation else { return }
                    if hasExplicitGitStateChange || controller.shouldRefreshGitForIndexEvent() {
                        controller.refreshGitState()
                    }
                }
            }
        }
        newWatcher.start()
        watcher = newWatcher

        refreshGitState()
        onWorkspaceChanged?()
    }

    public func openFile(url: URL) throws {
        let standardized = url.standardizedFileURL
        let paneIndex = activePaneIndex

        if let existingIndex = panes[paneIndex].tabs.firstIndex(where: { $0.fileURL?.standardizedFileURL == standardized }) {
            let changed = existingIndex != panes[paneIndex].activeTabIndex
            panes[paneIndex].activeTabIndex = existingIndex
            if rootURL == nil {
                try? openDirectory(url: standardized.deletingLastPathComponent())
            } else {
                refreshGitState()
            }
            if changed {
                onWorkspaceChanged?()
                onActiveTabChanged?()
            }
            return
        }

        if panes[paneIndex].tabs.count == 1 {
            let only = panes[paneIndex].tabs[0]
            if only.fileURL == nil && !only.document.isDirty && only.document.rope.isEmpty {
                try only.open(url: standardized)
                if rootURL == nil {
                    try? openDirectory(url: standardized.deletingLastPathComponent())
                } else {
                    notifyDocumentOpened(
                        url: standardized,
                        language: only.language,
                        text: only.document.rope.toString()
                    )
                    refreshGitState()
                }
                onWorkspaceChanged?()
                onActiveTabChanged?()
                return
            }
        }

        let editor = makeEditorController()
        try editor.open(url: standardized)
        panes[paneIndex].tabs.append(editor)
        panes[paneIndex].activeTabIndex = panes[paneIndex].tabs.count - 1

        if rootURL == nil {
            try? openDirectory(url: standardized.deletingLastPathComponent())
        } else {
            notifyDocumentOpened(
                url: standardized,
                language: editor.language,
                text: editor.document.rope.toString()
            )
            refreshGitState()
        }

        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func newUntitledTab() {
        let paneIndex = activePaneIndex
        let editor = makeEditorController()
        panes[paneIndex].tabs.append(editor)
        panes[paneIndex].activeTabIndex = panes[paneIndex].tabs.count - 1
        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func selectTab(at index: Int) {
        selectTab(at: index, inPane: activePaneID)
    }

    public func selectTab(at index: Int, inPane paneID: UUID) {
        guard let paneIndex = panes.firstIndex(where: { $0.id == paneID }),
              panes[paneIndex].tabs.indices.contains(index)
        else {
            return
        }
        let paneChanged = activePaneID != paneID
        let tabChanged = panes[paneIndex].activeTabIndex != index
        guard paneChanged || tabChanged else { return }

        activePaneID = paneID
        panes[paneIndex].activeTabIndex = index
        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func selectNextTab() {
        let paneIndex = activePaneIndex
        let count = panes[paneIndex].tabs.count
        guard count > 1 else { return }
        selectTab(at: (panes[paneIndex].activeTabIndex + 1) % count)
    }

    public func selectPreviousTab() {
        let paneIndex = activePaneIndex
        let count = panes[paneIndex].tabs.count
        guard count > 1 else { return }
        selectTab(at: (panes[paneIndex].activeTabIndex - 1 + count) % count)
    }

    public func closeTab(at index: Int) {
        closeTab(at: index, inPane: activePaneID)
    }

    public func closeTab(at index: Int, inPane paneID: UUID) {
        guard let paneIndex = panes.firstIndex(where: { $0.id == paneID }),
              panes[paneIndex].tabs.indices.contains(index)
        else {
            return
        }
        let closedURL = panes[paneIndex].tabs[index].fileURL

        if panes[paneIndex].tabs.count == 1 {
            panes[paneIndex].tabs = [makeEditorController()]
            panes[paneIndex].activeTabIndex = 0
        } else {
            panes[paneIndex].tabs.remove(at: index)
            if index < panes[paneIndex].activeTabIndex {
                panes[paneIndex].activeTabIndex -= 1
            } else if panes[paneIndex].activeTabIndex >= panes[paneIndex].tabs.count {
                panes[paneIndex].activeTabIndex = panes[paneIndex].tabs.count - 1
            }
        }

        if let closedURL {
            notifyDocumentClosedIfUnused(url: closedURL)
            refreshGitState()
        }

        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func diagnostics(for url: URL) -> [LSPDiagnostic] {
        diagnosticsByURL[url.standardizedFileURL] ?? []
    }

    public func gitLineStatuses(for url: URL) -> [Int: GitLineStatus] {
        gitLineStatusesByURL[url.standardizedFileURL] ?? [:]
    }

    public func refreshGitState() {
        // Generation counter drops stale background git runs when newer edits or workspace switches supersede them.
        gitGeneration &+= 1
        let generation = gitGeneration

        guard let workspaceURL = rootURL else {
            let hadGitData = gitStatus != nil || !gitLineStatusesByURL.isEmpty
            gitStatus = nil
            gitLineStatusesByURL = [:]
            if hadGitData {
                onWorkspaceChanged?()
            }
            return
        }

        let openFileURLs = Array(Set(allEditors.compactMap { $0.fileURL?.standardizedFileURL }))
        gitRefreshInFlightCount += 1
        Self.gitQueue.async { [weak self] in
            let status = GitService.status(in: workspaceURL)
            var diffs: [URL: [Int: GitLineStatus]] = [:]
            if status != nil {
                diffs.reserveCapacity(openFileURLs.count)
                for fileURL in openFileURLs {
                    let lineStatuses = GitService.lineDiff(for: fileURL, workspaceURL: workspaceURL)
                    if !lineStatuses.isEmpty {
                        diffs[fileURL] = lineStatuses
                    }
                }
            }

            let finalStatus = status
            let finalDiffs = diffs
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.gitRefreshInFlightCount = max(0, self.gitRefreshInFlightCount - 1)
                self.lastGitRefreshCompletedAt = ContinuousClock.now
                guard self.gitGeneration == generation else { return }
                self.gitStatus = finalStatus
                self.gitLineStatusesByURL = finalDiffs
                self.onWorkspaceChanged?()
            }
        }
    }

    private func shouldRefreshGitForIndexEvent() -> Bool {
        guard gitRefreshInFlightCount == 0 else { return false }
        guard let lastCompleted = lastGitRefreshCompletedAt else { return true }
        return lastCompleted.duration(to: .now) >= .milliseconds(500)
    }

    public func reloadOpenFilesFromDisk() {
        var didReloadAny = false
        for editor in allEditors {
            guard let url = editor.fileURL?.standardizedFileURL,
                  !editor.document.isDirty,
                  let diskText = try? String(contentsOf: url, encoding: .utf8)
            else {
                continue
            }
            if diskText != editor.document.rope.toString() {
                try? editor.open(url: url)
                notifyDocumentChanged(url: url, text: editor.document.rope.toString())
                didReloadAny = true
            }
        }
        refreshGitState()
        if didReloadAny {
            onWorkspaceChanged?()
        }
    }

    public func notifyDocumentOpened(url: URL, language: SyntaxLanguage, text: String) {
        let manager = lspManager
        let standardized = url.standardizedFileURL
        Task {
            await manager.documentOpened(url: standardized, language: language, text: text)
        }
    }

    public func notifyDocumentChanged(url: URL, text: String) {
        let manager = lspManager
        let standardized = url.standardizedFileURL
        Task {
            await manager.documentChanged(url: standardized, text: text)
        }
    }

    public func notifyDocumentSaved(url: URL, text: String?) {
        let manager = lspManager
        let standardized = url.standardizedFileURL
        Task {
            await manager.documentSaved(url: standardized, text: text)
        }
        refreshGitState()
    }

    public func notifyDocumentClosed(url: URL) {
        let standardized = url.standardizedFileURL
        diagnosticsByURL.removeValue(forKey: standardized)
        let manager = lspManager
        Task {
            await manager.documentClosed(url: standardized)
        }
    }

    public func shutdownLSP() {
        let manager = lspManager
        Task {
            await manager.shutdownAll()
        }
    }

    public func reloadConfiguration(
        configURL: URL = AxiomConfig.defaultConfigURL,
        themesDirectory: URL = EditorTheme.defaultThemesDirectory
    ) {
        let updatedConfig = EditorController.loadDefaultConfig(from: configURL)
        let updatedTheme = EditorTheme.resolve(named: updatedConfig.theme, themesDirectory: themesDirectory)
        config = updatedConfig
        theme = updatedTheme
        let manager = lspManager
        Task {
            await manager.updateConfig(updatedConfig)
        }
        for tab in allEditors {
            tab.config = updatedConfig
            tab.document.tabWidth = updatedConfig.tabWidth
            tab.document.insertSpaces = updatedConfig.insertSpaces
            tab.document.autoIndent = updatedConfig.autoIndent
            tab.theme = updatedTheme
            tab.notifyStateChanged()
        }
        onWorkspaceChanged?()
    }

    public func toggleTheme() {
        theme = theme.isDark ? .axiomLight : .axiomDark
        config.theme = theme.name
        for tab in allEditors {
            tab.theme = theme
            tab.config.theme = theme.name
            tab.notifyStateChanged()
        }
        onWorkspaceChanged?()
    }

    private func notifyDocumentClosedIfUnused(url: URL) {
        let standardized = url.standardizedFileURL
        let stillOpen = allEditors.contains { $0.fileURL?.standardizedFileURL == standardized }
        if !stillOpen {
            notifyDocumentClosed(url: standardized)
        }
    }

    private func startConfigWatcher() {
        let configDirectory = AxiomConfig.defaultConfigURL.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: configDirectory.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            return
        }

        let watcher = FileSystemWatcher(rootURL: configDirectory) { [weak self] batch in
            let relevant = batch.requiresFullRescan || batch.changedPaths.contains { path in
                path.hasSuffix("/config.toml") || path.hasSuffix(".toml")
            }
            guard relevant, let controller = self else { return }
            Task { @MainActor in
                controller.reloadConfiguration()
            }
        }
        watcher.start()
        configWatcher = watcher
    }

    private func replaceLSPManager(rootURL: URL) {
        let previousManager = lspManager
        Task {
            await previousManager.shutdownAll()
        }

        lspGeneration &+= 1
        let generation = lspGeneration
        diagnosticsByURL.removeAll()

        let nextManager = LSPWorkspaceManager(rootURL: rootURL, config: config)
        lspManager = nextManager
        attachLSPDiagnosticsHandler(to: nextManager, generation: generation)

        var openedURLs = Set<URL>()
        for tab in allEditors {
            if let fileURL = tab.fileURL?.standardizedFileURL, openedURLs.insert(fileURL).inserted {
                notifyDocumentOpened(
                    url: fileURL,
                    language: tab.language,
                    text: tab.document.rope.toString()
                )
            }
        }
    }

    private func attachLSPDiagnosticsHandler(to manager: LSPWorkspaceManager, generation: UInt64) {
        Task { [weak self] in
            await manager.setDiagnosticsUpdateHandler { [weak self] uri, diagnostics in
                guard let url = LSPURI.toFileURL(uri)?.standardizedFileURL else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.lspGeneration == generation else { return }
                    if diagnostics.isEmpty {
                        self.diagnosticsByURL.removeValue(forKey: url)
                    } else {
                        self.diagnosticsByURL[url] = diagnostics
                    }
                    self.onWorkspaceChanged?()
                }
            }
        }
    }

    private func makeEditorController() -> EditorController {
        let editor = EditorController(config: config)
        editor.theme = theme
        return editor
    }
}
