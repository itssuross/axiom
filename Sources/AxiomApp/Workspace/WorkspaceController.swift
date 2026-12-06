import AppKit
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
    private static let closedTabHistoryLimit = 32

    private struct ClosedTab: Sendable {
        let url: URL
        let cursorByteOffset: Int
        let scrollTopLine: Int
    }

    private enum DiskContent: Equatable, Sendable {
        case text(String)
        case binary(modifiedAt: Date?)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.text(let lhs), .text(let rhs)):
                lhs.utf8.elementsEqual(rhs.utf8)
            case (.binary(let lhs), .binary(let rhs)):
                lhs == rhs
            default:
                false
            }
        }
    }

    private static let gitQueue = DispatchQueue(label: "axiom.workspace.git", qos: .utility)

    public private(set) var rootURL: URL?
    public private(set) var projectIndex: ProjectIndex?
    public private(set) var panes: [EditorPaneState]
    public private(set) var splitTree: EditorSplitNode
    public private(set) var activePaneID: UUID
    public private(set) var lspManager: LSPWorkspaceManager
    private var diagnosticIndicesByURL: [URL: LSPDiagnosticIndex] = [:]
    public var diagnosticsByURL: [URL: [LSPDiagnostic]] {
        diagnosticIndicesByURL.mapValues(\.diagnostics)
    }
    public private(set) var gitStatus: GitRepositoryStatus?
    private var gitHunksByURL: [URL: [GitDiffHunk]] = [:]
    public private(set) var gitLineStatusesByURL: [URL: [Int: GitLineStatus]] = [:]
    public var config: AxiomConfig
    public var theme: EditorTheme
    public var onWorkspaceChanged: (() -> Void)?
    public var onActiveTabChanged: (() -> Void)?
    public var onBinaryFileRejected: ((URL) -> Void)?
    public var onExternalConflictDetected: ((URL) -> Void)?
    var onFileReloaded: ((URL) -> Void)?

    private var watcher: FileSystemWatcher?
    private var externalDirectoryWatchers: [URL: FileSystemWatcher] = [:]
    private var knownDiskContent: [URL: DiskContent] = [:]
    private var documentVersionsByURL: [URL: Int] = [:]
    private var closedDocumentVersionsByURL: [URL: Int] = [:]
    private var themesDirectory: URL
    private var appearanceObservation: NSKeyValueObservation?
    private var watchGeneration: UInt64 = 0
    private var directoryScanGeneration: UInt64 = 0
    private var directoryScanCancellation: ProjectScanCancellation?
    private var pendingDirectoryScan: (@Sendable (ProjectScanCancellation) throws -> ProjectIndex)?
    private var lspLifecycle: Task<Void, Never>?
    private(set) var intelligenceGeneration: UInt64 = 0
    private var lspGeneration: UInt64 = 0
    private var diagnosticsTask: Task<Void, Never>?
    private var gitGeneration: UInt64 = 0
    private var gitRefreshInFlightCount: Int = 0
    private var lastGitRefreshCompletedAt: ContinuousClock.Instant?
    private var splitRatiosByID: [UUID: Double] = [:]
    private var recentlyClosedTabs: [ClosedTab] = []
    private var tabIDs: [ObjectIdentifier: UUID] = [:]
    private var scrollTopLineByEditorID: [ObjectIdentifier: Int] = [:]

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

    public init(
        config: AxiomConfig = EditorController.loadDefaultConfig(),
        themesDirectory: URL = EditorTheme.defaultThemesDirectory
    ) {
        self.config = config
        self.themesDirectory = themesDirectory
        self.theme = EditorTheme.resolve(
            config: config,
            systemIsDark: Self.systemIsDark,
            themesDirectory: themesDirectory
        )
        let initialRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL
        self.lspManager = LSPWorkspaceManager(rootURL: initialRoot, config: config)
        let initialTab = EditorController(config: config)
        initialTab.theme = self.theme
        let initialPane = EditorPaneState(tabs: [initialTab], activeTabIndex: 0)
        self.panes = [initialPane]
        self.splitTree = .leaf(paneID: initialPane.id)
        self.activePaneID = initialPane.id
        attachLSPDiagnosticsHandler(to: lspManager, generation: lspGeneration)
        appearanceObservation = NSApp?.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.applyConfiguration(self.config)
            }
        }
    }

    deinit {
        directoryScanCancellation?.cancel()
        diagnosticsTask?.cancel()
    }

    public func pane(for id: UUID) -> EditorPaneState? {
        panes.first(where: { $0.id == id })
    }

    @discardableResult
    public func splitActivePane(orientation: NSUserInterfaceLayoutOrientation = .vertical) -> UUID {
        let sourcePaneID = activePaneID
        let newPane = EditorPaneState(tabs: [makeEditorController()], activeTabIndex: 0)
        panes.append(newPane)
        let splitResult = splitTree.splittingLeaf(
            paneID: sourcePaneID,
            newPaneID: newPane.id,
            orientation: orientation
        )
        if splitResult.didSplit {
            splitTree = splitResult.node
        }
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
        let removeResult = splitTree.removingLeaf(paneID: id)
        if removeResult.didRemove, let remaining = removeResult.node {
            splitTree = remaining
        }
        if activePaneID == id {
            let nextIndex = min(index, panes.count - 1)
            activePaneID = panes[nextIndex].id
        }

        for tab in closedPane.tabs {
            recordClosedTab(tab)
            forgetTabState(tab)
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
        directoryScanCancellation?.cancel()
        directoryScanCancellation = nil
        pendingDirectoryScan = nil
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
                Task { @MainActor [weak controller] in
                    guard let controller, controller.watchGeneration == generation else { return }
                    controller.scheduleDirectoryRefresh { cancellation in
                        try DirectoryScanner.scan(rootURL: standardized, cancellation: cancellation)
                    }
                    controller.handleWatchedFileChanges(batch, under: standardized)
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
        updateExternalDirectoryWatchers()

        refreshGitState()
        onWorkspaceChanged?()
    }

    func scheduleDirectoryRefresh(_ scan: @escaping @Sendable (ProjectScanCancellation) throws -> ProjectIndex) {
        directoryScanGeneration &+= 1
        directoryScanCancellation?.cancel()
        pendingDirectoryScan = scan
        startPendingDirectoryScan()
    }

    private func startPendingDirectoryScan() {
        guard directoryScanCancellation == nil, let scan = pendingDirectoryScan else { return }
        pendingDirectoryScan = nil
        let cancellation = ProjectScanCancellation()
        directoryScanCancellation = cancellation
        let generation = directoryScanGeneration
        let session = watchGeneration

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let updated = try? scan(cancellation)
            Task { @MainActor [weak self] in
                guard let self, self.watchGeneration == session else { return }
                self.directoryScanCancellation = nil
                if generation == self.directoryScanGeneration, let updated {
                    self.projectIndex = updated
                    self.refreshGitState()
                    self.onWorkspaceChanged?()
                }
                self.startPendingDirectoryScan()
            }
        }
    }

    private func refreshDirectoryIndex() {
        guard let rootURL, let updated = try? DirectoryScanner.scan(rootURL: rootURL) else { return }
        directoryScanGeneration &+= 1
        directoryScanCancellation?.cancel()
        pendingDirectoryScan = nil
        projectIndex = updated
    }

    public func openFile(url: URL) throws {
        try openFile(at: url)
    }

    @discardableResult
    public func openFile(at url: URL) throws -> Bool {
        try openFile(at: url, restoring: nil)
    }

    private func openFile(at url: URL, restoring closedTab: ClosedTab?) throws -> Bool {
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
            return true
        }

        let only = panes[paneIndex].tabs[0]
        let reusesUntitled = panes[paneIndex].tabs.count == 1
            && only.fileURL == nil && !only.document.isDirty && only.document.rope.isEmpty
        let editor = reusesUntitled ? only : makeEditorController()
        guard try loadFile(at: standardized, in: editor) else { return false }
        restoreClosedTab(closedTab, in: editor)
        if !reusesUntitled {
            panes[paneIndex].tabs.append(editor)
            panes[paneIndex].activeTabIndex = panes[paneIndex].tabs.count - 1
        }
        updateExternalDirectoryWatchers()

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
        return true
    }

    private func loadFile(at url: URL, in editor: EditorController) throws -> Bool {
        if try BinaryFileDetector.isBinaryFile(at: url) {
            onBinaryFileRejected?(url)
            return false
        }
        try editor.open(url: url)
        if knownDiskContent[url] == nil {
            knownDiskContent[url] = .text(editor.document.rope.toString())
        }
        return true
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

    public func moveTab(from source: Int, to destination: Int, inPane paneID: UUID) {
        guard let index = panes.firstIndex(where: { $0.id == paneID }),
              source != destination,
              panes[index].tabs.indices.contains(source),
              panes[index].tabs.indices.contains(destination) else { return }
        let active = panes[index].activeEditor
        let tab = panes[index].tabs.remove(at: source)
        panes[index].tabs.insert(tab, at: destination)
        if let activeIndex = panes[index].tabs.firstIndex(where: { $0 === active }) {
            panes[index].activeTabIndex = activeIndex
        }
        onWorkspaceChanged?()
    }

    public func selectTab(atOneBasedIndex index: Int) {
        guard (1...9).contains(index) else { return }
        selectTab(at: index == 9 ? tabs.count - 1 : index - 1)
    }

    public func tabID(for editor: EditorController) -> UUID? {
        guard allEditors.contains(where: { $0 === editor }) else { return nil }
        let key = ObjectIdentifier(editor)
        if let id = tabIDs[key] { return id }
        let id = UUID()
        tabIDs[key] = id
        return id
    }

    public func closeOtherTabs(keeping editorID: UUID) {
        let pane = activePane
        guard let kept = pane.tabs.firstIndex(where: { tabIDs[ObjectIdentifier($0)] == editorID }) else { return }
        for index in pane.tabs.indices.reversed() where index != kept {
            closeTab(at: index, inPane: pane.id)
        }
    }

    public func closeTabsToRight(of editorID: UUID) {
        let pane = activePane
        guard let kept = pane.tabs.firstIndex(where: { tabIDs[ObjectIdentifier($0)] == editorID }) else { return }
        for index in pane.tabs.indices.reversed() where index > kept {
            closeTab(at: index, inPane: pane.id)
        }
    }

    @discardableResult
    public func reopenLastClosedTab() -> Bool {
        while let closedTab = recentlyClosedTabs.popLast() {
            do {
                if try openFile(at: closedTab.url, restoring: closedTab) {
                    return true
                }
            } catch {
                continue
            }
        }
        return false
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
        let closedTab = panes[paneIndex].tabs[index]
        let closedURL = closedTab.fileURL
        recordClosedTab(closedTab)
        forgetTabState(closedTab)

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

    private func recordClosedTab(_ editor: EditorController) {
        guard let url = editor.fileURL?.standardizedFileURL else { return }
        recentlyClosedTabs.append(
            ClosedTab(
                url: url,
                cursorByteOffset: editor.document.selections.primary.head,
                scrollTopLine: scrollTopLine(for: editor)
            )
        )
        if recentlyClosedTabs.count > Self.closedTabHistoryLimit {
            recentlyClosedTabs.removeFirst()
        }
    }

    private func forgetTabState(_ editor: EditorController) {
        let key = ObjectIdentifier(editor)
        tabIDs.removeValue(forKey: key)
        scrollTopLineByEditorID.removeValue(forKey: key)
    }

    private func restoreClosedTab(_ closedTab: ClosedTab?, in editor: EditorController) {
        guard let closedTab else { return }
        restorePosition(closedTab.cursorByteOffset, scrollTopLine: closedTab.scrollTopLine, in: editor)
    }

    private func restorePosition(_ cursorByteOffset: Int, scrollTopLine: Int, in editor: EditorController) {
        let rope = editor.document.rope
        editor.document.selections = .caret(at: Self.restoredCaretOffset(cursorByteOffset, in: rope))
        setScrollTopLine(min(scrollTopLine, rope.lineCount - 1), for: editor)
    }

    private static func restoredCaretOffset(_ cursorByteOffset: Int, in rope: Rope) -> Int {
        let bytes = rope.toString().utf8
        var offset = min(max(0, cursorByteOffset), bytes.count)
        var boundary = bytes.index(bytes.startIndex, offsetBy: offset)
        while boundary != bytes.endIndex && bytes[boundary] & 0xC0 == 0x80 {
            bytes.formIndex(before: &boundary)
            offset -= 1
        }
        return offset
    }

    public func handleFileRenamed(from oldURL: URL, to newURL: URL) {
        let oldStandardized = oldURL.standardizedFileURL
        let newStandardized = newURL.standardizedFileURL
        let oldPrefix = oldStandardized.path.hasSuffix("/") ? oldStandardized.path : oldStandardized.path + "/"
        let newPrefix = newStandardized.path.hasSuffix("/") ? newStandardized.path : newStandardized.path + "/"

        var migratedURLs: [(old: URL, new: URL, language: SyntaxLanguage, text: String)] = []
        var seenOldURLs = Set<URL>()
        var didUpdateAnyTab = false

        for editor in allEditors {
            guard let currentURL = editor.fileURL?.standardizedFileURL else { continue }
            let updatedURL: URL?
            if currentURL == oldStandardized {
                updatedURL = newStandardized
            } else if currentURL.path.hasPrefix(oldPrefix) {
                let suffix = String(currentURL.path.dropFirst(oldPrefix.count))
                updatedURL = URL(fileURLWithPath: newPrefix + suffix).standardizedFileURL
            } else {
                updatedURL = nil
            }

            if let updatedURL {
                editor.updateFileURL(updatedURL)
                didUpdateAnyTab = true
                if seenOldURLs.insert(currentURL).inserted {
                    migratedURLs.append((
                        old: currentURL,
                        new: updatedURL,
                        language: editor.language,
                        text: editor.document.rope.toString()
                    ))
                }
            }
        }

        for migrated in migratedURLs {
            knownDiskContent[migrated.new] = knownDiskContent.removeValue(forKey: migrated.old)
            notifyDocumentClosed(url: migrated.old)
            notifyDocumentOpened(url: migrated.new, language: migrated.language, text: migrated.text)
        }
        updateExternalDirectoryWatchers()

        let staleDiagKeys = diagnosticIndicesByURL.keys.filter { key in
            key == oldStandardized || key.path.hasPrefix(oldPrefix)
        }
        for key in staleDiagKeys {
            diagnosticIndicesByURL.removeValue(forKey: key)
        }

        refreshDirectoryIndex()
        refreshGitState()
        onWorkspaceChanged?()
        if didUpdateAnyTab {
            onActiveTabChanged?()
        }
    }

    public func handleFileTrashed(at url: URL) {
        let standardized = url.standardizedFileURL
        let dirPrefix = standardized.path.hasSuffix("/") ? standardized.path : standardized.path + "/"

        var closedURLs = Set<URL>()
        var didCloseAnyTab = false

        for paneIndex in panes.indices {
            var remainingTabs: [EditorController] = []
            var nextActiveIndex = panes[paneIndex].activeTabIndex

            for (tabIndex, tab) in panes[paneIndex].tabs.enumerated() {
                let matches: Bool
                if let tabURL = tab.fileURL?.standardizedFileURL {
                    matches = tabURL == standardized || tabURL.path.hasPrefix(dirPrefix)
                } else {
                    matches = false
                }

                if matches {
                    didCloseAnyTab = true
                    forgetTabState(tab)
                    if let tabURL = tab.fileURL?.standardizedFileURL {
                        closedURLs.insert(tabURL)
                    }
                    if tabIndex < nextActiveIndex {
                        nextActiveIndex -= 1
                    }
                } else {
                    remainingTabs.append(tab)
                }
            }

            if remainingTabs.isEmpty {
                panes[paneIndex].tabs = [makeEditorController()]
                panes[paneIndex].activeTabIndex = 0
            } else {
                panes[paneIndex].tabs = remainingTabs
                panes[paneIndex].activeTabIndex = min(max(0, nextActiveIndex), remainingTabs.count - 1)
            }
        }

        for closedURL in closedURLs {
            notifyDocumentClosedIfUnused(url: closedURL)
        }

        let staleDiagKeys = diagnosticIndicesByURL.keys.filter { key in
            key == standardized || key.path.hasPrefix(dirPrefix)
        }
        for key in staleDiagKeys {
            diagnosticIndicesByURL.removeValue(forKey: key)
        }

        refreshDirectoryIndex()
        refreshGitState()
        onWorkspaceChanged?()
        if didCloseAnyTab {
            onActiveTabChanged?()
        }
    }

    public func diagnostics(for url: URL) -> [LSPDiagnostic] {
        diagnosticIndex(for: url).diagnostics
    }

    package func diagnosticIndex(for url: URL) -> LSPDiagnosticIndex {
        diagnosticIndicesByURL[url.standardizedFileURL] ?? .empty
    }

    public func documentVersion(for url: URL) -> Int? {
        documentVersionsByURL[url.standardizedFileURL]
    }

    public func currentLSPSelectionRange(in editor: EditorView) -> LSPRange {
        let rope = editor.controller.document.rope
        let primary = editor.controller.document.selections.primary.clamped(to: rope.byteCount)
        let start = Self.lspPosition(forByteOffset: primary.start, in: rope)
        let end = Self.lspPosition(forByteOffset: primary.end, in: rope)
        return LSPRange(start: start, end: end)
    }

    public func diagnosticsAtPrimaryCaret(in editor: EditorView) -> [LSPDiagnostic] {
        let selectionRange = currentLSPSelectionRange(in: editor)
        return diagnostics(in: editor).filter { Self.rangesOverlap($0.range, selectionRange) }
    }

    public func jumpToNextDiagnostic(in editor: EditorView) {
        jumpToDiagnostic(in: editor, forward: true)
    }

    public func jumpToPreviousDiagnostic(in editor: EditorView) {
        jumpToDiagnostic(in: editor, forward: false)
    }

    public func jumpToNextGitHunk(in editor: EditorView) {
        jumpToGitHunk(in: editor, forward: true)
    }

    public func jumpToPreviousGitHunk(in editor: EditorView) {
        jumpToGitHunk(in: editor, forward: false)
    }

    private func diagnostics(in editor: EditorView) -> [LSPDiagnostic] {
        let workspaceDiagnostics = editor.controller.fileURL.map { diagnostics(for: $0) } ?? []
        return workspaceDiagnostics.isEmpty ? editor.diagnostics : workspaceDiagnostics
    }

    @discardableResult
    func jumpToDiagnostic(in editor: EditorView, forward: Bool) -> LSPDiagnostic? {
        let document = editor.controller.document
        let rope = document.rope
        let current = document.selections.primary.clamped(to: rope.byteCount).head
        let targets = diagnostics(in: editor)
            .filter { (0..<rope.lineCount).contains($0.range.start.line) }
            .map { (offset: Self.byteOffset(for: $0.range.start, in: rope), diagnostic: $0) }
            .sorted { $0.offset < $1.offset }
        let target = forward
            ? targets.first { $0.offset > current } ?? targets.first
            : targets.last { $0.offset < current } ?? targets.last
        guard let target else { return nil }
        editor.reveal(point: rope.point(forByteOffset: target.offset), in: rope)
        return target.diagnostic
    }

    private func jumpToGitHunk(in editor: EditorView, forward: Bool) {
        let document = editor.controller.document
        let rope = document.rope
        let workspaceStatuses = editor.controller.fileURL.map { gitLineStatuses(for: $0) } ?? [:]
        let statuses = workspaceStatuses.isEmpty ? editor.gitLineStatuses : workspaceStatuses
        let lines = statuses.keys.filter { (0..<rope.lineCount).contains($0) }.sorted()
        guard !lines.isEmpty else { return }
        let current = document.selections.primary.clamped(to: rope.byteCount).head
        let currentLine = rope.point(forByteOffset: current).line
        let target = forward
            ? lines.first { $0 > currentLine } ?? lines.first
            : lines.last { $0 < currentLine } ?? lines.last
        guard let target else { return }
        editor.reveal(point: TextPoint(line: target, utf8Column: 0), in: rope)
    }

    @discardableResult
    public func applyWorkspaceEdit(_ edit: LSPWorkspaceEdit) -> Bool {
        for docChange in edit.documentChanges {
            guard let expectedVersion = docChange.version else { continue }
            guard let fileURL = LSPURI.toFileURL(docChange.uri)?.standardizedFileURL,
                  documentVersionsByURL[fileURL] == expectedVersion
            else {
                return false
            }
        }

        var didModifyAny = false
        for (uri, textEdits) in edit.changesByURI.sorted(by: { $0.key < $1.key }) {
            guard !textEdits.isEmpty,
                  let fileURL = LSPURI.toFileURL(uri)?.standardizedFileURL
            else {
                continue
            }

            var targetEditors = allEditors.filter { $0.fileURL?.standardizedFileURL == fileURL }
            if targetEditors.isEmpty {
                do {
                    try openFile(url: fileURL)
                    targetEditors = allEditors.filter { $0.fileURL?.standardizedFileURL == fileURL }
                } catch {
                    continue
                }
            }
            guard !targetEditors.isEmpty else { continue }

            let sortedEdits = textEdits.sorted { lhs, rhs in
                if lhs.range.start.line != rhs.range.start.line {
                    return lhs.range.start.line > rhs.range.start.line
                }
                if lhs.range.start.character != rhs.range.start.character {
                    return lhs.range.start.character > rhs.range.start.character
                }
                if lhs.range.end.line != rhs.range.end.line {
                    return lhs.range.end.line > rhs.range.end.line
                }
                return lhs.range.end.character > rhs.range.end.character
            }

            var updatedTextForLSP: String?
            for editor in targetEditors {
                if Self.applyTextEdits(sortedEdits, to: &editor.document) {
                    editor.notifyStateChanged()
                    updatedTextForLSP = editor.document.rope.toString()
                    didModifyAny = true
                }
            }

            if let updatedTextForLSP {
                notifyDocumentChanged(url: fileURL, text: updatedTextForLSP)
            }
        }

        if didModifyAny {
            onWorkspaceChanged?()
        }
        return didModifyAny
    }

    public func formatActiveDocument() async {
        await formatDocument(for: activeEditor)
    }

    public func formatDocument(for editor: EditorController) async {
        guard let url = editor.fileURL?.standardizedFileURL else { return }
        let tabSize = config.tabWidth
        let insertSpaces = config.insertSpaces
        let manager = lspManager
        let originalRope = editor.document.rope
        let edits = await manager.formatDocument(for: url, tabSize: tabSize, insertSpaces: insertSpaces)
        guard !edits.isEmpty,
              editor.fileURL?.standardizedFileURL == url,
              editor.document.rope == originalRope,
              allEditors.contains(where: { $0 === editor })
        else {
            return
        }
        let workspaceEdit = LSPWorkspaceEdit(changesByURI: [LSPURI.fromFileURL(url): edits])
        applyWorkspaceEdit(workspaceEdit)
    }

    @discardableResult
    public func saveActiveDocument() async throws -> Bool {
        try await saveDocument(activeEditor)
    }

    @discardableResult
    public func saveDocument(_ editor: EditorController) async throws -> Bool {
        guard let url = editor.fileURL?.standardizedFileURL else { return false }
        if config.formatOnSave {
            await formatDocument(for: editor)
            guard editor.fileURL?.standardizedFileURL == url else { return false }
        }
        return try writeDocument(editor)
    }

    @discardableResult
    func writeDocument(_ editor: EditorController, as destination: URL? = nil) throws -> Bool {
        let previousURL = editor.fileURL?.standardizedFileURL
        guard let url = destination?.standardizedFileURL ?? previousURL else { return false }

        let beforeCleanup = editor.document
        try applySaveHygiene(to: &editor.document)
        do {
            if destination != nil {
                try editor.saveAs(url: url)
            } else {
                try editor.save()
            }
        } catch {
            editor.document = beforeCleanup
            throw error
        }

        let text = editor.document.rope.toString()
        knownDiskContent[url] = .text(text)
        let cleanCopies = allEditors.filter {
            $0 !== editor && $0.fileURL?.standardizedFileURL == url && !$0.document.isDirty
                && $0.document.rope != editor.document.rope
        }
        reloadEditors(cleanCopies, at: url, text: text)
        if destination != nil {
            updateExternalDirectoryWatchers()
            if let previousURL, previousURL != url {
                notifyDocumentClosedIfUnused(url: previousURL)
            }
            notifyDocumentOpened(url: url, language: editor.language, text: text)
        } else if editor.document.rope != beforeCleanup.rope {
            notifyDocumentChanged(url: url, text: text)
        }
        notifyDocumentSaved(url: url, text: text)
        return true
    }

    private func applySaveHygiene(to document: inout TextDocument) throws {
        let rope = document.rope
        guard !rope.isEmpty, config.trimTrailingWhitespace || config.insertFinalNewline else { return }
        let bytes = Array(rope.toString().utf8)
        var removals: [Range<Int>] = []

        if config.trimTrailingWhitespace {
            var whitespaceStart: Int?
            for (offset, byte) in bytes.enumerated() {
                if byte == 0x20 || byte == 0x09 {
                    whitespaceStart = whitespaceStart ?? offset
                    continue
                }
                if let start = whitespaceStart {
                    let isCRLF = byte == 0x0D && (
                        (offset + 1 < bytes.count && bytes[offset + 1] == 0x0A)
                        || (offset + 1 == bytes.count && config.insertFinalNewline)
                    )
                    if byte == 0x0A || isCRLF {
                        removals.append(start..<offset)
                    }
                }
                whitespaceStart = nil
            }
            if let whitespaceStart {
                removals.append(whitespaceStart..<bytes.count)
            }
        }

        let finalRemoval = removals.last
        let retainedEnd = finalRemoval.flatMap { $0.upperBound == bytes.count ? $0.lowerBound : nil } ?? bytes.count
        let appendNewline = config.insertFinalNewline && retainedEnd > 0 && bytes[retainedEnd - 1] != 0x0A
        guard !removals.isEmpty || appendNewline else { return }

        let start = removals.first?.lowerBound ?? bytes.count
        let end = appendNewline ? bytes.count : (removals.last?.upperBound ?? bytes.count)
        var replacement: [UInt8] = []
        var cursor = start
        for removal in removals {
            replacement.append(contentsOf: bytes[cursor..<removal.lowerBound])
            cursor = removal.upperBound
        }
        replacement.append(contentsOf: bytes[cursor..<end])
        if appendNewline {
            let newline = bytes[retainedEnd - 1] == 0x0D ? "\n" : document.finalLineEnding
            replacement.append(contentsOf: newline.utf8)
        }

        let selections = document.selections
        let match = BufferMatch(
            byteRange: start..<end,
            textRange: TextRange(start: rope.point(forByteOffset: start), end: rope.point(forByteOffset: end))
        )
        try document.replaceMatch(match, with: String(decoding: replacement, as: UTF8.self))

        func adjustedOffset(_ offset: Int) -> Int {
            let clamped = min(max(0, offset), bytes.count)
            var removed = 0
            for range in removals where range.lowerBound < clamped {
                removed += min(clamped, range.upperBound) - range.lowerBound
            }
            return clamped - removed
        }
        document.selections = SelectionSet(
            selections.selections.map { Selection(anchor: adjustedOffset($0.anchor), head: adjustedOffset($0.head)) },
            primaryIndex: selections.primaryIndex
        )
    }

    public func gitLineStatuses(for url: URL) -> [Int: GitLineStatus] {
        gitLineStatusesByURL[url.standardizedFileURL] ?? [:]
    }

    func gitHunks(for url: URL) -> [GitDiffHunk] {
        gitHunksByURL[url.standardizedFileURL] ?? []
    }

    func revertGitHunk(_ hunk: GitDiffHunk, in editor: EditorController) throws {
        guard let url = editor.fileURL?.standardizedFileURL, gitHunks(for: url).contains(hunk) else {
            throw GitRepositoryError.commandFailed("The hunk changed. Refresh its diff and try again.")
        }
        let original = editor.document
        let rope = original.rope
        let startLine = hunk.newCount == 0 ? hunk.newStart : hunk.newStart - 1
        let endLine = startLine + hunk.newCount
        guard startLine >= 0, endLine <= rope.lineCount else {
            throw GitRepositoryError.commandFailed("The hunk has moved in the editor.")
        }
        let start = startLine == rope.lineCount ? rope.byteCount : rope.lineByteRange(at: startLine).lowerBound
        let end = endLine == rope.lineCount ? rope.byteCount : rope.lineByteRange(at: endLine).lowerBound
        let range = start..<end
        guard case .text(let knownText) = knownDiskContent[url],
              let disk = try? Data(contentsOf: url), disk == Data(knownText.utf8) else {
            throw GitRepositoryError.commandFailed("The file changed on disk. Reload it before reverting the hunk.")
        }
        guard disk.prefix(start).elementsEqual(rope.slice(byteRange: 0..<start).utf8) else {
            throw GitRepositoryError.commandFailed("Unsaved edits before the hunk changed its position.")
        }
        let selected = rope.slice(byteRange: range)
        let selectedLF = selected.replacingOccurrences(of: "\r\n", with: "\n")
        let expectedLF = hunk.newText.replacingOccurrences(of: "\r\n", with: "\n")
        guard selectedLF.utf8.elementsEqual(expectedLF.utf8) else {
            throw GitRepositoryError.commandFailed("The hunk no longer matches the editor.")
        }
        let usesCRLF = selected.contains("\r\n") || (selected.isEmpty && knownText.contains("\r\n"))
        let oldText = hunk.oldText
        let replacement = usesCRLF && !oldText.contains("\r\n")
            ? oldText.replacingOccurrences(of: "\n", with: "\r\n") : oldText
        let match = BufferMatch(byteRange: range, textRange: TextRange(
            start: rope.point(forByteOffset: start), end: rope.point(forByteOffset: end)
        ))
        try editor.document.replaceMatch(match, with: replacement)
        let updatedText = editor.document.rope.toString()
        if !original.isDirty {
            do { try editor.save() } catch {
                editor.document = original
                throw error
            }
            knownDiskContent[url] = .text(updatedText)
            let copies = allEditors.filter {
                $0 !== editor && $0.fileURL?.standardizedFileURL == url && !$0.document.isDirty
            }
            reloadEditors(copies, at: url, text: updatedText)
        }
        notifyDocumentChanged(url: url, text: updatedText)
        editor.notifyStateChanged()
        refreshGitState()
    }

    public func refreshGitState() {
        // Generation counter drops stale background git runs when newer edits or workspace switches supersede them.
        gitGeneration &+= 1
        let generation = gitGeneration

        guard let workspaceURL = rootURL else {
            let hadGitData = gitStatus != nil || !gitLineStatusesByURL.isEmpty
            gitStatus = nil
            gitLineStatusesByURL = [:]
            gitHunksByURL = [:]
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
            var hunksByURL: [URL: [GitDiffHunk]] = [:]
            if let status {
                for fileURL in openFileURLs {
                    guard let path = GitService.relativePath(of: fileURL, inside: workspaceURL) else { continue }
                    let untracked = status.status(forRelativePath: path, isDirectory: false) == .untracked
                    let hunks = GitService.hunks(for: fileURL, repositoryRoot: status.repositoryRoot, untracked: untracked)
                    guard !hunks.isEmpty else { continue }
                    hunksByURL[fileURL] = hunks
                    diffs[fileURL] = GitDiffParser.parseUnifiedZeroDiff(hunks.map(\.header).joined(separator: "\n"))
                }
            }

            let finalStatus = status
            let finalDiffs = diffs
            let finalHunks = hunksByURL
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.gitRefreshInFlightCount = max(0, self.gitRefreshInFlightCount - 1)
                self.lastGitRefreshCompletedAt = ContinuousClock.now
                guard self.gitGeneration == generation else { return }
                self.gitStatus = finalStatus
                self.gitLineStatusesByURL = finalDiffs
                self.gitHunksByURL = finalHunks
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
        handleExternalFileChanges(at: allEditors.compactMap(\.fileURL))
        refreshGitState()
    }

    public func handleExternalFileChanges(at urls: [URL]) {
        var visited = Set<URL>()
        for url in urls.map(\.standardizedFileURL) where visited.insert(url).inserted {
            guard let previous = knownDiskContent[url],
                  let content = readDiskContent(at: url),
                  previous != content
            else { continue }

            knownDiskContent[url] = content
            let editors = allEditors.filter { $0.fileURL?.standardizedFileURL == url }
            let hasDirtyEditor = editors.contains { $0.document.isDirty }
            if case .text(let text) = content {
                let cleanEditors = editors.filter { !$0.document.isDirty }
                reloadEditors(cleanEditors, at: url, text: text)
                if !hasDirtyEditor, !cleanEditors.isEmpty {
                    notifyDocumentChanged(url: url, text: text)
                }
            } else if !hasDirtyEditor {
                onBinaryFileRejected?(url)
            }
            if hasDirtyEditor {
                onExternalConflictDetected?(url)
            }
        }
    }

    public func reloadOpenFileFromDisk(at url: URL) {
        let standardized = url.standardizedFileURL
        let editors = allEditors.filter { $0.fileURL?.standardizedFileURL == standardized }
        guard !editors.isEmpty, let content = readDiskContent(at: standardized) else { return }
        guard case .text(let text) = content else {
            onBinaryFileRejected?(standardized)
            return
        }
        knownDiskContent[standardized] = content
        reloadEditors(editors, at: standardized, text: text)
        notifyDocumentChanged(url: standardized, text: text)
    }

    private func readDiskContent(at url: URL) -> DiskContent? {
        guard let isBinary = try? BinaryFileDetector.isBinaryFile(at: url) else { return nil }
        if isBinary {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            return .binary(modifiedAt: values?.contentModificationDate)
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return .text(text)
    }

    private func reloadEditors(_ editors: [EditorController], at url: URL, text: String) {
        guard !editors.isEmpty else { return }
        for editor in editors {
            let previous = editor.document
            editor.document = TextDocument(
                text: text,
                tabWidth: previous.tabWidth,
                insertSpaces: previous.insertSpaces,
                autoIndent: previous.autoIndent
            )
            restorePosition(previous.selections.primary.head, scrollTopLine: scrollTopLine(for: editor), in: editor)
            editor.notifyStateChanged()
        }
        onFileReloaded?(url)
        onWorkspaceChanged?()
    }

    private func handleWatchedFileChanges(_ batch: FileChangeBatch, under directory: URL) {
        let paths = Set(batch.changedPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        let urls = knownDiskContent.keys.filter { url in
            let watchedURL = url.resolvingSymlinksInPath()
            guard Self.contains(watchedURL, in: directory) else { return false }
            if batch.requiresFullRescan { return true }
            return paths.contains { path in
                watchedURL.path == path || watchedURL.path.hasPrefix(path + "/") || url.path == path
            }
        }
        handleExternalFileChanges(at: Array(urls))
    }

    private func updateExternalDirectoryWatchers() {
        let watchedRoot = watcher == nil ? nil : rootURL?.resolvingSymlinksInPath()
        let directories = Set(knownDiskContent.keys.compactMap { url -> URL? in
            let resolved = url.resolvingSymlinksInPath()
            if let watchedRoot, Self.contains(resolved, in: watchedRoot) { return nil }
            return resolved.deletingLastPathComponent()
        })
        for directory in externalDirectoryWatchers.keys where !directories.contains(directory) {
            externalDirectoryWatchers.removeValue(forKey: directory)?.stop()
        }
        for directory in directories where externalDirectoryWatchers[directory] == nil {
            let watcher = FileSystemWatcher(rootURL: directory) { [weak self] batch in
                Task { @MainActor in
                    guard let self, self.externalDirectoryWatchers[directory] != nil else { return }
                    self.handleWatchedFileChanges(batch, under: directory)
                }
            }
            externalDirectoryWatchers[directory] = watcher
            watcher.start()
        }
    }

    private static func contains(_ url: URL, in directory: URL) -> Bool {
        let path = directory.resolvingSymlinksInPath().path
        return url.path.hasPrefix(path.hasSuffix("/") ? path : path + "/")
    }

    private func enqueueLSP(_ operation: @escaping @Sendable (LSPWorkspaceManager) async -> Void) {
        let previous = lspLifecycle
        let manager = lspManager
        lspLifecycle = Task {
            await previous?.value
            await operation(manager)
        }
    }

    func synchronizedLSP(for url: URL, version: Int?) async -> LSPWorkspaceManager? {
        let manager = lspManager
        guard let version, documentVersion(for: url) == version else { return nil }
        await lspLifecycle?.value
        guard !Task.isCancelled, lspManager === manager, documentVersion(for: url) == version else {
            return nil
        }
        return manager
    }

    public func notifyDocumentOpened(url: URL, language: SyntaxLanguage, text: String) {
        let standardized = url.standardizedFileURL
        guard documentVersionsByURL[standardized] == nil else { return }
        let previous = closedDocumentVersionsByURL.removeValue(forKey: standardized)
        documentVersionsByURL[standardized] = (previous ?? 0) + 1
        enqueueLSP { await $0.documentOpened(url: standardized, language: language, text: text) }
    }

    public func notifyDocumentChanged(url: URL, text: String) {
        let standardized = url.standardizedFileURL
        guard let current = documentVersionsByURL[standardized] else { return }
        documentVersionsByURL[standardized] = current + 1
        enqueueLSP { await $0.documentChanged(url: standardized, text: text) }
    }

    public func notifyDocumentSaved(url: URL, text: String?) {
        let standardized = url.standardizedFileURL
        enqueueLSP { await $0.documentSaved(url: standardized, text: text) }
        refreshGitState()
    }

    public func notifyDocumentClosed(url: URL) {
        let standardized = url.standardizedFileURL
        if let version = documentVersionsByURL.removeValue(forKey: standardized) {
            closedDocumentVersionsByURL[standardized] = version
        }
        diagnosticIndicesByURL.removeValue(forKey: standardized)
        enqueueLSP { await $0.documentClosed(url: standardized) }
    }

    public func shutdownLSP() {
        documentVersionsByURL.removeAll()
        closedDocumentVersionsByURL.removeAll()
        enqueueLSP { await $0.shutdownAll() }
    }

    public func reloadConfiguration(
        configURL: URL = AxiomConfig.defaultConfigURL,
        themesDirectory: URL? = nil
    ) {
        if let themesDirectory {
            self.themesDirectory = themesDirectory
        }
        applyConfiguration(EditorController.loadConfigIfValid(from: configURL) ?? config)
    }

    public func toggleTheme() {
        var updatedConfig = config
        updatedConfig.theme = theme.isDark ? "axiom-light" : "axiom-dark"
        applyConfiguration(updatedConfig)
    }

    private static var systemIsDark: Bool {
        NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .aqua
    }

    private func applyConfiguration(_ updatedConfig: AxiomConfig) {
        let updatedTheme = EditorTheme.resolve(
            config: updatedConfig,
            systemIsDark: Self.systemIsDark,
            themesDirectory: themesDirectory
        )
        let configChanged = config != updatedConfig
        guard configChanged || theme != updatedTheme else { return }

        config = updatedConfig
        theme = updatedTheme
        if configChanged {
            enqueueLSP { await $0.updateConfig(updatedConfig) }
        }
        let editors = allEditors
        for tab in editors {
            tab.config = updatedConfig
            tab.document.tabWidth = updatedConfig.tabWidth
            tab.document.insertSpaces = updatedConfig.insertSpaces
            tab.document.autoIndent = updatedConfig.autoIndent
            tab.theme = updatedTheme
        }
        for tab in editors {
            tab.notifyStateChanged()
        }
        onWorkspaceChanged?()
    }

    private func notifyDocumentClosedIfUnused(url: URL) {
        let standardized = url.standardizedFileURL
        let stillOpen = allEditors.contains { $0.fileURL?.standardizedFileURL == standardized }
        if !stillOpen {
            knownDiskContent.removeValue(forKey: standardized)
            updateExternalDirectoryWatchers()
            notifyDocumentClosed(url: standardized)
        }
    }

    private func replaceLSPManager(rootURL: URL) {
        enqueueLSP { await $0.shutdownAll() }
        lspLifecycle = nil

        lspGeneration &+= 1
        let generation = lspGeneration
        diagnosticIndicesByURL.removeAll()
        documentVersionsByURL.removeAll()
        closedDocumentVersionsByURL.removeAll()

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
        diagnosticsTask?.cancel()
        let (updates, continuation) = AsyncStream<(String, LSPDiagnosticIndex)>.makeStream()
        diagnosticsTask = Task { [weak self] in
            await manager.setClientInvalidationHandler { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.lspGeneration == generation else { return }
                    self.intelligenceGeneration &+= 1
                    self.onWorkspaceChanged?()
                }
            }
            defer { continuation.finish() }
            await manager.setDiagnosticIndexUpdateHandler { uri, index in
                continuation.yield((uri, index))
            }
            for await (uri, index) in updates {
                guard let self, self.lspGeneration == generation else { break }
                guard let url = LSPURI.toFileURL(uri)?.standardizedFileURL else { continue }
                if index.diagnostics.isEmpty {
                    self.diagnosticIndicesByURL.removeValue(forKey: url)
                } else {
                    self.diagnosticIndicesByURL[url] = index
                }
                self.onWorkspaceChanged?()
            }
        }
    }

    public func scrollTopLine(for editor: EditorController) -> Int {
        max(0, scrollTopLineByEditorID[ObjectIdentifier(editor)] ?? 0)
    }

    public func setScrollTopLine(_ line: Int, for editor: EditorController) {
        scrollTopLineByEditorID[ObjectIdentifier(editor)] = max(0, line)
    }

    func splitRatio(for id: UUID) -> Double? {
        splitRatiosByID[id]
    }

    func recordSplitRatio(_ ratio: Double, for id: UUID) {
        splitRatiosByID[id] = ratio
    }

    public func makeSessionSnapshot(
        sessionID: String,
        sidebarVisible: Bool,
        sidebarWidth: Double,
        terminalVisible: Bool,
        terminalHeight: Double
    ) -> WorkspaceSessionSnapshot {
        WorkspaceSessionSnapshot(
            sessionID: sessionID,
            workspaceRootPath: rootURL?.standardizedFileURL.path,
            sidebarVisible: sidebarVisible,
            sidebarWidth: sidebarWidth,
            terminalVisible: terminalVisible,
            terminalHeight: terminalHeight,
            rootSplit: serializeSplitNode(splitTree)
        )
    }

    public func restore(from snapshot: WorkspaceSessionSnapshot) {
        let previousURLs = Set(allEditors.compactMap { $0.fileURL?.standardizedFileURL })

        tabIDs.removeAll()
        knownDiskContent.removeAll()
        let restored = reconstructSplitNode(snapshot.rootSplit)
        if let restored, !restored.panes.isEmpty {
            panes = restored.panes
            splitTree = restored.node
            splitRatiosByID = restored.ratios
            scrollTopLineByEditorID = restored.scrollLines
            activePaneID = restored.panes[0].id
        } else {
            // Fall back to a single clean untitled pane when all saved files were deleted or unreadable.
            let fallbackPane = EditorPaneState(tabs: [makeEditorController()], activeTabIndex: 0)
            panes = [fallbackPane]
            splitTree = .leaf(paneID: fallbackPane.id)
            splitRatiosByID = [:]
            scrollTopLineByEditorID = [:]
            activePaneID = fallbackPane.id
        }

        var restoredDirectory = false
        if let rootPath = snapshot.workspaceRootPath {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: rootPath, isDirectory: &isDirectory), isDirectory.boolValue {
                do {
                    try openDirectory(url: URL(fileURLWithPath: rootPath))
                    restoredDirectory = true
                } catch {
                    restoredDirectory = false
                }
            }
        }

        if !restoredDirectory {
            watcher?.stop()
            watcher = nil
            watchGeneration &+= 1
            directoryScanCancellation?.cancel()
            directoryScanCancellation = nil
            pendingDirectoryScan = nil
            rootURL = nil
            updateExternalDirectoryWatchers()
            projectIndex = nil
            gitStatus = nil
            gitLineStatusesByURL = [:]
            gitHunksByURL = [:]

            for url in previousURLs {
                notifyDocumentClosed(url: url)
            }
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
            onWorkspaceChanged?()
        }

        onActiveTabChanged?()
    }

    private func serializeSplitNode(_ node: EditorSplitNode) -> SessionSplitNode {
        switch node {
        case .leaf(let paneID):
            guard let pane = pane(for: paneID) else {
                return .pane(tabs: [], activeTabIndex: 0)
            }
            var persistedTabs: [SessionTabState] = []
            var persistedActiveIndex: Int?
            for (index, tab) in pane.tabs.enumerated() {
                guard let fileURL = tab.fileURL else { continue }
                if index == pane.activeTabIndex {
                    persistedActiveIndex = persistedTabs.count
                }
                let caretOffset = min(max(tab.document.selections.primary.head, 0), tab.document.rope.byteCount)
                persistedTabs.append(
                    SessionTabState(
                        filePath: fileURL.standardizedFileURL.path,
                        cursorByteOffset: caretOffset,
                        scrollTopLine: scrollTopLine(for: tab)
                    )
                )
            }
            let resolvedActiveIndex: Int
            if let persistedActiveIndex {
                resolvedActiveIndex = persistedActiveIndex
            } else if persistedTabs.isEmpty {
                resolvedActiveIndex = 0
            } else {
                resolvedActiveIndex = min(max(0, pane.activeTabIndex), persistedTabs.count - 1)
            }
            return .pane(tabs: persistedTabs, activeTabIndex: resolvedActiveIndex)

        case .split(let id, let orientation, let first, let second):
            let axis: SessionSplitAxis = orientation == .vertical ? .vertical : .horizontal
            let ratio = splitRatiosByID[id] ?? 0.5
            return .split(
                axis: axis,
                ratio: ratio,
                first: serializeSplitNode(first),
                second: serializeSplitNode(second)
            )
        }
    }

    private struct RestoredSplitSubtree {
        var node: EditorSplitNode
        var panes: [EditorPaneState]
        var ratios: [UUID: Double]
        var scrollLines: [ObjectIdentifier: Int]
    }

    private func reconstructSplitNode(_ node: SessionSplitNode) -> RestoredSplitSubtree? {
        switch node {
        case .pane(let savedTabs, let savedActiveIndex):
            var reopenedTabs: [EditorController] = []
            var scrollLines: [ObjectIdentifier: Int] = [:]
            var mappedActiveIndex: Int?

            for (index, savedTab) in savedTabs.enumerated() {
                let url = URL(fileURLWithPath: savedTab.filePath).standardizedFileURL
                let editor = makeEditorController()
                do {
                    guard try loadFile(at: url, in: editor) else { continue }
                } catch {
                    continue
                }

                let clampedOffset = Self.restoredCaretOffset(savedTab.cursorByteOffset, in: editor.document.rope)
                editor.document.selections = .caret(at: clampedOffset)

                let maxLine = max(0, editor.document.rope.lineCount - 1)
                let clampedLine = min(max(savedTab.scrollTopLine, 0), maxLine)
                scrollLines[ObjectIdentifier(editor)] = clampedLine

                if index == savedActiveIndex {
                    mappedActiveIndex = reopenedTabs.count
                }
                reopenedTabs.append(editor)
            }

            guard !reopenedTabs.isEmpty else {
                return nil
            }

            let activeIndex = mappedActiveIndex ?? min(max(0, savedActiveIndex), reopenedTabs.count - 1)
            let pane = EditorPaneState(tabs: reopenedTabs, activeTabIndex: activeIndex)
            return RestoredSplitSubtree(
                node: .leaf(paneID: pane.id),
                panes: [pane],
                ratios: [:],
                scrollLines: scrollLines
            )

        case .split(let axis, let ratio, let first, let second):
            let firstResult = reconstructSplitNode(first)
            let secondResult = reconstructSplitNode(second)
            switch (firstResult, secondResult) {
            case (.some(let lhs), .some(let rhs)):
                let splitID = UUID()
                let orientation: NSUserInterfaceLayoutOrientation = axis == .vertical ? .vertical : .horizontal
                var ratios = lhs.ratios
                for (id, value) in rhs.ratios {
                    ratios[id] = value
                }
                ratios[splitID] = ratio.isFinite ? min(max(ratio, 0), 1) : 0.5

                var scrollLines = lhs.scrollLines
                for (id, line) in rhs.scrollLines {
                    scrollLines[id] = line
                }

                return RestoredSplitSubtree(
                    node: .split(id: splitID, orientation: orientation, first: lhs.node, second: rhs.node),
                    panes: lhs.panes + rhs.panes,
                    ratios: ratios,
                    scrollLines: scrollLines
                )
            case (.some(let surviving), .none), (.none, .some(let surviving)):
                return surviving
            case (.none, .none):
                return nil
            }
        }
    }

    private func makeEditorController() -> EditorController {
        let editor = EditorController(config: config)
        editor.theme = theme
        return editor
    }

    private static func applyTextEdits(_ sortedDescendingEdits: [LSPTextEdit], to document: inout TextDocument) -> Bool {
        let originalRope = document.rope
        var updatedRope = originalRope
        var minStart = Int.max
        var maxEnd = Int.min

        for edit in sortedDescendingEdits {
            let rawOrigStart = byteOffset(for: edit.range.start, in: originalRope)
            let rawOrigEnd = byteOffset(for: edit.range.end, in: originalRope)
            let origStart = min(rawOrigStart, rawOrigEnd)
            let origEnd = max(rawOrigStart, rawOrigEnd)
            minStart = min(minStart, origStart)
            maxEnd = max(maxEnd, origEnd)

            let rawCurStart = byteOffset(for: edit.range.start, in: updatedRope)
            let rawCurEnd = byteOffset(for: edit.range.end, in: updatedRope)
            let curStart = min(rawCurStart, rawCurEnd)
            let curEnd = max(rawCurStart, rawCurEnd)
            updatedRope.replace(byteRange: curStart..<curEnd, with: edit.newText)
        }

        guard minStart <= maxEnd, updatedRope != originalRope else {
            return false
        }

        let totalDelta = updatedRope.byteCount - originalRope.byteCount
        let replacementEnd = max(minStart, min(updatedRope.byteCount, maxEnd + totalDelta))
        let replacementText = updatedRope.slice(byteRange: minStart..<replacementEnd)
        let match = BufferMatch(
            byteRange: minStart..<maxEnd,
            textRange: TextRange(
                start: originalRope.point(forByteOffset: minStart),
                end: originalRope.point(forByteOffset: maxEnd)
            )
        )
        try? document.replaceMatch(match, with: replacementText, isRegex: false)
        return true
    }

    static func lspPosition(forByteOffset byteOffset: Int, in rope: Rope) -> LSPPosition {
        let clamped = min(max(byteOffset, 0), rope.byteCount)
        let location = rope.utf16Location(forByteOffset: clamped)
        return LSPPosition(line: location.line, character: location.column)
    }

    static func byteOffset(for position: LSPPosition, in rope: Rope) -> Int {
        let line = max(0, min(rope.lineCount - 1, position.line))
        return rope.byteOffset(atLine: line, utf16Column: position.character)
    }

    private static func rangesOverlap(_ lhs: LSPRange, _ rhs: LSPRange) -> Bool {
        isPositionLessOrEqual(lhs.start, rhs.end) && isPositionLessOrEqual(rhs.start, lhs.end)
    }

    private static func isPositionLessOrEqual(_ lhs: LSPPosition, _ rhs: LSPPosition) -> Bool {
        if lhs.line != rhs.line {
            return lhs.line < rhs.line
        }
        return lhs.character <= rhs.character
    }
}
