import AppKit
import AxiomFS
import AxiomRender
import Foundation

@MainActor
public final class SourceControlViewController: NSViewController,
    NSTableViewDataSource,
    NSTableViewDelegate,
    NSTextViewDelegate
{
    private static let noRepositoryMessage = "Open a Git repository folder to manage changes."
    private static let sectionCellIdentifier = NSUserInterfaceItemIdentifier("AxiomSourceControlSectionCell")
    private static let fileCellIdentifier = NSUserInterfaceItemIdentifier("AxiomSourceControlFileCell")

    private enum RowItem: Equatable {
        case sectionHeader(title: String, count: Int)
        case file(GitFileChange)
    }

    private final class CommitMessageTextView: NSTextView {
        var onSubmitCommit: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.command) && (event.keyCode == 36 || event.keyCode == 76) {
                onSubmitCommit?()
                return
            }
            super.keyDown(with: event)
        }
    }

    private final class FileChangeCellView: NSTableCellView {
        let badgeLabel = NSTextField(labelWithString: "")
        let pathLabel = NSTextField(labelWithString: "")
        let primaryActionButton = NSButton()
        let discardButton = NSButton()
        var change: GitFileChange?
        var onPrimaryAction: ((GitFileChange) -> Void)?
        var onDiscardAction: ((GitFileChange) -> Void)?

        @objc func handlePrimaryAction(_ sender: Any?) {
            if let change {
                onPrimaryAction?(change)
            }
        }

        @objc func handleDiscardAction(_ sender: Any?) {
            if let change {
                onDiscardAction?(change)
            }
        }
    }

    public var onOpenFile: ((URL) -> Void)?
    public var onRepositoryMutated: (() -> Void)?

    public private(set) var repositoryRoot: URL?
    public private(set) var currentStatus: GitWorkspaceStatus?
    public private(set) var statusMessage: String = ""
    public private(set) var diffPreviewText: String = ""

    public var commitMessage: String {
        get { commitTextView.string }
        set {
            _ = view
            commitTextView.string = newValue
            updateCommitButtonState()
        }
    }

    public var isCommitButtonEnabled: Bool {
        commitButton.isEnabled
    }

    public let tableView = NSTableView()

    private var currentTheme: EditorTheme = .axiomDark
    private var rows: [RowItem] = []
    private var refreshGeneration: UInt64 = 0
    private var diffGeneration: UInt64 = 0

    private let headerContainer = NSView()
    private let branchLabel = NSTextField(labelWithString: "No Repository")
    private let refreshButton = NSButton()
    private let stageAllButton = NSButton()
    private let commitScrollView = NSScrollView()
    private let commitTextView = CommitMessageTextView()
    private let commitPlaceholder = NSTextField(labelWithString: "Commit message")
    private let commitButton = NSButton()
    private let feedbackLabel = NSTextField(wrappingLabelWithString: "")
    private let headerSeparator = NSView()
    private let tableScrollView = NSScrollView()
    private let diffSeparator = NSView()
    private let diffHeaderLabel = NSTextField(labelWithString: "Diff Preview")
    private let diffScrollView = NSScrollView()
    private let diffTextView = NSTextView()
    private let rightBorder = NSView()

    public init(
        repositoryRoot: URL? = nil,
        onOpenFile: ((URL) -> Void)? = nil,
        onRepositoryMutated: (() -> Void)? = nil
    ) {
        self.repositoryRoot = repositoryRoot
        self.onOpenFile = onOpenFile
        self.onRepositoryMutated = onRepositoryMutated
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: FileTreeSidebarViewController.defaultWidth, height: 600))
        container.wantsLayer = true
        self.view = container

        headerContainer.translatesAutoresizingMaskIntoConstraints = false
        headerContainer.wantsLayer = true
        container.addSubview(headerContainer)

        branchLabel.translatesAutoresizingMaskIntoConstraints = false
        branchLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        branchLabel.lineBreakMode = .byTruncatingTail
        branchLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerContainer.addSubview(branchLabel)

        refreshButton.translatesAutoresizingMaskIntoConstraints = false
        refreshButton.title = "Refresh"
        refreshButton.bezelStyle = .rounded
        refreshButton.controlSize = .small
        refreshButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        refreshButton.target = self
        refreshButton.action = #selector(handleRefreshButton(_:))
        headerContainer.addSubview(refreshButton)

        stageAllButton.translatesAutoresizingMaskIntoConstraints = false
        stageAllButton.title = "Stage All"
        stageAllButton.bezelStyle = .rounded
        stageAllButton.controlSize = .small
        stageAllButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        stageAllButton.target = self
        stageAllButton.action = #selector(handleStageAllButton(_:))
        headerContainer.addSubview(stageAllButton)

        commitTextView.drawsBackground = false
        commitTextView.isRichText = false
        commitTextView.isAutomaticQuoteSubstitutionEnabled = false
        commitTextView.isAutomaticDashSubstitutionEnabled = false
        commitTextView.isAutomaticTextReplacementEnabled = false
        commitTextView.font = NSFont.systemFont(ofSize: 12)
        commitTextView.textContainerInset = NSSize(width: 4, height: 4)
        commitTextView.isVerticallyResizable = true
        commitTextView.isHorizontallyResizable = false
        commitTextView.autoresizingMask = [.width]
        commitTextView.textContainer?.widthTracksTextView = true
        commitTextView.delegate = self
        commitTextView.onSubmitCommit = { [weak self] in
            self?.triggerCommitFromUI()
        }

        commitScrollView.translatesAutoresizingMaskIntoConstraints = false
        commitScrollView.hasVerticalScroller = true
        commitScrollView.hasHorizontalScroller = false
        commitScrollView.borderType = .noBorder
        commitScrollView.drawsBackground = false
        commitScrollView.wantsLayer = true
        commitScrollView.layer?.cornerRadius = 8
        commitScrollView.layer?.borderWidth = 0.5
        commitScrollView.layer?.masksToBounds = true
        commitScrollView.documentView = commitTextView
        headerContainer.addSubview(commitScrollView)
        commitPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        commitPlaceholder.font = commitTextView.font
        commitTextView.addSubview(commitPlaceholder)
        commitTextView.setAccessibilityLabel("Commit message")

        commitButton.translatesAutoresizingMaskIntoConstraints = false
        commitButton.title = "Commit"
        commitButton.bezelStyle = .rounded
        commitButton.controlSize = .small
        commitButton.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        commitButton.target = self
        commitButton.action = #selector(handleCommitButton(_:))
        commitButton.isEnabled = false
        headerContainer.addSubview(commitButton)

        feedbackLabel.translatesAutoresizingMaskIntoConstraints = false
        feedbackLabel.font = NSFont.systemFont(ofSize: 11)
        feedbackLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerContainer.addSubview(feedbackLabel)

        headerSeparator.translatesAutoresizingMaskIntoConstraints = false
        headerSeparator.wantsLayer = true
        container.addSubview(headerSeparator)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SourceControlColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowSizeStyle = .custom
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleTableDoubleClick(_:))

        tableScrollView.translatesAutoresizingMaskIntoConstraints = false
        tableScrollView.drawsBackground = false
        tableScrollView.borderType = .noBorder
        tableScrollView.hasVerticalScroller = true
        tableScrollView.hasHorizontalScroller = false
        tableScrollView.autohidesScrollers = true
        tableScrollView.documentView = tableView
        container.addSubview(tableScrollView)

        diffSeparator.translatesAutoresizingMaskIntoConstraints = false
        diffSeparator.wantsLayer = true
        container.addSubview(diffSeparator)

        diffHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        diffHeaderLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        container.addSubview(diffHeaderLabel)

        diffTextView.isEditable = false
        diffTextView.isSelectable = true
        diffTextView.isRichText = false
        diffTextView.drawsBackground = false
        diffTextView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        diffTextView.textContainerInset = NSSize(width: 4, height: 4)
        diffTextView.isVerticallyResizable = true
        diffTextView.isHorizontallyResizable = true
        diffTextView.autoresizingMask = [.width]
        diffTextView.textContainer?.widthTracksTextView = false
        diffTextView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )

        diffScrollView.translatesAutoresizingMaskIntoConstraints = false
        diffScrollView.hasVerticalScroller = true
        diffScrollView.hasHorizontalScroller = true
        diffScrollView.autohidesScrollers = true
        diffScrollView.borderType = .noBorder
        diffScrollView.drawsBackground = false
        diffScrollView.wantsLayer = true
        diffScrollView.layer?.cornerRadius = 8
        diffScrollView.layer?.borderWidth = 0.5
        diffScrollView.layer?.masksToBounds = true
        diffScrollView.documentView = diffTextView
        container.addSubview(diffScrollView)
        let cornerSafeArea = container.layoutGuide(for: .safeArea(cornerAdaptation: .vertical))

        rightBorder.translatesAutoresizingMaskIntoConstraints = false
        rightBorder.wantsLayer = true
        container.addSubview(rightBorder)

        NSLayoutConstraint.activate([
            headerContainer.topAnchor.constraint(equalTo: container.topAnchor),
            headerContainer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            headerContainer.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor),

            branchLabel.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 8),
            branchLabel.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 8),
            branchLabel.trailingAnchor.constraint(lessThanOrEqualTo: refreshButton.leadingAnchor, constant: -6),

            stageAllButton.centerYAnchor.constraint(equalTo: branchLabel.centerYAnchor),
            stageAllButton.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -8),

            refreshButton.centerYAnchor.constraint(equalTo: branchLabel.centerYAnchor),
            refreshButton.trailingAnchor.constraint(equalTo: stageAllButton.leadingAnchor, constant: -4),

            commitScrollView.topAnchor.constraint(equalTo: branchLabel.bottomAnchor, constant: 8),
            commitScrollView.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 8),
            commitScrollView.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -8),
            commitScrollView.heightAnchor.constraint(equalToConstant: 56),

            commitPlaceholder.topAnchor.constraint(equalTo: commitTextView.topAnchor, constant: 4),
            commitPlaceholder.leadingAnchor.constraint(equalTo: commitTextView.leadingAnchor, constant: 9),

            commitButton.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 8),
            commitButton.topAnchor.constraint(equalTo: commitScrollView.bottomAnchor, constant: 6),
            commitButton.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -8),

            feedbackLabel.topAnchor.constraint(equalTo: commitButton.bottomAnchor, constant: 4),
            feedbackLabel.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 8),
            feedbackLabel.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -8),
            feedbackLabel.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: -8),

            headerSeparator.topAnchor.constraint(equalTo: headerContainer.bottomAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor),
            headerSeparator.heightAnchor.constraint(equalToConstant: 1),

            tableScrollView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            tableScrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            tableScrollView.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor),

            diffSeparator.topAnchor.constraint(equalTo: tableScrollView.bottomAnchor),
            diffSeparator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            diffSeparator.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor),
            diffSeparator.heightAnchor.constraint(equalToConstant: 1),

            diffHeaderLabel.topAnchor.constraint(equalTo: diffSeparator.bottomAnchor, constant: 4),
            diffHeaderLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
            diffHeaderLabel.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor, constant: -8),

            diffScrollView.topAnchor.constraint(equalTo: diffHeaderLabel.bottomAnchor, constant: 4),
            diffScrollView.leadingAnchor.constraint(equalTo: cornerSafeArea.leadingAnchor, constant: 8),
            diffScrollView.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor, constant: -8),
            diffScrollView.bottomAnchor.constraint(equalTo: cornerSafeArea.bottomAnchor, constant: -8),
            diffScrollView.heightAnchor.constraint(equalToConstant: 160),

            rightBorder.topAnchor.constraint(equalTo: container.topAnchor),
            rightBorder.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rightBorder.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            rightBorder.widthAnchor.constraint(equalToConstant: 1),
        ])

        applyTheme(currentTheme)
        if repositoryRoot == nil {
            setFeedback(Self.noRepositoryMessage)
        }
        updateCommitButtonState()
    }

    public func update(repositoryRoot: URL?, theme: EditorTheme) {
        let rootChanged = self.repositoryRoot?.standardizedFileURL != repositoryRoot?.standardizedFileURL
        self.repositoryRoot = repositoryRoot
        self.currentTheme = theme
        _ = view
        applyTheme(theme)
        if rootChanged {
            currentStatus = nil
            rows = []
            setDiffPreview("")
            tableView.reloadData()
            if repositoryRoot == nil {
                branchLabel.stringValue = "No Repository"
                setFeedback(Self.noRepositoryMessage)
                updateCommitButtonState()
            } else {
                refreshStatus()
            }
        }
    }

    public func refreshStatus() {
        Task { @MainActor [weak self] in
            await self?.refreshStatusAsync()
        }
    }

    public func refreshStatusAsync() async {
        _ = view
        guard let repositoryRoot else {
            currentStatus = nil
            rows = []
            branchLabel.stringValue = "No Repository"
            setFeedback(Self.noRepositoryMessage)
            setDiffPreview("")
            tableView.reloadData()
            updateCommitButtonState()
            return
        }

        refreshGeneration &+= 1
        let generation = refreshGeneration
        let client = GitRepositoryClient(repositoryRoot: repositoryRoot)

        do {
            let status = try await client.status()
            guard generation == refreshGeneration else { return }
            applyStatus(status)
        } catch let error as GitRepositoryError {
            guard generation == refreshGeneration else { return }
            currentStatus = nil
            rows = []
            tableView.reloadData()
            setDiffPreview("")
            switch error {
            case .notAGitRepository:
                branchLabel.stringValue = "Not a Git Repo"
                setFeedback("Folder is not a Git repository.")
            case .emptyCommitMessage:
                setFeedback("Commit message cannot be empty.")
            case .commandFailed(let message):
                setFeedback(message.isEmpty ? "Git command failed." : message)
            }
            updateCommitButtonState()
        } catch {
            guard generation == refreshGeneration else { return }
            setFeedback(error.localizedDescription)
            updateCommitButtonState()
        }
    }

    public func stageFile(_ change: GitFileChange) async {
        guard let repositoryRoot else { return }
        let client = GitRepositoryClient(repositoryRoot: repositoryRoot)
        do {
            try await client.stage(relativePaths: [change.relativePath])
            setFeedback("Staged \(change.relativePath)")
            await refreshStatusAsync()
            onRepositoryMutated?()
        } catch {
            setFeedback(errorMessage(for: error))
        }
    }

    public func unstageFile(_ change: GitFileChange) async {
        guard let repositoryRoot else { return }
        let client = GitRepositoryClient(repositoryRoot: repositoryRoot)
        do {
            try await client.unstage(change)
            setFeedback("Unstaged \(change.relativePath)")
            await refreshStatusAsync()
            onRepositoryMutated?()
        } catch {
            setFeedback(errorMessage(for: error))
        }
    }

    public func stageAllChanges() async {
        guard let repositoryRoot else { return }
        let client = GitRepositoryClient(repositoryRoot: repositoryRoot)
        do {
            try await client.stageAll()
            setFeedback("Staged all changes.")
            await refreshStatusAsync()
            onRepositoryMutated?()
        } catch {
            setFeedback(errorMessage(for: error))
        }
    }

    public func discardFile(_ change: GitFileChange) async {
        guard let repositoryRoot else { return }
        let client = GitRepositoryClient(repositoryRoot: repositoryRoot)
        do {
            try await client.discardChanges(
                relativePath: change.relativePath,
                isUntracked: change.kind == .untracked
            )
            setFeedback("Discarded \(change.relativePath)")
            await refreshStatusAsync()
            onRepositoryMutated?()
        } catch {
            setFeedback(errorMessage(for: error))
        }
    }

    @discardableResult
    public func commitStagedChanges() async -> String? {
        guard let repositoryRoot else { return nil }
        guard let status = currentStatus, !status.staged.isEmpty else {
            setFeedback("No staged changes to commit.")
            return nil
        }
        let message = commitTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            setFeedback("Enter a commit message.")
            return nil
        }

        let client = GitRepositoryClient(repositoryRoot: repositoryRoot)
        do {
            let sha = try await client.commit(message: message)
            commitTextView.string = ""
            setFeedback("Committed \(sha)")
            setDiffPreview("")
            await refreshStatusAsync()
            onRepositoryMutated?()
            return sha
        } catch {
            setFeedback(errorMessage(for: error))
            return nil
        }
    }

    public func loadDiff(for change: GitFileChange) async {
        guard let repositoryRoot else {
            setDiffPreview("")
            return
        }
        diffGeneration &+= 1
        let generation = diffGeneration

        if change.kind == .untracked {
            setDiffPreview("Untracked file: \(change.relativePath)")
            return
        }

        let client = GitRepositoryClient(repositoryRoot: repositoryRoot)
        do {
            let diff = try await client.diff(relativePath: change.relativePath, staged: change.isStaged)
            guard generation == diffGeneration else { return }
            setDiffPreview(diff.isEmpty ? "No diff available." : diff)
        } catch {
            guard generation == diffGeneration else { return }
            setDiffPreview(errorMessage(for: error))
        }
    }

    public func textDidChange(_ notification: Notification) {
        updateCommitButtonState()
    }

    public func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    public func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        guard rows.indices.contains(row) else { return false }
        if case .sectionHeader = rows[row] {
            return true
        }
        return false
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard rows.indices.contains(row) else { return false }
        if case .file = rows[row] {
            return true
        }
        return false
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 22 }
        switch rows[row] {
        case .sectionHeader:
            return 22
        case .file:
            return 24
        }
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .sectionHeader(let title, let count):
            let cell = makeSectionCellView(in: tableView)
            cell.textField?.stringValue = "\(title) (\(count))"
            cell.textField?.textColor = .secondaryLabelColor
            return cell

        case .file(let change):
            let cell = makeFileCellView(in: tableView)
            cell.change = change
            cell.badgeLabel.stringValue = Self.badgeText(for: change.kind)
            cell.badgeLabel.textColor = Self.badgeColor(for: change.kind, theme: currentTheme)
            cell.pathLabel.stringValue = (change.relativePath as NSString).lastPathComponent
            cell.pathLabel.toolTip = change.relativePath
            cell.pathLabel.textColor = Self.nsColor(currentTheme.foreground)

            cell.discardButton.isHidden = change.isStaged
            if change.isStaged {
                cell.primaryActionButton.title = "Unstage"
                cell.primaryActionButton.toolTip = "Unstage \(change.relativePath)"
                cell.onPrimaryAction = { [weak self] target in
                    Task { @MainActor [weak self] in
                        await self?.unstageFile(target)
                    }
                }
            } else {
                cell.primaryActionButton.title = "Stage"
                cell.primaryActionButton.toolTip = "Stage \(change.relativePath)"
                cell.discardButton.toolTip = "Discard changes in \(change.relativePath)"
                cell.onPrimaryAction = { [weak self] target in
                    Task { @MainActor [weak self] in
                        await self?.stageFile(target)
                    }
                }
                cell.onDiscardAction = { [weak self] target in
                    self?.confirmAndDiscard(target)
                }
            }
            return cell
        }
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard rows.indices.contains(row), case .file(let change) = rows[row] else {
            return
        }
        Task { @MainActor [weak self] in
            await self?.loadDiff(for: change)
        }
    }

    private func applyStatus(_ status: GitWorkspaceStatus) {
        currentStatus = status
        branchLabel.stringValue = status.branchName.isEmpty ? "HEAD" : status.branchName

        var rebuilt: [RowItem] = []
        if !status.staged.isEmpty {
            rebuilt.append(.sectionHeader(title: "Staged Changes", count: status.staged.count))
            rebuilt.append(contentsOf: status.staged.map { .file($0) })
        }
        if !status.unstaged.isEmpty {
            rebuilt.append(.sectionHeader(title: "Changes", count: status.unstaged.count))
            rebuilt.append(contentsOf: status.unstaged.map { .file($0) })
        }
        if !status.untracked.isEmpty {
            rebuilt.append(.sectionHeader(title: "Untracked", count: status.untracked.count))
            rebuilt.append(contentsOf: status.untracked.map { .file($0) })
        }

        rows = rebuilt
        tableView.reloadData()

        let totalChanges = status.staged.count + status.unstaged.count + status.untracked.count
        stageAllButton.isEnabled = !status.unstaged.isEmpty || !status.untracked.isEmpty
        if totalChanges == 0 && statusMessage.isEmpty {
            setFeedback("Working tree clean.")
        }
        updateCommitButtonState()
    }

    private func updateCommitButtonState() {
        let hasStaged = !(currentStatus?.staged.isEmpty ?? true)
        let hasMessage = !commitTextView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        commitPlaceholder.isHidden = !commitTextView.string.isEmpty
        commitButton.isEnabled = hasStaged && hasMessage
    }

    private func setFeedback(_ message: String) {
        statusMessage = message
        feedbackLabel.stringValue = message
    }

    private func setDiffPreview(_ text: String) {
        diffPreviewText = text
        diffTextView.string = text
    }

    private func triggerCommitFromUI() {
        guard commitButton.isEnabled else { return }
        Task { @MainActor [weak self] in
            _ = await self?.commitStagedChanges()
        }
    }

    private func confirmAndDiscard(_ change: GitFileChange) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard changes to “\(change.relativePath)”?"
        alert.informativeText = change.kind == .untracked
            ? "This untracked file will be permanently removed."
            : "Unstaged changes to this file will be lost."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { @MainActor [weak self] in
            await self?.discardFile(change)
        }
    }

    private func makeSectionCellView(in tableView: NSTableView) -> NSTableCellView {
        if let reused = tableView.makeView(withIdentifier: Self.sectionCellIdentifier, owner: self) as? NSTableCellView {
            return reused
        }
        let cell = NSTableCellView()
        cell.identifier = Self.sectionCellIdentifier
        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        cell.textField = label
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private func makeFileCellView(in tableView: NSTableView) -> FileChangeCellView {
        if let reused = tableView.makeView(withIdentifier: Self.fileCellIdentifier, owner: self) as? FileChangeCellView {
            return reused
        }

        let cell = FileChangeCellView()
        cell.identifier = Self.fileCellIdentifier

        cell.badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        cell.badgeLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold)
        cell.badgeLabel.alignment = .center
        cell.addSubview(cell.badgeLabel)

        cell.pathLabel.translatesAutoresizingMaskIntoConstraints = false
        cell.pathLabel.font = NSFont.systemFont(ofSize: 11.5)
        cell.pathLabel.lineBreakMode = .byTruncatingMiddle
        cell.pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(cell.pathLabel)

        cell.primaryActionButton.translatesAutoresizingMaskIntoConstraints = false
        cell.primaryActionButton.bezelStyle = .inline
        cell.primaryActionButton.controlSize = .mini
        cell.primaryActionButton.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        cell.primaryActionButton.target = cell
        cell.primaryActionButton.action = #selector(FileChangeCellView.handlePrimaryAction(_:))

        cell.discardButton.translatesAutoresizingMaskIntoConstraints = false
        cell.discardButton.title = "Discard"
        cell.discardButton.bezelStyle = .inline
        cell.discardButton.controlSize = .mini
        cell.discardButton.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        cell.discardButton.target = cell
        cell.discardButton.action = #selector(FileChangeCellView.handleDiscardAction(_:))
        let actions = NSStackView(views: [cell.primaryActionButton, cell.discardButton])
        actions.orientation = .horizontal
        actions.spacing = 4
        actions.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(actions)

        NSLayoutConstraint.activate([
            cell.badgeLabel.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            cell.badgeLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            cell.badgeLabel.widthAnchor.constraint(equalToConstant: 14),

            cell.pathLabel.leadingAnchor.constraint(equalTo: cell.badgeLabel.trailingAnchor, constant: 4),
            cell.pathLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            cell.pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -4),

            actions.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            actions.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])

        return cell
    }

    private func applyTheme(_ theme: EditorTheme) {
        let editorBg = Self.nsColor(theme.background)
        let fg = Self.nsColor(theme.foreground)
        let separator = Self.nsColor(theme.gutterSeparator)

        headerSeparator.layer?.backgroundColor = separator.cgColor
        diffSeparator.layer?.backgroundColor = separator.cgColor
        rightBorder.layer?.backgroundColor = separator.cgColor

        branchLabel.textColor = fg
        feedbackLabel.textColor = .secondaryLabelColor
        commitPlaceholder.textColor = .secondaryLabelColor
        diffHeaderLabel.textColor = .secondaryLabelColor

        let surfaceFill = editorBg.withAlphaComponent(theme.isDark ? 0.38 : 0.52).cgColor
        let surfaceBorder = separator.withAlphaComponent(0.55).cgColor

        commitScrollView.layer?.backgroundColor = surfaceFill
        commitScrollView.layer?.borderColor = surfaceBorder
        commitTextView.backgroundColor = .clear
        commitTextView.textColor = fg
        commitTextView.insertionPointColor = Self.nsColor(theme.cursor)

        diffScrollView.drawsBackground = false
        diffScrollView.layer?.backgroundColor = surfaceFill
        diffScrollView.layer?.borderColor = surfaceBorder
        diffTextView.backgroundColor = .clear
        diffTextView.textColor = fg

        tableView.reloadData()
    }

    private func errorMessage(for error: Error) -> String {
        if let gitError = error as? GitRepositoryError {
            switch gitError {
            case .notAGitRepository:
                return "Not a Git repository."
            case .emptyCommitMessage:
                return "Commit message cannot be empty."
            case .commandFailed(let message):
                return message.isEmpty ? "Git command failed." : message
            }
        }
        return error.localizedDescription
    }

    @objc private func handleRefreshButton(_ sender: Any?) {
        refreshStatus()
    }

    @objc private func handleStageAllButton(_ sender: Any?) {
        Task { @MainActor [weak self] in
            await self?.stageAllChanges()
        }
    }

    @objc private func handleCommitButton(_ sender: Any?) {
        triggerCommitFromUI()
    }

    @objc private func handleTableDoubleClick(_ sender: Any?) {
        let clickedRow = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard rows.indices.contains(clickedRow),
              case .file(let change) = rows[clickedRow],
              let repositoryRoot
        else {
            return
        }
        let fileURL = repositoryRoot.appending(path: change.relativePath)
        onOpenFile?(fileURL)
    }

    private static func badgeText(for kind: GitChangeKind) -> String {
        switch kind {
        case .modified: return "M"
        case .added: return "A"
        case .deleted: return "D"
        case .renamed: return "R"
        case .untracked: return "?"
        case .conflicted: return "U"
        }
    }

    private static func badgeColor(for kind: GitChangeKind, theme: EditorTheme) -> NSColor {
        switch kind {
        case .added, .untracked:
            return nsColor(theme.gitAdded)
        case .modified, .renamed:
            return nsColor(theme.gitModified)
        case .deleted, .conflicted:
            return nsColor(theme.gitDeleted)
        }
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
