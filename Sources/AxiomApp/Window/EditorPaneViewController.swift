import AppKit
import AxiomCore
import AxiomFS
import AxiomLSP
import AxiomRender
import Foundation

@MainActor
public final class EditorPaneViewController: NSViewController {
    public static let statusBarClearance: CGFloat = 6.0

    public let paneID: UUID
    public let workspace: WorkspaceController
    public let tabBarView: TabBarView
    public let breadcrumbBarView: BreadcrumbBarView
    public private(set) var editorView: EditorView
    public let findReplaceBarView: FindReplaceBarView
    private var findBarConstraints: [NSLayoutConstraint] = []
    public let statusBarView: StatusBarView

    public var isFindBarVisible: Bool {
        !findReplaceBarView.isHidden
    }

    public var onRequestFocus: ((UUID) -> Void)?
    public var onCloseTab: ((UUID, Int) -> Void)?
    public var onSelectionChanged: ((EditorPaneViewController) -> Void)?
    public var onTextEdited: ((EditorPaneViewController) -> Void)?
    var onGitHunkClick: ((EditorPaneViewController, Int) -> Void)?
    var onSignatureInput: ((EditorPaneViewController, String) -> Void)?
    public var onRequestCompletion: ((EditorPaneViewController) -> Void)?
    public var onRequestHover: ((EditorPaneViewController) -> Void)?
    public var onRequestDefinition: ((EditorPaneViewController) -> Void)?
    public var onInspectLineDiagnostics: ((EditorPaneViewController, Int) -> Void)?
    public var onKeyEventInterceptor: ((EditorPaneViewController, NSEvent) -> Bool)?
    public var onEditorStateChanged: ((EditorPaneViewController) -> Void)?
    public var onSelectBreadcrumbFile: ((EditorPaneViewController, URL) -> Void)?
    public var documentSymbolsProvider: ((URL) async -> [LSPDocumentSymbol])?

    public private(set) var documentSymbols: [LSPDocumentSymbol] = []
    private var documentSymbolsURL: URL?
    private var documentSymbolsVersion: Int?
    private var documentSymbolsManager: LSPWorkspaceManager?
    private var documentSymbolsServerGeneration: UInt64 = 0
    private var documentSymbolsGeneration: UInt64 = 0
    private var cachedEnclosingState: (
        url: URL?,
        symbolsGeneration: UInt64,
        caret: LSPPosition,
        symbols: [LSPDocumentSymbol]
    )?
    private var symbolFetchGeneration: UInt64 = 0
    private var pendingSymbolRefresh: (
        url: URL, version: Int?, manager: LSPWorkspaceManager, task: Task<Void, Never>
    )?

    deinit {
        pendingSymbolRefresh?.task.cancel()
    }

    private let topChromeGlassContainer = NSGlassEffectContainerView()
    private let topChromeContent = NSView()
    private let editorHostView = NSView()
    private var editorViewsByTabID: [ObjectIdentifier: EditorView] = [:]
    private var searchPattern: String = ""
    private var searchOptions: BufferSearchOptions = BufferSearchOptions()
    private var matches: [BufferMatch] = []
    private var currentMatchIndex: Int? = nil
    private var isInvalidRegex: Bool = false
    private var isUpdatingSearch: Bool = false

    public init(paneID: UUID, workspace: WorkspaceController) {
        self.paneID = paneID
        self.workspace = workspace
        self.tabBarView = TabBarView()
        self.breadcrumbBarView = BreadcrumbBarView()
        self.findReplaceBarView = FindReplaceBarView()
        self.statusBarView = StatusBarView()

        let initialEditor = workspace.pane(for: paneID)?.activeEditor ?? workspace.activeEditor
        let initialView = EditorView(controller: initialEditor)
        self.editorView = initialView
        self.editorViewsByTabID[ObjectIdentifier(initialEditor)] = initialView

        super.init(nibName: nil, bundle: nil)
        wireEditorViewCallbacks(initialView)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 600))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(themeColor: workspace.theme.background).cgColor
        self.view = container

        let bounds = container.bounds
        let topChromeHeight = TabBarView.height + BreadcrumbBarView.height
        let bottomChromeHeight = StatusBarView.height + Self.statusBarClearance

        topChromeGlassContainer.frame = NSRect(
            x: 0, y: bounds.height - topChromeHeight, width: bounds.width, height: topChromeHeight
        )
        topChromeGlassContainer.autoresizingMask = [.width, .minYMargin]
        topChromeContent.frame = topChromeGlassContainer.bounds
        topChromeContent.autoresizingMask = [.width, .height]
        topChromeGlassContainer.contentView = topChromeContent

        tabBarView.frame = NSRect(
            x: 0, y: BreadcrumbBarView.height, width: bounds.width, height: TabBarView.height
        )
        tabBarView.autoresizingMask = [.width, .minYMargin]
        topChromeContent.addSubview(tabBarView)

        breadcrumbBarView.frame = NSRect(
            x: 0, y: 0, width: bounds.width, height: BreadcrumbBarView.height
        )
        breadcrumbBarView.autoresizingMask = [.width]
        topChromeContent.addSubview(breadcrumbBarView)

        statusBarView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: StatusBarView.height)
        statusBarView.autoresizingMask = [.width]

        editorHostView.frame = NSRect(
            x: 0, y: bottomChromeHeight, width: bounds.width,
            height: bounds.height - topChromeHeight - bottomChromeHeight
        )
        editorHostView.autoresizingMask = [.width, .height]

        container.addSubview(topChromeGlassContainer)
        container.addSubview(editorHostView)
        container.addSubview(statusBarView)

        breadcrumbBarView.onSelectSymbol = { [weak self] symbol in
            guard let self else { return }
            self.onRequestFocus?(self.paneID)
            self.jumpToSymbol(symbol)
        }
        breadcrumbBarView.onSelectFile = { [weak self] url in
            guard let self else { return }
            self.onRequestFocus?(self.paneID)
            self.onSelectBreadcrumbFile?(self, url)
        }

        tabBarView.onSelectTab = { [weak self] index in
            guard let self else { return }
            self.onRequestFocus?(self.paneID)
            self.workspace.selectTab(at: index, inPane: self.paneID)
            self.focusEditor()
        }
        tabBarView.onMoveTab = { [weak self] source, destination in
            guard let self else { return }
            self.workspace.moveTab(from: source, to: destination, inPane: self.paneID)
        }
        tabBarView.onCloseTab = { [weak self] index in
            guard let self else { return }
            if let onCloseTab = self.onCloseTab {
                onCloseTab(self.paneID, index)
            } else {
                self.workspace.closeTab(at: index, inPane: self.paneID)
            }
        }

        mountEditorView(editorView)
        mountFindReplaceBar()
        syncFromWorkspace()
    }

    public func syncFromWorkspace() {
        _ = view
        guard let pane = workspace.pane(for: paneID) else { return }

        let liveIDs = Set(pane.tabs.map(ObjectIdentifier.init))
        editorViewsByTabID = editorViewsByTabID.filter { liveIDs.contains($0.key) }

        for tab in pane.tabs {
            tab.onStateChanged = { [weak self] in
                guard let self else { return }
                self.syncMetadata()
                if self.isFindBarVisible && !self.isUpdatingSearch {
                    self.refreshSearchMatches(revealActive: false)
                }
                self.onEditorStateChanged?(self)
            }
        }

        let active = pane.activeEditor
        let activeID = ObjectIdentifier(active)
        let cached = editorViewsByTabID[activeID]
        let targetView: EditorView
        if let cached {
            targetView = cached
        } else {
            let created = EditorView(controller: active, frame: editorHostView.bounds)
            editorViewsByTabID[activeID] = created
            targetView = created
        }

        wireEditorViewCallbacks(targetView)

        if editorView !== targetView {
            let focusedWindow = editorView.window.flatMap { $0.firstResponder === editorView ? $0 : nil }
            editorView.searchMatchRanges = []
            editorView.activeSearchMatchRange = nil
            editorView.removeFromSuperview()
            editorView = targetView
            mountEditorView(targetView)
            if cached == nil {
                let topLine = workspace.scrollTopLine(for: active)
                if topLine > 0 {
                    view.layoutSubtreeIfNeeded()
                    targetView.scrollToTopLine(topLine)
                }
            }
            focusedWindow?.makeFirstResponder(targetView)
        }

        let activeURL = active.fileURL?.standardizedFileURL
        let activeVersion = activeURL.flatMap { workspace.documentVersion(for: $0) }
        let manager = workspace.lspManager
        let changedDocument = activeURL != documentSymbolsURL || documentSymbolsManager !== manager
            || documentSymbolsServerGeneration != workspace.intelligenceGeneration
        if changedDocument {
            documentSymbolsServerGeneration = workspace.intelligenceGeneration
            pendingSymbolRefresh?.task.cancel()
            pendingSymbolRefresh = nil
            documentSymbols = []
            documentSymbolsURL = activeURL
            documentSymbolsVersion = nil
            documentSymbolsManager = manager
            documentSymbolsGeneration &+= 1
        }
        if let activeURL {
            let alreadyLoading = pendingSymbolRefresh?.url == activeURL
                && pendingSymbolRefresh?.version == activeVersion && pendingSymbolRefresh?.manager === manager
            if !alreadyLoading && (changedDocument || activeVersion != documentSymbolsVersion) {
                refreshDocumentSymbols()
            }
        } else if pendingSymbolRefresh != nil {
            refreshDocumentSymbols()
        }

        syncMetadata()
        if isFindBarVisible {
            refreshSearchMatches(revealActive: false)
        }
        for cachedView in editorViewsByTabID.values {
            cachedView.applyVisualConfiguration(defaultFontSize: workspace.config.fontSize)
        }
        editorView.requestRender()
    }

    public func syncMetadata() {
        guard let pane = workspace.pane(for: paneID) else { return }
        if isViewLoaded {
            view.layer?.backgroundColor = NSColor(themeColor: workspace.theme.background).cgColor
        }
        let active = pane.activeEditor
        let diagnosticIndex = active.fileURL.map { workspace.diagnosticIndex(for: $0) } ?? .empty
        let gitLineStatuses = active.fileURL.map { workspace.gitLineStatuses(for: $0) } ?? [:]

        editorView.diagnosticIndex = diagnosticIndex
        editorView.gitLineStatuses = gitLineStatuses
        tabBarView.update(
            tabs: pane.tabs,
            activeIndex: pane.activeTabIndex,
            theme: workspace.theme,
            isPaneFocused: workspace.activePaneID == paneID,
            showPaneFocusIndicator: workspace.panes.count > 1
        )
        statusBarView.update(
            controller: active,
            diagnostics: diagnosticIndex.diagnostics,
            branchName: workspace.gitStatus?.branchName,
            workspaceRoot: workspace.rootURL
        )
        syncBreadcrumbs(for: active)
        if isFindBarVisible {
            findReplaceBarView.update(
                matchIndex: currentMatchIndex,
                totalMatches: matches.count,
                isInvalidRegex: isInvalidRegex,
                theme: workspace.theme
            )
        }
    }

    public func showFindBar(expandReplace: Bool = false) {
        _ = view
        let prefill = singleLineSelectionText()
        if let prefill {
            searchPattern = prefill
        }
        NSLayoutConstraint.activate(findBarConstraints)
        findReplaceBarView.isHidden = false
        findReplaceBarView.focusSearchField(prefill: prefill, expandReplace: expandReplace)
        refreshSearchMatches(revealActive: true)
    }

    public func hideFindBar() {
        guard isFindBarVisible else { return }
        findReplaceBarView.isHidden = true
        NSLayoutConstraint.deactivate(findBarConstraints)
        matches = []
        currentMatchIndex = nil
        isInvalidRegex = false
        editorView.searchMatchRanges = []
        editorView.activeSearchMatchRange = nil
        focusEditor()
    }

    public func findNext() {
        if isFindBarVisible {
            guard !isInvalidRegex, !matches.isEmpty else { return }
            let nextIndex = currentMatchIndex.map { ($0 + 1) % matches.count } ?? 0
            selectMatch(at: nextIndex)
            return
        }

        guard !searchPattern.isEmpty else {
            showFindBar(expandReplace: false)
            return
        }

        let document = editorView.controller.document
        let fromOffset = min(max(document.selections.primary.end, 0), document.rope.byteCount)
        if let result = try? BufferSearcher.nextMatch(
            pattern: searchPattern,
            in: document.rope,
            from: fromOffset,
            options: searchOptions
        ) {
            editorView.reveal(byteRange: result.match.byteRange, select: true)
        }
    }

    public func findPrevious() {
        if isFindBarVisible {
            guard !isInvalidRegex, !matches.isEmpty else { return }
            let previousIndex = ((currentMatchIndex ?? 0) - 1 + matches.count) % matches.count
            selectMatch(at: previousIndex)
            return
        }

        guard !searchPattern.isEmpty else {
            showFindBar(expandReplace: false)
            return
        }

        let document = editorView.controller.document
        let beforeOffset = min(max(document.selections.primary.start, 0), document.rope.byteCount)
        if let result = try? BufferSearcher.previousMatch(
            pattern: searchPattern,
            in: document.rope,
            before: beforeOffset,
            options: searchOptions
        ) {
            editorView.reveal(byteRange: result.match.byteRange, select: true)
        }
    }

    public func replaceCurrent() {
        guard !isInvalidRegex,
            let index = currentMatchIndex,
            matches.indices.contains(index)
        else {
            return
        }

        let match = matches[index]
        let replacement = findReplaceBarView.replacementText
        let controller = editorView.controller

        isUpdatingSearch = true
        do {
            try controller.document.replaceMatch(
                match,
                with: replacement,
                isRegex: searchOptions.isRegex
            )
        } catch {
            isUpdatingSearch = false
            return
        }

        controller.notifyStateChanged()
        if let url = controller.fileURL {
            workspace.notifyDocumentChanged(url: url, text: controller.document.rope.toString())
        }
        editorView.reloadFromController()
        isUpdatingSearch = false
        refreshSearchMatches(revealActive: true)
    }

    public func replaceAll() {
        guard !isInvalidRegex, !searchPattern.isEmpty else { return }

        let replacement = findReplaceBarView.replacementText
        let controller = editorView.controller

        isUpdatingSearch = true
        let replacedCount: Int
        do {
            replacedCount = try controller.document.replaceAllMatches(
                pattern: searchPattern,
                with: replacement,
                options: searchOptions
            )
        } catch {
            isUpdatingSearch = false
            isInvalidRegex = true
            matches = []
            currentMatchIndex = nil
            editorView.searchMatchRanges = []
            editorView.activeSearchMatchRange = nil
            findReplaceBarView.update(
                matchIndex: nil,
                totalMatches: 0,
                isInvalidRegex: true,
                theme: workspace.theme
            )
            return
        }

        guard replacedCount > 0 else {
            isUpdatingSearch = false
            return
        }

        controller.notifyStateChanged()
        if let url = controller.fileURL {
            workspace.notifyDocumentChanged(url: url, text: controller.document.rope.toString())
        }
        editorView.reloadFromController()
        isUpdatingSearch = false
        refreshSearchMatches(revealActive: false)
    }

    public func reloadAllEditorViews() {
        for view in editorViewsByTabID.values {
            view.reloadFromController()
        }
        syncMetadata()
    }

    @discardableResult
    public func applyDocumentSymbols(_ symbols: [LSPDocumentSymbol], for url: URL, version: Int?) -> Bool {
        guard let pane = workspace.pane(for: paneID) else { return false }
        let active = pane.activeEditor
        let standardized = url.standardizedFileURL
        guard active.fileURL?.standardizedFileURL == standardized,
              workspace.documentVersion(for: standardized) == version
        else {
            return false
        }
        documentSymbolsURL = standardized
        documentSymbolsVersion = version
        documentSymbolsManager = workspace.lspManager
        documentSymbols = symbols
        documentSymbolsGeneration &+= 1
        syncBreadcrumbs(for: active)
        return true
    }

    public func refreshDocumentSymbols(debounceMilliseconds: Int = 0) {
        pendingSymbolRefresh?.task.cancel()
        pendingSymbolRefresh = nil
        symbolFetchGeneration &+= 1
        let generation = symbolFetchGeneration

        guard let pane = workspace.pane(for: paneID),
              let url = pane.activeEditor.fileURL?.standardizedFileURL
        else {
            documentSymbols = []
            documentSymbolsURL = nil
            documentSymbolsVersion = nil
            documentSymbolsGeneration &+= 1
            if let pane = workspace.pane(for: paneID) {
                syncBreadcrumbs(for: pane.activeEditor)
            }
            return
        }

        let expectedVersion = workspace.documentVersion(for: url)
        let provider = documentSymbolsProvider
        let manager = workspace.lspManager

        let task = Task { @MainActor [weak self] in
            if debounceMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(debounceMilliseconds))
                guard !Task.isCancelled else { return }
            }
            let symbols: [LSPDocumentSymbol]
            if let provider {
                symbols = await provider(url)
            } else if let workspace = self?.workspace,
                      let synchronized = await workspace.synchronizedLSP(for: url, version: expectedVersion),
                      synchronized === manager {
                symbols = await manager.documentSymbols(for: url, expectedVersion: expectedVersion)
            } else {
                symbols = []
            }
            guard let self, !Task.isCancelled, self.symbolFetchGeneration == generation else { return }
            self.pendingSymbolRefresh = nil
            guard self.workspace.lspManager === manager else { return }
            _ = self.applyDocumentSymbols(symbols, for: url, version: expectedVersion)
        }
        pendingSymbolRefresh = (url, expectedVersion, manager, task)
    }

    private func syncBreadcrumbs(for active: EditorController) {
        let activeURL = active.fileURL?.standardizedFileURL
        let validSymbols: [LSPDocumentSymbol]
        let activeSymbolsGeneration: UInt64
        if let activeURL, activeURL == documentSymbolsURL,
           workspace.documentVersion(for: activeURL) == documentSymbolsVersion,
           workspace.lspManager === documentSymbolsManager {
            validSymbols = documentSymbols
            activeSymbolsGeneration = documentSymbolsGeneration
        } else {
            validSymbols = []
            activeSymbolsGeneration = 0
        }

        let enclosing: [LSPDocumentSymbol]
        if validSymbols.isEmpty {
            enclosing = []
            cachedEnclosingState = nil
        } else {
            let rope = active.document.rope
            let head = min(max(active.document.selections.primary.head, 0), rope.byteCount)
            let caretPosition = WorkspaceController.lspPosition(forByteOffset: head, in: rope)
            if let cached = cachedEnclosingState,
               cached.url == activeURL,
               cached.symbolsGeneration == activeSymbolsGeneration,
               cached.caret == caretPosition
            {
                enclosing = cached.symbols
            } else {
                let computed = LSPDocumentSymbol.enclosingChain(for: caretPosition, in: validSymbols)
                cachedEnclosingState = (activeURL, activeSymbolsGeneration, caretPosition, computed)
                enclosing = computed
            }
        }

        breadcrumbBarView.update(
            fileURL: activeURL,
            workspaceRoot: workspace.rootURL,
            projectIndex: workspace.projectIndex,
            allSymbols: validSymbols,
            enclosingSymbols: enclosing,
            theme: workspace.theme
        )
    }

    private func jumpToSymbol(_ symbol: LSPDocumentSymbol) {
        let rope = editorView.controller.document.rope
        let offset = WorkspaceController.byteOffset(for: symbol.selectionRange.start, in: rope)
        let point = rope.point(forByteOffset: offset)
        editorView.reveal(point: point, in: rope)
        syncMetadata()
        focusEditor()
    }

    public func focusEditor() {
        view.window?.makeFirstResponder(editorView)
    }

    private func mountEditorView(_ target: EditorView) {
        target.translatesAutoresizingMaskIntoConstraints = false
        if findReplaceBarView.superview === editorHostView {
            editorHostView.addSubview(target, positioned: .below, relativeTo: findReplaceBarView)
        } else {
            editorHostView.addSubview(target)
        }
        NSLayoutConstraint.activate([
            target.topAnchor.constraint(equalTo: editorHostView.topAnchor),
            target.leadingAnchor.constraint(equalTo: editorHostView.leadingAnchor),
            target.trailingAnchor.constraint(equalTo: editorHostView.trailingAnchor),
            target.bottomAnchor.constraint(equalTo: editorHostView.bottomAnchor),
        ])
    }

    private func mountFindReplaceBar() {
        findReplaceBarView.translatesAutoresizingMaskIntoConstraints = false
        findReplaceBarView.isHidden = true
        editorHostView.addSubview(findReplaceBarView)

        let leadingInset = findReplaceBarView.leadingAnchor.constraint(
            greaterThanOrEqualTo: editorHostView.leadingAnchor, constant: 12
        )
        leadingInset.priority = .defaultHigh
        findBarConstraints = [
            leadingInset,
            findReplaceBarView.topAnchor.constraint(equalTo: editorHostView.topAnchor, constant: 8),
            findReplaceBarView.trailingAnchor.constraint(equalTo: editorHostView.trailingAnchor, constant: -12),
        ]

        findReplaceBarView.onQueryChanged = { [weak self] pattern, options in
            guard let self else { return }
            self.searchPattern = pattern
            self.searchOptions = options
            self.refreshSearchMatches(revealActive: true)
        }
        findReplaceBarView.onNextMatch = { [weak self] in
            self?.findNext()
        }
        findReplaceBarView.onPreviousMatch = { [weak self] in
            self?.findPrevious()
        }
        findReplaceBarView.onReplaceCurrent = { [weak self] _ in
            self?.replaceCurrent()
        }
        findReplaceBarView.onReplaceAll = { [weak self] _ in
            self?.replaceAll()
        }
        findReplaceBarView.onDismiss = { [weak self] in
            self?.hideFindBar()
        }
    }

    private func refreshSearchMatches(revealActive: Bool) {
        guard isFindBarVisible else { return }

        let document = editorView.controller.document
        let rope = document.rope
        let caretOffset = min(max(document.selections.primary.start, 0), rope.byteCount)

        do {
            let found = try BufferSearcher.findAll(
                pattern: searchPattern,
                in: rope,
                options: searchOptions
            )
            isInvalidRegex = false
            matches = found
            if found.isEmpty {
                currentMatchIndex = nil
            } else if let idx = found.firstIndex(where: { $0.byteRange.lowerBound >= caretOffset }) {
                currentMatchIndex = idx
            } else {
                currentMatchIndex = 0
            }
        } catch {
            isInvalidRegex = true
            matches = []
            currentMatchIndex = nil
        }

        editorView.searchMatchRanges = matches.map(\.textRange)
        editorView.activeSearchMatchRange = currentMatchIndex.map { matches[$0].textRange }

        findReplaceBarView.update(
            matchIndex: currentMatchIndex,
            totalMatches: matches.count,
            isInvalidRegex: isInvalidRegex,
            theme: workspace.theme
        )

        if revealActive, let index = currentMatchIndex, matches.indices.contains(index) {
            editorView.reveal(byteRange: matches[index].byteRange, select: false)
        }
    }

    private func selectMatch(at index: Int) {
        guard matches.indices.contains(index) else { return }
        currentMatchIndex = index
        let match = matches[index]
        editorView.activeSearchMatchRange = match.textRange
        editorView.reveal(byteRange: match.byteRange, select: true)
        findReplaceBarView.update(
            matchIndex: currentMatchIndex,
            totalMatches: matches.count,
            isInvalidRegex: isInvalidRegex,
            theme: workspace.theme
        )
    }

    private func singleLineSelectionText() -> String? {
        let document = editorView.controller.document
        let rope = document.rope
        let primary = document.selections.primary.clamped(to: rope.byteCount)
        guard !primary.isCaret else { return nil }
        let selected = rope.slice(byteRange: primary.range)
        guard !selected.isEmpty, !selected.contains("\n"), !selected.contains("\r") else {
            return nil
        }
        return selected
    }

    private func wireEditorViewCallbacks(_ target: EditorView) {
        target.onDidBecomeFirstResponder = { [weak self] in
            guard let self else { return }
            self.onRequestFocus?(self.paneID)
        }
        target.intelligenceWorkspace = workspace
        target.onGitHunkClick = { [weak self] line in
            guard let self else { return }
            self.onGitHunkClick?(self, line)
        }
        target.onSignatureInput = { [weak self] input in
            guard let self else { return }
            self.onSignatureInput?(self, input)
        }
        target.onSelectionChanged = { [weak self] in
            guard let self else { return }
            self.syncMetadata()
            self.onSelectionChanged?(self)
        }
        target.onTextEdited = { [weak self] in
            guard let self else { return }
            self.onTextEdited?(self)
        }
        target.onRequestCompletion = { [weak self] in
            guard let self else { return }
            self.onRequestCompletion?(self)
        }
        target.onRequestHover = { [weak self] in
            guard let self else { return }
            self.onRequestHover?(self)
        }
        target.onRequestDefinition = { [weak self] in
            guard let self else { return }
            self.onRequestDefinition?(self)
        }
        target.onInspectLineDiagnostics = { [weak self] line in
            guard let self else { return }
            self.onInspectLineDiagnostics?(self, line)
        }
        target.onKeyEventInterceptor = { [weak self] event in
            guard let self else { return false }
            return self.onKeyEventInterceptor?(self, event) ?? false
        }
    }
}
