import AppKit
import AxiomCore
import AxiomFS
import AxiomLSP
import AxiomRender
import Foundation

@MainActor
public final class EditorPaneViewController: NSViewController {
    public let paneID: UUID
    public let workspace: WorkspaceController
    public let tabBarView: TabBarView
    public private(set) var editorView: EditorView
    public let statusBarView: StatusBarView

    public var onRequestFocus: ((UUID) -> Void)?
    public var onCloseTab: ((UUID, Int) -> Void)?
    public var onSelectionChanged: ((EditorPaneViewController) -> Void)?
    public var onTextEdited: ((EditorPaneViewController) -> Void)?
    public var onRequestCompletion: ((EditorPaneViewController) -> Void)?
    public var onRequestHover: ((EditorPaneViewController) -> Void)?
    public var onRequestDefinition: ((EditorPaneViewController) -> Void)?
    public var onKeyEventInterceptor: ((EditorPaneViewController, NSEvent) -> Bool)?
    public var onEditorStateChanged: ((EditorPaneViewController) -> Void)?

    private let editorHostView = NSView()
    private var editorViewsByTabID: [ObjectIdentifier: EditorView] = [:]

    public init(paneID: UUID, workspace: WorkspaceController) {
        self.paneID = paneID
        self.workspace = workspace
        self.tabBarView = TabBarView()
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
        self.view = container

        tabBarView.translatesAutoresizingMaskIntoConstraints = false
        editorHostView.translatesAutoresizingMaskIntoConstraints = false
        statusBarView.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(tabBarView)
        container.addSubview(editorHostView)
        container.addSubview(statusBarView)

        NSLayoutConstraint.activate([
            tabBarView.topAnchor.constraint(equalTo: container.topAnchor),
            tabBarView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            tabBarView.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            editorHostView.topAnchor.constraint(equalTo: tabBarView.bottomAnchor),
            editorHostView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            editorHostView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            editorHostView.bottomAnchor.constraint(equalTo: statusBarView.topAnchor),

            statusBarView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            statusBarView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            statusBarView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        tabBarView.onSelectTab = { [weak self] index in
            guard let self else { return }
            self.onRequestFocus?(self.paneID)
            self.workspace.selectTab(at: index, inPane: self.paneID)
            self.focusEditor()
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
                self.onEditorStateChanged?(self)
            }
        }

        let active = pane.activeEditor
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
        }

        syncMetadata()
        editorView.requestRender()
    }

    public func syncMetadata() {
        guard let pane = workspace.pane(for: paneID) else { return }
        let active = pane.activeEditor
        let diagnostics = active.fileURL.map { workspace.diagnostics(for: $0) } ?? []
        let gitLineStatuses = active.fileURL.map { workspace.gitLineStatuses(for: $0) } ?? [:]

        editorView.diagnostics = diagnostics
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
            diagnostics: diagnostics,
            branchName: workspace.gitStatus?.branchName
        )
    }

    public func reloadAllEditorViews() {
        for view in editorViewsByTabID.values {
            view.reloadFromController()
        }
        syncMetadata()
    }

    public func focusEditor() {
        view.window?.makeFirstResponder(editorView)
    }

    private func mountEditorView(_ target: EditorView) {
        target.translatesAutoresizingMaskIntoConstraints = false
        editorHostView.addSubview(target)
        NSLayoutConstraint.activate([
            target.topAnchor.constraint(equalTo: editorHostView.topAnchor),
            target.leadingAnchor.constraint(equalTo: editorHostView.leadingAnchor),
            target.trailingAnchor.constraint(equalTo: editorHostView.trailingAnchor),
            target.bottomAnchor.constraint(equalTo: editorHostView.bottomAnchor),
        ])
    }

    private func wireEditorViewCallbacks(_ target: EditorView) {
        target.onDidBecomeFirstResponder = { [weak self] in
            guard let self else { return }
            self.onRequestFocus?(self.paneID)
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
        target.onKeyEventInterceptor = { [weak self] event in
            guard let self else { return false }
            return self.onKeyEventInterceptor?(self, event) ?? false
        }
    }
}
