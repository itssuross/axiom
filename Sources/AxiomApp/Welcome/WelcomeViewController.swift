import AppKit
import AxiomCore

@MainActor
public final class WelcomeViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    public var onOpenFolder: (() -> Void)?
    public var onNewFile: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onOpenRecentWorkspace: ((URL) -> Void)?
    public var onClearRecent: (() -> Void)?
    public var recentWorkspacesStore: RecentWorkspacesStore {
        didSet { reloadRecentWorkspaces() }
    }

    public private(set) var recentEntries: [RecentWorkspaceEntry] = []
    public var recentTableView: NSTableView { tableView }
    private let tableView = RecentWorkspacesTableView()
    private let recentPlaceholder = NSTextField(labelWithString: "No Recent Workspaces")
    private let clearButton = NSButton(title: "Clear Recent", target: nil, action: nil)

    public init(recentWorkspacesStore: RecentWorkspacesStore = RecentWorkspacesStore()) {
        self.recentWorkspacesStore = recentWorkspacesStore
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        let background = NSBox()
        background.boxType = .custom
        background.borderWidth = 0
        background.fillColor = .windowBackgroundColor
        background.contentViewMargins = .zero
        view = background

        let heading = NSTextField(labelWithString: "Axiom")
        heading.font = .systemFont(ofSize: 32, weight: .bold)
        let version = NSTextField(labelWithString: "Version \(AxiomVersion.current)")
        version.textColor = .secondaryLabelColor

        let actions = NSStackView(views: [
            makeButton("Open Folder…", action: #selector(openFolder(_:))),
            makeButton("New File", action: #selector(newFile(_:))),
            makeButton("Settings…", action: #selector(openSettings(_:)))
        ])
        actions.spacing = 6

        let hints = NSTextField(wrappingLabelWithString:
            "⌘O Open     ⌘P Quick Open\n⌘⇧P Command Palette     ⌘, Settings"
        )
        hints.alignment = .center
        hints.textColor = .secondaryLabelColor
        hints.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let recentHeading = NSTextField(labelWithString: "Recent Workspaces")
        recentHeading.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        clearButton.target = self
        clearButton.action = #selector(clearRecent(_:))
        clearButton.bezelStyle = .rounded

        let recentHeader = NSStackView(views: [recentHeading, NSView(), clearButton])
        recentHeader.alignment = .centerY
        let recentList = makeRecentList()

        let stack = NSStackView(views: [heading, version, actions, hints, recentHeader, recentList])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 5
        stack.setCustomSpacing(12, after: version)
        stack.setCustomSpacing(12, after: hints)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = background.contentView ?? background
        content.addSubview(stack)
        let preferredWidth = stack.widthAnchor.constraint(equalToConstant: 440)
        preferredWidth.priority = .defaultHigh
        let preferredListHeight = recentList.heightAnchor.constraint(equalToConstant: 126)
        preferredListHeight.priority = .defaultHigh
        let top = stack.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 8)
        let bottom = stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -8)
        top.priority = .defaultHigh + 1
        bottom.priority = .defaultHigh + 1
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -24),
            preferredWidth,
            top,
            bottom,
            recentHeader.widthAnchor.constraint(equalTo: stack.widthAnchor),
            recentList.widthAnchor.constraint(equalTo: stack.widthAnchor),
            recentList.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            preferredListHeight
        ])
        reloadRecentWorkspaces()
    }

    public func reloadRecentWorkspaces() {
        recentEntries = recentWorkspacesStore.loadEntries()
        recentPlaceholder.isHidden = !recentEntries.isEmpty
        recentTableView.isHidden = recentEntries.isEmpty
        recentTableView.reloadData()
        clearButton.isEnabled = !recentWorkspacesStore.loadEntries(pruningMissing: false).isEmpty
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        recentEntries.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = recentEntries[row]
        let label = NSTextField(labelWithString: "\(entry.name)  ·  \(entry.path)")
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = entry.path
        return label
    }

    private func makeRecentList() -> NSView {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Workspace"))
        recentTableView.addTableColumn(column)
        recentTableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        recentTableView.headerView = nil
        recentTableView.style = .inset
        recentTableView.usesAlternatingRowBackgroundColors = true
        recentTableView.dataSource = self
        recentTableView.delegate = self
        recentTableView.target = self
        tableView.returnAction = { [weak self] row in
            self?.openRecentWorkspace(at: row)
        }
        recentTableView.doubleAction = #selector(openClickedWorkspace(_:))
        recentTableView.setAccessibilityLabel("Recent Workspaces")

        let scroller = NSScrollView()
        scroller.borderType = .bezelBorder
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.documentView = recentTableView
        recentPlaceholder.textColor = .secondaryLabelColor
        recentPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        scroller.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroller)
        container.addSubview(recentPlaceholder)
        NSLayoutConstraint.activate([
            scroller.topAnchor.constraint(equalTo: container.topAnchor),
            scroller.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            scroller.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            recentPlaceholder.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            recentPlaceholder.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    private func makeButton(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    @objc private func openFolder(_ sender: Any?) { onOpenFolder?() }
    @objc private func newFile(_ sender: Any?) { onNewFile?() }
    @objc private func openSettings(_ sender: Any?) { onOpenSettings?() }
    @objc private func clearRecent(_ sender: Any?) { onClearRecent?() }

    @objc private func openClickedWorkspace(_ sender: NSTableView) {
        openRecentWorkspace(at: sender.clickedRow)
    }

    private func openRecentWorkspace(at row: Int) {
        guard recentEntries.indices.contains(row) else { return }
        onOpenRecentWorkspace?(URL(fileURLWithPath: recentEntries[row].path, isDirectory: true))
    }
}

@MainActor
private final class RecentWorkspacesTableView: NSTableView {
    var returnAction: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.characters == "\r" || event.characters == "\u{3}" {
            returnAction?(selectedRow)
        } else {
            super.keyDown(with: event)
        }
    }
}
