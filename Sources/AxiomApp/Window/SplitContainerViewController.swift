import AppKit
import Foundation

public indirect enum EditorSplitNode: Sendable, Equatable {
    case leaf(paneID: UUID)
    case split(
        id: UUID,
        orientation: NSUserInterfaceLayoutOrientation,
        first: EditorSplitNode,
        second: EditorSplitNode
    )

    public func orderedPaneIDs() -> [UUID] {
        switch self {
        case .leaf(let paneID):
            return [paneID]
        case .split(_, _, let first, let second):
            return first.orderedPaneIDs() + second.orderedPaneIDs()
        }
    }

    func splittingLeaf(
        paneID: UUID,
        newPaneID: UUID,
        orientation: NSUserInterfaceLayoutOrientation
    ) -> (node: EditorSplitNode, didSplit: Bool) {
        switch self {
        case .leaf(let id):
            if id == paneID {
                let split = EditorSplitNode.split(
                    id: UUID(),
                    orientation: orientation,
                    first: .leaf(paneID: id),
                    second: .leaf(paneID: newPaneID)
                )
                return (split, true)
            }
            return (self, false)

        case .split(let id, let nodeOrientation, let first, let second):
            let firstResult = first.splittingLeaf(
                paneID: paneID,
                newPaneID: newPaneID,
                orientation: orientation
            )
            if firstResult.didSplit {
                return (
                    .split(id: id, orientation: nodeOrientation, first: firstResult.node, second: second),
                    true
                )
            }
            let secondResult = second.splittingLeaf(
                paneID: paneID,
                newPaneID: newPaneID,
                orientation: orientation
            )
            if secondResult.didSplit {
                return (
                    .split(id: id, orientation: nodeOrientation, first: first, second: secondResult.node),
                    true
                )
            }
            return (self, false)
        }
    }

    // Removing a leaf collapses its immediate parent split node into the surviving sibling.
    func removingLeaf(paneID: UUID) -> (node: EditorSplitNode?, didRemove: Bool) {
        switch self {
        case .leaf(let id):
            if id == paneID {
                return (nil, true)
            }
            return (self, false)

        case .split(let id, let orientation, let first, let second):
            let firstResult = first.removingLeaf(paneID: paneID)
            if firstResult.didRemove {
                guard let remainingFirst = firstResult.node else {
                    return (second, true)
                }
                return (.split(id: id, orientation: orientation, first: remainingFirst, second: second), true)
            }

            let secondResult = second.removingLeaf(paneID: paneID)
            if secondResult.didRemove {
                guard let remainingSecond = secondResult.node else {
                    return (first, true)
                }
                return (.split(id: id, orientation: orientation, first: first, second: remainingSecond), true)
            }

            return (self, false)
        }
    }
}

@MainActor
public final class SplitContainerViewController: NSViewController {
    private static let minimumPaneThickness: CGFloat = 140.0

    private final class PaneSplitController: NSSplitViewController {
        var pendingRatio: Double?

        var availableThickness: CGFloat {
            let extent = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
            return extent - splitView.dividerThickness
        }

        var liveRatio: Double? {
            guard pendingRatio == nil, availableThickness > 0,
                  let first = splitView.arrangedSubviews.first else { return nil }
            let size = splitView.isVertical ? first.frame.width : first.frame.height
            guard size > 0, size < availableThickness else { return nil }
            return size / availableThickness
        }

        func applyPendingRatio() {
            guard let ratio = pendingRatio,
                  availableThickness >= 2 * SplitContainerViewController.minimumPaneThickness else { return }
            let minimum = splitView.minPossiblePositionOfDivider(at: 0)
            let maximum = splitView.maxPossiblePositionOfDivider(at: 0)
            guard maximum > minimum else { return }
            pendingRatio = nil
            splitView.setPosition(min(max(availableThickness * ratio, minimum), maximum), ofDividerAt: 0)
        }
    }

    public let workspace: WorkspaceController
    public private(set) var rootNode: EditorSplitNode
    public var onConfigurePane: ((EditorPaneViewController) -> Void)? {
        didSet {
            guard let onConfigurePane else { return }
            for paneController in paneControllers.values {
                onConfigurePane(paneController)
            }
        }
    }

    private var paneControllers: [UUID: EditorPaneViewController] = [:]
    private var splitControllers: [UUID: PaneSplitController] = [:]
    private var mountedRootController: NSViewController?

    public init(
        workspace: WorkspaceController,
        onConfigurePane: ((EditorPaneViewController) -> Void)? = nil
    ) {
        self.workspace = workspace
        self.rootNode = .leaf(paneID: workspace.activePaneID)
        self.onConfigurePane = onConfigurePane
        super.init(nibName: nil, bundle: nil)
        _ = obtainPaneController(for: workspace.activePaneID)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 600))
        self.view = container
        rebuildHierarchy()
    }

    public override func viewDidLayout() {
        super.viewDidLayout()
        applyDividerRatios(in: rootNode)
    }

    private func applyDividerRatios(in node: EditorSplitNode) {
        guard case .split(let id, _, let first, let second) = node,
              let controller = splitControllers[id] else { return }
        controller.applyPendingRatio()
        controller.view.layoutSubtreeIfNeeded()
        applyDividerRatios(in: first)
        applyDividerRatios(in: second)
    }

    public func splitLeaf(
        paneID: UUID,
        newPaneID: UUID,
        orientation: NSUserInterfaceLayoutOrientation
    ) {
        let result = rootNode.splittingLeaf(
            paneID: paneID,
            newPaneID: newPaneID,
            orientation: orientation
        )
        guard result.didSplit else { return }
        recordDividerRatios()
        rootNode = result.node
        _ = obtainPaneController(for: newPaneID)
        if isViewLoaded {
            rebuildHierarchy()
        }
    }

    @discardableResult
    public func removeLeaf(paneID: UUID) -> Bool {
        if case .leaf = rootNode {
            return false
        }
        let result = rootNode.removingLeaf(paneID: paneID)
        guard result.didRemove, let collapsed = result.node else {
            return false
        }
        recordDividerRatios()
        rootNode = collapsed
        if let removed = paneControllers.removeValue(forKey: paneID) {
            removed.view.removeFromSuperview()
            removed.removeFromParent()
        }
        if isViewLoaded {
            rebuildHierarchy()
        }
        return true
    }

    func recordDividerRatios() {
        for (id, controller) in splitControllers {
            if let ratio = controller.liveRatio {
                workspace.recordSplitRatio(ratio, for: id)
            }
        }
    }

    func setTree(_ tree: EditorSplitNode, restoring: Bool = false) {
        guard tree != rootNode else { return }
        if !restoring { recordDividerRatios() }
        rootNode = tree
        let retained = Set(tree.orderedPaneIDs())
        paneControllers = paneControllers.filter { retained.contains($0.key) }
        if isViewLoaded { rebuildHierarchy() }
    }

    public func paneViewController(for paneID: UUID) -> EditorPaneViewController? {
        paneControllers[paneID]
    }

    public func orderedPaneIDs() -> [UUID] {
        rootNode.orderedPaneIDs()
    }

    public func syncAllPanes() {
        for paneID in orderedPaneIDs() {
            paneControllers[paneID]?.syncFromWorkspace()
        }
    }

    public func reloadAllPaneEditorViews() {
        for paneID in orderedPaneIDs() {
            paneControllers[paneID]?.reloadAllEditorViews()
        }
    }

    private func obtainPaneController(for paneID: UUID) -> EditorPaneViewController {
        if let existing = paneControllers[paneID] {
            return existing
        }
        let created = EditorPaneViewController(paneID: paneID, workspace: workspace)
        paneControllers[paneID] = created
        onConfigurePane?(created)
        return created
    }

    private func rebuildHierarchy() {
        // Detach split containers while retaining EditorPaneViewController instances so Metal layers survive splits.
        if let existingRoot = mountedRootController {
            detachSplitHierarchy(existingRoot)
            existingRoot.view.removeFromSuperview()
            existingRoot.removeFromParent()
            mountedRootController = nil
        }

        splitControllers.removeAll(keepingCapacity: true)
        let newRoot = buildViewController(for: rootNode)
        addChild(newRoot)
        let rootView = newRoot.view
        rootView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootView)

        NSLayoutConstraint.activate([
            rootView.topAnchor.constraint(equalTo: view.topAnchor),
            rootView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rootView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rootView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        mountedRootController = newRoot
        view.needsLayout = true
        syncAllPanes()
    }

    private func detachSplitHierarchy(_ controller: NSViewController) {
        if let splitVC = controller as? NSSplitViewController {
            let items = splitVC.splitViewItems
            for item in items {
                let child = item.viewController
                splitVC.removeSplitViewItem(item)
                detachSplitHierarchy(child)
            }
        }
        controller.view.removeFromSuperview()
        if controller.parent != nil {
            controller.removeFromParent()
        }
    }

    private func buildViewController(for node: EditorSplitNode) -> NSViewController {
        switch node {
        case .leaf(let paneID):
            return obtainPaneController(for: paneID)

        case .split(let id, let orientation, let first, let second):
            let splitVC = PaneSplitController()
            splitVC.pendingRatio = workspace.splitRatio(for: id) ?? 0.5
            splitControllers[id] = splitVC
            splitVC.splitView.isVertical = (orientation == .vertical)
            splitVC.splitView.dividerStyle = .thin

            let firstVC = buildViewController(for: first)
            let secondVC = buildViewController(for: second)

            let firstItem = NSSplitViewItem(viewController: firstVC)
            firstItem.minimumThickness = Self.minimumPaneThickness
            firstItem.holdingPriority = .defaultLow

            let secondItem = NSSplitViewItem(viewController: secondVC)
            secondItem.minimumThickness = Self.minimumPaneThickness
            secondItem.holdingPriority = .defaultLow

            splitVC.addSplitViewItem(firstItem)
            splitVC.addSplitViewItem(secondItem)
            return splitVC
        }
    }
}
