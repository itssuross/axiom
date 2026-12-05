import AppKit
import AxiomCore
import AxiomRender
import Foundation

@MainActor
public final class CommandPaletteController: NSViewController,
    NSWindowDelegate,
    NSSearchFieldDelegate,
    NSTableViewDataSource,
    NSTableViewDelegate
{
    private static let panelSize = NSSize(width: 620, height: 380)
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("AxiomCommandPaletteCell")

    public var onExecuteCommand: ((String) -> Void)?
    public var onDismiss: (() -> Void)?

    public let panel: SymbolPalettePanel
    public let searchField = NSSearchField()
    public let tableView = NSTableView()

    public private(set) var filteredCommands: [IDECommandDescriptor] = []

    public var isPresented: Bool {
        panel.isVisible
    }

    public var displayedRowCount: Int {
        filteredCommands.count
    }

    public var selectedRowIndex: Int {
        tableView.selectedRow
    }

    public var displayedCommandIDs: [String] {
        filteredCommands.map(\.id)
    }

    private let glassView = NSGlassEffectView()
    private let contentContainer = NSView()
    private let dividerView = NSView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "No matching commands")

    private var allCommands: [IDECommandDescriptor] = []
    private var currentTheme: EditorTheme = .axiomDark

    public init(onExecuteCommand: ((String) -> Void)? = nil) {
        self.onExecuteCommand = onExecuteCommand
        self.panel = SymbolPalettePanel(contentRect: NSRect(origin: .zero, size: Self.panelSize))
        super.init(nibName: nil, bundle: nil)

        panel.onCancel = { [weak self] in
            self?.onDismiss?()
        }
        panel.delegate = self
        panel.contentView = view
        applyTheme(currentTheme)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        glassView.frame = NSRect(origin: .zero, size: Self.panelSize)
        glassView.style = .regular
        glassView.cornerRadius = 16.0

        contentContainer.frame = glassView.bounds
        contentContainer.autoresizingMask = [.width, .height]
        glassView.contentView = contentContainer

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.font = NSFont.systemFont(ofSize: 15, weight: .regular)
        searchField.placeholderString = "Type a command…"
        searchField.focusRingType = .none
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        contentContainer.addSubview(searchField)

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.wantsLayer = true
        contentContainer.addSubview(dividerView)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("CommandPaletteColumn"))
        column.isEditable = false
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 30
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(handleRowClick(_:))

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
        emptyLabel.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        emptyLabel.isHidden = true
        contentContainer.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: contentContainer.topAnchor, constant: 12),
            searchField.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 14),
            searchField.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -14),
            searchField.heightAnchor.constraint(equalToConstant: 28),

            dividerView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            dividerView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            dividerView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            dividerView.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: dividerView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])

        self.view = glassView
    }

    public func configure(commands: [IDECommandDescriptor], theme: EditorTheme = .axiomDark) {
        loadViewIfNeeded()
        allCommands = commands
        currentTheme = theme
        applyTheme(theme)

        searchField.stringValue = ""
        refreshFilteredCommands(query: "")
    }

    public func present(
        commands: [IDECommandDescriptor],
        relativeTo parentWindow: NSWindow?,
        theme: EditorTheme = .axiomDark
    ) {
        configure(commands: commands, theme: theme)
        position(panel: panel, relativeTo: parentWindow)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
    }

    public func updateQuery(_ query: String) {
        loadViewIfNeeded()
        searchField.stringValue = query
        refreshFilteredCommands(query: query)
    }

    public func moveSelection(delta: Int) {
        guard !filteredCommands.isEmpty else { return }
        let current = tableView.selectedRow
        let base = current < 0 ? 0 : current
        let next = min(max(base + delta, 0), filteredCommands.count - 1)
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    public func confirmSelection() {
        let row = tableView.selectedRow
        if filteredCommands.indices.contains(row) {
            executeRow(at: row)
        } else if !filteredCommands.isEmpty {
            executeRow(at: 0)
        } else {
            dismiss()
        }
    }

    public func dismiss() {
        if panel.isVisible {
            panel.close()
        }
        onDismiss?()
    }

    public func windowDidResignKey(_ notification: Notification) {
        dismiss()
    }

    public func controlTextDidChange(_ obj: Notification) {
        refreshFilteredCommands(query: searchField.stringValue)
    }

    public func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(delta: -1)
            return true
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(delta: 1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            confirmSelection()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
            return true
        default:
            return false
        }
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        filteredCommands.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredCommands.indices.contains(row) else { return nil }
        let command = filteredCommands[row]

        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = makeCellView()
        }

        let categoryLabel = cell.viewWithTag(1) as? NSTextField
        let titleLabel = cell.viewWithTag(2) as? NSTextField
        let shortcutLabel = cell.viewWithTag(3) as? NSTextField

        categoryLabel?.stringValue = command.category
        categoryLabel?.textColor = .secondaryLabelColor

        titleLabel?.stringValue = command.title
        titleLabel?.textColor = Self.nsColor(currentTheme.foreground)

        shortcutLabel?.stringValue = command.activeBinding?.displayString ?? ""
        shortcutLabel?.textColor = .secondaryLabelColor

        return cell
    }

    @objc private func handleRowClick(_ sender: Any?) {
        let row = tableView.clickedRow
        guard filteredCommands.indices.contains(row) else { return }
        executeRow(at: row)
    }

    private func executeRow(at row: Int) {
        guard filteredCommands.indices.contains(row) else { return }
        let command = filteredCommands[row]
        dismiss()
        onExecuteCommand?(command.id)
    }

    private func refreshFilteredCommands(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            filteredCommands = allCommands
        } else {
            var scored: [(command: IDECommandDescriptor, score: Int, index: Int)] = []
            scored.reserveCapacity(allCommands.count)
            for (index, command) in allCommands.enumerated() {
                let combined = "\(command.category): \(command.title)"
                let combinedScore = FuzzyMatcher.match(query: trimmed, candidate: combined)?.score
                let titleScore = FuzzyMatcher.match(query: trimmed, candidate: command.title)?.score
                let bestScore: Int?
                switch (titleScore, combinedScore) {
                case (.some(let title), .some(let full)):
                    bestScore = max(title + 4, full)
                case (.some(let title), .none):
                    bestScore = title + 4
                case (.none, .some(let full)):
                    bestScore = full
                case (.none, .none):
                    bestScore = nil
                }
                if let bestScore {
                    scored.append((command, bestScore, index))
                }
            }
            scored.sort { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                return lhs.index < rhs.index
            }
            filteredCommands = scored.map(\.command)
        }

        tableView.reloadData()
        emptyLabel.isHidden = !filteredCommands.isEmpty
        if !filteredCommands.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    private func position(panel: NSWindow, relativeTo parentWindow: NSWindow?) {
        guard let parentWindow else {
            panel.center()
            return
        }
        let parentFrame = parentWindow.frame
        let x = parentFrame.midX - (Self.panelSize.width / 2.0)
        var y = parentFrame.maxY - Self.panelSize.height - 64.0
        if let screenFrame = parentWindow.screen?.visibleFrame {
            y = max(screenFrame.minY + 16, min(y, screenFrame.maxY - Self.panelSize.height - 16))
        }
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    private func makeCellView() -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = Self.cellIdentifier

        let categoryLabel = NSTextField(labelWithString: "")
        categoryLabel.tag = 1
        categoryLabel.translatesAutoresizingMaskIntoConstraints = false
        categoryLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        categoryLabel.setContentHuggingPriority(.required, for: .horizontal)
        categoryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let titleLabel = NSTextField(labelWithString: "")
        titleLabel.tag = 2
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let shortcutLabel = NSTextField(labelWithString: "")
        shortcutLabel.tag = 3
        shortcutLabel.translatesAutoresizingMaskIntoConstraints = false
        shortcutLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        shortcutLabel.alignment = .right
        shortcutLabel.setContentHuggingPriority(.required, for: .horizontal)
        shortcutLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        cell.addSubview(categoryLabel)
        cell.addSubview(titleLabel)
        cell.addSubview(shortcutLabel)

        NSLayoutConstraint.activate([
            categoryLabel.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 14),
            categoryLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 78),
            categoryLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: categoryLabel.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: shortcutLabel.leadingAnchor, constant: -12),
            titleLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            shortcutLabel.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -14),
            shortcutLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])

        return cell
    }

    private func applyTheme(_ theme: EditorTheme) {
        let appearanceName: NSAppearance.Name = theme.isDark ? .darkAqua : .aqua
        let appearance = NSAppearance(named: appearanceName)
        panel.appearance = appearance
        view.appearance = appearance
        glassView.tintColor = Self.nsColor(theme.background)
        dividerView.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).cgColor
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
