import AppKit
import AxiomFS
import AxiomRender
import Dispatch
import Foundation

@MainActor
public final class ProjectSearchSidebarViewController: NSViewController,
    NSOutlineViewDataSource,
    NSOutlineViewDelegate,
    NSSearchFieldDelegate
{
    private static let fileCellIdentifier = NSUserInterfaceItemIdentifier("AxiomSearchFileCell")
    private static let matchCellIdentifier = NSUserInterfaceItemIdentifier("AxiomSearchMatchCell")
    private static let debounceMilliseconds = 120
    private static let autoExpandMatchThreshold = 200

    private final class FileGroupItem {
        let result: FileSearchResult
        let matches: [MatchItem]

        init(result: FileSearchResult) {
            self.result = result
            self.matches = result.matches.map(MatchItem.init)
        }
    }

    private final class MatchItem {
        let match: SearchMatch

        init(match: SearchMatch) {
            self.match = match
        }
    }

    private final class SearchOutlineView: NSOutlineView {
        var onReturnPressed: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 36 || event.keyCode == 76 {
                onReturnPressed?()
                return
            }
            super.keyDown(with: event)
        }
    }

    private final class FileGroupCellView: NSTableCellView {
        let countLabel = NSTextField(labelWithString: "")
    }

    private final class MatchCellView: NSTableCellView {
        let lineNumberLabel = NSTextField(labelWithString: "")
    }

    public var onSelectMatch: ((SearchMatch) -> Void)?
    public var onDidReplaceAll: (() -> Void)?
    public var dirtyOpenFileURLsProvider: (() -> Set<URL>)?
    public private(set) var activeReplacePreviewController: ProjectReplacePreviewPanelController?

    private var projectIndex: ProjectIndex?
    private var currentTheme: EditorTheme = .axiomDark
    private var fileGroups: [FileGroupItem] = []
    private var currentReport: ProjectSearchReport? {
        didSet { reportGeneration &+= 1 }
    }
    private var reportGeneration: UInt64 = 0
    private var isPreparingReplacePreview = false
    private var searchErrorMessage: String?
    private var searchGeneration: UInt64 = 0
    private var searchCancellation: ProjectScanCancellation?
    private var debounceWorkItem: DispatchWorkItem?

    private let controlsContainer = NSView()
    private let searchField = NSSearchField()
    private let caseSensitiveButton = NSButton()
    private let wholeWordButton = NSButton()
    private let regexButton = NSButton()
    private let replaceField = NSTextField()
    private let replaceAllButton = NSButton()
    private let summaryLabel = NSTextField(labelWithString: "")
    private let controlsSeparator = NSView()
    private let rightBorder = NSView()
    private let scrollView = NSScrollView()
    private let outlineView = SearchOutlineView()

    public init(
        onSelectMatch: ((SearchMatch) -> Void)? = nil,
        onDidReplaceAll: (() -> Void)? = nil
    ) {
        self.onSelectMatch = onSelectMatch
        self.onDidReplaceAll = onDidReplaceAll
        super.init(nibName: nil, bundle: nil)
    }

    deinit {
        searchCancellation?.cancel()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: FileTreeSidebarViewController.defaultWidth, height: 600))
        container.wantsLayer = true
        self.view = container

        controlsContainer.translatesAutoresizingMaskIntoConstraints = false
        controlsContainer.wantsLayer = true
        container.addSubview(controlsContainer)

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Search in Project"
        searchField.font = NSFont.systemFont(ofSize: 12)
        searchField.controlSize = .small
        searchField.sendsSearchStringImmediately = false
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchFieldSubmitted(_:))
        controlsContainer.addSubview(searchField)

        configureToggleButton(caseSensitiveButton, title: "Aa", toolTip: "Match Case")
        configureToggleButton(wholeWordButton, title: "W", toolTip: "Match Whole Word")
        configureToggleButton(regexButton, title: ".*", toolTip: "Use Regular Expression")

        let optionsStack = NSStackView(views: [caseSensitiveButton, wholeWordButton, regexButton])
        optionsStack.orientation = .horizontal
        optionsStack.alignment = .centerY
        optionsStack.spacing = 4
        optionsStack.translatesAutoresizingMaskIntoConstraints = false
        controlsContainer.addSubview(optionsStack)

        replaceField.translatesAutoresizingMaskIntoConstraints = false
        replaceField.placeholderString = "Replace"
        replaceField.font = NSFont.systemFont(ofSize: 12)
        replaceField.controlSize = .small
        replaceField.bezelStyle = .roundedBezel
        replaceField.lineBreakMode = .byTruncatingTail
        controlsContainer.addSubview(replaceField)

        replaceAllButton.translatesAutoresizingMaskIntoConstraints = false
        replaceAllButton.title = "Replace All"
        replaceAllButton.bezelStyle = .rounded
        replaceAllButton.controlSize = .small
        replaceAllButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        replaceAllButton.target = self
        replaceAllButton.action = #selector(replaceAllClicked(_:))
        replaceAllButton.isEnabled = false
        replaceAllButton.setContentHuggingPriority(.required, for: .horizontal)
        replaceAllButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        controlsContainer.addSubview(replaceAllButton)

        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        summaryLabel.lineBreakMode = .byTruncatingTail
        controlsContainer.addSubview(summaryLabel)

        controlsSeparator.translatesAutoresizingMaskIntoConstraints = false
        controlsSeparator.wantsLayer = true
        container.addSubview(controlsSeparator)

        rightBorder.translatesAutoresizingMaskIntoConstraints = false
        rightBorder.wantsLayer = true
        container.addSubview(rightBorder)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ProjectSearchColumn"))
        column.isEditable = false
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.rowSizeStyle = .custom
        outlineView.rowHeight = 22
        outlineView.indentationPerLevel = 12
        outlineView.backgroundColor = .clear
        outlineView.selectionHighlightStyle = .regular
        outlineView.allowsMultipleSelection = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(handleRowClick(_:))
        outlineView.onReturnPressed = { [weak self] in
            self?.activateSelectedRow()
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = outlineView
        container.addSubview(scrollView)
        let cornerSafeArea = container.layoutGuide(for: .safeArea(cornerAdaptation: .vertical))

        NSLayoutConstraint.activate([
            controlsContainer.topAnchor.constraint(equalTo: container.topAnchor),
            controlsContainer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            controlsContainer.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor),

            searchField.topAnchor.constraint(equalTo: controlsContainer.topAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: controlsContainer.leadingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: controlsContainer.trailingAnchor, constant: -8),

            optionsStack.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6),
            optionsStack.leadingAnchor.constraint(equalTo: controlsContainer.leadingAnchor, constant: 8),
            optionsStack.trailingAnchor.constraint(lessThanOrEqualTo: controlsContainer.trailingAnchor, constant: -8),

            replaceField.topAnchor.constraint(equalTo: optionsStack.bottomAnchor, constant: 6),
            replaceField.leadingAnchor.constraint(equalTo: controlsContainer.leadingAnchor, constant: 8),
            replaceField.trailingAnchor.constraint(equalTo: replaceAllButton.leadingAnchor, constant: -6),

            replaceAllButton.centerYAnchor.constraint(equalTo: replaceField.centerYAnchor),
            replaceAllButton.trailingAnchor.constraint(equalTo: controlsContainer.trailingAnchor, constant: -8),

            summaryLabel.topAnchor.constraint(equalTo: replaceField.bottomAnchor, constant: 6),
            summaryLabel.leadingAnchor.constraint(equalTo: controlsContainer.leadingAnchor, constant: 10),
            summaryLabel.trailingAnchor.constraint(equalTo: controlsContainer.trailingAnchor, constant: -8),
            summaryLabel.bottomAnchor.constraint(equalTo: controlsContainer.bottomAnchor, constant: -6),

            controlsSeparator.topAnchor.constraint(equalTo: controlsContainer.bottomAnchor),
            controlsSeparator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            controlsSeparator.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor),
            controlsSeparator.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: controlsSeparator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: cornerSafeArea.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: cornerSafeArea.bottomAnchor, constant: -4),

            rightBorder.topAnchor.constraint(equalTo: container.topAnchor),
            rightBorder.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rightBorder.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            rightBorder.widthAnchor.constraint(equalToConstant: 1),
        ])

        applyTheme(currentTheme)
    }

    public func focusSearchField(prefill: String?) {
        _ = view
        if let prefill, !prefill.isEmpty {
            searchField.stringValue = prefill
            scheduleSearch(immediate: true)
        }
        view.window?.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }

    public func update(projectIndex: ProjectIndex?, theme: EditorTheme) {
        let indexChanged = self.projectIndex != projectIndex
        self.projectIndex = projectIndex
        self.currentTheme = theme
        _ = view

        applyTheme(theme)

        if indexChanged && !searchField.stringValue.isEmpty {
            scheduleSearch(immediate: false)
        } else if !fileGroups.isEmpty {
            let expanded = collectExpandedPaths()
            outlineView.reloadData()
            restoreExpandedPaths(expanded)
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as AnyObject?) === searchField else { return }
        scheduleSearch(immediate: false)
    }

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let group = item as? FileGroupItem {
            return group.matches.count
        }
        return fileGroups.count
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let group = item as? FileGroupItem {
            return group.matches[index]
        }
        return fileGroups[index]
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is FileGroupItem
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let group = item as? FileGroupItem {
            let cell = (outlineView.makeView(withIdentifier: Self.fileCellIdentifier, owner: self) as? FileGroupCellView)
                ?? makeFileGroupCellView()
            let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
            cell.imageView?.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            cell.imageView?.contentTintColor = .secondaryLabelColor
            cell.textField?.stringValue = group.result.relativePath
            cell.textField?.textColor = Self.nsColor(currentTheme.foreground)
            cell.countLabel.stringValue = "\(group.matches.count)"
            cell.countLabel.textColor = .secondaryLabelColor
            return cell
        }

        if let matchItem = item as? MatchItem {
            let cell = (outlineView.makeView(withIdentifier: Self.matchCellIdentifier, owner: self) as? MatchCellView)
                ?? makeMatchCellView()
            cell.lineNumberLabel.stringValue = "\(matchItem.match.lineNumber)"
            cell.lineNumberLabel.textColor = .secondaryLabelColor
            cell.textField?.stringValue = matchItem.match.linePreview.trimmingCharacters(in: .whitespaces)
            cell.textField?.textColor = Self.nsColor(currentTheme.foreground)
            return cell
        }

        return nil
    }

    @objc private func searchFieldSubmitted(_ sender: Any?) {
        scheduleSearch(immediate: true)
    }

    @objc private func optionToggled(_ sender: Any?) {
        scheduleSearch(immediate: true)
    }

    @objc private func handleRowClick(_ sender: Any?) {
        let row = outlineView.clickedRow
        guard row >= 0 else { return }
        activateRow(row)
    }

    @objc private func replaceAllClicked(_ sender: Any?) {
        Task { [weak self] in await self?.presentReplacePreview() }
    }

    public func presentReplacePreview() async {
        guard let report = currentReport,
              report.totalMatchCount > 0,
              !isPreparingReplacePreview, activeReplacePreviewController == nil
        else {
            return
        }

        isPreparingReplacePreview = true
        defer { isPreparingReplacePreview = false }
        let replacement = replaceField.stringValue
        let generation = reportGeneration
        let queryGeneration = searchGeneration
        let preview = await Task.detached(priority: .userInitiated) {
            ProjectSearcher.previewReplacements(in: report, replacement: replacement)
        }.value
        guard reportGeneration == generation, searchGeneration == queryGeneration,
              replaceField.stringValue == replacement else { return }

        let dirtyOpenURLs = dirtyOpenFileURLsProvider?() ?? []
        let previewController = ProjectReplacePreviewPanelController(
            preview: preview,
            theme: currentTheme,
            dirtyOpenFileURLs: dirtyOpenURLs,
            onConfirm: { [weak self] confirmedPreview, includedMatchIDs in
                guard let self else { return }
                self.activeReplacePreviewController = nil
                self.applyConfirmedReplacement(preview: confirmedPreview, includedMatchIDs: includedMatchIDs)
            },
            onCancel: { [weak self] in
                self?.activeReplacePreviewController = nil
            }
        )
        activeReplacePreviewController = previewController
        previewController.present(relativeTo: view.window)
    }

    private func applyConfirmedReplacement(
        preview: ProjectReplacePreview,
        includedMatchIDs: Set<String>
    ) {
        guard !includedMatchIDs.isEmpty else { return }
        replaceAllButton.isEnabled = false

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                _ = try ProjectSearcher.applyReplacementPreview(preview, includedMatchIDs: includedMatchIDs)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.onDidReplaceAll?()
                    self.scheduleSearch(immediate: true)
                }
            } catch {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.replaceAllButton.isEnabled = (self.currentReport?.totalMatchCount ?? 0) > 0
                    let errorAlert = NSAlert()
                    errorAlert.alertStyle = .critical
                    errorAlert.messageText = "Replace All Failed"
                    errorAlert.informativeText = message
                    errorAlert.runModal()
                }
            }
        }
    }

    internal func setReplacementTextForTesting(_ text: String) {
        _ = view
        replaceField.stringValue = text
    }

    internal func setReportForTesting(_ report: ProjectSearchReport) {
        _ = view
        currentReport = report
        fileGroups = report.fileResults.map(FileGroupItem.init)
        replaceAllButton.isEnabled = report.totalMatchCount > 0
        updateSummaryLabel()
        outlineView.reloadData()
    }

    private func activateSelectedRow() {
        let row = outlineView.selectedRow
        guard row >= 0 else { return }
        activateRow(row)
    }

    private func activateRow(_ row: Int) {
        let item = outlineView.item(atRow: row)
        if let group = item as? FileGroupItem {
            if outlineView.isItemExpanded(group) {
                outlineView.collapseItem(group)
            } else {
                outlineView.expandItem(group)
            }
        } else if let matchItem = item as? MatchItem {
            onSelectMatch?(matchItem.match)
        }
    }

    private func scheduleSearch(immediate: Bool) {
        searchCancellation?.cancel()
        searchCancellation = nil
        searchGeneration &+= 1
        let generation = searchGeneration
        debounceWorkItem?.cancel()
        debounceWorkItem = nil

        if immediate || searchField.stringValue.isEmpty {
            executeSearch()
            return
        }

        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.searchGeneration == generation else { return }
                self.executeSearch()
            }
        }
        debounceWorkItem = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .milliseconds(Self.debounceMilliseconds),
            execute: item
        )
    }

    private func executeSearch() {
        let generation = searchGeneration
        let pattern = searchField.stringValue

        guard !pattern.isEmpty, let index = projectIndex else {
            fileGroups = []
            currentReport = nil
            searchErrorMessage = nil
            replaceAllButton.isEnabled = false
            updateSummaryLabel()
            outlineView.reloadData()
            return
        }

        let query = ProjectSearchQuery(
            pattern: pattern,
            isCaseSensitive: caseSensitiveButton.state == .on,
            isWholeWord: wholeWordButton.state == .on,
            isRegex: regexButton.state == .on
        )

        let cancellation = ProjectScanCancellation()
        searchCancellation = cancellation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome: Result<ProjectSearchReport, ProjectSearchError>
            do {
                let report = try ProjectSearcher.search(query: query, in: index, cancellation: cancellation)
                outcome = .success(report)
            } catch is CancellationError {
                return
            } catch let error as ProjectSearchError {
                outcome = .failure(error)
            } catch {
                outcome = .failure(.invalidRegex(error.localizedDescription))
            }

            Task { @MainActor [weak self] in
                guard let self, self.searchGeneration == generation else { return }
                switch outcome {
                case .success(let report):
                    self.currentReport = report
                    self.searchErrorMessage = nil
                    self.fileGroups = report.fileResults.map(FileGroupItem.init)
                    self.replaceAllButton.isEnabled = report.totalMatchCount > 0
                    self.updateSummaryLabel()
                    self.outlineView.reloadData()
                    if report.totalMatchCount <= Self.autoExpandMatchThreshold {
                        for group in self.fileGroups {
                            self.outlineView.expandItem(group)
                        }
                    }
                case .failure(let error):
                    self.currentReport = nil
                    self.fileGroups = []
                    self.replaceAllButton.isEnabled = false
                    switch error {
                    case .emptyPattern:
                        self.searchErrorMessage = nil
                    case .invalidRegex:
                        self.searchErrorMessage = "Invalid regex"
                    }
                    self.updateSummaryLabel()
                    self.outlineView.reloadData()
                }
            }
        }
    }

    private func updateSummaryLabel() {
        if let searchErrorMessage {
            summaryLabel.stringValue = searchErrorMessage
            summaryLabel.textColor = Self.nsColor(currentTheme.diagnosticError)
            return
        }

        summaryLabel.textColor = .secondaryLabelColor
        guard let report = currentReport else {
            summaryLabel.stringValue = ""
            return
        }

        if report.totalMatchCount == 0 {
            summaryLabel.stringValue = "No results"
        } else {
            let truncatedSuffix = report.isTruncated ? "+" : ""
            summaryLabel.stringValue = "\(report.totalMatchCount)\(truncatedSuffix) results in \(report.fileResults.count) files"
        }
    }

    private func configureToggleButton(_ button: NSButton, title: String, toolTip: String) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.title = title
        button.toolTip = toolTip
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .recessed
        button.controlSize = .small
        button.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        button.target = self
        button.action = #selector(optionToggled(_:))
    }

    private func makeFileGroupCellView() -> FileGroupCellView {
        let cell = FileGroupCellView()
        cell.identifier = Self.fileCellIdentifier

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyDown

        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let countLabel = cell.countLabel
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        countLabel.alignment = .right
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        cell.addSubview(icon)
        cell.addSubview(label)
        cell.addSubview(countLabel)
        cell.imageView = icon
        cell.textField = label

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),

            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(lessThanOrEqualTo: countLabel.leadingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            countLabel.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            countLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])

        return cell
    }

    private func makeMatchCellView() -> MatchCellView {
        let cell = MatchCellView()
        cell.identifier = Self.matchCellIdentifier

        let lineLabel = cell.lineNumberLabel
        lineLabel.translatesAutoresizingMaskIntoConstraints = false
        lineLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        lineLabel.alignment = .right
        lineLabel.setContentHuggingPriority(.required, for: .horizontal)
        lineLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let preview = NSTextField(labelWithString: "")
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        preview.lineBreakMode = .byTruncatingTail
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cell.addSubview(lineLabel)
        cell.addSubview(preview)
        cell.textField = preview

        NSLayoutConstraint.activate([
            lineLabel.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            lineLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            lineLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),

            preview.leadingAnchor.constraint(equalTo: lineLabel.trailingAnchor, constant: 6),
            preview.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            preview.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])

        return cell
    }

    private func collectExpandedPaths() -> Set<String> {
        var expanded = Set<String>()
        for group in fileGroups where outlineView.isItemExpanded(group) {
            expanded.insert(group.result.relativePath)
        }
        return expanded
    }

    private func restoreExpandedPaths(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        for group in fileGroups where paths.contains(group.result.relativePath) {
            outlineView.expandItem(group)
        }
    }

    private func applyTheme(_ theme: EditorTheme) {
        controlsSeparator.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).cgColor
        rightBorder.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).cgColor
        updateSummaryLabel()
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
