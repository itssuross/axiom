import AppKit
import AxiomFS
import AxiomRender

@MainActor
public final class SidebarContainerViewController: NSViewController {
    public enum Mode: Int, Sendable, Equatable {
        case explorer = 0
        case search = 1
        case sourceControl = 2
    }

    private static let modeStripHeight: CGFloat = 28.0

    public let fileTreeViewController: FileTreeSidebarViewController
    public let searchViewController: ProjectSearchSidebarViewController
    public let sourceControlViewController: SourceControlViewController
    public private(set) var mode: Mode = .explorer

    private var currentTheme: EditorTheme = .axiomDark

    private let modeStripView = NSView()
    private let modeControl: NSSegmentedControl
    private let stripSeparator = NSView()
    private let stripRightBorder = NSView()
    private let contentContainer = NSView()

    public init(
        fileTreeViewController: FileTreeSidebarViewController = FileTreeSidebarViewController(),
        searchViewController: ProjectSearchSidebarViewController = ProjectSearchSidebarViewController(),
        sourceControlViewController: SourceControlViewController = SourceControlViewController()
    ) {
        self.fileTreeViewController = fileTreeViewController
        self.searchViewController = searchViewController
        self.sourceControlViewController = sourceControlViewController
        self.modeControl = NSSegmentedControl(
            labels: ["Explorer", "Search", "Git"],
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: FileTreeSidebarViewController.defaultWidth, height: 600))
        container.wantsLayer = true
        self.view = container

        modeStripView.translatesAutoresizingMaskIntoConstraints = false
        modeStripView.wantsLayer = true
        container.addSubview(modeStripView)

        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.segmentStyle = .rounded
        modeControl.controlSize = .small
        modeControl.selectedSegment = Mode.explorer.rawValue
        modeControl.target = self
        modeControl.action = #selector(modeSegmentChanged(_:))
        modeStripView.addSubview(modeControl)

        stripRightBorder.translatesAutoresizingMaskIntoConstraints = false
        stripRightBorder.wantsLayer = true
        modeStripView.addSubview(stripRightBorder)

        stripSeparator.translatesAutoresizingMaskIntoConstraints = false
        stripSeparator.wantsLayer = true
        container.addSubview(stripSeparator)

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(contentContainer)

        addChild(fileTreeViewController)
        addChild(searchViewController)
        addChild(sourceControlViewController)

        let fileTreeView = fileTreeViewController.view
        let searchView = searchViewController.view
        let sourceControlView = sourceControlViewController.view
        fileTreeView.translatesAutoresizingMaskIntoConstraints = false
        searchView.translatesAutoresizingMaskIntoConstraints = false
        sourceControlView.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.addSubview(fileTreeView)
        contentContainer.addSubview(searchView)
        contentContainer.addSubview(sourceControlView)

        NSLayoutConstraint.activate([
            modeStripView.topAnchor.constraint(equalTo: container.topAnchor),
            modeStripView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            modeStripView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            modeStripView.heightAnchor.constraint(equalToConstant: Self.modeStripHeight),

            modeControl.centerYAnchor.constraint(equalTo: modeStripView.centerYAnchor),
            modeControl.leadingAnchor.constraint(equalTo: modeStripView.leadingAnchor, constant: 8),
            modeControl.trailingAnchor.constraint(equalTo: stripRightBorder.leadingAnchor, constant: -8),

            stripRightBorder.topAnchor.constraint(equalTo: modeStripView.topAnchor),
            stripRightBorder.trailingAnchor.constraint(equalTo: modeStripView.trailingAnchor),
            stripRightBorder.bottomAnchor.constraint(equalTo: modeStripView.bottomAnchor),
            stripRightBorder.widthAnchor.constraint(equalToConstant: 1),

            stripSeparator.topAnchor.constraint(equalTo: modeStripView.bottomAnchor),
            stripSeparator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stripSeparator.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stripSeparator.heightAnchor.constraint(equalToConstant: 1),

            contentContainer.topAnchor.constraint(equalTo: stripSeparator.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            fileTreeView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            fileTreeView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            fileTreeView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            fileTreeView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            searchView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            searchView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            searchView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            searchView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            sourceControlView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            sourceControlView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            sourceControlView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            sourceControlView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
        ])

        applyModeVisibility()
        applyTheme(currentTheme)
    }

    public func showExplorer() {
        _ = view
        mode = .explorer
        modeControl.selectedSegment = Mode.explorer.rawValue
        applyModeVisibility()
    }

    public func showSearch(prefill: String? = nil) {
        _ = view
        mode = .search
        modeControl.selectedSegment = Mode.search.rawValue
        applyModeVisibility()
        searchViewController.focusSearchField(prefill: prefill)
    }

    public func showSourceControl() {
        _ = view
        mode = .sourceControl
        modeControl.selectedSegment = Mode.sourceControl.rawValue
        applyModeVisibility()
        sourceControlViewController.refreshStatus()
    }

    public func reload(
        projectIndex: ProjectIndex?,
        gitStatus: GitRepositoryStatus?,
        theme: EditorTheme,
        workspaceRoot: URL? = nil
    ) {
        currentTheme = theme
        _ = view
        applyTheme(theme)
        fileTreeViewController.reload(projectIndex: projectIndex, gitStatus: gitStatus, theme: theme)
        searchViewController.update(projectIndex: projectIndex, theme: theme)
        sourceControlViewController.update(
            repositoryRoot: workspaceRoot ?? projectIndex?.rootURL,
            theme: theme
        )
    }

    @objc private func modeSegmentChanged(_ sender: NSSegmentedControl) {
        switch Mode(rawValue: sender.selectedSegment) {
        case .search:
            showSearch(prefill: nil)
        case .sourceControl:
            showSourceControl()
        case .explorer, .none:
            showExplorer()
        }
    }

    private func applyModeVisibility() {
        fileTreeViewController.view.isHidden = mode != .explorer
        searchViewController.view.isHidden = mode != .search
        sourceControlViewController.view.isHidden = mode != .sourceControl
    }

    private func applyTheme(_ theme: EditorTheme) {
        view.layer?.backgroundColor = Self.nsColor(theme.gutterBackground).cgColor
        modeStripView.layer?.backgroundColor = Self.nsColor(theme.gutterBackground).cgColor
        stripSeparator.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).cgColor
        stripRightBorder.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).cgColor
    }

    private static func nsColor(_ color: RGBAColor) -> NSColor {
        NSColor(
            srgbRed: CGFloat(color.r),
            green: CGFloat(color.g),
            blue: CGFloat(color.b),
            alpha: CGFloat(color.a)
        )
    }
}
