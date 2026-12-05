import AppKit
import AxiomCore
import AxiomLSP
import AxiomRender
import Foundation

@MainActor
public final class RenameSymbolPopoverController: NSViewController,
    NSTextFieldDelegate,
    NSPopoverDelegate
{
    private static let popoverSize = NSSize(width: 280, height: 68)

    public var onConfirmRename: ((String) -> Void)?
    public var onDismiss: (() -> Void)?

    public let popover = NSPopover()
    public let nameField = NSTextField()

    public var isShown: Bool {
        popover.isShown
    }

    private let glassView = NSGlassEffectView()
    private let contentContainer = NSView()
    private let headerLabel = NSTextField(labelWithString: "Rename Symbol")
    private var currentTheme: EditorTheme = .axiomDark
    private weak var anchorView: NSView?

    public init(onConfirmRename: ((String) -> Void)? = nil) {
        self.onConfirmRename = onConfirmRename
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
        glassView.frame = NSRect(origin: .zero, size: Self.popoverSize)
        glassView.style = .regular
        glassView.cornerRadius = 12.0

        contentContainer.frame = glassView.bounds
        contentContainer.autoresizingMask = [.width, .height]
        glassView.contentView = contentContainer

        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        contentContainer.addSubview(headerLabel)

        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        nameField.placeholderString = "New symbol name"
        nameField.isBordered = true
        nameField.isBezeled = true
        nameField.bezelStyle = .roundedBezel
        nameField.delegate = self
        contentContainer.addSubview(nameField)

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: contentContainer.topAnchor, constant: 10),
            headerLabel.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 12),
            headerLabel.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -12),

            nameField.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 6),
            nameField.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 12),
            nameField.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -12),
            nameField.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor, constant: -10),
        ])

        preferredContentSize = Self.popoverSize
        popover.contentSize = Self.popoverSize
        self.view = glassView
    }

    public func configure(initialName: String, theme: EditorTheme = .axiomDark) {
        loadViewIfNeeded()
        currentTheme = theme
        applyTheme(theme)
        nameField.stringValue = initialName
        preferredContentSize = Self.popoverSize
        popover.contentSize = Self.popoverSize
    }

    public func show(
        initialName: String,
        relativeTo positioningRect: NSRect,
        of positioningView: NSView,
        preferredEdge: NSRectEdge? = nil,
        theme: EditorTheme = .axiomDark
    ) {
        configure(initialName: initialName, theme: theme)
        guard positioningView.window != nil else { return }
        anchorView = positioningView

        let clampedRect = positioningRect.intersection(positioningView.bounds)
        let anchorRect = clampedRect.isNull || clampedRect.isEmpty ? positioningRect : clampedRect
        let edge = preferredEdge ?? (positioningView.isFlipped ? .maxY : .minY)
        popover.show(relativeTo: anchorRect, of: positioningView, preferredEdge: edge)

        if let popoverWindow = view.window {
            popoverWindow.makeFirstResponder(nameField)
            nameField.selectText(nil)
        }
    }

    public func confirmRename() {
        let trimmed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss()
        guard !trimmed.isEmpty else { return }
        onConfirmRename?(trimmed)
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

    public func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            confirmRename()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
            return true
        default:
            return false
        }
    }

    private func restoreFocusToAnchor() {
        let anchor = anchorView
        anchorView = nil
        guard let anchor, let window = anchor.window,
              window.firstResponder === window || window.firstResponder === anchor
        else { return }
        window.makeFirstResponder(anchor)
    }

    private func applyTheme(_ theme: EditorTheme) {
        let appearanceName: NSAppearance.Name = theme.isDark ? .darkAqua : .aqua
        let appearance = NSAppearance(named: appearanceName)
        popover.appearance = appearance
        view.appearance = appearance
        glassView.tintColor = Self.nsColor(theme.background)
        headerLabel.textColor = .secondaryLabelColor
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

@MainActor
public final class ReferencesPaletteController: NSViewController,
    NSWindowDelegate,
    NSSearchFieldDelegate,
    NSTableViewDataSource,
    NSTableViewDelegate
{
    public struct ReferenceEntry: Sendable, Equatable {
        public let location: LSPLocation
        public let relativePath: String
        public let lineNumber: Int
        public let columnNumber: Int
        public let preview: String

        public var locationLabel: String {
            "\(relativePath):\(lineNumber):\(columnNumber)"
        }
    }

    private static let panelSize = NSSize(width: 660, height: 380)
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("AxiomReferencesPaletteCell")

    public var onSelectLocation: ((LSPLocation) -> Void)?
    public var onDismiss: (() -> Void)?

    public let panel: SymbolPalettePanel
    public let searchField = NSSearchField()
    public let tableView = NSTableView()

    public private(set) var filteredEntries: [ReferenceEntry] = []

    public var isPresented: Bool {
        panel.isVisible
    }

    public var displayedRowCount: Int {
        filteredEntries.count
    }

    public var selectedRowIndex: Int {
        tableView.selectedRow
    }

    private let glassView = NSGlassEffectView()
    private let contentContainer = NSView()
    private let dividerView = NSView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "No references found")

    private var allEntries: [ReferenceEntry] = []
    private var currentTheme: EditorTheme = .axiomDark

    public init(onSelectLocation: ((LSPLocation) -> Void)? = nil) {
        self.onSelectLocation = onSelectLocation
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
        searchField.placeholderString = "Filter references…"
        searchField.focusRingType = .none
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        contentContainer.addSubview(searchField)

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.wantsLayer = true
        contentContainer.addSubview(dividerView)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ReferencesPaletteColumn"))
        column.isEditable = false
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 32
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleRowDoubleClick(_:))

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
        locations: [LSPLocation],
        workspaceRootURL: URL? = nil,
        linePreviewProvider: ((URL, Int) -> String?)? = nil,
        theme: EditorTheme = .axiomDark
    ) {
        loadViewIfNeeded()
        currentTheme = theme
        applyTheme(theme)

        var fileLinesCache: [URL: [Substring]] = [:]
        allEntries = locations.map { location in
            let relativePath = Self.relativeDisplayPath(forURI: location.uri, relativeTo: workspaceRootURL)
            let lineIndex = max(0, location.range.start.line)
            let lineNumber = lineIndex + 1
            let columnNumber = max(0, location.range.start.character) + 1
            let preview = Self.sourceLinePreview(
                forURI: location.uri,
                lineIndex: lineIndex,
                linePreviewProvider: linePreviewProvider,
                cache: &fileLinesCache
            )
            return ReferenceEntry(
                location: location,
                relativePath: relativePath,
                lineNumber: lineNumber,
                columnNumber: columnNumber,
                preview: preview
            )
        }

        searchField.stringValue = ""
        refreshFilteredEntries(query: "")
    }

    public func present(
        locations: [LSPLocation],
        relativeTo parentWindow: NSWindow?,
        workspaceRootURL: URL? = nil,
        linePreviewProvider: ((URL, Int) -> String?)? = nil,
        theme: EditorTheme = .axiomDark
    ) {
        configure(
            locations: locations,
            workspaceRootURL: workspaceRootURL,
            linePreviewProvider: linePreviewProvider,
            theme: theme
        )
        position(panel: panel, relativeTo: parentWindow)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
    }

    public func updateQuery(_ query: String) {
        loadViewIfNeeded()
        searchField.stringValue = query
        refreshFilteredEntries(query: query)
    }

    public func moveSelection(delta: Int) {
        guard !filteredEntries.isEmpty else { return }
        let current = tableView.selectedRow
        let base = current < 0 ? 0 : current
        let next = min(max(base + delta, 0), filteredEntries.count - 1)
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    public func confirmSelection() {
        let row = tableView.selectedRow
        if filteredEntries.indices.contains(row) {
            selectRow(at: row)
        } else if !filteredEntries.isEmpty {
            selectRow(at: 0)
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
        refreshFilteredEntries(query: searchField.stringValue)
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
        filteredEntries.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredEntries.indices.contains(row) else { return nil }
        let entry = filteredEntries[row]

        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = makeCellView()
        }

        let pathLabel = cell.viewWithTag(1) as? NSTextField
        let coordLabel = cell.viewWithTag(2) as? NSTextField
        let previewLabel = cell.viewWithTag(3) as? NSTextField

        pathLabel?.stringValue = entry.relativePath
        pathLabel?.textColor = Self.nsColor(currentTheme.foreground)

        coordLabel?.stringValue = ":\(entry.lineNumber):\(entry.columnNumber)"
        coordLabel?.textColor = .secondaryLabelColor

        previewLabel?.stringValue = entry.preview
        previewLabel?.textColor = .secondaryLabelColor

        return cell
    }

    @objc private func handleRowDoubleClick(_ sender: Any?) {
        let row = tableView.clickedRow
        guard filteredEntries.indices.contains(row) else { return }
        selectRow(at: row)
    }

    private func selectRow(at row: Int) {
        guard filteredEntries.indices.contains(row) else { return }
        let location = filteredEntries[row].location
        dismiss()
        onSelectLocation?(location)
    }

    private func refreshFilteredEntries(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            filteredEntries = allEntries
        } else {
            var scored: [(entry: ReferenceEntry, score: Int, index: Int)] = []
            scored.reserveCapacity(allEntries.count)
            for (index, entry) in allEntries.enumerated() {
                let candidate = "\(entry.locationLabel) \(entry.preview)"
                if let match = FuzzyMatcher.match(query: trimmed, candidate: candidate) {
                    scored.append((entry, match.score, index))
                }
            }
            scored.sort { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                return lhs.index < rhs.index
            }
            filteredEntries = scored.map(\.entry)
        }

        tableView.reloadData()
        emptyLabel.stringValue = allEntries.isEmpty ? "No references found" : "No matching references"
        emptyLabel.isHidden = !filteredEntries.isEmpty
        if !filteredEntries.isEmpty {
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

        let pathLabel = NSTextField(labelWithString: "")
        pathLabel.tag = 1
        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        pathLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        pathLabel.lineBreakMode = .byTruncatingHead
        pathLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        pathLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let coordLabel = NSTextField(labelWithString: "")
        coordLabel.tag = 2
        coordLabel.translatesAutoresizingMaskIntoConstraints = false
        coordLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        coordLabel.setContentHuggingPriority(.required, for: .horizontal)
        coordLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let previewLabel = NSTextField(labelWithString: "")
        previewLabel.tag = 3
        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        previewLabel.lineBreakMode = .byTruncatingTail
        previewLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cell.addSubview(pathLabel)
        cell.addSubview(coordLabel)
        cell.addSubview(previewLabel)

        NSLayoutConstraint.activate([
            pathLabel.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 14),
            pathLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            coordLabel.leadingAnchor.constraint(equalTo: pathLabel.trailingAnchor, constant: 2),
            coordLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            previewLabel.leadingAnchor.constraint(equalTo: coordLabel.trailingAnchor, constant: 12),
            previewLabel.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -14),
            previewLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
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

    private static func sourceLinePreview(
        forURI uri: String,
        lineIndex: Int,
        linePreviewProvider: ((URL, Int) -> String?)?,
        cache: inout [URL: [Substring]]
    ) -> String {
        guard let url = LSPURI.toFileURL(uri)?.standardizedFileURL else {
            return ""
        }
        if let livePreview = linePreviewProvider?(url, lineIndex) {
            return livePreview.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let lines: [Substring]
        if let cached = cache[url] {
            lines = cached
        } else if let contents = try? String(contentsOf: url, encoding: .utf8) {
            let split = contents.split(separator: "\n", omittingEmptySubsequences: false)
            cache[url] = split
            lines = split
        } else {
            cache[url] = []
            return ""
        }
        guard lines.indices.contains(lineIndex) else { return "" }
        return lines[lineIndex].trimmingCharacters(in: .whitespacesAndNewlines)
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
