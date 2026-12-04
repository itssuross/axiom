import AppKit
import AxiomCore
import AxiomFS
import AxiomRender

@MainActor
public final class QuickOpenPanelController: NSWindowController,
    NSWindowDelegate,
    NSTextFieldDelegate,
    NSTableViewDataSource,
    NSTableViewDelegate
{
    private static let panelSize = NSSize(width: 600, height: 360)
    private static let maxResults = 100
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("AxiomQuickOpenCell")

    private final class FloatingPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

        override func cancelOperation(_ sender: Any?) {
            close()
        }
    }

    private struct RankedResult {
        let node: FileNode
        let match: FuzzyMatch
    }

    public var onSelectFile: ((URL) -> Void)?

    private var allFiles: [FileNode] = []
    private var results: [RankedResult] = []
    private var currentTheme: EditorTheme = .axiomDark

    private let containerView = NSView()
    private let searchField = NSTextField()
    private let dividerView = NSView()
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()

    public init(onSelectFile: ((URL) -> Void)? = nil) {
        self.onSelectFile = onSelectFile

        let panel = FloatingPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false

        super.init(window: panel)
        panel.delegate = self

        setupUI(in: panel)
        applyTheme(currentTheme)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func present(relativeTo parentWindow: NSWindow?, projectIndex: ProjectIndex?, theme: EditorTheme) {
        currentTheme = theme
        allFiles = projectIndex?.allFiles ?? []
        searchField.stringValue = ""
        applyTheme(theme)
        refreshResults(query: "")

        guard let panel = window else { return }
        position(panel: panel, relativeTo: parentWindow)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
    }

    public func windowDidResignKey(_ notification: Notification) {
        close()
    }

    public func controlTextDidChange(_ obj: Notification) {
        refreshResults(query: searchField.stringValue)
    }

    public func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(delta: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(delta: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            confirmSelection()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        default:
            return false
        }
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        results.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard results.indices.contains(row) else { return nil }
        let node = results[row].node

        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = makeCellView()
        }

        let nameLabel = cell.viewWithTag(1) as? NSTextField
        let pathLabel = cell.viewWithTag(2) as? NSTextField

        nameLabel?.stringValue = node.name
        nameLabel?.textColor = Self.nsColor(currentTheme.foreground)

        let parentPath = Self.parentDirectoryPath(of: node.relativePath)
        pathLabel?.stringValue = parentPath
        pathLabel?.textColor = Self.nsColor(currentTheme.lineNumber)

        return cell
    }

    @objc private func handleRowClick(_ sender: Any?) {
        let row = tableView.clickedRow
        guard results.indices.contains(row) else { return }
        openResult(at: row)
    }

    private func setupUI(in panel: NSPanel) {
        containerView.frame = NSRect(origin: .zero, size: Self.panelSize)
        containerView.wantsLayer = true
        containerView.layer?.cornerRadius = 10
        containerView.layer?.masksToBounds = true
        containerView.layer?.borderWidth = 1
        panel.contentView = containerView

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Type a file name to open…"
        searchField.font = NSFont.systemFont(ofSize: 15, weight: .regular)
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.delegate = self
        containerView.addSubview(searchField)

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.wantsLayer = true
        containerView.addSubview(dividerView)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("QuickOpenColumn"))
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
            searchField.topAnchor.constraint(equalTo: containerView.topAnchor, constant: 12),
            searchField.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 14),
            searchField.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -14),
            searchField.heightAnchor.constraint(equalToConstant: 24),

            dividerView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            dividerView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            dividerView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            dividerView.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: dividerView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
        ])
    }

    private func refreshResults(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            results = allFiles.prefix(Self.maxResults).map {
                RankedResult(node: $0, match: FuzzyMatch(score: 0, matchedUTF16Offsets: []))
            }
        } else {
            var matched: [RankedResult] = []
            matched.reserveCapacity(min(allFiles.count, Self.maxResults))
            for file in allFiles {
                if let match = FuzzyMatcher.match(query: trimmed, candidate: file.relativePath) {
                    matched.append(RankedResult(node: file, match: match))
                }
            }
            matched.sort { lhs, rhs in
                if lhs.match.score != rhs.match.score {
                    return lhs.match.score > rhs.match.score
                }
                return lhs.node.relativePath < rhs.node.relativePath
            }
            if matched.count > Self.maxResults {
                matched.removeSubrange(Self.maxResults...)
            }
            results = matched
        }

        tableView.reloadData()
        if !results.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
    }

    private func moveSelection(delta: Int) {
        guard !results.isEmpty else { return }
        let current = tableView.selectedRow
        let base = current < 0 ? 0 : current
        let next = min(max(base + delta, 0), results.count - 1)
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    private func confirmSelection() {
        let row = tableView.selectedRow
        if results.indices.contains(row) {
            openResult(at: row)
        } else if !results.isEmpty {
            openResult(at: 0)
        } else {
            close()
        }
    }

    private func openResult(at row: Int) {
        let url = results[row].node.url
        close()
        onSelectFile?(url)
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

        let nameLabel = NSTextField(labelWithString: "")
        nameLabel.tag = 1
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentHuggingPriority(.required, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let pathLabel = NSTextField(labelWithString: "")
        pathLabel.tag = 2
        pathLabel.translatesAutoresizingMaskIntoConstraints = false
        pathLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        pathLabel.lineBreakMode = .byTruncatingHead
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cell.addSubview(nameLabel)
        cell.addSubview(pathLabel)

        NSLayoutConstraint.activate([
            nameLabel.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 14),
            nameLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            pathLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 10),
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -14),
            pathLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])

        return cell
    }

    private func applyTheme(_ theme: EditorTheme) {
        let appearanceName: NSAppearance.Name = theme.isDark ? .darkAqua : .aqua
        window?.appearance = NSAppearance(named: appearanceName)
        containerView.layer?.backgroundColor = Self.nsColor(theme.gutterBackground).cgColor
        containerView.layer?.borderColor = Self.nsColor(theme.gutterSeparator).cgColor
        dividerView.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).cgColor
        searchField.textColor = Self.nsColor(theme.foreground)
    }

    private static func parentDirectoryPath(of relativePath: String) -> String {
        guard let slashIndex = relativePath.lastIndex(of: "/") else {
            return ""
        }
        return String(relativePath[..<slashIndex])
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
