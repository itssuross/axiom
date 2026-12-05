import AppKit
import AxiomLSP
import AxiomRender
import Foundation

@MainActor
public final class CodeActionPopoverController: NSViewController,
    NSTableViewDataSource,
    NSTableViewDelegate,
    NSPopoverDelegate
{
    private final class ActionTableView: NSTableView {
        var onMoveSelection: ((Int) -> Void)?
        var onConfirmSelection: (() -> Void)?
        var onCancel: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 126:
                onMoveSelection?(-1)
            case 125:
                onMoveSelection?(1)
            case 36, 76:
                onConfirmSelection?()
            case 53:
                onCancel?()
            default:
                super.keyDown(with: event)
            }
        }

        override func cancelOperation(_ sender: Any?) {
            onCancel?()
        }
    }

    private static let minWidth: CGFloat = 240
    private static let maxWidth: CGFloat = 440
    private static let rowHeight: CGFloat = 28
    private static let maxVisibleRows = 8
    private static let verticalPadding: CGFloat = 8
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("AxiomCodeActionCell")

    public var onSelectAction: ((LSPCodeAction) -> Void)?
    public var onDismiss: (() -> Void)?

    public let popover = NSPopover()
    public private(set) var actions: [LSPCodeAction] = []

    public var isShown: Bool {
        popover.isShown
    }

    public var selectedRowIndex: Int {
        tableView.selectedRow
    }

    public var emptyStateMessage: String {
        emptyLabel.stringValue
    }

    private let glassView = NSGlassEffectView()
    private let contentContainer = NSView()
    private let scrollView = NSScrollView()
    private let tableView = ActionTableView()
    private let emptyLabel = NSTextField(labelWithString: "No code actions available")
    private var currentTheme: EditorTheme = .axiomDark
    private weak var anchorView: NSView?

    public init(onSelectAction: ((LSPCodeAction) -> Void)? = nil) {
        self.onSelectAction = onSelectAction
        super.init(nibName: nil, bundle: nil)

        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        let contentController = NSViewController()
        contentController.view = view
        popover.contentViewController = contentController
        applyTheme(currentTheme)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        glassView.frame = NSRect(x: 0, y: 0, width: Self.minWidth, height: Self.rowHeight + Self.verticalPadding * 2)
        glassView.style = .regular
        glassView.cornerRadius = 12.0

        contentContainer.frame = glassView.bounds
        contentContainer.autoresizingMask = [.width, .height]
        glassView.contentView = contentContainer

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("CodeActionColumn"))
        column.isEditable = false
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = Self.rowHeight
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(handleRowClick(_:))
        tableView.onMoveSelection = { [weak self] delta in
            self?.moveSelection(delta: delta)
        }
        tableView.onConfirmSelection = { [weak self] in
            self?.confirmSelection()
        }
        tableView.onCancel = { [weak self] in
            self?.dismiss()
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = tableView
        contentContainer.addSubview(scrollView)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.alignment = .center
        emptyLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        emptyLabel.isHidden = true
        contentContainer.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: contentContainer.topAnchor, constant: Self.verticalPadding),
            scrollView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor, constant: -Self.verticalPadding),

            emptyLabel.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: contentContainer.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: contentContainer.leadingAnchor, constant: 14),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: contentContainer.trailingAnchor, constant: -14),
        ])

        self.view = glassView
    }

    public func configure(actions: [LSPCodeAction], theme: EditorTheme = .axiomDark) {
        loadViewIfNeeded()
        self.actions = actions
        self.currentTheme = theme
        applyTheme(theme)

        emptyLabel.stringValue = "No code actions available"
        emptyLabel.isHidden = !actions.isEmpty
        scrollView.isHidden = actions.isEmpty
        tableView.reloadData()

        if !actions.isEmpty {
            let initialRow = actions.firstIndex(where: \.isPreferred) ?? 0
            tableView.selectRowIndexes(IndexSet(integer: initialRow), byExtendingSelection: false)
            tableView.scrollRowToVisible(initialRow)
        }

        let contentSize = computeContentSize()
        preferredContentSize = contentSize
        popover.contentSize = contentSize
    }

    public func show(
        actions: [LSPCodeAction],
        relativeTo positioningRect: NSRect,
        of positioningView: NSView,
        preferredEdge: NSRectEdge? = nil,
        theme: EditorTheme = .axiomDark
    ) {
        configure(actions: actions, theme: theme)
        guard positioningView.window != nil else { return }
        anchorView = positioningView

        let clampedRect = positioningRect.intersection(positioningView.bounds)
        let anchorRect = clampedRect.isNull || clampedRect.isEmpty ? positioningRect : clampedRect
        let edge = preferredEdge ?? (positioningView.isFlipped ? .maxY : .minY)
        popover.show(relativeTo: anchorRect, of: positioningView, preferredEdge: edge)

        if !actions.isEmpty, let popoverWindow = view.window {
            popoverWindow.makeFirstResponder(tableView)
        }
    }

    public func moveSelection(delta: Int) {
        guard !actions.isEmpty else { return }
        let current = tableView.selectedRow
        let base = current < 0 ? 0 : current
        let next = min(max(base + delta, 0), actions.count - 1)
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    public func confirmSelection() {
        let row = tableView.selectedRow
        if actions.indices.contains(row) {
            selectAction(at: row)
        } else if !actions.isEmpty {
            selectAction(at: 0)
        } else {
            dismiss()
        }
    }

    public func dismiss() {
        guard popover.isShown else {
            anchorView = nil
            return
        }
        popover.performClose(nil)
    }

    public override func cancelOperation(_ sender: Any?) {
        dismiss()
    }

    public func popoverDidClose(_ notification: Notification) {
        restoreFocusToAnchor()
        onDismiss?()
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        actions.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard actions.indices.contains(row) else { return nil }
        let action = actions[row]

        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = makeCellView()
        }

        let badgeLabel = cell.viewWithTag(1) as? NSTextField
        let titleLabel = cell.viewWithTag(2) as? NSTextField
        let kindLabel = cell.viewWithTag(3) as? NSTextField

        badgeLabel?.stringValue = action.isPreferred ? "★" : "•"
        badgeLabel?.textColor = action.isPreferred
            ? NSColor.controlAccentColor
            : .secondaryLabelColor

        titleLabel?.stringValue = action.title
        titleLabel?.font = NSFont.systemFont(ofSize: 13, weight: action.isPreferred ? .semibold : .regular)
        titleLabel?.textColor = Self.nsColor(currentTheme.foreground)

        kindLabel?.stringValue = action.isPreferred ? "Preferred" : (action.kind ?? "")
        kindLabel?.textColor = action.isPreferred
            ? NSColor.controlAccentColor
            : .secondaryLabelColor

        return cell
    }

    @objc private func handleRowClick(_ sender: Any?) {
        let row = tableView.clickedRow
        guard actions.indices.contains(row) else { return }
        selectAction(at: row)
    }

    private func selectAction(at row: Int) {
        guard actions.indices.contains(row) else { return }
        let chosen = actions[row]
        dismiss()
        onSelectAction?(chosen)
    }

    private func restoreFocusToAnchor() {
        let anchor = anchorView
        anchorView = nil
        guard let anchor, let window = anchor.window,
              window.firstResponder === window || window.firstResponder === anchor
        else { return }
        window.makeFirstResponder(anchor)
    }

    private func computeContentSize() -> NSSize {
        guard !actions.isEmpty else {
            return NSSize(width: Self.minWidth, height: Self.rowHeight + Self.verticalPadding * 2)
        }

        let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
        var widest: CGFloat = Self.minWidth
        for action in actions {
            let titleWidth = (action.title as NSString).size(withAttributes: [.font: titleFont]).width
            let extra: CGFloat = action.isPreferred || (action.kind?.isEmpty == false) ? 96 : 44
            widest = max(widest, ceil(titleWidth) + extra)
        }

        let width = min(Self.maxWidth, max(Self.minWidth, widest))
        let visibleRows = min(Self.maxVisibleRows, actions.count)
        let height = CGFloat(visibleRows) * Self.rowHeight + Self.verticalPadding * 2
        return NSSize(width: width, height: height)
    }

    private func makeCellView() -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = Self.cellIdentifier

        let badgeLabel = NSTextField(labelWithString: "")
        badgeLabel.tag = 1
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let titleLabel = NSTextField(labelWithString: "")
        titleLabel.tag = 2
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let kindLabel = NSTextField(labelWithString: "")
        kindLabel.tag = 3
        kindLabel.translatesAutoresizingMaskIntoConstraints = false
        kindLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        kindLabel.alignment = .right
        kindLabel.setContentHuggingPriority(.required, for: .horizontal)
        kindLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        cell.addSubview(badgeLabel)
        cell.addSubview(titleLabel)
        cell.addSubview(kindLabel)

        NSLayoutConstraint.activate([
            badgeLabel.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12),
            badgeLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: badgeLabel.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: kindLabel.leadingAnchor, constant: -10),
            titleLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            kindLabel.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12),
            kindLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])

        return cell
    }

    private func applyTheme(_ theme: EditorTheme) {
        let appearanceName: NSAppearance.Name = theme.isDark ? .darkAqua : .aqua
        let appearance = NSAppearance(named: appearanceName)
        popover.appearance = appearance
        view.appearance = appearance
        glassView.tintColor = Self.nsColor(theme.background)
        emptyLabel.textColor = .secondaryLabelColor
        tableView.reloadData()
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
