import AppKit
import AxiomCore
import AxiomLSP
import AxiomRender
import Foundation

@MainActor
public final class SymbolPalettePanel: NSPanel {
    public var onCancel: (() -> Void)?

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    public override var canBecomeKey: Bool {
        true
    }

    public override var canBecomeMain: Bool {
        false
    }

    public override func cancelOperation(_ sender: Any?) {
        onCancel?()
        close()
    }
}

@MainActor
public final class SymbolPalettePanelController: NSViewController,
    NSWindowDelegate,
    NSSearchFieldDelegate,
    NSTableViewDataSource,
    NSTableViewDelegate
{
    public enum Mode: Sendable {
        case documentSymbols([LSPDocumentSymbol])
        case workspaceSymbols
    }

    public enum SelectionResult: Sendable, Equatable {
        case documentSymbol(LSPDocumentSymbol)
        case workspaceSymbol(LSPWorkspaceSymbol)
    }

    private struct RowItem {
        let name: String
        let badge: String
        let detail: String
        let lineNumber: Int
        let depth: Int
        let selection: SelectionResult
    }

    private static let panelSize = NSSize(width: 620, height: 380)
    private static let maxResults = 200
    private static let debounceNanoseconds: UInt64 = 120_000_000
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("AxiomSymbolPaletteCell")

    public var onSelectSymbol: ((SelectionResult) -> Void)?
    public var onDismiss: (() -> Void)?

    public let panel: SymbolPalettePanel
    public let searchField = NSSearchField()
    public let tableView = NSTableView()

    public private(set) var mode: Mode = .documentSymbols([])

    public var isPresented: Bool {
        panel.isVisible
    }

    public var displayedRowCount: Int {
        rows.count
    }

    public var selectedRowIndex: Int {
        tableView.selectedRow
    }

    public var displayedSymbolNames: [String] {
        rows.map(\.name)
    }

    private let glassView = NSGlassEffectView()
    private let contentContainer = NSView()
    private let dividerView = NSView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "")

    private var documentSymbols: [LSPDocumentSymbol] = []
    private var rows: [RowItem] = []
    private var currentTheme: EditorTheme = .axiomDark
    private var workspaceManager: LSPWorkspaceManager?
    private var workspaceRootURL: URL?
    private var workspaceQueryTask: Task<Void, Never>?
    private var workspaceQueryGeneration: UInt64 = 0

    public init(onSelectSymbol: ((SelectionResult) -> Void)? = nil) {
        self.onSelectSymbol = onSelectSymbol
        self.panel = SymbolPalettePanel(contentRect: NSRect(origin: .zero, size: Self.panelSize))
        super.init(nibName: nil, bundle: nil)

        panel.onCancel = { [weak self] in
            self?.handlePanelDismissed()
        }
        panel.delegate = self
        panel.contentViewController = self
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
        searchField.focusRingType = .none
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        contentContainer.addSubview(searchField)

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.wantsLayer = true
        contentContainer.addSubview(dividerView)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SymbolPaletteColumn"))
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

    public func configure(
        mode: Mode,
        workspaceManager: LSPWorkspaceManager? = nil,
        workspaceRootURL: URL? = nil,
        theme: EditorTheme = .axiomDark
    ) {
        loadViewIfNeeded()
        cancelWorkspaceQuery()

        self.mode = mode
        self.workspaceManager = workspaceManager
        self.workspaceRootURL = workspaceRootURL
        self.currentTheme = theme
        applyTheme(theme)

        searchField.stringValue = ""
        switch mode {
        case .documentSymbols(let symbols):
            documentSymbols = symbols
            searchField.placeholderString = "Go to Symbol in Editor…"
            refreshDocumentSymbols(query: "")
        case .workspaceSymbols:
            documentSymbols = []
            searchField.placeholderString = "Go to Symbol in Workspace…"
            rows = []
            reloadTable(emptyMessage: "Type to search workspace symbols…")
            scheduleWorkspaceQuery(query: "")
        }
    }

    public func present(
        mode: Mode,
        relativeTo parentWindow: NSWindow?,
        workspaceManager: LSPWorkspaceManager? = nil,
        workspaceRootURL: URL? = nil,
        theme: EditorTheme = .axiomDark
    ) {
        configure(
            mode: mode,
            workspaceManager: workspaceManager,
            workspaceRootURL: workspaceRootURL,
            theme: theme
        )
        position(panel: panel, relativeTo: parentWindow)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
    }

    public func updateQuery(_ query: String) {
        loadViewIfNeeded()
        searchField.stringValue = query
        handleQueryChanged(query)
    }

    public func moveSelection(delta: Int) {
        guard !rows.isEmpty else { return }
        let current = tableView.selectedRow
        let base = current < 0 ? 0 : current
        let next = min(max(base + delta, 0), rows.count - 1)
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    public func confirmSelection() {
        let row = tableView.selectedRow
        if rows.indices.contains(row) {
            selectRow(at: row)
        } else if !rows.isEmpty {
            selectRow(at: 0)
        } else {
            dismiss()
        }
    }

    public func dismiss() {
        cancelWorkspaceQuery()
        if panel.isVisible {
            panel.close()
        }
        handlePanelDismissed()
    }

    public func windowDidResignKey(_ notification: Notification) {
        dismiss()
    }

    public func controlTextDidChange(_ obj: Notification) {
        handleQueryChanged(searchField.stringValue)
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
        rows.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let item = rows[row]

        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = makeCellView()
        }

        let badgeLabel = cell.viewWithTag(1) as? NSTextField
        let nameLabel = cell.viewWithTag(2) as? NSTextField
        let detailLabel = cell.viewWithTag(3) as? NSTextField
        let lineLabel = cell.viewWithTag(4) as? NSTextField

        let indent = item.depth > 0 ? String(repeating: "  ", count: min(item.depth, 8)) : ""
        badgeLabel?.stringValue = "\(indent)\(item.badge)"
        badgeLabel?.textColor = Self.nsColor(currentTheme.lineNumber)

        nameLabel?.stringValue = item.name
        nameLabel?.textColor = Self.nsColor(currentTheme.foreground)

        detailLabel?.stringValue = item.detail
        detailLabel?.textColor = Self.nsColor(currentTheme.lineNumber)

        lineLabel?.stringValue = ":\(item.lineNumber)"
        lineLabel?.textColor = Self.nsColor(currentTheme.lineNumber)

        return cell
    }

    @objc private func handleRowClick(_ sender: Any?) {
        let row = tableView.clickedRow
        guard rows.indices.contains(row) else { return }
        selectRow(at: row)
    }

    private func handleQueryChanged(_ query: String) {
        switch mode {
        case .documentSymbols:
            refreshDocumentSymbols(query: query)
        case .workspaceSymbols:
            scheduleWorkspaceQuery(query: query)
        }
    }

    private func refreshDocumentSymbols(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            rows = documentSymbols.prefix(Self.maxResults).map { symbol in
                RowItem(
                    name: symbol.name,
                    badge: symbol.kind.shortBadge,
                    detail: symbol.detail ?? symbol.containerName ?? "",
                    lineNumber: symbol.selectionRange.start.line + 1,
                    depth: symbol.depth,
                    selection: .documentSymbol(symbol)
                )
            }
            reloadTable(emptyMessage: "No symbols in document")
            return
        }

        var scored: [(symbol: LSPDocumentSymbol, score: Int)] = []
        scored.reserveCapacity(min(documentSymbols.count, Self.maxResults))
        for symbol in documentSymbols {
            if let match = FuzzyMatcher.match(query: trimmed, candidate: symbol.name) {
                scored.append((symbol, match.score))
            }
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if lhs.symbol.selectionRange.start.line != rhs.symbol.selectionRange.start.line {
                return lhs.symbol.selectionRange.start.line < rhs.symbol.selectionRange.start.line
            }
            if lhs.symbol.selectionRange.start.character != rhs.symbol.selectionRange.start.character {
                return lhs.symbol.selectionRange.start.character < rhs.symbol.selectionRange.start.character
            }
            return lhs.symbol.name < rhs.symbol.name
        }
        if scored.count > Self.maxResults {
            scored.removeSubrange(Self.maxResults...)
        }

        rows = scored.map { entry in
            RowItem(
                name: entry.symbol.name,
                badge: entry.symbol.kind.shortBadge,
                detail: entry.symbol.detail ?? entry.symbol.containerName ?? "",
                lineNumber: entry.symbol.selectionRange.start.line + 1,
                depth: entry.symbol.depth,
                selection: .documentSymbol(entry.symbol)
            )
        }
        reloadTable(emptyMessage: "No matching symbols")
    }

    private func scheduleWorkspaceQuery(query: String) {
        cancelWorkspaceQuery()
        guard let manager = workspaceManager else {
            rows = []
            reloadTable(emptyMessage: "No language server active")
            return
        }

        workspaceQueryGeneration &+= 1
        let generation = workspaceQueryGeneration
        let rootURL = workspaceRootURL
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        workspaceQueryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.debounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            let symbols = await manager.workspaceSymbols(query: trimmed, in: rootURL)
            guard !Task.isCancelled,
                  let self,
                  self.workspaceQueryGeneration == generation
            else {
                return
            }

            self.applyWorkspaceSymbols(symbols, query: trimmed)
        }
    }

    private func applyWorkspaceSymbols(_ symbols: [LSPWorkspaceSymbol], query: String) {
        let limited = symbols.prefix(Self.maxResults)
        rows = limited.map { symbol in
            let fileLabel = Self.relativeDisplayPath(forURI: symbol.uri, relativeTo: workspaceRootURL)
            let detail: String
            if let container = symbol.containerName, !container.isEmpty, !fileLabel.isEmpty {
                detail = "\(container) — \(fileLabel)"
            } else if !fileLabel.isEmpty {
                detail = fileLabel
            } else {
                detail = symbol.containerName ?? ""
            }
            return RowItem(
                name: symbol.name,
                badge: symbol.kind.shortBadge,
                detail: detail,
                lineNumber: symbol.range.start.line + 1,
                depth: 0,
                selection: .workspaceSymbol(symbol)
            )
        }
        let message = query.isEmpty ? "No workspace symbols" : "No matching workspace symbols"
        reloadTable(emptyMessage: message)
    }

    private func reloadTable(emptyMessage: String) {
        tableView.reloadData()
        emptyLabel.stringValue = emptyMessage
        emptyLabel.isHidden = !rows.isEmpty
        if !rows.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    private func selectRow(at row: Int) {
        guard rows.indices.contains(row) else { return }
        let selection = rows[row].selection
        dismiss()
        onSelectSymbol?(selection)
    }

    private func cancelWorkspaceQuery() {
        workspaceQueryTask?.cancel()
        workspaceQueryTask = nil
        workspaceQueryGeneration &+= 1
    }

    private func handlePanelDismissed() {
        cancelWorkspaceQuery()
        onDismiss?()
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

        let badgeLabel = NSTextField(labelWithString: "")
        badgeLabel.tag = 1
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let nameLabel = NSTextField(labelWithString: "")
        nameLabel.tag = 2
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let detailLabel = NSTextField(labelWithString: "")
        detailLabel.tag = 3
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        detailLabel.lineBreakMode = .byTruncatingHead
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let lineLabel = NSTextField(labelWithString: "")
        lineLabel.tag = 4
        lineLabel.translatesAutoresizingMaskIntoConstraints = false
        lineLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        lineLabel.alignment = .right
        lineLabel.setContentHuggingPriority(.required, for: .horizontal)
        lineLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        cell.addSubview(badgeLabel)
        cell.addSubview(nameLabel)
        cell.addSubview(detailLabel)
        cell.addSubview(lineLabel)

        NSLayoutConstraint.activate([
            badgeLabel.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 14),
            badgeLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            nameLabel.leadingAnchor.constraint(equalTo: badgeLabel.trailingAnchor, constant: 8),
            nameLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            detailLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 10),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: lineLabel.leadingAnchor, constant: -10),
            detailLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            lineLabel.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -14),
            lineLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])

        return cell
    }

    private func applyTheme(_ theme: EditorTheme) {
        let appearanceName: NSAppearance.Name = theme.isDark ? .darkAqua : .aqua
        let appearance = NSAppearance(named: appearanceName)
        panel.appearance = appearance
        view.appearance = appearance
        dividerView.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).cgColor
        emptyLabel.textColor = Self.nsColor(theme.lineNumber)
        tableView.reloadData()
    }

    private static func relativeDisplayPath(forURI uri: String, relativeTo rootURL: URL?) -> String {
        guard let url = LSPURI.toFileURL(uri) else {
            return uri
        }
        if let rootURL {
            let rootPath = rootURL.standardizedFileURL.path
            let filePath = url.standardizedFileURL.path
            if filePath.hasPrefix(rootPath + "/") {
                return String(filePath.dropFirst(rootPath.count + 1))
            }
        }
        return url.lastPathComponent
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
