import AppKit
import AxiomCore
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
        workspace.activeEditor.notifyStateChanged()
        editorView.reloadFromController()
    }

    @objc public func redo(_ sender: Any?) {
        guard workspace.activeEditor.document.redo() else { return }
        workspace.activeEditor.notifyStateChanged()
        editorView.reloadFromController()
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
        quickOpenController.close()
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
        do {
            try tab.saveAs(url: url)
            return true
        } catch {
            presentErrorAlert(title: "Unable to Save File", error: error)
            return false
        }
    }

    private func syncActiveTabUI() {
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

        targetView.onSelectionChanged = { [weak self] in
            guard let self else { return }
            self.statusBarView.update(controller: self.workspace.activeEditor)
        }

        if editorView !== targetView {
            editorView.removeFromSuperview()
            editorView = targetView
            mountEditorView(targetView)
            window?.makeFirstResponder(targetView)
        }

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
        tabBarView.update(tabs: workspace.tabs, activeIndex: workspace.activeTabIndex, theme: workspace.theme)
        statusBarView.update(controller: active)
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

    private func presentErrorAlert(title: String, error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}
