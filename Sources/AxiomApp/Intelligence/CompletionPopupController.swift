import AppKit
import AxiomCore
import AxiomLSP
import AxiomRender
import Dispatch

@MainActor
public final class CompletionPopupController: NSWindowController,
    NSTableViewDataSource,
    NSTableViewDelegate
{
    private static let panelSize = NSSize(width: 360, height: 200)
    private static let rowHeight: CGFloat = 24
    private static let maxVisibleItems = 200
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("AxiomCompletionCell")

    // Non-activating panel so the editor retains focus while typing filters results.
    private final class NonActivatingPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    public var onAcceptItem: ((LSPCompletionItem) -> Void)?

    public var isVisible: Bool {
        window?.isVisible == true && !filteredItems.isEmpty
    }

    private var allItems: [LSPCompletionItem] = []
    private var filteredItems: [LSPCompletionItem] = []
    private var currentTheme: EditorTheme = .axiomDark

    private let containerView = NSView()
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()

    public init(onAcceptItem: ((LSPCompletionItem) -> Void)? = nil) {
        self.onAcceptItem = onAcceptItem

        let panel = NonActivatingPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false

        super.init(window: panel)

        setupUI(in: panel)
        applyTheme(currentTheme)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func present(
        items: [LSPCompletionItem],
        prefix: String,
        caretScreenRect: NSRect,
        parentWindow: NSWindow?,
        theme: EditorTheme
    ) {
        currentTheme = theme
        allItems = items
        applyTheme(theme)
        applyFilter(prefix: prefix)

        guard !filteredItems.isEmpty, let panel = window else {
            dismiss()
            return
        }

        let desiredHeight = min(
            Self.panelSize.height,
            max(Self.rowHeight + 8, CGFloat(filteredItems.count) * Self.rowHeight + 8)
        )
        let size = NSSize(width: Self.panelSize.width, height: desiredHeight)
        panel.setContentSize(size)
        containerView.frame = NSRect(origin: .zero, size: size)
        position(panel: panel, size: size, caretScreenRect: caretScreenRect, parentWindow: parentWindow)

        if let parentWindow, panel.parent !== parentWindow {
            parentWindow.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    public func updateFilter(prefix: String) {
        guard window?.isVisible == true else { return }
        applyFilter(prefix: prefix)
        if filteredItems.isEmpty {
            dismiss()
        }
    }

    public func moveSelectionUp() {
        moveSelection(delta: -1)
    }

    public func moveSelectionDown() {
        moveSelection(delta: 1)
    }

    @discardableResult
    public func acceptSelectedItem() -> Bool {
        guard isVisible else { return false }
        let row = tableView.selectedRow
        let index = filteredItems.indices.contains(row) ? row : 0
        let item = filteredItems[index]
        dismiss()
        onAcceptItem?(item)
        return true
    }

    public func dismiss() {
        guard let panel = window else { return }
        if let parent = panel.parent {
            parent.removeChildWindow(panel)
        }
        panel.orderOut(nil)
        allItems.removeAll(keepingCapacity: true)
        filteredItems.removeAll(keepingCapacity: true)
    }

    public static func identifierPrefix(beforeCaretIn document: TextDocument) -> (prefix: String, byteRange: Range<Int>) {
        let rope = document.rope
        let head = min(max(document.selections.primary.head, 0), rope.byteCount)
        let point = rope.point(forByteOffset: head)
        let lineRange = rope.lineByteRange(at: point.line)
        let prefixEnd = min(head, lineRange.upperBound)
        let prefixLength = max(0, prefixEnd - lineRange.lowerBound)
        guard prefixLength > 0 else {
            return ("", head..<head)
        }

        let linePrefix = rope.slice(byteRange: lineRange.lowerBound..<prefixEnd)
        var startByteOffset = prefixEnd
        for scalar in linePrefix.unicodeScalars.reversed() {
            if isIdentifierScalar(scalar) {
                startByteOffset -= scalar.utf8.count
            } else {
                break
            }
        }
        let range = startByteOffset..<prefixEnd
        let prefix = range.isEmpty ? "" : rope.slice(byteRange: range)
        return (prefix, range)
    }

    public static func applyCompletion(_ item: LSPCompletionItem, to document: inout TextDocument) {
        let (_, byteRange) = identifierPrefix(beforeCaretIn: document)
        let replacement = item.insertText ?? item.label
        document.selections = SelectionSet(
            [Selection(anchor: byteRange.lowerBound, head: byteRange.upperBound)],
            primaryIndex: 0
        )
        document.insertText(replacement, timestampNanoseconds: DispatchTime.now().uptimeNanoseconds)
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        filteredItems.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredItems.indices.contains(row) else { return nil }
        let item = filteredItems[row]

        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = makeCellView()
        }

        let titleLabel = cell.viewWithTag(1) as? NSTextField
        let detailLabel = cell.viewWithTag(2) as? NSTextField

        titleLabel?.stringValue = item.label
        titleLabel?.textColor = Self.nsColor(currentTheme.foreground)

        detailLabel?.stringValue = item.detail ?? ""
        detailLabel?.textColor = Self.nsColor(currentTheme.lineNumber)

        return cell
    }

    @objc private func handleRowClick(_ sender: Any?) {
        let row = tableView.clickedRow
        guard filteredItems.indices.contains(row) else { return }
        let item = filteredItems[row]
        dismiss()
        onAcceptItem?(item)
    }

    private func setupUI(in panel: NSPanel) {
        containerView.frame = NSRect(origin: .zero, size: Self.panelSize)
        containerView.wantsLayer = true
        containerView.layer?.cornerRadius = 6
        containerView.layer?.masksToBounds = true
        containerView.layer?.borderWidth = 1
        panel.contentView = containerView

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("CompletionColumn"))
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

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = tableView
        containerView.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: containerView.topAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor, constant: -4),
        ])
    }

    private func applyFilter(prefix: String) {
        let needle = prefix.lowercased()
        let matched: [LSPCompletionItem]
        if needle.isEmpty {
            matched = Array(allItems.prefix(Self.maxVisibleItems))
        } else {
            let candidates = allItems.filter { item in
                let key = (item.filterText ?? item.label).lowercased()
                return key.contains(needle)
            }
            let sorted = candidates.sorted { lhs, rhs in
                let lhsKey = (lhs.filterText ?? lhs.label).lowercased()
                let rhsKey = (rhs.filterText ?? rhs.label).lowercased()
                let lhsPrefix = lhsKey.hasPrefix(needle)
                let rhsPrefix = rhsKey.hasPrefix(needle)
                if lhsPrefix != rhsPrefix {
                    return lhsPrefix
                }
                return (lhs.sortText ?? lhs.label) < (rhs.sortText ?? rhs.label)
            }
            matched = Array(sorted.prefix(Self.maxVisibleItems))
        }

        filteredItems = matched
        tableView.reloadData()
        if !filteredItems.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    private func moveSelection(delta: Int) {
        guard !filteredItems.isEmpty else { return }
        let current = tableView.selectedRow
        let base = current < 0 ? 0 : current
        let next = (base + delta + filteredItems.count) % filteredItems.count
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    private func position(
        panel: NSWindow,
        size: NSSize,
        caretScreenRect: NSRect,
        parentWindow: NSWindow?
    ) {
        var x = caretScreenRect.minX
        var y = caretScreenRect.minY - size.height - 4.0

        if let visibleFrame = parentWindow?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            if y < visibleFrame.minY + 8.0 {
                y = caretScreenRect.maxY + 4.0
            }
            x = max(visibleFrame.minX + 8.0, min(x, visibleFrame.maxX - size.width - 8.0))
            y = max(visibleFrame.minY + 8.0, min(y, visibleFrame.maxY - size.height - 8.0))
        }

        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    private func makeCellView() -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = Self.cellIdentifier

        let titleLabel = NSTextField(labelWithString: "")
        titleLabel.tag = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let detailLabel = NSTextField(labelWithString: "")
        detailLabel.tag = 2
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.alignment = .right
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cell.addSubview(titleLabel)
        cell.addSubview(detailLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            detailLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 12),
            detailLabel.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10),
            detailLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])

        return cell
    }

    private func applyTheme(_ theme: EditorTheme) {
        let appearanceName: NSAppearance.Name = theme.isDark ? .darkAqua : .aqua
        window?.appearance = NSAppearance(named: appearanceName)
        containerView.layer?.backgroundColor = Self.nsColor(theme.gutterBackground).cgColor
        containerView.layer?.borderColor = Self.nsColor(theme.gutterSeparator).cgColor
    }

    private static func isIdentifierScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || CharacterSet.alphanumerics.contains(scalar)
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
