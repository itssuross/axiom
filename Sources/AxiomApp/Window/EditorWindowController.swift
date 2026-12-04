import AppKit
import AxiomCore
import AxiomLSP
import AxiomRender

@MainActor
public final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private static let defaultWindowSize = NSSize(width: 1200, height: 780)

    public let workspace: WorkspaceController
    public let sidebarViewController: FileTreeSidebarViewController
    public let tabBarView: TabBarView
    public let statusBarView: StatusBarView
    public private(set) var editorView: EditorView
    public var onWindowWillClose: ((EditorWindowController) -> Void)?

    public var controller: EditorController {
        workspace.activeEditor
    }

    private let splitViewController: NSSplitViewController
    private let sidebarSplitItem: NSSplitViewItem
    private let editorHostView: NSView
    private var editorViewsByTabID: [ObjectIdentifier: EditorView] = [:]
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
    private let hoverPopoverController = HoverPopoverController()
    private var completionGeneration: UInt64 = 0
    private var hoverGeneration: UInt64 = 0
    private var definitionGeneration: UInt64 = 0
    private var suppressCompletionDismissOnNextSelectionChange = false

    public init(workspace: WorkspaceController = WorkspaceController()) {
        self.workspace = workspace
        let initialRect = NSRect(origin: .zero, size: Self.defaultWindowSize)

        self.sidebarViewController = FileTreeSidebarViewController()
        self.tabBarView = TabBarView(frame: NSRect(x: 0, y: 0, width: initialRect.width, height: TabBarView.height))
        self.statusBarView = StatusBarView(frame: NSRect(x: 0, y: 0, width: initialRect.width, height: StatusBarView.height))
        self.editorHostView = NSView(frame: initialRect)

        let initialEditor = workspace.activeEditor
        let initialEditorView = EditorView(controller: initialEditor, frame: initialRect)
        self.editorView = initialEditorView
        self.editorViewsByTabID[ObjectIdentifier(initialEditor)] = initialEditorView

        let editorAreaController = NSViewController()
        let rightContainer = NSView(frame: initialRect)
        tabBarView.translatesAutoresizingMaskIntoConstraints = false
        editorHostView.translatesAutoresizingMaskIntoConstraints = false
        statusBarView.translatesAutoresizingMaskIntoConstraints = false
        rightContainer.addSubview(tabBarView)
        rightContainer.addSubview(editorHostView)
        rightContainer.addSubview(statusBarView)

        NSLayoutConstraint.activate([
            tabBarView.topAnchor.constraint(equalTo: rightContainer.topAnchor),
            tabBarView.leadingAnchor.constraint(equalTo: rightContainer.leadingAnchor),
            tabBarView.trailingAnchor.constraint(equalTo: rightContainer.trailingAnchor),

            editorHostView.topAnchor.constraint(equalTo: tabBarView.bottomAnchor),
            editorHostView.leadingAnchor.constraint(equalTo: rightContainer.leadingAnchor),
            editorHostView.trailingAnchor.constraint(equalTo: rightContainer.trailingAnchor),
            editorHostView.bottomAnchor.constraint(equalTo: statusBarView.topAnchor),

            statusBarView.leadingAnchor.constraint(equalTo: rightContainer.leadingAnchor),
            statusBarView.trailingAnchor.constraint(equalTo: rightContainer.trailingAnchor),
            statusBarView.bottomAnchor.constraint(equalTo: rightContainer.bottomAnchor),
        ])
        editorAreaController.view = rightContainer

        let splitVC = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(viewController: sidebarViewController)
        sidebarItem.canCollapse = true
        sidebarItem.minimumThickness = FileTreeSidebarViewController.minimumWidth
        sidebarItem.maximumThickness = FileTreeSidebarViewController.maximumWidth
        sidebarItem.holdingPriority = .defaultHigh

        let editorItem = NSSplitViewItem(viewController: editorAreaController)
        editorItem.minimumThickness = 320

        splitVC.addSplitViewItem(sidebarItem)
        splitVC.addSplitViewItem(editorItem)
        self.splitViewController = splitVC
        self.sidebarSplitItem = sidebarItem

        let window = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = splitVC
        window.setContentSize(Self.defaultWindowSize)
        window.titlebarAppearsTransparent = true
        window.tabbingMode = .preferred
        window.minSize = NSSize(width: 640, height: 360)
        window.center()

        super.init(window: window)
        window.delegate = self

        mountEditorView(initialEditorView)
        splitVC.splitView.setPosition(FileTreeSidebarViewController.defaultWidth, ofDividerAt: 0)

        sidebarViewController.onOpenFile = { [weak self] url in
            self?.openFile(at: url)
        }
        tabBarView.onSelectTab = { [weak self] index in
            self?.workspace.selectTab(at: index)
        }
        tabBarView.onCloseTab = { [weak self] index in
            self?.closeTab(at: index)
        }
        workspace.onWorkspaceChanged = { [weak self] in
            self?.syncWorkspaceUI()
        }
        workspace.onActiveTabChanged = { [weak self] in
            self?.syncActiveTabUI()
        }

        syncActiveTabUI()
        syncWorkspaceUI()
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
        do {
            try workspace.openDirectory(url: url)
            if sidebarSplitItem.isCollapsed {
                sidebarSplitItem.isCollapsed = false
            }
        } catch {
            presentErrorAlert(title: "Unable to Open Folder", error: error)
        }
    }

    public func openFile(at url: URL) {
        do {
            try workspace.openFile(url: url)
            editorView.reloadFromController()
            window?.makeFirstResponder(editorView)
        } catch {
            presentErrorAlert(title: "Unable to Open File", error: error)
        }
    }

    public func toggleSidebar() {
        sidebarSplitItem.isCollapsed.toggle()
    }

    public func showQuickOpen() {
        quickOpenController.present(
            relativeTo: window,
            projectIndex: workspace.projectIndex,
            theme: workspace.theme
        )
    }

    public func closeCurrentTab() {
        if workspace.tabs.count == 1 {
            let only = workspace.tabs[0]
            if only.fileURL == nil && !only.document.isDirty && only.document.rope.isEmpty {
                window?.performClose(nil)
                return
            }
        }
        closeTab(at: workspace.activeTabIndex)
    }

    public func closeTab(at index: Int) {
        guard workspace.tabs.indices.contains(index) else { return }
        let tab = workspace.tabs[index]
        guard confirmCloseTab(tab) else { return }
        workspace.closeTab(at: index)
    }

    @objc public func newTab(_ sender: Any?) {
        workspace.newUntitledTab()
        window?.makeFirstResponder(editorView)
    }

    @objc public func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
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

    @objc public func saveDocument(_ sender: Any?) {
        _ = performSave(for: workspace.activeEditor)
    }

    @objc public func saveDocumentAs(_ sender: Any?) {
        _ = performSaveAs(for: workspace.activeEditor)
    }

    @objc public func closeCurrentTab(_ sender: Any?) {
        closeCurrentTab()
    }

    @objc public func undo(_ sender: Any?) {
        guard workspace.activeEditor.document.undo() else { return }
        dismissIntelligencePopups()
        workspace.activeEditor.notifyStateChanged()
        if let url = workspace.activeEditor.fileURL {
            workspace.notifyDocumentChanged(url: url, text: workspace.activeEditor.document.rope.toString())
        }
        editorView.reloadFromController()
    }

    @objc public func redo(_ sender: Any?) {
        guard workspace.activeEditor.document.redo() else { return }
        dismissIntelligencePopups()
        workspace.activeEditor.notifyStateChanged()
        if let url = workspace.activeEditor.fileURL {
            workspace.notifyDocumentChanged(url: url, text: workspace.activeEditor.document.rope.toString())
        }
        editorView.reloadFromController()
    }

    @objc public func triggerCompletion(_ sender: Any?) {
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

    @objc public func toggleSidebar(_ sender: Any?) {
        toggleSidebar()
    }

    @objc public func selectNextTab(_ sender: Any?) {
        workspace.selectNextTab()
    }

    @objc public func selectPreviousTab(_ sender: Any?) {
        workspace.selectPreviousTab()
    }

    @objc public func toggleTheme(_ sender: Any?) {
        workspace.toggleTheme()
        editorView.requestRender()
    }

    @objc public func zoomIn(_ sender: Any?) {
        editorView.zoomIn()
    }

    @objc public func zoomOut(_ sender: Any?) {
        editorView.zoomOut()
    }

    @objc public func resetZoom(_ sender: Any?) {
        editorView.resetZoom()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        for tab in workspace.tabs where tab.document.isDirty {
            if let index = workspace.tabs.firstIndex(where: { $0 === tab }) {
                workspace.selectTab(at: index)
            }
            if !confirmCloseTab(tab) {
                return false
            }
        }
        return true
    }

    public func windowWillClose(_ notification: Notification) {
        dismissIntelligencePopups()
        quickOpenController.close()
        workspace.shutdownLSP()
        onWindowWillClose?(self)
    }

    private func confirmCloseTab(_ tab: EditorController) -> Bool {
        guard tab.document.isDirty else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Do you want to save the changes made to “\(tab.displayTitle)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don’t Save")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return performSave(for: tab)
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    @discardableResult
    private func performSave(for tab: EditorController) -> Bool {
        if tab.fileURL == nil {
            return performSaveAs(for: tab)
        }
        do {
            try tab.save()
            if let url = tab.fileURL {
                workspace.notifyDocumentSaved(url: url, text: tab.document.rope.toString())
            }
            return true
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
        let previousURL = tab.fileURL
        do {
            try tab.saveAs(url: url)
            if let previousURL, previousURL.standardizedFileURL != url.standardizedFileURL {
                workspace.notifyDocumentClosed(url: previousURL)
            }
            let text = tab.document.rope.toString()
            workspace.notifyDocumentOpened(url: url, language: tab.language, text: text)
            workspace.notifyDocumentSaved(url: url, text: text)
            return true
        } catch {
            presentErrorAlert(title: "Unable to Save File", error: error)
            return false
        }
    }

    private func syncActiveTabUI() {
        dismissIntelligencePopups()

        let liveIDs = Set(workspace.tabs.map(ObjectIdentifier.init))
        editorViewsByTabID = editorViewsByTabID.filter { liveIDs.contains($0.key) }

        for tab in workspace.tabs {
            tab.onStateChanged = { [weak self] in
                self?.syncWindowMetadata()
            }
        }

        let active = workspace.activeEditor
        let activeID = ObjectIdentifier(active)
        let targetView: EditorView
        if let cached = editorViewsByTabID[activeID] {
            targetView = cached
        } else {
            let created = EditorView(controller: active, frame: editorHostView.bounds)
            editorViewsByTabID[activeID] = created
            targetView = created
        }

        wireEditorViewCallbacks(targetView)

        if editorView !== targetView {
            editorView.removeFromSuperview()
            editorView = targetView
            mountEditorView(targetView)
            window?.makeFirstResponder(targetView)
        }

        editorView.diagnostics = activeDiagnostics()
        editorView.requestRender()
        syncWindowMetadata()
    }

    private func syncWorkspaceUI() {
        for tab in workspace.tabs {
            tab.onStateChanged = { [weak self] in
                self?.syncWindowMetadata()
            }
        }
        sidebarViewController.reload(projectIndex: workspace.projectIndex, theme: workspace.theme)
        syncWindowMetadata()
    }

    private func mountEditorView(_ view: EditorView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        editorHostView.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: editorHostView.topAnchor),
            view.leadingAnchor.constraint(equalTo: editorHostView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: editorHostView.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: editorHostView.bottomAnchor),
        ])
    }

    private func syncWindowMetadata() {
        let active = workspace.activeEditor
        let diagnostics = activeDiagnostics()
        editorView.diagnostics = diagnostics
        tabBarView.update(tabs: workspace.tabs, activeIndex: workspace.activeTabIndex, theme: workspace.theme)
        statusBarView.update(controller: active, diagnostics: diagnostics)
        guard let window else { return }

        if let folderName = workspace.rootURL?.lastPathComponent {
            window.title = "\(active.displayTitle) — \(folderName)"
        } else {
            window.title = active.displayTitle
        }
        window.isDocumentEdited = workspace.tabs.contains { $0.document.isDirty }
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

    private func wireEditorViewCallbacks(_ view: EditorView) {
        view.onSelectionChanged = { [weak self] in
            guard let self else { return }
            self.hoverPopoverController.dismiss()
            if self.suppressCompletionDismissOnNextSelectionChange {
                self.suppressCompletionDismissOnNextSelectionChange = false
            } else if self.completionPopupController.isVisible {
                self.completionPopupController.dismiss()
            }
            self.statusBarView.update(
                controller: self.workspace.activeEditor,
                diagnostics: self.activeDiagnostics()
            )
        }

        view.onTextEdited = { [weak self] in
            guard let self else { return }
            let active = self.workspace.activeEditor
            if let url = active.fileURL {
                self.workspace.notifyDocumentChanged(url: url, text: active.document.rope.toString())
            }
            self.hoverPopoverController.dismiss()
            if self.completionPopupController.isVisible {
                self.suppressCompletionDismissOnNextSelectionChange = true
                let (prefix, _) = CompletionPopupController.identifierPrefix(beforeCaretIn: active.document)
                self.completionPopupController.updateFilter(prefix: prefix)
            }
        }

        view.onRequestCompletion = { [weak self] in
            self?.requestCompletion()
        }

        view.onRequestHover = { [weak self] in
            self?.requestHover()
        }

        view.onRequestDefinition = { [weak self] in
            self?.requestDefinition()
        }

        view.onKeyEventInterceptor = { [weak self] event in
            guard let self else { return false }
            if self.completionPopupController.isVisible {
                switch event.keyCode {
                case 126: // Up arrow
                    self.completionPopupController.moveSelectionUp()
                    return true
                case 125: // Down arrow
                    self.completionPopupController.moveSelectionDown()
                    return true
                case 36, 76, 48: // Return, Enter, Tab
                    return self.completionPopupController.acceptSelectedItem()
                case 53: // Escape
                    self.completionPopupController.dismiss()
                    return true
                default:
                    return false
                }
            }
            if self.hoverPopoverController.isShown && event.keyCode == 53 {
                self.hoverPopoverController.dismiss()
                return true
            }
            return false
        }
    }

    private func activeDiagnostics() -> [LSPDiagnostic] {
        guard let url = workspace.activeEditor.fileURL else { return [] }
        return workspace.diagnostics(for: url)
    }

    private func dismissIntelligencePopups() {
        completionGeneration &+= 1
        hoverGeneration &+= 1
        completionPopupController.dismiss()
        hoverPopoverController.dismiss()
    }

    private func requestCompletion() {
        let active = workspace.activeEditor
        guard let url = active.fileURL else { return }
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
                      self.workspace.activeEditor.fileURL?.standardizedFileURL == url.standardizedFileURL
                else {
                    return
                }
                let caretScreenRect = self.editorView.primaryCaretScreenRect()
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
        let active = workspace.activeEditor
        CompletionPopupController.applyCompletion(item, to: &active.document)
        active.notifyStateChanged()
        if let url = active.fileURL {
            workspace.notifyDocumentChanged(url: url, text: active.document.rope.toString())
        }
        editorView.reloadFromController()
        statusBarView.update(controller: active, diagnostics: activeDiagnostics())
    }

    private func requestHover() {
        let active = workspace.activeEditor
        guard let url = active.fileURL else { return }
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
                      self.workspace.activeEditor.fileURL?.standardizedFileURL == url.standardizedFileURL
                else {
                    return
                }
                let anchorRect = self.editorView.primaryCaretViewRect()
                self.hoverPopoverController.show(
                    hover: hover,
                    relativeTo: anchorRect,
                    of: self.editorView,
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
                    self.openFile(at: targetURL)
                }
                let rope = self.workspace.activeEditor.document.rope
                let targetPoint = Self.textPoint(for: first.range.start, in: rope)
                self.editorView.reveal(point: targetPoint, in: rope)
                self.window?.makeFirstResponder(self.editorView)
            }
        }
    }

    private static func lspPosition(forPrimaryCaretIn document: TextDocument) -> LSPPosition {
        let rope = document.rope
        let head = min(max(document.selections.primary.head, 0), rope.byteCount)
        let point = rope.point(forByteOffset: head)
        let lineText = rope.line(at: point.line)
        let prefixBytes = min(point.utf8Column, lineText.utf8.count)
        let utf16Col = String(decoding: lineText.utf8.prefix(prefixBytes), as: UTF8.self).utf16.count
        return LSPPosition(line: point.line, character: utf16Col)
    }

    private static func textPoint(for position: LSPPosition, in rope: Rope) -> TextPoint {
        let lineCount = max(1, rope.lineCount)
        let line = max(0, min(lineCount - 1, position.line))
        let lineText = rope.line(at: line)
        let targetUTF16 = max(0, position.character)
        var utf16Count = 0
        var utf8Offset = 0
        for scalar in lineText.unicodeScalars {
            if utf16Count >= targetUTF16 {
                break
            }
            utf16Count += scalar.utf16.count
            utf8Offset += scalar.utf8.count
        }
        return TextPoint(line: line, utf8Column: utf8Offset)
    }

    private func jumpToDiagnostic(forward: Bool) {
        let sorted = activeDiagnostics().sorted { lhs, rhs in
            if lhs.range.start.line != rhs.range.start.line {
                return lhs.range.start.line < rhs.range.start.line
            }
            return lhs.range.start.character < rhs.range.start.character
        }
        guard !sorted.isEmpty else { return }

        let active = workspace.activeEditor
        let current = Self.lspPosition(forPrimaryCaretIn: active.document)
        let target: LSPDiagnostic
        if forward {
            target = sorted.first { diag in
                diag.range.start.line > current.line
                    || (diag.range.start.line == current.line && diag.range.start.character > current.character)
            } ?? sorted[0]
        } else {
            target = sorted.last { diag in
                diag.range.start.line < current.line
                    || (diag.range.start.line == current.line && diag.range.start.character < current.character)
            } ?? sorted[sorted.count - 1]
        }

        dismissIntelligencePopups()
        let rope = active.document.rope
        let targetPoint = Self.textPoint(for: target.range.start, in: rope)
        editorView.reveal(point: targetPoint, in: rope)
        window?.makeFirstResponder(editorView)

        let hover = LSPHover(
            contents: LSPMarkupContent(kind: "plaintext", value: target.message),
            range: target.range
        )
        hoverPopoverController.show(
            hover: hover,
            relativeTo: editorView.primaryCaretViewRect(),
            of: editorView,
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
