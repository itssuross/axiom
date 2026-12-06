import AppKit
import AxiomLSP
import AxiomRender
import Foundation

@MainActor
public final class ProblemsPanelViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    public enum Filter: Int, Sendable, Equatable {
        case all = 0
        case errors = 1
        case warnings = 2
    }

    public struct ProblemItem: Sendable, Equatable {
        public let fileURL: URL
        public let relativePath: String
        public let diagnostic: LSPDiagnostic

        public var severity: LSPDiagnosticSeverity {
            diagnostic.severity ?? .error
        }

        public var severityBadge: String {
            switch severity {
            case .error:
                return "ERR"
            case .warning:
                return "WARN"
            case .information:
                return "INFO"
            case .hint:
                return "HINT"
            }
        }

        public var lineNumber: Int {
            diagnostic.range.start.line + 1
        }

        public var columnNumber: Int {
            diagnostic.range.start.character + 1
        }

        public var locationText: String {
            "\(relativePath):\(lineNumber):\(columnNumber)"
        }

        public var codeAndSourceText: String {
            let sourceText = diagnostic.source?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let codeText = Self.formatCode(diagnostic.code)
            switch (sourceText.isEmpty, codeText.isEmpty) {
            case (false, false):
                return "\(sourceText)(\(codeText))"
            case (false, true):
                return sourceText
            case (true, false):
                return codeText
            case (true, true):
                return ""
            }
        }

        private static func formatCode(_ code: JSONValue?) -> String {
            guard let code else { return "" }
            switch code {
            case .string(let value):
                return value
            case .int(let value):
                return String(value)
            case .double(let value):
                return String(value)
            case .bool(let value):
                return value ? "true" : "false"
            case .null, .array, .object:
                return ""
            }
        }
    }

    private static let toolbarHeight: CGFloat = 28.0
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("AxiomProblemCell")

    private final class ProblemsTableView: NSTableView {
        var onReturnPressed: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 36 || event.keyCode == 76 {
                onReturnPressed?()
                return
            }
            super.keyDown(with: event)
        }
    }

    private final class ProblemCellView: NSTableCellView {
        let badgeLabel = NSTextField(labelWithString: "")
        let messageLabel = NSTextField(labelWithString: "")
        let sourceLabel = NSTextField(labelWithString: "")
        let locationLabel = NSTextField(labelWithString: "")

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setupViews()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        private func setupViews() {
            badgeLabel.translatesAutoresizingMaskIntoConstraints = false
            badgeLabel.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .bold)
            badgeLabel.alignment = .center
            badgeLabel.setContentHuggingPriority(.required, for: .horizontal)
            badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

            messageLabel.translatesAutoresizingMaskIntoConstraints = false
            messageLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
            messageLabel.lineBreakMode = .byTruncatingTail
            messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            sourceLabel.translatesAutoresizingMaskIntoConstraints = false
            sourceLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            sourceLabel.lineBreakMode = .byTruncatingTail
            sourceLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            sourceLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

            locationLabel.translatesAutoresizingMaskIntoConstraints = false
            locationLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            locationLabel.alignment = .right
            locationLabel.lineBreakMode = .byTruncatingMiddle
            locationLabel.setContentHuggingPriority(.required, for: .horizontal)
            locationLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

            addSubview(badgeLabel)
            addSubview(messageLabel)
            addSubview(sourceLabel)
            addSubview(locationLabel)

            NSLayoutConstraint.activate([
                badgeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                badgeLabel.widthAnchor.constraint(equalToConstant: 36),

                messageLabel.leadingAnchor.constraint(equalTo: badgeLabel.trailingAnchor, constant: 8),
                messageLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

                sourceLabel.leadingAnchor.constraint(greaterThanOrEqualTo: messageLabel.trailingAnchor, constant: 10),
                sourceLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

                locationLabel.leadingAnchor.constraint(equalTo: sourceLabel.trailingAnchor, constant: 10),
                locationLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                locationLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
    }

    public var onSelectProblem: ((URL, LSPRange) -> Void)?

    public private(set) var filter: Filter = .all
    public private(set) var allProblems: [ProblemItem] = []
    public private(set) var filteredProblems: [ProblemItem] = []

    public var totalProblemCount: Int {
        allProblems.count
    }

    public var errorCount: Int {
        allProblems.reduce(into: 0) { count, item in
            if item.severity == .error { count += 1 }
        }
    }

    public var warningCount: Int {
        allProblems.reduce(into: 0) { count, item in
            if item.severity == .warning { count += 1 }
        }
    }

    private var theme: EditorTheme

    private let toolbarGlassView = NSGlassEffectView(chromeCornerRadius: 10)
    private let toolbarView = NSView()
    private let toolbarSeparator = NSView()
    private let filterControl: NSSegmentedControl
    private let summaryLabel = NSTextField(labelWithString: "No problems")
    private let scrollView = NSScrollView()
    private let tableView = ProblemsTableView()
    private let emptyLabel = NSTextField(labelWithString: "No problems in workspace")

    public init(theme: EditorTheme = .axiomDark) {
        self.theme = theme
        self.filterControl = NSSegmentedControl(
            labels: ["All", "Errors", "Warnings"],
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
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 200))
        container.wantsLayer = true
        self.view = container

        toolbarGlassView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(toolbarGlassView)

        toolbarView.translatesAutoresizingMaskIntoConstraints = false
        toolbarGlassView.contentView = toolbarView

        toolbarSeparator.translatesAutoresizingMaskIntoConstraints = false
        toolbarSeparator.wantsLayer = true
        container.addSubview(toolbarSeparator)

        filterControl.translatesAutoresizingMaskIntoConstraints = false
        filterControl.segmentStyle = .rounded
        filterControl.controlSize = .small
        filterControl.selectedSegment = filter.rawValue
        filterControl.target = self
        filterControl.action = #selector(filterSegmentChanged(_:))
        toolbarView.addSubview(filterControl)

        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        summaryLabel.alignment = .right
        summaryLabel.lineBreakMode = .byTruncatingTail
        toolbarView.addSubview(summaryLabel)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ProblemColumn"))
        column.isEditable = false
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 24
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleDoubleClick(_:))
        tableView.onReturnPressed = { [weak self] in
            self?.activateSelectedRow()
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = tableView
        container.addSubview(scrollView)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        emptyLabel.alignment = .center
        container.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            toolbarGlassView.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
            toolbarGlassView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 3),
            toolbarGlassView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -3),
            toolbarGlassView.heightAnchor.constraint(equalToConstant: Self.toolbarHeight),

            toolbarView.topAnchor.constraint(equalTo: toolbarGlassView.topAnchor),
            toolbarView.leadingAnchor.constraint(equalTo: toolbarGlassView.leadingAnchor),
            toolbarView.trailingAnchor.constraint(equalTo: toolbarGlassView.trailingAnchor),
            toolbarView.bottomAnchor.constraint(equalTo: toolbarGlassView.bottomAnchor),

            filterControl.leadingAnchor.constraint(equalTo: toolbarView.leadingAnchor, constant: 10),
            filterControl.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),

            summaryLabel.leadingAnchor.constraint(greaterThanOrEqualTo: filterControl.trailingAnchor, constant: 12),
            summaryLabel.trailingAnchor.constraint(equalTo: toolbarView.trailingAnchor, constant: -10),
            summaryLabel.centerYAnchor.constraint(equalTo: toolbarView.centerYAnchor),

            toolbarSeparator.topAnchor.constraint(equalTo: toolbarGlassView.bottomAnchor, constant: 1),
            toolbarSeparator.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            toolbarSeparator.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            toolbarSeparator.heightAnchor.constraint(equalToConstant: 0.5),

            scrollView.topAnchor.constraint(equalTo: toolbarSeparator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])

        applyThemeStyling()
        rebuildFilteredProblems()
    }

    public func updateDiagnostics(_ diagnosticsByURL: [URL: [LSPDiagnostic]], workspaceRoot: URL?) {
        var collected: [ProblemItem] = []
        for (url, diagnostics) in diagnosticsByURL {
            let standardized = url.standardizedFileURL
            let relative = Self.relativePath(for: standardized, workspaceRoot: workspaceRoot)
            for diagnostic in diagnostics {
                collected.append(
                    ProblemItem(
                        fileURL: standardized,
                        relativePath: relative,
                        diagnostic: diagnostic
                    )
                )
            }
        }

        collected.sort { lhs, rhs in
            if lhs.relativePath != rhs.relativePath {
                return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
            }
            if lhs.severity.rawValue != rhs.severity.rawValue {
                return lhs.severity.rawValue < rhs.severity.rawValue
            }
            if lhs.diagnostic.range.start.line != rhs.diagnostic.range.start.line {
                return lhs.diagnostic.range.start.line < rhs.diagnostic.range.start.line
            }
            if lhs.diagnostic.range.start.character != rhs.diagnostic.range.start.character {
                return lhs.diagnostic.range.start.character < rhs.diagnostic.range.start.character
            }
            return lhs.diagnostic.message < rhs.diagnostic.message
        }

        allProblems = collected
        rebuildFilteredProblems()
    }

    public func setFilter(_ newFilter: Filter) {
        filter = newFilter
        if isViewLoaded {
            filterControl.selectedSegment = newFilter.rawValue
        }
        rebuildFilteredProblems()
    }

    public func selectProblem(at row: Int) {
        guard filteredProblems.indices.contains(row) else { return }
        let item = filteredProblems[row]
        onSelectProblem?(item.fileURL, item.diagnostic.range)
    }

    public func updateTheme(_ theme: EditorTheme) {
        self.theme = theme
        if isViewLoaded {
            applyThemeStyling()
            tableView.reloadData()
        }
    }

    public func focusTable() {
        _ = view
        view.window?.makeFirstResponder(tableView)
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        filteredProblems.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredProblems.indices.contains(row) else { return nil }
        let item = filteredProblems[row]

        let cell: ProblemCellView
        if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? ProblemCellView {
            cell = reused
        } else {
            cell = ProblemCellView()
            cell.identifier = Self.cellIdentifier
        }

        cell.badgeLabel.stringValue = item.severityBadge
        cell.badgeLabel.textColor = badgeColor(for: item.severity)
        cell.messageLabel.stringValue = item.diagnostic.message
        cell.messageLabel.textColor = Self.nsColor(theme.foreground)

        let codeAndSource = item.codeAndSourceText
        cell.sourceLabel.stringValue = codeAndSource
        cell.sourceLabel.isHidden = codeAndSource.isEmpty
        cell.sourceLabel.textColor = Self.nsColor(theme.lineNumber)

        cell.locationLabel.stringValue = item.locationText
        cell.locationLabel.textColor = Self.nsColor(theme.lineNumber)

        return cell
    }

    @objc private func filterSegmentChanged(_ sender: NSSegmentedControl) {
        guard let selected = Filter(rawValue: sender.selectedSegment) else { return }
        setFilter(selected)
    }

    @objc private func handleDoubleClick(_ sender: Any?) {
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        selectProblem(at: row)
    }

    private func activateSelectedRow() {
        selectProblem(at: tableView.selectedRow)
    }

    private func rebuildFilteredProblems() {
        switch filter {
        case .all:
            filteredProblems = allProblems
        case .errors:
            filteredProblems = allProblems.filter { $0.severity == .error }
        case .warnings:
            filteredProblems = allProblems.filter { $0.severity == .warning }
        }

        if isViewLoaded {
            updateSummaryText()
            emptyLabel.isHidden = !filteredProblems.isEmpty
            tableView.reloadData()
        }
    }

    private func updateSummaryText() {
        let errors = errorCount
        let warnings = warningCount
        let total = allProblems.count

        if total == 0 {
            summaryLabel.stringValue = "No problems"
            emptyLabel.stringValue = "No problems in workspace"
            return
        }

        let errText = errors == 1 ? "1 error" : "\(errors) errors"
        let warnText = warnings == 1 ? "1 warning" : "\(warnings) warnings"
        let otherCount = total - errors - warnings
        if otherCount > 0 {
            summaryLabel.stringValue = "\(errText), \(warnText), \(otherCount) other"
        } else {
            summaryLabel.stringValue = "\(errText), \(warnText)"
        }

        switch filter {
        case .all:
            emptyLabel.stringValue = "No problems in workspace"
        case .errors:
            emptyLabel.stringValue = "No errors in workspace"
        case .warnings:
            emptyLabel.stringValue = "No warnings in workspace"
        }
    }

    private func badgeColor(for severity: LSPDiagnosticSeverity) -> NSColor {
        switch severity {
        case .error:
            return Self.nsColor(theme.diagnosticError)
        case .warning:
            return Self.nsColor(theme.diagnosticWarning)
        case .information:
            return Self.nsColor(theme.cursor)
        case .hint:
            return Self.nsColor(theme.lineNumber)
        }
    }

    private func applyThemeStyling() {
        view.layer?.backgroundColor = Self.nsColor(theme.background).cgColor
        toolbarGlassView.applyChromeTheme(theme)
        toolbarSeparator.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).withAlphaComponent(0.5).cgColor
        summaryLabel.textColor = .secondaryLabelColor
        emptyLabel.textColor = .secondaryLabelColor
    }

    private static func relativePath(for url: URL, workspaceRoot: URL?) -> String {
        guard let root = workspaceRoot?.standardizedFileURL else {
            return url.lastPathComponent
        }
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        if url.path.hasPrefix(rootPath) {
            return String(url.path.dropFirst(rootPath.count))
        }
        let resolvedRoot = root.resolvingSymlinksInPath().path
        let resolvedRootPrefix = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        let resolvedFile = url.resolvingSymlinksInPath().path
        if resolvedFile.hasPrefix(resolvedRootPrefix) {
            return String(resolvedFile.dropFirst(resolvedRootPrefix.count))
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
