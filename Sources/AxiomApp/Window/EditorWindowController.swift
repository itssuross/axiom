import AppKit
import AxiomCore
import AxiomFS
import AxiomLSP
import AxiomRender

@MainActor
public final class EditorWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    private static let defaultWindowSize = NSSize(width: 1200, height: 780)

    public let workspace: WorkspaceController
    public let commandRegistry: CommandRegistry
    public let sidebarContainerViewController: SidebarContainerViewController
    public let splitContainerViewController: SplitContainerViewController
    public let terminalPanelController: TerminalPanelViewController
    public var workspaceSessionID: String
    public var sessionStore: WorkspaceSessionStore
    public var recentWorkspacesStore = RecentWorkspacesStore() {
        didSet { welcomeViewController?.recentWorkspacesStore = recentWorkspacesStore }
    }
    public var suppressWelcomeView = false {
        didSet { updateWelcomeVisibility() }
    }
    public var onWorkspaceOpened: ((URL) -> Void)?
    var onRequestShowAbout: (() -> Void)?
    var onRequestClearRecentWorkspaces: (() -> Void)?
    private(set) var welcomeViewController: WelcomeViewController?

    var isPristineEmpty: Bool {
        let editor = workspace.activeEditor
        return workspace.rootURL == nil && workspace.panes.count == 1 && workspace.tabs.count == 1
            && editor.fileURL == nil && !editor.document.isDirty && editor.document.rope.isEmpty
    }
    public var onWindowWillClose: ((EditorWindowController) -> Void)?
    public var onRequestShowSettings: (() -> Void)?
    public var onRequestNewWindow: (() -> Void)?

    public enum DirtyCloseDecision: Sendable {
        case save
        case discard
        case cancel
    }

    public var dirtyCloseDecision: ((EditorController) -> DirtyCloseDecision)?

    public var isSidebarVisible: Bool {
        !sidebarSplitItem.isCollapsed
    }

    public var isTerminalVisible: Bool {
        !terminalSplitItem.isCollapsed
    }

    public var sidebarViewController: FileTreeSidebarViewController {
        sidebarContainerViewController.fileTreeViewController
    }

    public var sourceControlViewController: SourceControlViewController {
        sidebarContainerViewController.sourceControlViewController
    }

    public var problemsPanelController: ProblemsPanelViewController {
        terminalPanelController.problemsPanelController
    }

    public var activePaneViewController: EditorPaneViewController? {
        splitContainerViewController.paneViewController(for: workspace.activePaneID)
    }

    private var resolvedActivePaneViewController: EditorPaneViewController {
        if let pane = activePaneViewController {
            return pane
        }
        if let firstID = splitContainerViewController.orderedPaneIDs().first,
            let first = splitContainerViewController.paneViewController(for: firstID)
        {
            return first
        }
        return EditorPaneViewController(paneID: workspace.activePaneID, workspace: workspace)
    }

    public var editorView: EditorView {
        resolvedActivePaneViewController.editorView
    }

    public var tabBarView: TabBarView {
        resolvedActivePaneViewController.tabBarView
    }

    public var statusBarView: StatusBarView {
        resolvedActivePaneViewController.statusBarView
    }

    public var controller: EditorController {
        workspace.activeEditor
    }

    private final class EditorAreaView: NSView {
        private let contentView: NSView

        init(frame: NSRect, contentView: NSView) {
            self.contentView = contentView
            super.init(frame: frame)
            contentView.frame = bounds
            addSubview(contentView)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func layout() {
            super.layout()
            var contentFrame = bounds
            contentFrame.size.height = max(0, bounds.height - safeAreaInsets.top)
            contentView.frame = contentFrame
        }
    }

    private let splitViewController: NSSplitViewController
    private let sidebarSplitItem: NSSplitViewItem
    private let editorTerminalSplitViewController: NSSplitViewController
    private let editorAreaController: NSViewController
    private let terminalSplitItem: NSSplitViewItem
    private lazy var quickOpenController: QuickOpenPanelController = {
        QuickOpenPanelController { [weak self] url in
            self?.openFile(at: url)
        }
    }()
    private lazy var completionPopupController: CompletionPopupController = {
        CompletionPopupController { [weak self] item in
            self?.acceptCompletion(item)
        }
    }()
    private var appliedOverlayTheme: EditorTheme?
    private var isSavingBeforeClose = false
    private var isReopeningTab = false
    private var binaryFileNotice: String?
    private var binaryFileNoticeTask: Task<Void, Never>?
    private var pendingExternalConflicts: [URL] = []
    private var isPresentingExternalConflict = false
    private let gitHunkPopover = GitHunkPopoverController()
    private var gitHunkActionInFlight = false
    private let signatureHelpPopover = SignatureHelpPopoverController()
    private var signatureTask: Task<Void, Never>?
    private var signatureVersion: Int?
    private let hoverPopoverController = HoverPopoverController()
    private var goToLineController: GoToLinePanelController?

    private func goToLineForPresentation() -> GoToLinePanelController {
        if let goToLineController { return goToLineController }
        let controller = GoToLinePanelController()
        goToLineController = controller
        return controller
    }
    private var symbolPaletteController: SymbolPalettePanelController?

    private func symbolPaletteForPresentation() -> SymbolPalettePanelController {
        if let symbolPaletteController { return symbolPaletteController }
        let controller = SymbolPalettePanelController { [weak self] selection in
            self?.handleSymbolSelection(selection)
        }
        symbolPaletteController = controller
        return controller
    }
    private var codeActionPopoverController: CodeActionPopoverController?

    private func codeActionPopoverForPresentation() -> CodeActionPopoverController {
        if let codeActionPopoverController { return codeActionPopoverController }
        let controller = CodeActionPopoverController { [weak self] action in
            self?.applyCodeAction(action)
        }
        codeActionPopoverController = controller
        return controller
    }
    private var commandPaletteController: CommandPaletteController?

    private func commandPaletteForPresentation() -> CommandPaletteController {
        if let commandPaletteController { return commandPaletteController }
        let controller = CommandPaletteController { [weak self] commandID in
            self?.executeCommand(id: commandID)
        }
        commandPaletteController = controller
        return controller
    }
    private var renameSymbolPopoverController: RenameSymbolPopoverController?

    private func renameSymbolPopoverForPresentation() -> RenameSymbolPopoverController {
        if let renameSymbolPopoverController { return renameSymbolPopoverController }
        let controller = RenameSymbolPopoverController { [weak self] newName in
            self?.performRename(to: newName)
        }
        renameSymbolPopoverController = controller
        return controller
    }
    private var referencesPaletteController: ReferencesPaletteController?

    private func referencesPaletteForPresentation() -> ReferencesPaletteController {
        if let referencesPaletteController { return referencesPaletteController }
        let controller = ReferencesPaletteController { [weak self] location in
            self?.handleReferenceSelection(location)
        }
        referencesPaletteController = controller
        return controller
    }
    private var completionGeneration: UInt64 = 0
    private var hoverGeneration: UInt64 = 0
    private var definitionGeneration: UInt64 = 0
    private var pendingDocumentSymbols: (
        url: URL, version: Int?, manager: LSPWorkspaceManager, task: Task<Void, Never>
    )?
    private var codeActionGeneration: UInt64 = 0
    private var renameGeneration: UInt64 = 0
    private var referencesGeneration: UInt64 = 0
    private var pendingRenameContext: (url: URL, position: LSPPosition)?
    private var suppressCompletionDismissOnNextSelectionChange = false
    private var pendingSessionSaveWorkItem: DispatchWorkItem?
    private var isRestoringSession = false
    private var isInitializing = true

    public init(
        workspace: WorkspaceController = WorkspaceController(),
        workspaceSessionID: String = UUID().uuidString,
        sessionStore: WorkspaceSessionStore = WorkspaceSessionStore(),
        commandRegistry: CommandRegistry = CommandRegistry()
    ) {
        self.workspace = workspace
        self.commandRegistry = commandRegistry
        self.workspaceSessionID = workspaceSessionID
        self.sessionStore = sessionStore
        let initialRect = NSRect(origin: .zero, size: Self.defaultWindowSize)

        self.sidebarContainerViewController = SidebarContainerViewController()
        self.splitContainerViewController = SplitContainerViewController(workspace: workspace)
        self.terminalPanelController = TerminalPanelViewController(
            theme: workspace.theme,
            config: workspace.config
        )

        let rightSplitVC = NSSplitViewController()
        rightSplitVC.splitView.isVertical = false
        rightSplitVC.splitView.dividerStyle = .thin

        let editorArea = NSViewController()
        editorArea.addChild(splitContainerViewController)
        editorArea.view = EditorAreaView(
            frame: NSRect(origin: .zero, size: Self.defaultWindowSize),
            contentView: splitContainerViewController.view
        )
        self.editorAreaController = editorArea

        let editorTopItem = NSSplitViewItem(viewController: editorArea)
        editorTopItem.minimumThickness = 180

        let terminalItem = NSSplitViewItem(viewController: terminalPanelController)
        terminalItem.canCollapse = true
        terminalItem.isCollapsed = true
        terminalItem.minimumThickness = TerminalPanelViewController.minimumHeight
        terminalItem.holdingPriority = .defaultHigh

        rightSplitVC.addSplitViewItem(editorTopItem)
        rightSplitVC.addSplitViewItem(terminalItem)

        let splitVC = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarContainerViewController)
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.canCollapse = true
        sidebarItem.minimumThickness = FileTreeSidebarViewController.minimumWidth
        sidebarItem.maximumThickness = FileTreeSidebarViewController.maximumWidth
        sidebarItem.holdingPriority = .defaultHigh

        let rightItem = NSSplitViewItem(viewController: rightSplitVC)
        rightItem.minimumThickness = 320

        splitVC.addSplitViewItem(sidebarItem)
        splitVC.addSplitViewItem(rightItem)
        self.splitViewController = splitVC
        self.sidebarSplitItem = sidebarItem
        self.editorTerminalSplitViewController = rightSplitVC
        self.terminalSplitItem = terminalItem

        let window = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = splitVC
        window.setContentSize(Self.defaultWindowSize)
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.tabbingMode = .preferred
        window.minSize = NSSize(width: 640, height: 360)
        window.center()

        super.init(window: window)
        window.delegate = self
        let toolbar = NSToolbar(identifier: "AxiomWorkspaceToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        window.contentView?.layoutSubtreeIfNeeded()
        splitVC.splitView.setPosition(FileTreeSidebarViewController.defaultWidth, ofDividerAt: 0)

        splitContainerViewController.onConfigurePane = { [weak self] paneVC in
            self?.configurePane(paneVC)
        }
        terminalPanelController.onRequestHide = { [weak self] in
            self?.hideTerminal()
        }
        terminalPanelController.onOpenFileLocation = { [weak self] location in
            self?.openFileLocation(location)
        }
        terminalPanelController.problemsPanelController.onSelectProblem = { [weak self] url, range in
            self?.openProblemLocation(url: url, range: range)
        }
        sidebarContainerViewController.fileTreeViewController.onOpenFile = { [weak self] url in
            self?.openFile(at: url)
        }
        sidebarContainerViewController.fileTreeViewController.onItemRenamed = { [weak self] oldURL, newURL in
            self?.workspace.handleFileRenamed(from: oldURL, to: newURL)
        }
        sidebarContainerViewController.fileTreeViewController.onItemTrashed = { [weak self] url in
            self?.workspace.handleFileTrashed(at: url)
        }
        sidebarContainerViewController.searchViewController.onSelectMatch = { [weak self] match in
            self?.openSearchMatch(match)
        }
        sidebarContainerViewController.searchViewController.onDidReplaceAll = { [weak self] in
            self?.handleProjectReplaceAll()
        }
        sidebarContainerViewController.searchViewController.dirtyOpenFileURLsProvider = { [weak self] in
            guard let self else { return [] }
            let dirtyURLs = self.workspace.panes
                .flatMap(\.tabs)
                .filter { $0.document.isDirty }
                .compactMap { $0.fileURL?.standardizedFileURL }
            return Set(dirtyURLs)
        }
        sidebarContainerViewController.sourceControlViewController.onOpenFile = { [weak self] url in
            self?.openFile(at: url)
        }
        sidebarContainerViewController.sourceControlViewController.onRepositoryMutated = { [weak self] in
            self?.handleSourceControlMutated()
        }

        workspace.onWorkspaceChanged = { [weak self] in
            self?.syncWorkspaceUI()
        }
        workspace.onActiveTabChanged = { [weak self] in
            self?.syncActiveTabUI()
        }
        workspace.onBinaryFileRejected = { [weak self] url in
            self?.showBinaryFileNotice(for: url)
        }
        workspace.onExternalConflictDetected = { [weak self] url in
            guard let self else { return }
            if !self.pendingExternalConflicts.contains(url) {
                self.pendingExternalConflicts.append(url)
            }
            self.presentNextExternalConflict()
        }
        workspace.onFileReloaded = { [weak self] _ in
            self?.splitContainerViewController.reloadAllPaneEditorViews()
        }

        syncActiveTabUI()
        syncWorkspaceUI()
        isInitializing = false
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func openURL(_ url: URL) {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            openDirectory(at: url)
        } else {
            openFile(at: url)
        }
    }

    public func openDirectory(at url: URL) {
        openWorkspaceFolder(at: url)
    }

    public func openWorkspaceFolder(at url: URL) {
        do {
            try workspace.openDirectory(url: url)
            if sidebarSplitItem.isCollapsed {
                sidebarSplitItem.isCollapsed = false
            }
            try? recentWorkspacesStore.recordWorkspace(at: url)
            onWorkspaceOpened?(url)
        } catch {
            presentErrorAlert(title: "Unable to Open Folder", error: error)
        }
    }

    public func openFile(at url: URL) {
        _ = openTextFile(at: url)
    }

    private func openTextFile(at url: URL) -> Bool {
        do {
            guard try workspace.openFile(at: url) else { return false }
            if let pane = activePaneViewController {
                pane.editorView.reloadFromController()
                pane.focusEditor()
            }
            return true
        } catch {
            presentErrorAlert(title: "Unable to Open File", error: error)
            return false
        }
    }

    private func showBinaryFileNotice(for url: URL) {
        let notice = "Cannot open binary file in text editor: \(url.lastPathComponent)"
        binaryFileNotice = notice
        statusBarView.fileLabel.stringValue = notice
        binaryFileNoticeTask?.cancel()
        binaryFileNoticeTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            self?.binaryFileNotice = nil
            self?.activePaneViewController?.syncMetadata()
        }
    }

    private func presentNextExternalConflict() {
        guard !isPresentingExternalConflict, let window else { return }
        while let url = pendingExternalConflicts.first {
            guard workspace.allEditors.contains(where: {
                $0.fileURL?.standardizedFileURL == url && $0.document.isDirty
            }) else {
                pendingExternalConflicts.removeFirst()
                continue
            }

            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(url.lastPathComponent) Changed on Disk"
            alert.informativeText = "Reloading will discard your unsaved changes."
            alert.addButton(withTitle: "Reload from Disk")
            alert.addButton(withTitle: "Keep Local Changes").keyEquivalent = "\u{1B}"
            alert.buttons[0].keyEquivalent = ""
            isPresentingExternalConflict = true
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self else { return }
                if response == .alertFirstButtonReturn {
                    self.workspace.reloadOpenFileFromDisk(at: url)
                }
                self.pendingExternalConflicts.removeFirst()
                self.isPresentingExternalConflict = false
                self.presentNextExternalConflict()
            }
            return
        }
    }

    public func toggleSidebar() {
        sidebarSplitItem.isCollapsed.toggle()
        scheduleDebouncedSessionSave()
    }

    public func toggleTerminal() {
        if terminalSplitItem.isCollapsed || terminalPanelController.activeMode != .terminal {
            showTerminal()
        } else {
            hideTerminal()
        }
    }

    public func toggleProblemsPanel() {
        if terminalSplitItem.isCollapsed || terminalPanelController.activeMode != .problems {
            showProblemsPanel()
        } else {
            hideTerminal()
        }
    }

    public func showProblemsPanel() {
        expandBottomPanelIfNeeded()
        terminalPanelController.showProblems()
        scheduleDebouncedSessionSave()
    }

    public func showTerminal() {
        expandBottomPanelIfNeeded()
        terminalPanelController.showTerminal()
        if !terminalPanelController.hasActiveSessions {
            terminalPanelController.createNewSession(workingDirectory: workspace.rootURL)
        }
        terminalPanelController.focusTerminal()
        scheduleDebouncedSessionSave()
    }

    private func expandBottomPanelIfNeeded() {
        guard terminalSplitItem.isCollapsed else { return }
        terminalSplitItem.isCollapsed = false
        let totalHeight = editorTerminalSplitViewController.splitView.bounds.height
        if totalHeight > TerminalPanelViewController.defaultHeight + 120 {
            editorTerminalSplitViewController.splitView.setPosition(
                totalHeight - TerminalPanelViewController.defaultHeight,
                ofDividerAt: 0
            )
        }
    }

    public func hideTerminal() {
        if !terminalSplitItem.isCollapsed {
            terminalSplitItem.isCollapsed = true
        }
        activePaneViewController?.focusEditor()
        scheduleDebouncedSessionSave()
    }

    public func newTerminalTab() {
        expandBottomPanelIfNeeded()
        terminalPanelController.showTerminal()
        terminalPanelController.createNewSession(workingDirectory: workspace.rootURL)
        terminalPanelController.focusTerminal()
        scheduleDebouncedSessionSave()
    }

    public func closeTerminalTab() {
        terminalPanelController.closeActiveSession()
    }

    public func showExplorerSidebar() {
        if sidebarSplitItem.isCollapsed {
            sidebarSplitItem.isCollapsed = false
        }
        sidebarContainerViewController.showExplorer()
        scheduleDebouncedSessionSave()
    }

    public func showProjectSearch() {
        if sidebarSplitItem.isCollapsed {
            sidebarSplitItem.isCollapsed = false
        }
        let prefill = singleLineSelectionText()
        sidebarContainerViewController.showSearch(prefill: prefill)
        scheduleDebouncedSessionSave()
    }

    public func showSourceControl() {
        if sidebarSplitItem.isCollapsed {
            sidebarSplitItem.isCollapsed = false
        }
        sidebarContainerViewController.showSourceControl()
        scheduleDebouncedSessionSave()
    }

    @discardableResult
    public func runBuildTask() -> ResolvedWorkspaceTask? {
        runWorkspaceTask(.build)
    }

    @discardableResult
    public func runTestTask() -> ResolvedWorkspaceTask? {
        runWorkspaceTask(.test)
    }

    public func openFileLocation(_ location: FileLineLocation) {
        let targetURL: URL
        if location.path.hasPrefix("/") {
            targetURL = URL(fileURLWithPath: location.path).standardizedFileURL
        } else if let rootURL = workspace.rootURL {
            targetURL = rootURL.appending(path: location.path).standardizedFileURL
        } else {
            return
        }

        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            return
        }

        guard openTextFile(at: targetURL), let pane = activePaneViewController else { return }
        // Compiler and test output use 1-based line/column coordinates; EditorView.reveal expects 0-based indices.
        let zeroBasedLine = max(0, location.line - 1)
        let zeroBasedColumn = max(0, (location.column ?? 1) - 1)
        pane.editorView.reveal(line: zeroBasedLine, character: zeroBasedColumn)
        pane.focusEditor()
    }

    public func showFindInFile() {
        if terminalPanelController.isResponderInTerminal(window?.firstResponder) {
            terminalPanelController.showFindBar()
            return
        }
        activePaneViewController?.showFindBar(expandReplace: false)
    }

    public func showReplaceInFile() {
        activePaneViewController?.showFindBar(expandReplace: true)
    }

    public func findNextInFile() {
        if terminalPanelController.isResponderInTerminal(window?.firstResponder) {
            terminalPanelController.findNextMatch()
            return
        }
        activePaneViewController?.findNext()
    }

    public func findPreviousInFile() {
        if terminalPanelController.isResponderInTerminal(window?.firstResponder) {
            terminalPanelController.findPreviousMatch()
            return
        }
        activePaneViewController?.findPrevious()
    }

    public func selectNextOccurrence() {
        activePaneViewController?.editorView.selectNextOccurrence()
    }

    public func selectAllOccurrences() {
        activePaneViewController?.editorView.selectAllOccurrences()
    }

    public func toggleLineComment() {
        activePaneViewController?.editorView.toggleLineComment()
    }

    public func moveSelectedLinesUp() {
        activePaneViewController?.editorView.moveSelectedLinesUp()
    }

    public func moveSelectedLinesDown() {
        activePaneViewController?.editorView.moveSelectedLinesDown()
    }

    public func duplicateSelectedLinesDown() {
        activePaneViewController?.editorView.duplicateSelectedLinesDown()
    }

    public func showQuickOpen() {
        quickOpenController.present(
            relativeTo: window,
            projectIndex: workspace.projectIndex,
            theme: workspace.theme
        )
    }

    public func showCommandPalette() {
        dismissIntelligencePopups()
        commandPaletteForPresentation().present(
            commands: commandRegistry.allCommands(),
            relativeTo: window,
            theme: workspace.theme
        )
    }

    public func showGoToLine() {
        guard let pane = activePaneViewController else { return }
        dismissIntelligencePopups()
        let editorView = pane.editorView
        let controller = goToLineForPresentation()
        controller.onJumpToLocation = { [weak pane, weak editorView] line, column in
            guard let pane, let editorView, pane.editorView === editorView else { return }
            editorView.reveal(line: line, character: column)
            pane.focusEditor()
        }
        controller.present(in: editorView.controller.document.rope, relativeTo: window)
        controller.applyTheme(workspace.theme)
    }

    @discardableResult
    public func reopenLastClosedTab() -> Bool {
        recordVisibleScrollPositions()
        isReopeningTab = true
        defer { isReopeningTab = false }
        guard workspace.reopenLastClosedTab() else { return false }
        if let pane = activePaneViewController {
            pane.view.layoutSubtreeIfNeeded()
            let topLine = workspace.scrollTopLine(for: pane.editorView.controller)
            pane.editorView.scrollToTopLine(topLine)
            pane.focusEditor()
        }
        return true
    }

    public func selectTab(atOneBasedIndex index: Int) {
        workspace.selectTab(atOneBasedIndex: index)
        activePaneViewController?.focusEditor()
    }

    public func renameSymbolAtCaret() {
        dismissIntelligencePopups()
        guard let activePane = activePaneViewController else { return }
        let active = workspace.activeEditor
        guard let url = active.fileURL?.standardizedFileURL else { return }

        let targetPaneID = activePane.paneID
        let position = Self.lspPosition(forPrimaryCaretIn: active.document)
        let fallbackIdentifier = Self.identifierAtPrimaryCaret(in: active.document)
        let manager = workspace.lspManager

        renameGeneration &+= 1
        let generation = renameGeneration

        Task { [weak self] in
            let prepared = await manager.prepareRename(
                for: url,
                line: position.line,
                character: position.character
            )
            await MainActor.run {
                guard let self,
                      self.renameGeneration == generation,
                      self.workspace.activePaneID == targetPaneID,
                      self.workspace.activeEditor.fileURL?.standardizedFileURL == url,
                      let pane = self.activePaneViewController
                else {
                    return
                }

                let initialName: String
                if let placeholder = prepared?.placeholder, !placeholder.isEmpty {
                    initialName = placeholder
                } else if let preparedRange = prepared?.range,
                          let extracted = Self.text(in: preparedRange, of: self.workspace.activeEditor.document.rope),
                          !extracted.isEmpty
                {
                    initialName = extracted
                } else {
                    initialName = fallbackIdentifier
                }

                self.pendingRenameContext = (url: url, position: position)
                self.renameSymbolPopoverForPresentation().show(
                    initialName: initialName,
                    relativeTo: pane.editorView.primaryCaretViewRect(),
                    of: pane.editorView,
                    theme: self.workspace.theme
                )
            }
        }
    }

    public func findReferencesAtCaret() {
        dismissIntelligencePopups()
        let active = workspace.activeEditor
        guard let url = active.fileURL?.standardizedFileURL else { return }

        let position = Self.lspPosition(forPrimaryCaretIn: active.document)
        let manager = workspace.lspManager

        referencesGeneration &+= 1
        let generation = referencesGeneration

        Task { [weak self] in
            let locations = await manager.references(
                for: url,
                line: position.line,
                character: position.character,
                includeDeclaration: true
            )
            await MainActor.run {
                guard let self,
                      self.referencesGeneration == generation,
                      self.workspace.activeEditor.fileURL?.standardizedFileURL == url
                else {
                    return
                }
                self.referencesPaletteForPresentation().present(
                    locations: locations,
                    relativeTo: self.window,
                    workspaceRootURL: self.workspace.rootURL,
                    linePreviewProvider: { [weak self] fileURL, lineIndex in
                        self?.openBufferLinePreview(for: fileURL, lineIndex: lineIndex)
                    },
                    theme: self.workspace.theme
                )
            }
        }
    }

    public func formatDocument() {
        Task { [weak self] in
            guard let self else { return }
            await self.workspace.formatActiveDocument()
            self.splitContainerViewController.reloadAllPaneEditorViews()
            self.syncWindowMetadata()
        }
    }

    private static let focusedEditorActions: [String: Selector] = [
        "edit.undo": #selector(undo(_:)),
        "edit.redo": #selector(redo(_:)),
        "edit.toggleLineComment": #selector(toggleLineComment(_:)),
        "editor.moveLineUp": #selector(moveSelectedLinesUp(_:)),
        "edit.moveLineUp": #selector(moveSelectedLinesUp(_:)),
        "editor.moveLineDown": #selector(moveSelectedLinesDown(_:)),
        "edit.moveLineDown": #selector(moveSelectedLinesDown(_:)),
        "edit.duplicateLineDown": #selector(duplicateSelectedLinesDown(_:)),
        "editor.duplicateLine": #selector(duplicateSelectionOrLine(_:)),
        "editor.deleteLine": #selector(deleteSelectedLines(_:)),
        "editor.joinLines": #selector(joinLines(_:)),
        "editor.indentLines": #selector(indentSelectedLines(_:)),
        "editor.outdentLines": #selector(outdentSelectedLines(_:)),
        "editor.formatDocument": #selector(formatDocument(_:)),
        "selection.selectNextOccurrence": #selector(selectNextOccurrence(_:)),
        "selection.selectAllOccurrences": #selector(selectAllOccurrences(_:)),
        "lsp.triggerCompletion": #selector(triggerCompletion(_:)),
        "lsp.codeActions": #selector(showCodeActions(_:)),
        "lsp.renameSymbol": #selector(renameSymbolAtCaret(_:)),
    ]

    private var hasFocusedEditor: Bool {
        guard let editor = activePaneViewController?.editorView else { return false }
        return window?.firstResponder === editor
    }

    @discardableResult
    public func executeCommand(id commandID: String) -> Bool {
        if let action = Self.focusedEditorActions[commandID] {
            guard hasFocusedEditor else { return false }
            perform(action, with: nil)
            return true
        }
        switch commandID {
        case "workbench.commandPalette":
            showCommandPalette()
        case "file.newTab":
            newTab(nil)
        case "file.newWindow":
            if let onRequestNewWindow {
                onRequestNewWindow()
            } else {
                NSApp?.sendAction(#selector(AppDelegate.newWindow(_:)), to: nil, from: self)
            }
        case "file.open":
            openDocument(nil)
        case "file.clearRecentWorkspaces":
            clearRecentWorkspaces()
        case "file.save":
            saveDocument(nil)
        case "file.saveAs":
            saveDocumentAs(nil)
        case "file.closeTab":
            closeActiveTab()
        case "file.reopenClosedTab":
            reopenLastClosedTab()
        case "edit.find":
            showFindInFile()
        case "edit.replace":
            showReplaceInFile()
        case "edit.findNext":
            findNextInFile()
        case "edit.findPrevious":
            findPreviousInFile()
        case "edit.findInProject":
            showProjectSearch()
        case "view.explorer":
            showExplorerSidebar()
        case "view.search":
            showProjectSearch()
        case "view.sourceControl":
            showSourceControl()
        case "view.problems":
            toggleProblemsPanel()
        case "view.toggleSidebar":
            toggleSidebar()
        case "view.splitRight":
            splitRight()
        case "view.splitDown":
            splitDown()
        case "view.closePane":
            closeActivePane()
        case "view.focusNextPane":
            focusNextPane()
        case "view.focusPreviousPane":
            focusPreviousPane()
        case "view.nextTab":
            workspace.selectNextTab()
        case "view.previousTab":
            workspace.selectPreviousTab()
        case "view.toggleTheme":
            toggleTheme(nil)
        case "view.toggleWordWrap":
            toggleWordWrap(nil)
        case "view.zoomIn":
            zoomIn(nil)
        case "view.zoomOut":
            zoomOut(nil)
        case "view.resetZoom":
            resetZoom(nil)
        case "navigation.quickOpen":
            showQuickOpen()
        case "navigation.goToLine":
            showGoToLine()
        case "navigation.nextDiagnostic":
            jumpToNextDiagnostic()
        case "navigation.previousDiagnostic":
            jumpToPreviousDiagnostic()
        case "git.previewHunk":
            handleGitHunkAtCaret(action: nil)
        case "git.stageHunk":
            handleGitHunkAtCaret(action: .stage)
        case "git.revertHunk":
            handleGitHunkAtCaret(action: .revert)
        case "navigation.nextGitHunk":
            jumpToNextGitHunk(nil)
        case "navigation.previousGitHunk":
            jumpToPreviousGitHunk(nil)
        case "lsp.signatureHelp":
            showSignatureHelp()
        case "lsp.showHover":
            requestHover()
        case "lsp.showLineDiagnostics":
            showLineDiagnosticsAtCaret()
        case "lsp.goToDefinition":
            requestDefinition()
        case "lsp.findReferences":
            findReferencesAtCaret()
        case "lsp.documentSymbols":
            showDocumentSymbols()
        case "lsp.workspaceSymbols":
            showWorkspaceSymbols()
        case "tasks.runBuild":
            _ = runBuildTask()
        case "tasks.runTest":
            _ = runTestTask()
        case "terminal.toggle":
            toggleTerminal()
        case "terminal.newTab":
            newTerminalTab()
        case "terminal.closeTab":
            closeTerminalTab()
        case "terminal.clear":
            terminalPanelController.terminalView.clearTerminal()
        case "terminal.clearScrollback":
            clearTerminalScrollback()
        case "terminal.find":
            if !isTerminalVisible {
                toggleTerminal()
            }
            terminalPanelController.showFindBar()
        case "terminal.previousPrompt":
            _ = terminalPanelController.jumpToPreviousPrompt()
        case "terminal.nextPrompt":
            _ = terminalPanelController.jumpToNextPrompt()
        case "app.about":
            guard let onRequestShowAbout else { return false }
            onRequestShowAbout()
        case "app.settings":
            if let onRequestShowSettings {
                onRequestShowSettings()
            } else {
                NSApp?.sendAction(#selector(AppDelegate.showSettings(_:)), to: nil, from: self)
            }
        default:
            let prefix = "view.selectTab"
            guard commandID.hasPrefix(prefix),
                  let index = Int(commandID.dropFirst(prefix.count)),
                  (1...9).contains(index),
                  commandID == "\(prefix)\(index)"
            else { return false }
            selectTab(atOneBasedIndex: index)
        }
        return true
    }

    private func showSignatureHelp(trigger: String? = nil) {
        guard let editor = activePaneViewController?.editorView,
              let url = editor.controller.fileURL?.standardizedFileURL,
              let version = workspace.documentVersion(for: url) else { return }
        let retrigger = signatureHelpPopover.isShown
        let position = Self.lspPosition(forPrimaryCaretIn: editor.controller.document)
        signatureVersion = version
        signatureTask?.cancel()
        signatureTask = Task { [weak self, weak editor] in
            guard let self, let editor,
                  let manager = await self.workspace.synchronizedLSP(for: url, version: version) else { return }
            let help = await manager.signatureHelp(
                for: url, version: version, position: position, trigger: trigger, isRetrigger: retrigger
            )
            guard !Task.isCancelled, self.activePaneViewController?.editorView === editor,
                  self.workspace.lspManager === manager, self.workspace.documentVersion(for: url) == version,
                  Self.lspPosition(forPrimaryCaretIn: editor.controller.document) == position else { return }
            self.signatureTask = nil
            if let help {
                self.signatureHelpPopover.show(help, in: editor)
            } else {
                self.signatureHelpPopover.dismiss()
            }
        }
    }

    private func dismissSignatureHelp() {
        signatureTask?.cancel()
        signatureTask = nil
        signatureHelpPopover.dismiss()
    }

    public func showDocumentSymbols() {
        let url = workspace.activeEditor.fileURL?.standardizedFileURL
        let version = url.flatMap { workspace.documentVersion(for: $0) }
        let manager = workspace.lspManager
        if let pendingDocumentSymbols, pendingDocumentSymbols.url == url,
           pendingDocumentSymbols.version == version, pendingDocumentSymbols.manager === manager { return }

        dismissIntelligencePopups()
        guard let url else {
            symbolPaletteForPresentation().present(
                mode: .documentSymbols([]),
                relativeTo: window,
                theme: workspace.theme
            )
            return
        }

        let task = Task { [weak self] in
            let synchronized = await self?.workspace.synchronizedLSP(for: url, version: version)
            let symbols = synchronized === manager
                ? await manager.documentSymbols(for: url, expectedVersion: version) : []
            guard let self, !Task.isCancelled else { return }
            self.pendingDocumentSymbols = nil
            guard self.workspace.lspManager === manager,
                  self.workspace.documentVersion(for: url) == version,
                  self.workspace.activeEditor.fileURL?.standardizedFileURL == url
            else { return }
            self.symbolPaletteForPresentation().present(
                mode: .documentSymbols(symbols),
                relativeTo: self.window,
                theme: self.workspace.theme
            )
        }
        pendingDocumentSymbols = (url, version, manager, task)
    }

    public func showWorkspaceSymbols() {
        dismissIntelligencePopups()
        symbolPaletteForPresentation().present(
            mode: .workspaceSymbols,
            relativeTo: window,
            workspaceManager: workspace.lspManager,
            workspaceRootURL: workspace.rootURL,
            theme: workspace.theme
        )
    }

    public func showCodeActions() {
        dismissIntelligencePopups()
        guard let activePane = activePaneViewController else { return }
        let active = workspace.activeEditor
        guard let url = active.fileURL else {
            codeActionPopoverForPresentation().show(
                actions: [],
                relativeTo: activePane.editorView.primaryCaretViewRect(),
                of: activePane.editorView,
                theme: workspace.theme
            )
            return
        }

        let targetPaneID = activePane.paneID
        let range = workspace.currentLSPSelectionRange(in: activePane.editorView)
        let diagnostics = workspace.diagnosticsAtPrimaryCaret(in: activePane.editorView)
        let manager = workspace.lspManager

        codeActionGeneration &+= 1
        let generation = codeActionGeneration

        Task { [weak self] in
            let actions = await manager.codeActions(for: url, range: range, diagnostics: diagnostics)
            await MainActor.run {
                guard let self,
                      self.codeActionGeneration == generation,
                      self.workspace.activePaneID == targetPaneID,
                      self.workspace.activeEditor.fileURL?.standardizedFileURL == url.standardizedFileURL,
                      let pane = self.activePaneViewController
                else {
                    return
                }
                self.codeActionPopoverForPresentation().show(
                    actions: actions,
                    relativeTo: pane.editorView.primaryCaretViewRect(),
                    of: pane.editorView,
                    theme: self.workspace.theme
                )
            }
        }
    }

    public func splitRight() {
        splitActivePane(orientation: .vertical)
    }

    public func splitDown() {
        splitActivePane(orientation: .horizontal)
    }

    public func closeActivePane() {
        guard workspace.panes.count > 1 else { return }
        let targetPaneID = workspace.activePaneID
        guard let pane = workspace.pane(for: targetPaneID) else { return }

        let finish = { [weak self] in
            guard let self, self.workspace.pane(for: targetPaneID)?.tabs.map(ObjectIdentifier.init)
                    == pane.tabs.map(ObjectIdentifier.init)
            else { return }
            self.removePane(id: targetPaneID)
        }
        if confirmClosing(pane.tabs, selectDirtyTabs: true, onDeferredApproval: finish) {
            finish()
        }
    }

    private func removePane(id paneID: UUID) {
        recordVisibleScrollPositions()
        dismissIntelligencePopups()
        workspace.closePane(id: paneID)
        splitContainerViewController.setTree(workspace.splitTree)
        activePaneViewController?.focusEditor()
        syncWindowMetadata()
    }

    public func focusNextPane() {
        let ordered = splitContainerViewController.orderedPaneIDs()
        guard ordered.count > 1,
              let currentIndex = ordered.firstIndex(of: workspace.activePaneID)
        else {
            return
        }
        let nextID = ordered[(currentIndex + 1) % ordered.count]
        workspace.focusPane(id: nextID)
        activePaneViewController?.focusEditor()
    }

    public func focusPreviousPane() {
        let ordered = splitContainerViewController.orderedPaneIDs()
        guard ordered.count > 1,
              let currentIndex = ordered.firstIndex(of: workspace.activePaneID)
        else {
            return
        }
        let prevID = ordered[(currentIndex - 1 + ordered.count) % ordered.count]
        workspace.focusPane(id: prevID)
        activePaneViewController?.focusEditor()
    }

    public func closeCurrentTab() {
        closeActiveTab()
    }

    public func closeActiveTab() {
        if workspace.tabs.count > 1 {
            closeTab(at: workspace.activeTabIndex, inPane: workspace.activePaneID)
            return
        }

        if workspace.panes.count > 1 {
            closeActivePane()
            return
        }

        let only = workspace.tabs[0]
        if only.fileURL == nil && !only.document.isDirty && only.document.rope.isEmpty {
            window?.performClose(nil)
            return
        }
        closeTab(at: 0, inPane: workspace.activePaneID)
    }

    public func closeTab(at index: Int) {
        closeTab(at: index, inPane: workspace.activePaneID)
    }

    public func closeTab(at index: Int, inPane paneID: UUID) {
        guard let pane = workspace.pane(for: paneID),
              pane.tabs.indices.contains(index)
        else {
            return
        }
        let tab = pane.tabs[index]
        let finish = { [weak self] in
            guard let self, let currentPane = self.workspace.pane(for: paneID),
                  let currentIndex = currentPane.tabs.firstIndex(where: { $0 === tab })
            else { return }

            if currentPane.tabs.count == 1 && self.workspace.panes.count > 1 {
                self.removePane(id: paneID)
            } else {
                self.recordVisibleScrollPositions()
                self.workspace.closeTab(at: currentIndex, inPane: paneID)
            }
        }
        if confirmClosing([tab], onDeferredApproval: finish) {
            finish()
        }
    }

    private func closeTabs(in paneID: UUID, keeping index: Int, onlyToRight: Bool) {
        guard let pane = workspace.pane(for: paneID), pane.tabs.indices.contains(index),
              let id = workspace.tabID(for: pane.tabs[index])
        else { return }

        let closing = pane.tabs.enumerated().compactMap { candidateIndex, tab in
            let shouldClose = onlyToRight ? candidateIndex > index : candidateIndex != index
            return shouldClose ? tab : nil
        }
        guard !closing.isEmpty else { return }

        let finish = { [weak self] in
            guard let self, self.workspace.pane(for: paneID)?.tabs.map(ObjectIdentifier.init)
                    == pane.tabs.map(ObjectIdentifier.init)
            else { return }
            self.recordVisibleScrollPositions()
            self.workspace.focusPane(id: paneID)
            if onlyToRight {
                self.workspace.closeTabsToRight(of: id)
            } else {
                self.workspace.closeOtherTabs(keeping: id)
            }
            self.activePaneViewController?.focusEditor()
        }
        if confirmClosing(closing, onDeferredApproval: finish) {
            finish()
        }
    }

    @objc public func newTab(_ sender: Any?) {
        workspace.newUntitledTab()
        activePaneViewController?.focusEditor()
    }

    @objc public func openDocument(_ sender: Any?) {
        chooseDocument(canChooseFiles: true)
    }

    private func chooseDocument(canChooseFiles: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = canChooseFiles
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if let currentDir = workspace.activeEditor.fileURL?.deletingLastPathComponent() ?? workspace.rootURL {
            panel.directoryURL = currentDir
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openURL(url)
    }

    @objc public func showQuickOpen(_ sender: Any?) {
        showQuickOpen()
    }

    @objc public func showGoToLine(_ sender: Any?) {
        showGoToLine()
    }

    @objc public func reopenLastClosedTab(_ sender: Any?) {
        reopenLastClosedTab()
    }

    @objc public func selectNumberedTab(_ sender: NSMenuItem) {
        selectTab(atOneBasedIndex: sender.tag)
    }

    @objc public func showCommandPalette(_ sender: Any?) {
        showCommandPalette()
    }

    @objc public func renameSymbolAtCaret(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        renameSymbolAtCaret()
    }

    @objc public func findReferencesAtCaret(_ sender: Any?) {
        findReferencesAtCaret()
    }

    @objc public func formatDocument(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        formatDocument()
    }

    @objc public func showDocumentSymbols(_ sender: Any?) {
        showDocumentSymbols()
    }

    @objc public func showWorkspaceSymbols(_ sender: Any?) {
        showWorkspaceSymbols()
    }

    @objc public func showCodeActions(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        showCodeActions()
    }

    @objc public func showExplorerSidebar(_ sender: Any?) {
        showExplorerSidebar()
    }

    @objc public func showProjectSearch(_ sender: Any?) {
        showProjectSearch()
    }

    @objc public func showSourceControl(_ sender: Any?) {
        showSourceControl()
    }

    @objc public func toggleProblemsPanel(_ sender: Any?) {
        toggleProblemsPanel()
    }

    @objc public func runBuildTask(_ sender: Any?) {
        _ = runBuildTask()
    }

    @objc public func runTestTask(_ sender: Any?) {
        _ = runTestTask()
    }

    @objc public func showFindInFile(_ sender: Any?) {
        showFindInFile()
    }

    @objc public func showReplaceInFile(_ sender: Any?) {
        showReplaceInFile()
    }

    @objc public func findNextInFile(_ sender: Any?) {
        findNextInFile()
    }

    @objc public func findPreviousInFile(_ sender: Any?) {
        findPreviousInFile()
    }

    @objc public func selectNextOccurrence(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        selectNextOccurrence()
    }

    @objc public func selectAllOccurrences(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        selectAllOccurrences()
    }

    @objc public func toggleLineComment(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        toggleLineComment()
    }

    @objc public func moveSelectedLinesUp(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        moveSelectedLinesUp()
    }

    @objc public func moveSelectedLinesDown(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        moveSelectedLinesDown()
    }

    @objc public func duplicateSelectedLinesDown(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        duplicateSelectedLinesDown()
    }

    @objc public func duplicateSelectionOrLine(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        activePaneViewController?.editorView.duplicateSelectionOrLine()
    }

    @objc public func deleteSelectedLines(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        activePaneViewController?.editorView.deleteSelectedLines()
    }

    @objc public func joinLines(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        activePaneViewController?.editorView.joinLines()
    }

    @objc public func indentSelectedLines(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        activePaneViewController?.editorView.indentSelectedLines()
    }

    @objc public func outdentSelectedLines(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        activePaneViewController?.editorView.outdentSelectedLines()
    }

    @objc public func splitRight(_ sender: Any?) {
        splitRight()
    }

    @objc public func splitDown(_ sender: Any?) {
        splitDown()
    }

    @objc public func closeActivePane(_ sender: Any?) {
        closeActivePane()
    }

    @objc public func focusNextPane(_ sender: Any?) {
        focusNextPane()
    }

    @objc public func focusPreviousPane(_ sender: Any?) {
        focusPreviousPane()
    }

    @objc public func saveDocument(_ sender: Any?) {
        let active = workspace.activeEditor
        if active.fileURL == nil {
            _ = performSaveAs(for: active)
            return
        }
        if workspace.config.formatOnSave {
            Task { [weak self] in
                guard let self else { return }
                do {
                    _ = try await self.workspace.saveDocument(active)
                    self.splitContainerViewController.reloadAllPaneEditorViews()
                    self.syncWindowMetadata()
                } catch {
                    self.presentErrorAlert(title: "Unable to Save File", error: error)
                }
            }
        } else {
            _ = performSave(for: active)
        }
    }

    @objc public func saveDocumentAs(_ sender: Any?) {
        _ = performSaveAs(for: workspace.activeEditor)
    }

    @objc public func closeCurrentTab(_ sender: Any?) {
        closeCurrentTab()
    }

    @objc public func undo(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        guard workspace.activeEditor.document.undo() else { return }
        dismissIntelligencePopups()
        workspace.activeEditor.notifyStateChanged()
        if let url = workspace.activeEditor.fileURL {
            workspace.notifyDocumentChanged(url: url, text: workspace.activeEditor.document.rope.toString())
        }
        activePaneViewController?.editorView.reloadFromController()
    }

    @objc public func redo(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        guard workspace.activeEditor.document.redo() else { return }
        dismissIntelligencePopups()
        workspace.activeEditor.notifyStateChanged()
        if let url = workspace.activeEditor.fileURL {
            workspace.notifyDocumentChanged(url: url, text: workspace.activeEditor.document.rope.toString())
        }
        activePaneViewController?.editorView.reloadFromController()
    }

    @objc public func triggerCompletion(_ sender: Any?) {
        guard hasFocusedEditor else { return }
        requestCompletion()
    }

    @objc public func showHover(_ sender: Any?) {
        requestHover()
    }

    @objc public func goToDefinition(_ sender: Any?) {
        requestDefinition()
    }

    @objc public func jumpToNextDiagnostic(_ sender: Any?) {
        jumpToNextDiagnostic()
    }

    @objc public func jumpToPreviousDiagnostic(_ sender: Any?) {
        jumpToPreviousDiagnostic()
    }

    public func jumpToNextDiagnostic() {
        jumpToDiagnostic(forward: true)
    }

    public func jumpToPreviousDiagnostic() {
        jumpToDiagnostic(forward: false)
    }

    @objc public func jumpToNextGitHunk(_ sender: Any?) {
        guard let pane = activePaneViewController else { return }
        dismissIntelligencePopups()
        workspace.jumpToNextGitHunk(in: pane.editorView)
        pane.focusEditor()
    }

    @objc public func jumpToPreviousGitHunk(_ sender: Any?) {
        guard let pane = activePaneViewController else { return }
        dismissIntelligencePopups()
        workspace.jumpToPreviousGitHunk(in: pane.editorView)
        pane.focusEditor()
    }

    @objc public func toggleSidebar(_ sender: Any?) {
        toggleSidebar()
    }

    @objc public func toggleTerminal(_ sender: Any?) {
        toggleTerminal()
    }

    @objc public func newTerminalTab(_ sender: Any?) {
        newTerminalTab()
    }

    @objc public func closeTerminalTab(_ sender: Any?) {
        closeTerminalTab()
    }

    public func clearTerminalScrollback() {
        terminalPanelController.clearActiveTerminalScrollback()
    }

    @objc public func clearTerminalScrollback(_ sender: Any?) {
        clearTerminalScrollback()
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let action = menuItem.action, Self.focusedEditorActions.values.contains(action) {
            return hasFocusedEditor
        }
        if menuItem.action == #selector(clearTerminalScrollback(_:)) {
            return terminalPanelController.hasActiveSessions
        }
        if menuItem.action == #selector(toggleWordWrap(_:)) {
            menuItem.state = (activePaneViewController?.editorView.viewport.isSoftWrapEnabled == true) ? .on : .off
            return activePaneViewController != nil
        }
        return true
    }

    @objc public func clearTerminal(_ sender: Any?) {
        guard !terminalSplitItem.isCollapsed,
              window?.firstResponder === terminalPanelController.terminalView
        else {
            return
        }
        terminalPanelController.terminalView.clearTerminal()
    }

    @objc public func selectNextTab(_ sender: Any?) {
        workspace.selectNextTab()
    }

    @objc public func selectPreviousTab(_ sender: Any?) {
        workspace.selectPreviousTab()
    }

    @objc public func toggleTheme(_ sender: Any?) {
        workspace.toggleTheme()
    }

    @objc public func toggleWordWrap(_ sender: Any?) {
        activePaneViewController?.editorView.toggleWordWrap()
    }

    @objc public func zoomIn(_ sender: Any?) {
        activePaneViewController?.editorView.zoomIn()
    }

    @objc public func zoomOut(_ sender: Any?) {
        activePaneViewController?.editorView.zoomOut()
    }

    @objc public func resetZoom(_ sender: Any?) {
        activePaneViewController?.editorView.resetZoom()
    }

    public func saveWorkspaceSessionNow() {
        pendingSessionSaveWorkItem?.cancel()
        pendingSessionSaveWorkItem = nil

        recordVisibleScrollPositions()

        let sidebarFrameWidth = sidebarContainerViewController.isViewLoaded
            ? sidebarContainerViewController.view.frame.width
            : FileTreeSidebarViewController.defaultWidth
        let sidebarWidth = Double(sidebarFrameWidth > 0 ? sidebarFrameWidth : FileTreeSidebarViewController.defaultWidth)

        let terminalFrameHeight = terminalPanelController.isViewLoaded
            ? terminalPanelController.view.frame.height
            : TerminalPanelViewController.defaultHeight
        let terminalHeight = Double(terminalFrameHeight > 0 ? terminalFrameHeight : TerminalPanelViewController.defaultHeight)

        splitContainerViewController.recordDividerRatios()
        let snapshot = workspace.makeSessionSnapshot(
            sessionID: workspaceSessionID,
            sidebarVisible: isSidebarVisible,
            sidebarWidth: sidebarWidth,
            terminalVisible: isTerminalVisible,
            terminalHeight: terminalHeight
        )
        try? sessionStore.save(snapshot)
    }

    public func applyRestoredSession(_ snapshot: WorkspaceSessionSnapshot) {
        isRestoringSession = true
        defer { isRestoringSession = false }

        pendingSessionSaveWorkItem?.cancel()
        pendingSessionSaveWorkItem = nil
        workspaceSessionID = snapshot.sessionID

        workspace.restore(from: snapshot)
        window?.contentView?.layoutSubtreeIfNeeded()

        sidebarSplitItem.isCollapsed = !snapshot.sidebarVisible
        if snapshot.sidebarVisible {
            let clampedWidth = min(
                max(CGFloat(snapshot.sidebarWidth), FileTreeSidebarViewController.minimumWidth),
                FileTreeSidebarViewController.maximumWidth
            )
            splitViewController.splitView.setPosition(clampedWidth, ofDividerAt: 0)
        }

        terminalSplitItem.isCollapsed = !snapshot.terminalVisible
        if snapshot.terminalVisible {
            let desiredHeight = max(CGFloat(snapshot.terminalHeight), TerminalPanelViewController.minimumHeight)
            let totalHeight = editorTerminalSplitViewController.splitView.bounds.height
            if totalHeight > desiredHeight + 120 {
                editorTerminalSplitViewController.splitView.setPosition(
                    totalHeight - desiredHeight,
                    ofDividerAt: 0
                )
            }
            if !terminalPanelController.hasActiveSessions {
                terminalPanelController.createNewSession(workingDirectory: workspace.rootURL)
            }
        }

        splitContainerViewController.setTree(workspace.splitTree, restoring: true)
        syncWorkspaceUI()
        syncActiveTabUI()
        window?.contentView?.layoutSubtreeIfNeeded()

        for paneID in splitContainerViewController.orderedPaneIDs() {
            guard let paneVC = splitContainerViewController.paneViewController(for: paneID),
                  paneVC.isViewLoaded
            else {
                continue
            }
            let controller = paneVC.editorView.controller
            let topLine = workspace.scrollTopLine(for: controller)
            paneVC.editorView.scrollToTopLine(topLine)
        }

        activePaneViewController?.focusEditor()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        let tabs = workspace.allEditors
        return confirmClosing(tabs, selectDirtyTabs: true) { [weak self, weak sender] in
            guard let self, self.workspace.allEditors.map(ObjectIdentifier.init) == tabs.map(ObjectIdentifier.init)
            else { return }
            sender?.close()
        }
    }

    public func windowWillClose(_ notification: Notification) {
        saveWorkspaceSessionNow()
        dismissIntelligencePopups()
        symbolPaletteController?.dismiss()
        goToLineController?.dismiss()
        commandPaletteController?.dismiss()
        referencesPaletteController?.dismiss()
        quickOpenController.close()
        terminalPanelController.shutdownAllSessions()
        workspace.shutdownLSP()
        onWindowWillClose?(self)
    }

    public func windowDidMiniaturize(_ notification: Notification) {
        for paneID in splitContainerViewController.orderedPaneIDs() {
            guard let paneVC = splitContainerViewController.paneViewController(for: paneID),
                  paneVC.isViewLoaded
            else {
                continue
            }
            paneVC.editorView.suspendForWindowState()
        }
        terminalPanelController.terminalView.suspendForWindowState()
    }

    public func windowDidDeminiaturize(_ notification: Notification) {
        for paneID in splitContainerViewController.orderedPaneIDs() {
            guard let paneVC = splitContainerViewController.paneViewController(for: paneID),
                  paneVC.isViewLoaded
            else {
                continue
            }
            paneVC.editorView.resumeFromWindowState()
        }
        terminalPanelController.terminalView.resumeFromWindowState()
    }

    private func splitActivePane(orientation: NSUserInterfaceLayoutOrientation) {
        dismissIntelligencePopups()
        _ = workspace.splitActivePane(orientation: orientation)
        splitContainerViewController.setTree(workspace.splitTree)
        activePaneViewController?.focusEditor()
        syncWindowMetadata()
        scheduleDebouncedSessionSave()
    }

    private func openProblemLocation(url: URL, range: LSPRange) {
        if workspace.activeEditor.fileURL?.standardizedFileURL != url.standardizedFileURL {
            guard openTextFile(at: url) else { return }
        }
        guard let pane = activePaneViewController else { return }
        pane.editorView.reveal(line: range.start.line, character: range.start.character)
        pane.focusEditor()
    }

    private func openSearchMatch(_ match: SearchMatch) {
        guard openTextFile(at: match.fileURL), let pane = activePaneViewController else { return }
        let rope = pane.editorView.controller.document.rope
        let line = max(0, match.lineNumber - 1)
        let column = max(0, match.matchByteRange.lowerBound - match.lineByteRange.lowerBound)
        let point = TextPoint(line: line, utf8Column: column)
        pane.editorView.reveal(point: point, in: rope)
        pane.focusEditor()
    }

    private func handleProjectReplaceAll() {
        workspace.reloadOpenFilesFromDisk()
        splitContainerViewController.reloadAllPaneEditorViews()
        syncWindowMetadata()
    }

    private func handleGitHunkAtCaret(action: GitHunkPopoverController.Action?) {
        guard let editor = activePaneViewController?.editorView,
              let url = editor.controller.fileURL else { return }
        let document = editor.controller.document
        let line = document.rope.point(forByteOffset: document.selections.primary.head).line
        let hunks = workspace.gitHunks(for: url)
        guard let hunk = hunks.first(where: { $0.markerLines.contains(line) }) else { return }
        if let action {
            performGitHunkAction(action, hunk: hunk, in: editor)
        } else {
            showGitHunk(hunk, in: editor, line: line)
        }
    }

    private func showGitHunk(_ hunk: GitDiffHunk, in editor: EditorView, line: Int) {
        gitHunkPopover.show(hunk, in: editor, at: line) { [weak self, weak editor] action in
            guard let self, let editor else { return }
            self.performGitHunkAction(action, hunk: hunk, in: editor)
        }
    }

    private func performGitHunkAction(_ action: GitHunkPopoverController.Action, hunk: GitDiffHunk, in editor: EditorView) {
        guard let url = editor.controller.fileURL?.standardizedFileURL else { return }
        switch action {
        case .previous, .next:
            let hunks = workspace.gitHunks(for: url)
            guard let index = hunks.firstIndex(of: hunk) else { gitHunkPopover.dismiss(); return }
            let delta = action == .previous ? -1 : 1
            let next = hunks[(index + delta + hunks.count) % hunks.count]
            let rope = editor.controller.document.rope
            let line = min(next.markerLines.lowerBound, rope.lineCount - 1)
            editor.reveal(point: TextPoint(line: line, utf8Column: 0), in: rope)
            showGitHunk(next, in: editor, line: line)
        case .stage, .revert:
            guard !gitHunkActionInFlight, let root = workspace.gitStatus?.repositoryRoot,
                  let path = GitService.relativePath(of: url, inside: root) else { return }
            gitHunkActionInFlight = true
            gitHunkPopover.dismiss()
            let client = GitRepositoryClient(repositoryRoot: root)
            Task { [weak self, weak editor] in
                guard let self else { return }
                defer { self.gitHunkActionInFlight = false }
                do {
                    if action == .stage {
                        try await client.stageHunk(hunk, relativePath: path)
                        self.workspace.refreshGitState()
                    } else {
                        guard try await client.hunks(relativePath: path).contains(hunk),
                              let editor, editor.controller.fileURL?.standardizedFileURL == url else {
                            throw GitRepositoryError.commandFailed("The hunk changed. Refresh its diff and try again.")
                        }
                        try self.workspace.revertGitHunk(hunk, in: editor.controller)
                        editor.reloadFromController()
                    }
                    self.sourceControlViewController.refreshStatus()
                } catch {
                    self.presentErrorAlert(title: "Unable to Apply Git Hunk Action", error: error)
                }
            }
        }
    }

    private func handleSourceControlMutated() {
        workspace.reloadOpenFilesFromDisk()
        workspace.refreshGitState()
        splitContainerViewController.reloadAllPaneEditorViews()
        splitContainerViewController.syncAllPanes()
        syncWindowMetadata()
    }

    @discardableResult
    private func runWorkspaceTask(_ kind: WorkspaceTaskKind) -> ResolvedWorkspaceTask? {
        guard let task = WorkspaceTaskResolver.resolveTask(
            kind,
            config: workspace.config,
            workspaceRoot: workspace.rootURL
        ) else {
            return nil
        }
        showTerminal()
        terminalPanelController.runCommand(task.command)
        return task
    }

    private func singleLineSelectionText() -> String? {
        let document = workspace.activeEditor.document
        let rope = document.rope
        let primary = document.selections.primary.clamped(to: rope.byteCount)
        guard !primary.isCaret else { return nil }
        let selected = rope.slice(byteRange: primary.range)
        guard !selected.isEmpty, !selected.contains("\n"), !selected.contains("\r") else {
            return nil
        }
        return selected
    }

    private func configurePane(_ paneVC: EditorPaneViewController) {
        paneVC.onRequestFocus = { [weak self] paneID in
            self?.workspace.focusPane(id: paneID)
        }
        paneVC.onCloseTab = { [weak self] paneID, index in
            self?.closeTab(at: index, inPane: paneID)
        }
        paneVC.tabBarView.onCloseOtherTabs = { [weak self, weak paneVC] index in
            guard let paneVC else { return }
            self?.closeTabs(in: paneVC.paneID, keeping: index, onlyToRight: false)
        }
        paneVC.tabBarView.onCloseTabsToRight = { [weak self, weak paneVC] index in
            guard let paneVC else { return }
            self?.closeTabs(in: paneVC.paneID, keeping: index, onlyToRight: true)
        }
        paneVC.onEditorStateChanged = { [weak self] _ in
            self?.syncWindowMetadata()
        }
        paneVC.onSelectBreadcrumbFile = { [weak self] pane, url in
            guard let self else { return }
            self.workspace.focusPane(id: pane.paneID)
            self.openFile(at: url)
        }
        paneVC.onSelectionChanged = { [weak self] changedPane in
            guard let self else { return }
            guard changedPane.paneID == self.workspace.activePaneID else { return }
            let version = changedPane.editorView.controller.fileURL.flatMap { self.workspace.documentVersion(for: $0) }
            if version == self.signatureVersion { self.dismissSignatureHelp() }
            self.hoverPopoverController.dismiss()
            self.codeActionPopoverController?.dismiss()
            self.renameSymbolPopoverController?.dismiss()
            if self.suppressCompletionDismissOnNextSelectionChange {
                self.suppressCompletionDismissOnNextSelectionChange = false
            } else if self.completionPopupController.isVisible {
                self.completionPopupController.dismiss()
            }
        }
        paneVC.onTextEdited = { [weak self] editedPane in
            guard let self else { return }
            let editedController = editedPane.editorView.controller
            if let url = editedController.fileURL {
                self.workspace.notifyDocumentChanged(url: url, text: editedController.document.rope.toString())
                editedPane.refreshDocumentSymbols(debounceMilliseconds: 180)
            }
            guard editedPane.paneID == self.workspace.activePaneID else { return }
            self.hoverPopoverController.dismiss()
            self.codeActionPopoverController?.dismiss()
            self.renameSymbolPopoverController?.dismiss()
            if self.completionPopupController.isVisible {
                self.suppressCompletionDismissOnNextSelectionChange = true
                let (prefix, _) = CompletionPopupController.identifierPrefix(beforeCaretIn: editedController.document)
                self.completionPopupController.updateFilter(prefix: prefix)
            }
        }
        paneVC.onGitHunkClick = { [weak self] pane, line in
            guard let self, let url = pane.editorView.controller.fileURL,
                  let hunk = self.workspace.gitHunks(for: url).first(where: { $0.markerLines.contains(line) })
            else { return }
            self.showGitHunk(hunk, in: pane.editorView, line: line)
        }
        paneVC.onSignatureInput = { [weak self] pane, input in
            guard let self, pane.paneID == self.workspace.activePaneID else { return }
            if input.count == 1 || self.signatureHelpPopover.isShown {
                self.showSignatureHelp(trigger: input.count == 1 ? input : nil)
            }
        }
        paneVC.onRequestCompletion = { [weak self] requestingPane in
            guard let self else { return }
            self.workspace.focusPane(id: requestingPane.paneID)
            self.requestCompletion()
        }
        paneVC.onRequestHover = { [weak self] requestingPane in
            guard let self else { return }
            self.workspace.focusPane(id: requestingPane.paneID)
            self.requestHover()
        }
        paneVC.onRequestDefinition = { [weak self] requestingPane in
            guard let self else { return }
            self.workspace.focusPane(id: requestingPane.paneID)
            self.requestDefinition()
        }
        paneVC.onInspectLineDiagnostics = { [weak self] requestingPane, line in
            guard let self else { return }
            self.workspace.focusPane(id: requestingPane.paneID)
            self.showLineDiagnostics(in: requestingPane, line: line)
        }
        paneVC.onKeyEventInterceptor = { [weak self] pane, event in
            guard let self else { return false }
            pane.editorView.commandRegistry = self.commandRegistry
            if event.keyCode == 53 && pane.isFindBarVisible {
                pane.hideFindBar()
                return true
            }
            if event.keyCode == 53, self.signatureHelpPopover.isShown || self.signatureTask != nil {
                self.dismissSignatureHelp()
                return true
            }
            if self.signatureHelpPopover.isShown, event.modifierFlags.contains(.option) {
                if event.keyCode == 126 || event.keyCode == 125 {
                    self.signatureHelpPopover.cycle(by: event.keyCode == 126 ? -1 : 1)
                    return true
                }
            }
            if self.completionPopupController.isVisible {
                switch event.keyCode {
                case 126:
                    self.completionPopupController.moveSelectionUp()
                    return true
                case 125:
                    self.completionPopupController.moveSelectionDown()
                    return true
                case 36, 76, 48:
                    return self.completionPopupController.acceptSelectedItem()
                case 53:
                    self.completionPopupController.dismiss()
                    return true
                default:
                    return false
                }
            }
            if self.codeActionPopoverController?.isShown == true {
                switch event.keyCode {
                case 126:
                    self.codeActionPopoverController?.moveSelection(delta: -1)
                    return true
                case 125:
                    self.codeActionPopoverController?.moveSelection(delta: 1)
                    return true
                case 36, 76:
                    self.codeActionPopoverController?.confirmSelection()
                    return true
                case 53:
                    self.codeActionPopoverController?.dismiss()
                    return true
                default:
                    return false
                }
            }
            if self.goToLineController?.isPresented == true && event.keyCode == 53 {
                self.goToLineController?.dismiss()
                return true
            }
            if self.symbolPaletteController?.isPresented == true && event.keyCode == 53 {
                self.symbolPaletteController?.dismiss()
                return true
            }
            if self.commandPaletteController?.isPresented == true && event.keyCode == 53 {
                self.commandPaletteController?.dismiss()
                return true
            }
            if self.referencesPaletteController?.isPresented == true && event.keyCode == 53 {
                self.referencesPaletteController?.dismiss()
                return true
            }
            if self.renameSymbolPopoverController?.isShown == true && event.keyCode == 53 {
                self.renameSymbolPopoverController?.dismiss()
                return true
            }
            if self.hoverPopoverController.isShown && event.keyCode == 53 {
                self.hoverPopoverController.dismiss()
                return true
            }
            return false
        }
    }

    private func confirmClosing(
        _ tabs: [EditorController],
        selectDirtyTabs: Bool = false,
        onDeferredApproval: @escaping () -> Void
    ) -> Bool {
        guard !isSavingBeforeClose else { return false }

        var deferredSaves: [EditorController] = []
        for tab in tabs where tab.document.isDirty {
            if selectDirtyTabs,
               let pane = workspace.panes.first(where: { $0.tabs.contains(where: { $0 === tab }) }),
               let index = pane.tabs.firstIndex(where: { $0 === tab })
            {
                workspace.selectTab(at: index, inPane: pane.id)
            }

            switch dirtyCloseDecision?(tab) ?? promptToSave(tab) {
            case .save:
                if workspace.config.formatOnSave && tab.fileURL != nil {
                    deferredSaves.append(tab)
                } else if !performSave(for: tab) {
                    return false
                }
            case .discard:
                continue
            case .cancel:
                return false
            }
        }

        guard !deferredSaves.isEmpty else { return true }
        isSavingBeforeClose = true
        let initialRopes = Dictionary(uniqueKeysWithValues: tabs.map { (ObjectIdentifier($0), $0.document.rope) })
        Task { [weak self] in
            guard let self else { return }
            defer { self.isSavingBeforeClose = false }

            var approvedRopes = initialRopes
            for tab in deferredSaves {
                let id = ObjectIdentifier(tab)
                guard tab.document.rope == approvedRopes[id] else { return }
                do {
                    guard try await self.workspace.saveDocument(tab), !tab.document.isDirty else { return }
                } catch {
                    self.presentErrorAlert(title: "Unable to Save File", error: error)
                    return
                }
                approvedRopes[id] = tab.document.rope
            }

            guard tabs.allSatisfy({ $0.document.rope == approvedRopes[ObjectIdentifier($0)] }) else { return }
            onDeferredApproval()
        }
        return false
    }

    private func promptToSave(_ tab: EditorController) -> DirtyCloseDecision {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Do you want to save the changes made to “\(tab.displayTitle)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don’t Save")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .save
        case .alertSecondButtonReturn:
            return .discard
        default:
            return .cancel
        }
    }

    @discardableResult
    private func performSave(for tab: EditorController) -> Bool {
        if tab.fileURL == nil {
            return performSaveAs(for: tab)
        }
        do {
            let beforeSave = tab.document.rope
            let saved = try workspace.writeDocument(tab)
            if tab.document.rope != beforeSave {
                splitContainerViewController.reloadAllPaneEditorViews()
            }
            return saved
        } catch {
            presentErrorAlert(title: "Unable to Save File", error: error)
            return false
        }
    }

    @discardableResult
    private func performSaveAs(for tab: EditorController) -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = tab.fileURL?.lastPathComponent ?? "Untitled.txt"
        if let currentDir = tab.fileURL?.deletingLastPathComponent() ?? workspace.rootURL {
            panel.directoryURL = currentDir
        }
        guard panel.runModal() == .OK, let url = panel.url else {
            return false
        }
        do {
            let saved = try workspace.writeDocument(tab, as: url)
            splitContainerViewController.reloadAllPaneEditorViews()
            return saved
        } catch {
            presentErrorAlert(title: "Unable to Save File", error: error)
            return false
        }
    }

    private func recordVisibleScrollPositions() {
        for paneID in splitContainerViewController.orderedPaneIDs() {
            guard let paneVC = splitContainerViewController.paneViewController(for: paneID),
                  paneVC.isViewLoaded,
                  let pane = workspace.pane(for: paneID),
                  pane.tabs.contains(where: { $0 === paneVC.editorView.controller })
            else {
                continue
            }
            let viewport = paneVC.editorView.viewport
            let lineHeight = max(1.0, viewport.metrics.lineHeightPoints)
            let topLine = max(0, Int(floor(max(0, viewport.scrollOffset.y - viewport.topPadding) / lineHeight)))
            let lastLine = paneVC.editorView.controller.document.rope.lineCount - 1
            workspace.setScrollTopLine(min(topLine, lastLine), for: paneVC.editorView.controller)
        }
    }

    private func syncActiveTabUI() {
        dismissIntelligencePopups()
        splitContainerViewController.syncAllPanes()
        syncWindowMetadata()
        scheduleDebouncedSessionSave()
    }

    private func syncWorkspaceUI() {
        if !isReopeningTab && !isRestoringSession { recordVisibleScrollPositions() }
        sidebarContainerViewController.reload(
            projectIndex: workspace.projectIndex,
            gitStatus: workspace.gitStatus,
            theme: workspace.theme,
            workspaceRoot: workspace.rootURL
        )
        terminalPanelController.defaultWorkingDirectory = workspace.rootURL
        terminalPanelController.updateAppearance(theme: workspace.theme, config: workspace.config)
        syncOverlayThemes()
        terminalPanelController.updateDiagnostics(
            workspace.diagnosticsByURL,
            workspaceRoot: workspace.rootURL
        )
        splitContainerViewController.syncAllPanes()
        syncWindowMetadata()
        scheduleDebouncedSessionSave()
    }

    private func syncOverlayThemes() {
        let theme = workspace.theme
        guard appliedOverlayTheme != theme else { return }
        defer { appliedOverlayTheme = theme }
        guard appliedOverlayTheme != nil else { return }
        if quickOpenController.window?.isVisible == true {
            quickOpenController.applyTheme(theme)
        }
        if completionPopupController.isVisible {
            completionPopupController.applyTheme(theme)
        }
        if hoverPopoverController.isShown {
            hoverPopoverController.applyTheme(theme)
        }
        commandPaletteController?.applyTheme(theme)
        symbolPaletteController?.applyTheme(theme)
        codeActionPopoverController?.applyTheme(theme)
        renameSymbolPopoverController?.applyTheme(theme)
        referencesPaletteController?.applyTheme(theme)
        goToLineController?.applyTheme(theme)
    }

    private func scheduleDebouncedSessionSave() {
        guard !isInitializing, !isRestoringSession else { return }
        pendingSessionSaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.saveWorkspaceSessionNow()
        }
        pendingSessionSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
    }

    private func updateWelcomeVisibility() {
        if !suppressWelcomeView && isPristineEmpty {
            guard welcomeViewController == nil else { return }
            let welcome = WelcomeViewController(recentWorkspacesStore: recentWorkspacesStore)
            welcome.onOpenFolder = { [weak self] in self?.chooseDocument(canChooseFiles: false) }
            welcome.onNewFile = { [weak self] in
                self?.suppressWelcomeView = true
                self?.activePaneViewController?.focusEditor()
            }
            welcome.onOpenSettings = { [weak self] in self?.executeCommand(id: "app.settings") }
            welcome.onOpenRecentWorkspace = { [weak self] in self?.openWorkspaceFolder(at: $0) }
            welcome.onClearRecent = { [weak self] in self?.clearRecentWorkspaces() }
            welcomeViewController = welcome
            editorAreaController.addChild(welcome)
            let host = editorAreaController.view
            host.addSubview(welcome.view)
            welcome.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                welcome.view.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor),
                welcome.view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                welcome.view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                welcome.view.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -StatusBarView.height),
            ])
        } else if let welcome = welcomeViewController {
            let restoreEditorFocus = (window?.firstResponder as? NSView)?.isDescendant(of: welcome.view) == true
            welcome.view.removeFromSuperview()
            welcome.removeFromParent()
            welcomeViewController = nil
            if restoreEditorFocus {
                activePaneViewController?.focusEditor()
            }
        }
    }

    private func clearRecentWorkspaces() {
        if let onRequestClearRecentWorkspaces {
            onRequestClearRecentWorkspaces()
        } else {
            do {
                try recentWorkspacesStore.clear()
                welcomeViewController?.reloadRecentWorkspaces()
            } catch {
                presentErrorAlert(title: "Unable to Clear Recent Workspaces", error: error)
            }
        }
    }

    private func syncWindowMetadata() {
        updateWelcomeVisibility()
        if let binaryFileNotice {
            statusBarView.fileLabel.stringValue = binaryFileNotice
        }
        let active = workspace.activeEditor
        guard let window else { return }

        if let folderName = workspace.rootURL?.lastPathComponent {
            window.title = "\(active.displayTitle) · \(folderName)"
        } else {
            window.title = active.displayTitle
        }
        window.isDocumentEdited = workspace.allEditors.contains { $0.document.isDirty }
        window.representedURL = active.fileURL ?? workspace.rootURL

        let appearanceName: NSAppearance.Name = workspace.theme.isDark ? .darkAqua : .aqua
        if window.appearance?.name != appearanceName {
            window.appearance = NSAppearance(named: appearanceName)
        }
        let bg = workspace.theme.background
        window.backgroundColor = NSColor(
            srgbRed: CGFloat(bg.r),
            green: CGFloat(bg.g),
            blue: CGFloat(bg.b),
            alpha: CGFloat(bg.a)
        )
    }

    private func dismissIntelligencePopups() {
        gitHunkPopover.dismiss()
        dismissSignatureHelp()
        completionGeneration &+= 1
        hoverGeneration &+= 1
        pendingDocumentSymbols?.task.cancel()
        pendingDocumentSymbols = nil
        codeActionGeneration &+= 1
        renameGeneration &+= 1
        referencesGeneration &+= 1
        pendingRenameContext = nil
        completionPopupController.dismiss()
        hoverPopoverController.dismiss()
        codeActionPopoverController?.dismiss()
        renameSymbolPopoverController?.dismiss()
    }

    private func performRename(to newName: String) {
        guard let context = pendingRenameContext else { return }
        pendingRenameContext = nil
        let manager = workspace.lspManager
        renameGeneration &+= 1
        let generation = renameGeneration

        Task { [weak self] in
            let edit = await manager.rename(
                for: context.url,
                line: context.position.line,
                character: context.position.character,
                newName: newName
            )
            await MainActor.run {
                guard let self, self.renameGeneration == generation else { return }
                if let edit {
                    self.workspace.applyWorkspaceEdit(edit)
                    self.splitContainerViewController.reloadAllPaneEditorViews()
                    self.syncWindowMetadata()
                }
                self.activePaneViewController?.focusEditor()
            }
        }
    }

    private func handleReferenceSelection(_ location: LSPLocation) {
        guard let targetURL = LSPURI.toFileURL(location.uri) else { return }
        if workspace.activeEditor.fileURL?.standardizedFileURL != targetURL.standardizedFileURL {
            guard openTextFile(at: targetURL) else { return }
        }
        guard let pane = activePaneViewController else { return }
        pane.editorView.reveal(
            line: location.range.start.line,
            character: location.range.start.character
        )
        pane.focusEditor()
    }

    private func openBufferLinePreview(for url: URL, lineIndex: Int) -> String? {
        let standardized = url.standardizedFileURL
        guard let editor = workspace.allEditors.first(where: { $0.fileURL?.standardizedFileURL == standardized }) else {
            return nil
        }
        let rope = editor.document.rope
        guard lineIndex >= 0, lineIndex < rope.lineCount else { return nil }
        return rope.line(at: lineIndex)
    }

    private static func identifierAtPrimaryCaret(in document: TextDocument) -> String {
        let rope = document.rope
        let head = min(max(document.selections.primary.head, 0), rope.byteCount)
        let point = rope.point(forByteOffset: head)
        let lineText = rope.line(at: point.line)
        let bytes = Array(lineText.utf8)
        let col = min(max(point.utf8Column, 0), bytes.count)

        func isIdentByte(_ byte: UInt8) -> Bool {
            (byte >= 65 && byte <= 90)
                || (byte >= 97 && byte <= 122)
                || (byte >= 48 && byte <= 57)
                || byte == 95
        }

        var start = col
        while start > 0 && isIdentByte(bytes[start - 1]) {
            start -= 1
        }
        var end = col
        while end < bytes.count && isIdentByte(bytes[end]) {
            end += 1
        }
        guard start < end else { return "" }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    private static func text(in range: LSPRange, of rope: Rope) -> String? {
        let startPoint = textPoint(for: range.start, in: rope)
        let endPoint = textPoint(for: range.end, in: rope)
        let startOffset = rope.byteOffset(for: startPoint)
        let endOffset = rope.byteOffset(for: endPoint)
        guard startOffset < endOffset, endOffset <= rope.byteCount else {
            return nil
        }
        return rope.slice(byteRange: startOffset..<endOffset)
    }

    private func handleSymbolSelection(_ selection: SymbolPalettePanelController.SelectionResult) {
        switch selection {
        case .documentSymbol(let symbol):
            guard let pane = activePaneViewController else { return }
            pane.editorView.reveal(
                line: symbol.selectionRange.start.line,
                character: symbol.selectionRange.start.character
            )
            pane.focusEditor()
        case .workspaceSymbol(let symbol):
            guard let targetURL = LSPURI.toFileURL(symbol.uri) else { return }
            if workspace.activeEditor.fileURL?.standardizedFileURL != targetURL.standardizedFileURL {
                guard openTextFile(at: targetURL) else { return }
            }
            guard let pane = activePaneViewController else { return }
            pane.editorView.reveal(
                line: symbol.range.start.line,
                character: symbol.range.start.character
            )
            pane.focusEditor()
        }
    }

    private func applyCodeAction(_ action: LSPCodeAction) {
        let activeURL = workspace.activeEditor.fileURL
        if let edit = action.edit {
            workspace.applyWorkspaceEdit(edit)
            splitContainerViewController.reloadAllPaneEditorViews()
            syncWindowMetadata()
        }
        if let commandID = action.commandIdentifier, let url = activeURL {
            let manager = workspace.lspManager
            let args = action.commandArgumentsJSON
            Task {
                await manager.executeCommand(for: url, command: commandID, argumentsJSON: args)
            }
        }
        activePaneViewController?.focusEditor()
    }

    private func requestCompletion() {
        guard let activePane = activePaneViewController else { return }
        let active = workspace.activeEditor
        guard let url = active.fileURL else { return }
        let targetPaneID = activePane.paneID
        let position = Self.lspPosition(forPrimaryCaretIn: active.document)
        let (prefix, _) = CompletionPopupController.identifierPrefix(beforeCaretIn: active.document)
        let manager = workspace.lspManager

        completionGeneration &+= 1
        let generation = completionGeneration

        Task { [weak self] in
            guard let items = try? await manager.completion(for: url, position: position), !items.isEmpty else {
                await MainActor.run {
                    guard let self, self.completionGeneration == generation else { return }
                    self.completionPopupController.dismiss()
                }
                return
            }
            await MainActor.run {
                guard let self,
                      self.completionGeneration == generation,
                      self.workspace.activePaneID == targetPaneID,
                      self.workspace.activeEditor.fileURL?.standardizedFileURL == url.standardizedFileURL,
                      let pane = self.activePaneViewController
                else {
                    return
                }
                let caretScreenRect = pane.editorView.primaryCaretScreenRect()
                self.completionPopupController.present(
                    items: items,
                    prefix: prefix,
                    caretScreenRect: caretScreenRect,
                    parentWindow: self.window,
                    theme: self.workspace.theme
                )
            }
        }
    }

    private func acceptCompletion(_ item: LSPCompletionItem) {
        guard let pane = activePaneViewController else { return }
        let active = workspace.activeEditor
        CompletionPopupController.applyCompletion(item, to: &active.document)
        active.notifyStateChanged()
        if let url = active.fileURL {
            workspace.notifyDocumentChanged(url: url, text: active.document.rope.toString())
        }
        pane.editorView.reloadFromController()
        pane.syncMetadata()
    }

    private func requestHover() {
        guard let activePane = activePaneViewController else { return }
        let active = workspace.activeEditor
        guard let url = active.fileURL else { return }
        let targetPaneID = activePane.paneID
        let position = Self.lspPosition(forPrimaryCaretIn: active.document)
        let manager = workspace.lspManager

        hoverGeneration &+= 1
        let generation = hoverGeneration

        Task { [weak self] in
            guard let hover = try? await manager.hover(for: url, position: position) else {
                await MainActor.run {
                    guard let self, self.hoverGeneration == generation else { return }
                    self.hoverPopoverController.dismiss()
                }
                return
            }
            await MainActor.run {
                guard let self,
                      self.hoverGeneration == generation,
                      self.workspace.activePaneID == targetPaneID,
                      self.workspace.activeEditor.fileURL?.standardizedFileURL == url.standardizedFileURL,
                      let pane = self.activePaneViewController
                else {
                    return
                }
                let anchorRect = pane.editorView.primaryCaretViewRect()
                self.hoverPopoverController.show(
                    hover: hover,
                    relativeTo: anchorRect,
                    of: pane.editorView,
                    theme: self.workspace.theme
                )
            }
        }
    }

    private func requestDefinition() {
        let active = workspace.activeEditor
        guard let url = active.fileURL else { return }
        let position = Self.lspPosition(forPrimaryCaretIn: active.document)
        let manager = workspace.lspManager

        definitionGeneration &+= 1
        let generation = definitionGeneration

        Task { [weak self] in
            guard let locations = try? await manager.definition(for: url, position: position),
                  let first = locations.first,
                  let targetURL = LSPURI.toFileURL(first.uri)
            else {
                return
            }
            await MainActor.run {
                guard let self, self.definitionGeneration == generation else { return }
                self.dismissIntelligencePopups()
                if self.workspace.activeEditor.fileURL?.standardizedFileURL != targetURL.standardizedFileURL {
                    guard self.openTextFile(at: targetURL) else { return }
                }
                guard let pane = self.activePaneViewController else { return }
                let rope = self.workspace.activeEditor.document.rope
                let targetPoint = Self.textPoint(for: first.range.start, in: rope)
                pane.editorView.reveal(point: targetPoint, in: rope)
                pane.focusEditor()
            }
        }
    }

    private static func lspPosition(forPrimaryCaretIn document: TextDocument) -> LSPPosition {
        WorkspaceController.lspPosition(forByteOffset: document.selections.primary.head, in: document.rope)
    }

    private static func textPoint(for position: LSPPosition, in rope: Rope) -> TextPoint {
        rope.point(forByteOffset: WorkspaceController.byteOffset(for: position, in: rope))
    }

    public func showLineDiagnosticsAtCaret() {
        guard let pane = activePaneViewController else { return }
        let rope = pane.editorView.controller.document.rope
        let head = min(max(pane.editorView.controller.document.selections.primary.head, 0), rope.byteCount)
        let line = rope.point(forByteOffset: head).line
        showLineDiagnostics(in: pane, line: line)
    }

    public func showLineDiagnostics(in pane: EditorPaneViewController, line: Int) {
        let lineDiagnostics = pane.editorView.diagnostics(onLine: line)
        guard !lineDiagnostics.isEmpty else { return }
        let formatted = Self.formatLineDiagnostics(lineDiagnostics)
        let anchorRect = pane.editorView.inlineDiagnosticRect(forLine: line) ?? pane.editorView.primaryCaretViewRect()
        let hover = LSPHover(
            contents: LSPMarkupContent(kind: "plaintext", value: formatted),
            range: lineDiagnostics.first?.range
        )
        hoverPopoverController.show(
            hover: hover,
            relativeTo: anchorRect,
            of: pane.editorView,
            theme: workspace.theme
        )
    }

    static func formatLineDiagnostics(_ diagnostics: [LSPDiagnostic]) -> String {
        diagnostics.map { diag in
            let severityLabel: String
            switch diag.severity ?? .warning {
            case .error: severityLabel = "Error"
            case .warning: severityLabel = "Warning"
            case .information: severityLabel = "Info"
            case .hint: severityLabel = "Hint"
            }
            if let source = diag.source, !source.isEmpty {
                return "[\(severityLabel) (\(source))] \(diag.message)"
            }
            return "[\(severityLabel)] \(diag.message)"
        }.joined(separator: "\n\n")
    }

    private func jumpToDiagnostic(forward: Bool) {
        guard let pane = activePaneViewController,
              let target = workspace.jumpToDiagnostic(in: pane.editorView, forward: forward)
        else { return }
        dismissIntelligencePopups()
        pane.focusEditor()

        let lineDiagnostics = pane.editorView.diagnostics(onLine: target.range.start.line)
        let messageText = lineDiagnostics.isEmpty
            ? target.message
            : Self.formatLineDiagnostics(lineDiagnostics)
        let hover = LSPHover(
            contents: LSPMarkupContent(kind: "plaintext", value: messageText),
            range: target.range
        )
        hoverPopoverController.show(
            hover: hover,
            relativeTo: pane.editorView.primaryCaretViewRect(),
            of: pane.editorView,
            theme: workspace.theme
        )
    }

    private func presentErrorAlert(title: String, error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}

extension EditorWindowController: NSToolbarDelegate {
    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace]
    }

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace]
    }

    public func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        nil
    }
}
