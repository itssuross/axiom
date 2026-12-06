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

    private static let modeStripHeight: CGFloat = 34.0

    public let fileTreeViewController: FileTreeSidebarViewController
    public let searchViewController: ProjectSearchSidebarViewController
    public let sourceControlViewController: SourceControlViewController
    public private(set) var mode: Mode = .explorer

    private var currentTheme: EditorTheme = .axiomDark

    private let modeStripView = NSView()
    private let glassView = NSGlassEffectView(chromeCornerRadius: 14)
    private let modeButtons: [NSButton]
    private let stripSeparator = NSView()
    private let contentContainer = NSView()

    public init(
        fileTreeViewController: FileTreeSidebarViewController = FileTreeSidebarViewController(),
        searchViewController: ProjectSearchSidebarViewController = ProjectSearchSidebarViewController(),
        sourceControlViewController: SourceControlViewController = SourceControlViewController()
    ) {
        self.fileTreeViewController = fileTreeViewController
        self.searchViewController = searchViewController
        self.sourceControlViewController = sourceControlViewController
        self.modeButtons = [
            ("folder", "Explorer"),
            ("magnifyingglass", "Search"),
            ("arrow.triangle.branch", "Git"),
        ].enumerated().map { index, mode in
            let (symbol, label) = mode
            let button = NSButton()
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(label)
            button.toolTip = label
            button.tag = index
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 12
            return button
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        glassView.frame = NSRect(x: 0, y: 0, width: FileTreeSidebarViewController.defaultWidth, height: 600)
        let container = NSView(frame: glassView.bounds)
        container.autoresizingMask = [.width, .height]
        glassView.contentView = container
        self.view = glassView

        modeStripView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(modeStripView)

        let modeControl = NSStackView(views: modeButtons)
        modeControl.distribution = .fillEqually
        modeControl.alignment = .centerY
        modeControl.spacing = 4
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeStripView.addSubview(modeControl)
        for button in modeButtons {
            button.target = self
            button.action = #selector(selectMode(_:))
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }

        stripSeparator.translatesAutoresizingMaskIntoConstraints = false
        stripSeparator.wantsLayer = true
        container.addSubview(stripSeparator)

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.wantsLayer = true
        contentContainer.layer?.masksToBounds = true
        container.addSubview(contentContainer)
        let cornerSafeArea = container.layoutGuide(for: .safeArea(cornerAdaptation: .vertical))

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
            modeStripView.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            modeStripView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            modeStripView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            modeStripView.heightAnchor.constraint(equalToConstant: Self.modeStripHeight),

            modeControl.centerYAnchor.constraint(equalTo: modeStripView.centerYAnchor),
            modeControl.leadingAnchor.constraint(equalTo: modeStripView.leadingAnchor, constant: 8),
            modeControl.trailingAnchor.constraint(equalTo: modeStripView.trailingAnchor, constant: -8),

            stripSeparator.topAnchor.constraint(equalTo: modeStripView.bottomAnchor),
            stripSeparator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stripSeparator.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stripSeparator.heightAnchor.constraint(equalToConstant: 1),

            contentContainer.topAnchor.constraint(equalTo: stripSeparator.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: cornerSafeArea.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: cornerSafeArea.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: cornerSafeArea.bottomAnchor),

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
        applyModeVisibility()
    }

    public func showSearch(prefill: String? = nil) {
        _ = view
        mode = .search
        applyModeVisibility()
        searchViewController.focusSearchField(prefill: prefill)
    }

    public func showSourceControl() {
        _ = view
        mode = .sourceControl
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

    @objc private func selectMode(_ sender: NSButton) {
        switch Mode(rawValue: sender.tag) {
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
        updateModeButtons()
    }

    private func applyTheme(_ theme: EditorTheme) {
        glassView.applyChromeTheme(theme)
        stripSeparator.layer?.backgroundColor = NSColor(themeColor: theme.gutterSeparator)
            .withAlphaComponent(0.55).cgColor
        updateModeButtons()
    }

    private func updateModeButtons() {
        let accent = NSColor(themeColor: currentTheme.uiAccent)
        for button in modeButtons {
            let isSelected = button.tag == mode.rawValue
            button.setAccessibilitySelected(isSelected)
            button.contentTintColor = isSelected ? accent : NSColor(themeColor: currentTheme.foreground)
            button.layer?.backgroundColor = isSelected ? accent.withAlphaComponent(0.16).cgColor : nil
        }
    }
}
