import AppKit
import AxiomFS
import AxiomRender
import Foundation

@MainActor
public final class ProjectReplacePreviewPanelController: NSWindowController,
    NSOutlineViewDataSource,
    NSOutlineViewDelegate,
    NSWindowDelegate
{
    private static let defaultSize = NSSize(width: 680, height: 480)
    private static let fileCellIdentifier = NSUserInterfaceItemIdentifier("AxiomReplacePreviewFileCell")
    private static let matchCellIdentifier = NSUserInterfaceItemIdentifier("AxiomReplacePreviewMatchCell")
    private static let initialExpandedFileLimit = 20
    private static let initialExpandedMatchBudget = 100
    private static let maxPreviewLinesPerSide = 6
    private static let diffLineHeight: CGFloat = 15.0
    private static let matchRowVerticalChrome: CGFloat = 8.0

    private final class FileRowItem {
        let preview: FileReplacementPreview
        let matchItems: [MatchRowItem]

        init(preview: FileReplacementPreview) {
            self.preview = preview
            self.matchItems = preview.matches.map { MatchRowItem(preview: $0, isStale: preview.isStale) }
        }
    }

    private final class MatchRowItem {
        let preview: SearchMatchReplacementPreview
        let isStale: Bool

        init(preview: SearchMatchReplacementPreview, isStale: Bool) {
            self.preview = preview
            self.isStale = isStale
        }
    }

    private final class FilePreviewCellView: NSTableCellView {
        let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        let pathLabel = NSTextField(labelWithString: "")
        let countLabel = NSTextField(labelWithString: "")
        let staleBadge = NSTextField(labelWithString: "Stale")
        var relativePath: String = ""
    }

    private final class MatchPreviewCellView: NSTableCellView {
        let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        let lineLabel = NSTextField(labelWithString: "")
        let beforeLabel = NSTextField(labelWithString: "")
        let afterLabel = NSTextField(labelWithString: "")
        var matchID: String = ""
    }

    public let preview: ProjectReplacePreview
    public private(set) var includedMatchIDs: Set<String>

    public var onConfirm: ((ProjectReplacePreview, Set<String>) -> Void)?
    public var onCancel: (() -> Void)?

    public var selectedMatchCount: Int {
        includedMatchIDs.count
    }

    public var selectedFileCount: Int {
        preview.files.reduce(0) { count, file in
            let hasIncluded = !file.isStale && file.matches.contains { includedMatchIDs.contains($0.id) }
            return count + (hasIncluded ? 1 : 0)
        }
    }

    public var summaryText: String {
        summaryLabel.stringValue
    }

    public var warningText: String {
        warningLabel.stringValue
    }

    public var isApplyEnabled: Bool {
        applyButton.isEnabled
    }

    private let theme: EditorTheme
    private let fileItems: [FileRowItem]
    private let fileItemByPath: [String: FileRowItem]
    private let matchLocationByID: [String: (fileItem: FileRowItem, matchItem: MatchRowItem)]
    private let dirtyMatchedFileCount: Int
    private var didCompleteDismissal = false
    private weak var presentedParentWindow: NSWindow?

    private let headerGlassView = NSGlassEffectView(chromeCornerRadius: 10)
    private let titleLabel = NSTextField(labelWithString: "Replace Preview")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let warningBanner = NSView()
    private let warningLabel = NSTextField(wrappingLabelWithString: "")
    private let scrollView = NSScrollView()
    private let outlineView = NSOutlineView()
    private let selectAllButton = NSButton()
    private let deselectAllButton = NSButton()
    private let cancelButton = NSButton()
    private let applyButton = NSButton()

    public init(
        preview: ProjectReplacePreview,
        theme: EditorTheme,
        dirtyOpenFileURLs: Set<URL> = [],
        onConfirm: ((ProjectReplacePreview, Set<String>) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.preview = preview
        self.theme = theme
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        let createdFileItems = preview.files.map(FileRowItem.init)
        self.fileItems = createdFileItems

        var byPath: [String: FileRowItem] = [:]
        byPath.reserveCapacity(createdFileItems.count)
        var byMatchID: [String: (fileItem: FileRowItem, matchItem: MatchRowItem)] = [:]
        byMatchID.reserveCapacity(preview.totalMatchCount)
        for fileItem in createdFileItems {
            byPath[fileItem.preview.relativePath] = fileItem
            for matchItem in fileItem.matchItems {
                byMatchID[matchItem.preview.id] = (fileItem, matchItem)
            }
        }
        self.fileItemByPath = byPath
        self.matchLocationByID = byMatchID

        let standardizedDirty = Set(dirtyOpenFileURLs.map(\.standardizedFileURL))
        self.dirtyMatchedFileCount = preview.files.reduce(0) { count, file in
            count + (!file.isStale && standardizedDirty.contains(file.fileURL.standardizedFileURL) ? 1 : 0)
        }

        var initialIncluded = Set<String>()
        for file in preview.files where !file.isStale {
            for match in file.matches {
                initialIncluded.insert(match.id)
            }
        }
        self.includedMatchIDs = initialIncluded

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Replace Preview"
        panel.minSize = NSSize(width: 520, height: 340)
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)

        super.init(window: panel)
        panel.delegate = self

        setupUI(in: panel)
        updateSummaryAndControls()
        outlineView.reloadData()

        var expandedFiles = 0
        var expandedMatches = 0
        for item in fileItems {
            let matchesInFile = item.matchItems.count
            let withinBudget = expandedFiles < Self.initialExpandedFileLimit
                && expandedMatches + matchesInFile <= Self.initialExpandedMatchBudget
            if expandedFiles == 0 || withinBudget {
                outlineView.expandItem(item)
                expandedFiles += 1
                expandedMatches += matchesInFile
            }
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func present(relativeTo parentWindow: NSWindow?) {
        guard let panel = window else { return }
        if let parentWindow {
            presentedParentWindow = parentWindow
            parentWindow.beginSheet(panel, completionHandler: nil)
        } else {
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        }
    }

    public func setFileIncluded(_ included: Bool, relativePath: String) {
        guard let fileItem = fileItemByPath[relativePath], !fileItem.preview.isStale else {
            return
        }
        for match in fileItem.preview.matches {
            if included {
                includedMatchIDs.insert(match.id)
            } else {
                includedMatchIDs.remove(match.id)
            }
        }
        updateSummaryAndControls()
        outlineView.reloadItem(fileItem, reloadChildren: true)
    }

    public func setMatchIncluded(_ included: Bool, matchID: String) {
        guard let location = matchLocationByID[matchID], !location.fileItem.preview.isStale else {
            return
        }
        if included {
            includedMatchIDs.insert(matchID)
        } else {
            includedMatchIDs.remove(matchID)
        }
        updateSummaryAndControls()
        outlineView.reloadItem(location.fileItem, reloadChildren: false)
        outlineView.reloadItem(location.matchItem, reloadChildren: false)
    }

    public func confirmApply() {
        guard !didCompleteDismissal, selectedMatchCount > 0 else { return }
        didCompleteDismissal = true
        let selected = includedMatchIDs
        let targetPreview = preview
        let confirmHandler = onConfirm
        onConfirm = nil
        onCancel = nil
        dismissSheetOrWindow()
        confirmHandler?(targetPreview, selected)
    }

    public func cancel() {
        guard !didCompleteDismissal else { return }
        didCompleteDismissal = true
        let cancelHandler = onCancel
        onConfirm = nil
        onCancel = nil
        dismissSheetOrWindow()
        cancelHandler?()
    }

    public func windowWillClose(_ notification: Notification) {
        presentedParentWindow = nil
        guard !didCompleteDismissal else { return }
        didCompleteDismissal = true
        let cancelHandler = onCancel
        onConfirm = nil
        onCancel = nil
        cancelHandler?()
    }

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let fileItem = item as? FileRowItem {
            return fileItem.matchItems.count
        }
        return fileItems.count
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let fileItem = item as? FileRowItem {
            return fileItem.matchItems[index]
        }
        return fileItems[index]
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        item is FileRowItem
    }

    public func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if item is FileRowItem {
            return 26
        }
        guard let matchItem = item as? MatchRowItem else { return 38 }
        let beforeLines = Self.formatDiffBlock(
            prefix: "- ",
            text: matchItem.preview.beforeLine,
            maxLines: Self.maxPreviewLinesPerSide
        ).lineCount
        let afterLines = matchItem.isStale
            ? 1
            : Self.formatDiffBlock(
                prefix: "+ ",
                text: matchItem.preview.afterLine,
                maxLines: Self.maxPreviewLinesPerSide
            ).lineCount
        return max(38, CGFloat(beforeLines + afterLines) * Self.diffLineHeight + Self.matchRowVerticalChrome)
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let fileItem = item as? FileRowItem {
            let cell = (outlineView.makeView(withIdentifier: Self.fileCellIdentifier, owner: self) as? FilePreviewCellView)
                ?? makeFileCellView()
            let file = fileItem.preview
            cell.relativePath = file.relativePath
            cell.pathLabel.stringValue = file.relativePath
            cell.pathLabel.textColor = NSColor(themeColor: theme.foreground)

            let includedCount = file.isStale
                ? 0
                : file.matches.reduce(0) { $0 + (includedMatchIDs.contains($1.id) ? 1 : 0) }
            cell.countLabel.stringValue = "\(includedCount)/\(file.matches.count)"
            cell.countLabel.textColor = .secondaryLabelColor

            cell.staleBadge.isHidden = !file.isStale
            cell.staleBadge.textColor = NSColor(themeColor: theme.diagnosticWarning)

            cell.checkbox.isEnabled = !file.isStale
            if file.isStale || includedCount == 0 {
                cell.checkbox.state = .off
            } else if includedCount == file.matches.count {
                cell.checkbox.state = .on
            } else {
                cell.checkbox.state = .mixed
            }
            return cell
        }

        if let matchItem = item as? MatchRowItem {
            let cell = (outlineView.makeView(withIdentifier: Self.matchCellIdentifier, owner: self) as? MatchPreviewCellView)
                ?? makeMatchCellView()
            let previewItem = matchItem.preview
            cell.matchID = previewItem.id
            cell.checkbox.isEnabled = !matchItem.isStale
            cell.checkbox.state = (!matchItem.isStale && includedMatchIDs.contains(previewItem.id)) ? .on : .off
            cell.lineLabel.stringValue = ":\(previewItem.match.lineNumber)"
            cell.lineLabel.textColor = .secondaryLabelColor

            let beforeFormatted = Self.formatDiffBlock(
                prefix: "- ",
                text: previewItem.beforeLine,
                maxLines: Self.maxPreviewLinesPerSide
            )
            cell.beforeLabel.stringValue = beforeFormatted.text
            cell.beforeLabel.textColor = NSColor(themeColor: theme.diagnosticError)

            if matchItem.isStale {
                cell.afterLabel.stringValue = "File changed on disk since searching"
                cell.afterLabel.textColor = NSColor(themeColor: theme.diagnosticWarning)
            } else {
                let afterFormatted = Self.formatDiffBlock(
                    prefix: "+ ",
                    text: previewItem.afterLine,
                    maxLines: Self.maxPreviewLinesPerSide
                )
                cell.afterLabel.stringValue = afterFormatted.text
                cell.afterLabel.textColor = NSColor(themeColor: theme.gitAdded)
            }
            return cell
        }

        return nil
    }

    private func setupUI(in panel: NSPanel) {
        let root = NSView(frame: NSRect(origin: .zero, size: Self.defaultSize))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(themeColor: theme.background).cgColor
        panel.contentView = root

        headerGlassView.translatesAutoresizingMaskIntoConstraints = false
        headerGlassView.applyChromeTheme(theme)
        root.addSubview(headerGlassView)

        let headerContent = NSView()
        headerContent.translatesAutoresizingMaskIntoConstraints = false
        headerGlassView.contentView = headerContent

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = NSColor(themeColor: theme.foreground)
        headerContent.addSubview(titleLabel)

        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        headerContent.addSubview(summaryLabel)

        warningBanner.translatesAutoresizingMaskIntoConstraints = false
        warningBanner.wantsLayer = true
        warningBanner.layer?.cornerRadius = 8
        warningBanner.layer?.backgroundColor = NSColor(themeColor: theme.diagnosticWarning)
            .withAlphaComponent(0.14).cgColor
        root.addSubview(warningBanner)

        warningLabel.translatesAutoresizingMaskIntoConstraints = false
        warningLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        warningLabel.textColor = NSColor(themeColor: theme.diagnosticWarning)
        warningBanner.addSubview(warningLabel)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ReplacePreviewColumn"))
        column.isEditable = false
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.backgroundColor = .clear
        outlineView.selectionHighlightStyle = .none
        outlineView.indentationPerLevel = 16
        outlineView.dataSource = self
        outlineView.delegate = self

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = outlineView
        root.addSubview(scrollView)

        selectAllButton.title = "Select All"
        selectAllButton.bezelStyle = .rounded
        selectAllButton.controlSize = .small
        selectAllButton.target = self
        selectAllButton.action = #selector(handleSelectAll(_:))

        deselectAllButton.title = "Deselect All"
        deselectAllButton.bezelStyle = .rounded
        deselectAllButton.controlSize = .small
        deselectAllButton.target = self
        deselectAllButton.action = #selector(handleDeselectAll(_:))

        cancelButton.title = "Cancel"
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1B}"
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel(_:))

        applyButton.title = "Apply Replacements"
        applyButton.bezelStyle = .rounded
        applyButton.keyEquivalent = "\r"
        applyButton.target = self
        applyButton.action = #selector(handleApply(_:))

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let footerStack = NSStackView(views: [selectAllButton, deselectAllButton, spacer, cancelButton, applyButton])
        footerStack.orientation = .horizontal
        footerStack.alignment = .centerY
        footerStack.spacing = 8
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(footerStack)

        let hasWarning = preview.isTruncated || preview.staleFileCount > 0 || dirtyMatchedFileCount > 0
        warningBanner.isHidden = !hasWarning

        var constraints: [NSLayoutConstraint] = [
            headerGlassView.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            headerGlassView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            headerGlassView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),

            headerContent.topAnchor.constraint(equalTo: headerGlassView.topAnchor),
            headerContent.leadingAnchor.constraint(equalTo: headerGlassView.leadingAnchor),
            headerContent.trailingAnchor.constraint(equalTo: headerGlassView.trailingAnchor),
            headerContent.bottomAnchor.constraint(equalTo: headerGlassView.bottomAnchor),

            titleLabel.topAnchor.constraint(equalTo: headerContent.topAnchor, constant: 8),
            titleLabel.leadingAnchor.constraint(equalTo: headerContent.leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: headerContent.trailingAnchor, constant: -12),

            summaryLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            summaryLabel.leadingAnchor.constraint(equalTo: headerContent.leadingAnchor, constant: 12),
            summaryLabel.trailingAnchor.constraint(equalTo: headerContent.trailingAnchor, constant: -12),
            summaryLabel.bottomAnchor.constraint(equalTo: headerContent.bottomAnchor, constant: -8),

            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scrollView.bottomAnchor.constraint(equalTo: footerStack.topAnchor, constant: -10),

            footerStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            footerStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            footerStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ]

        if hasWarning {
            constraints.append(contentsOf: [
                warningBanner.topAnchor.constraint(equalTo: headerGlassView.bottomAnchor, constant: 8),
                warningBanner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
                warningBanner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),

                warningLabel.topAnchor.constraint(equalTo: warningBanner.topAnchor, constant: 6),
                warningLabel.leadingAnchor.constraint(equalTo: warningBanner.leadingAnchor, constant: 10),
                warningLabel.trailingAnchor.constraint(equalTo: warningBanner.trailingAnchor, constant: -10),
                warningLabel.bottomAnchor.constraint(equalTo: warningBanner.bottomAnchor, constant: -6),

                scrollView.topAnchor.constraint(equalTo: warningBanner.bottomAnchor, constant: 8),
            ])
        } else {
            constraints.append(
                scrollView.topAnchor.constraint(equalTo: headerGlassView.bottomAnchor, constant: 8)
            )
        }

        NSLayoutConstraint.activate(constraints)
    }

    private func makeFileCellView() -> FilePreviewCellView {
        let cell = FilePreviewCellView()
        cell.identifier = Self.fileCellIdentifier

        cell.checkbox.translatesAutoresizingMaskIntoConstraints = false
        cell.checkbox.allowsMixedState = true
        cell.checkbox.controlSize = .small
        cell.checkbox.target = self
        cell.checkbox.action = #selector(handleFileCheckboxToggled(_:))

        cell.pathLabel.translatesAutoresizingMaskIntoConstraints = false
        cell.pathLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        cell.pathLabel.lineBreakMode = .byTruncatingMiddle
        cell.pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cell.staleBadge.translatesAutoresizingMaskIntoConstraints = false
        cell.staleBadge.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        cell.staleBadge.setContentHuggingPriority(.required, for: .horizontal)

        cell.countLabel.translatesAutoresizingMaskIntoConstraints = false
        cell.countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        cell.countLabel.setContentHuggingPriority(.required, for: .horizontal)

        cell.addSubview(cell.checkbox)
        cell.addSubview(cell.pathLabel)
        cell.addSubview(cell.staleBadge)
        cell.addSubview(cell.countLabel)

        NSLayoutConstraint.activate([
            cell.checkbox.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            cell.checkbox.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            cell.pathLabel.leadingAnchor.constraint(equalTo: cell.checkbox.trailingAnchor, constant: 6),
            cell.pathLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            cell.pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: cell.staleBadge.leadingAnchor, constant: -8),

            cell.staleBadge.trailingAnchor.constraint(equalTo: cell.countLabel.leadingAnchor, constant: -8),
            cell.staleBadge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            cell.countLabel.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            cell.countLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])

        return cell
    }

    private func makeMatchCellView() -> MatchPreviewCellView {
        let cell = MatchPreviewCellView()
        cell.identifier = Self.matchCellIdentifier

        cell.checkbox.translatesAutoresizingMaskIntoConstraints = false
        cell.checkbox.controlSize = .small
        cell.checkbox.target = self
        cell.checkbox.action = #selector(handleMatchCheckboxToggled(_:))

        cell.lineLabel.translatesAutoresizingMaskIntoConstraints = false
        cell.lineLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        cell.lineLabel.alignment = .right
        cell.lineLabel.setContentHuggingPriority(.required, for: .horizontal)

        cell.beforeLabel.translatesAutoresizingMaskIntoConstraints = false
        cell.beforeLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        cell.beforeLabel.lineBreakMode = .byTruncatingTail
        cell.beforeLabel.maximumNumberOfLines = 0
        cell.beforeLabel.usesSingleLineMode = false
        cell.beforeLabel.cell?.wraps = false
        cell.beforeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cell.afterLabel.translatesAutoresizingMaskIntoConstraints = false
        cell.afterLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        cell.afterLabel.lineBreakMode = .byTruncatingTail
        cell.afterLabel.maximumNumberOfLines = 0
        cell.afterLabel.usesSingleLineMode = false
        cell.afterLabel.cell?.wraps = false
        cell.afterLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cell.addSubview(cell.checkbox)
        cell.addSubview(cell.lineLabel)
        cell.addSubview(cell.beforeLabel)
        cell.addSubview(cell.afterLabel)

        NSLayoutConstraint.activate([
            cell.checkbox.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            cell.checkbox.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            cell.lineLabel.leadingAnchor.constraint(equalTo: cell.checkbox.trailingAnchor, constant: 4),
            cell.lineLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            cell.lineLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 32),

            cell.beforeLabel.topAnchor.constraint(equalTo: cell.topAnchor, constant: 3),
            cell.beforeLabel.leadingAnchor.constraint(equalTo: cell.lineLabel.trailingAnchor, constant: 8),
            cell.beforeLabel.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),

            cell.afterLabel.topAnchor.constraint(equalTo: cell.beforeLabel.bottomAnchor, constant: 2),
            cell.afterLabel.leadingAnchor.constraint(equalTo: cell.beforeLabel.leadingAnchor),
            cell.afterLabel.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
        ])

        return cell
    }

    private func updateSummaryAndControls() {
        let selectedMatches = selectedMatchCount
        let totalMatches = preview.totalMatchCount
        let selectedFiles = selectedFileCount
        let totalFiles = preview.files.count
        summaryLabel.stringValue = "Replacing \(selectedMatches) of \(totalMatches) matches in \(selectedFiles) of \(totalFiles) files"

        var warnings: [String] = []
        if preview.isTruncated {
            warnings.append("Search results were truncated; only loaded matches are shown.")
        }
        if preview.staleFileCount > 0 {
            let suffix = preview.staleFileCount == 1 ? "file changed" : "files changed"
            warnings.append("\(preview.staleFileCount) \(suffix) on disk since searching and cannot be applied until you search again.")
        }
        if dirtyMatchedFileCount > 0 {
            let suffix = dirtyMatchedFileCount == 1 ? "open file has" : "open files have"
            warnings.append("\(dirtyMatchedFileCount) \(suffix) unsaved edits that may conflict with disk replacements.")
        }
        warningLabel.stringValue = warnings.joined(separator: " ")

        applyButton.isEnabled = selectedMatches > 0
        selectAllButton.isEnabled = preview.applicableMatchCount > 0 && selectedMatches < preview.applicableMatchCount
        deselectAllButton.isEnabled = selectedMatches > 0
    }

    private func dismissSheetOrWindow() {
        guard let panel = window else { return }
        if let parent = presentedParentWindow {
            parent.endSheet(panel)
            presentedParentWindow = nil
        } else {
            panel.orderOut(nil)
        }
    }

    @objc private func handleFileCheckboxToggled(_ sender: NSButton) {
        guard let cell = sender.superview as? FilePreviewCellView else { return }
        let include = sender.state != .off
        setFileIncluded(include, relativePath: cell.relativePath)
    }

    @objc private func handleMatchCheckboxToggled(_ sender: NSButton) {
        guard let cell = sender.superview as? MatchPreviewCellView else { return }
        setMatchIncluded(sender.state == .on, matchID: cell.matchID)
    }

    @objc private func handleSelectAll(_ sender: Any?) {
        for file in preview.files where !file.isStale {
            for match in file.matches {
                includedMatchIDs.insert(match.id)
            }
        }
        updateSummaryAndControls()
        outlineView.reloadData()
    }

    @objc private func handleDeselectAll(_ sender: Any?) {
        includedMatchIDs.removeAll()
        updateSummaryAndControls()
        outlineView.reloadData()
    }

    @objc private func handleCancel(_ sender: Any?) {
        cancel()
    }

    @objc private func handleApply(_ sender: Any?) {
        confirmApply()
    }

    internal static func formatDiffBlock(
        prefix: String,
        text: String,
        maxLines: Int
    ) -> (text: String, lineCount: Int) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.count <= maxLines {
            return (lines.map { prefix + $0 }.joined(separator: "\n"), max(1, lines.count))
        }
        let kept = max(1, maxLines - 1)
        let omitted = lines.count - kept
        var formatted = lines.prefix(kept).map { prefix + $0 }
        formatted.append("\(prefix)… (+\(omitted) more lines)")
        return (formatted.joined(separator: "\n"), formatted.count)
    }

    internal var expandedFileCountForTesting: Int {
        fileItems.reduce(0) { $0 + (outlineView.isItemExpanded($1) ? 1 : 0) }
    }

    internal func rowHeightForMatch(id: String) -> CGFloat? {
        guard let location = matchLocationByID[id] else { return nil }
        return outlineView(outlineView, heightOfRowByItem: location.matchItem)
    }

    internal func displayedDiffTextsForMatch(id: String) -> (before: String, after: String)? {
        guard let location = matchLocationByID[id],
              let cell = outlineView(outlineView, viewFor: nil, item: location.matchItem) as? MatchPreviewCellView
        else {
            return nil
        }
        return (cell.beforeLabel.stringValue, cell.afterLabel.stringValue)
    }
}
