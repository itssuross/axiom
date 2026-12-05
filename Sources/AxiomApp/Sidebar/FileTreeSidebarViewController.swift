import AppKit
import AxiomFS
import AxiomRender

@MainActor
public final class FileTreeSidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    public static let defaultWidth: CGFloat = 240.0
    public static let minimumWidth: CGFloat = 180.0
    public static let maximumWidth: CGFloat = 420.0

    private static let headerHeight: CGFloat = 28.0
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("AxiomFileTreeCell")

    private final class OutlineNode {
        let fileNode: FileNode
        let children: [OutlineNode]

        init(fileNode: FileNode) {
            self.fileNode = fileNode
            self.children = fileNode.children.map(OutlineNode.init)
        }
    }

    private final class FileTreeOutlineView: NSOutlineView {
        var onReturnPressed: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 36 || event.keyCode == 76 {
                onReturnPressed?()
                return
            }
            super.keyDown(with: event)
        }
    }

    private final class FileTreeCellView: NSTableCellView {
        let gitBadgeLabel: NSTextField

        override init(frame frameRect: NSRect) {
            self.gitBadgeLabel = NSTextField(labelWithString: "")
            super.init(frame: frameRect)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }
    }

    public var onOpenFile: ((URL) -> Void)?
    public var onItemRenamed: ((URL, URL) -> Void)?
    public var onItemTrashed: ((URL) -> Void)?
    public var onRequestRefresh: (() -> Void)?

    private var workspaceRootURL: URL?
    private var rootItems: [OutlineNode] = []
    private var currentGitStatus: GitRepositoryStatus?
    private var currentTheme: EditorTheme = .axiomDark
    private let contextMenu = NSMenu()

    private let headerView = NSView()
    private let headerLabel = NSTextField(labelWithString: "NO FOLDER")
    private let headerSeparator = NSView()
    private let rightBorder = NSView()
    private let scrollView = NSScrollView()
    private let outlineView = FileTreeOutlineView()

    public init(onOpenFile: ((URL) -> Void)? = nil) {
        self.onOpenFile = onOpenFile
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.defaultWidth, height: 600))
        container.wantsLayer = true
        self.view = container

        headerView.translatesAutoresizingMaskIntoConstraints = false
        headerView.wantsLayer = true
        container.addSubview(headerView)

        headerLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        headerLabel.lineBreakMode = .byTruncatingTail
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(headerLabel)

        headerSeparator.translatesAutoresizingMaskIntoConstraints = false
        headerSeparator.wantsLayer = true
        container.addSubview(headerSeparator)

        rightBorder.translatesAutoresizingMaskIntoConstraints = false
        rightBorder.wantsLayer = true
        container.addSubview(rightBorder)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("FileTreeColumn"))
        column.isEditable = false
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.rowSizeStyle = .custom
        outlineView.rowHeight = 22
        outlineView.indentationPerLevel = 14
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
        contextMenu.delegate = self
        outlineView.menu = contextMenu

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = outlineView
        container.addSubview(scrollView)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: container.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: Self.headerHeight),

            headerLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 12),
            headerLabel.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -10),
            headerLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerSeparator.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor),
            headerSeparator.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: rightBorder.leadingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            rightBorder.topAnchor.constraint(equalTo: container.topAnchor),
            rightBorder.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rightBorder.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            rightBorder.widthAnchor.constraint(equalToConstant: 1),
        ])

        applyTheme(currentTheme)
    }

    public func reload(
        projectIndex: ProjectIndex?,
        gitStatus: GitRepositoryStatus? = nil,
        theme: EditorTheme
    ) {
        currentGitStatus = gitStatus
        currentTheme = theme
        _ = view

        var expandedPaths = Set<String>()
        collectExpandedPaths(from: rootItems, into: &expandedPaths)

        if let projectIndex {
            workspaceRootURL = projectIndex.rootURL.standardizedFileURL
            headerLabel.stringValue = projectIndex.rootNode.name
            rootItems = projectIndex.rootNode.children.map(OutlineNode.init)
        } else {
            workspaceRootURL = nil
            headerLabel.stringValue = "NO FOLDER"
            rootItems = []
        }

        applyTheme(theme)
        outlineView.reloadData()
        restoreExpandedPaths(expandedPaths, in: rootItems)
    }

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? OutlineNode {
            return node.children.count
        }
        return rootItems.count
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? OutlineNode {
            return node.children[index]
        }
        return rootItems[index]
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? OutlineNode else { return false }
        return node.fileNode.kind == .directory
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? OutlineNode else { return nil }

        let cell: FileTreeCellView
        if let reused = outlineView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? FileTreeCellView {
            cell = reused
        } else {
            cell = makeCellView()
        }

        let isDirectory = node.fileNode.kind == .directory
        let symbolName = isDirectory ? "folder.fill" : "doc.text"
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        cell.imageView?.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        cell.imageView?.contentTintColor = isDirectory
            ? Self.nsColor(currentTheme.cursor)
            : Self.nsColor(currentTheme.lineNumber)

        cell.textField?.stringValue = node.fileNode.name
        cell.textField?.textColor = Self.nsColor(currentTheme.foreground)

        if let status = currentGitStatus?.status(
            forRelativePath: node.fileNode.relativePath,
            isDirectory: isDirectory
        ) {
            cell.gitBadgeLabel.stringValue = status.badgeText
            cell.gitBadgeLabel.textColor = gitColor(for: status, theme: currentTheme)
            cell.gitBadgeLabel.isHidden = false
        } else {
            cell.gitBadgeLabel.stringValue = ""
            cell.gitBadgeLabel.isHidden = true
        }

        return cell
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard workspaceRootURL != nil else { return }

        let targetNode = contextTargetNode()

        let newFileItem = NSMenuItem(
            title: "New File…",
            action: #selector(contextMenuNewFile(_:)),
            keyEquivalent: ""
        )
        newFileItem.target = self
        menu.addItem(newFileItem)

        let newFolderItem = NSMenuItem(
            title: "New Folder…",
            action: #selector(contextMenuNewFolder(_:)),
            keyEquivalent: ""
        )
        newFolderItem.target = self
        menu.addItem(newFolderItem)

        menu.addItem(.separator())

        let renameItem = NSMenuItem(
            title: "Rename…",
            action: #selector(contextMenuRename(_:)),
            keyEquivalent: ""
        )
        renameItem.target = self
        renameItem.isEnabled = targetNode != nil
        menu.addItem(renameItem)

        let revealItem = NSMenuItem(
            title: "Reveal in Finder",
            action: #selector(contextMenuRevealInFinder(_:)),
            keyEquivalent: ""
        )
        revealItem.target = self
        menu.addItem(revealItem)

        menu.addItem(.separator())

        let trashItem = NSMenuItem(
            title: "Move to Trash",
            action: #selector(contextMenuMoveToTrash(_:)),
            keyEquivalent: ""
        )
        trashItem.target = self
        trashItem.isEnabled = targetNode != nil
        menu.addItem(trashItem)
    }

    @discardableResult
    public func createNewFile(named name: String, in directoryURL: URL? = nil) throws -> URL {
        guard let rootURL = workspaceRootURL else {
            throw WorkspaceFileOperationError.notFound
        }
        let targetDir = directoryURL ?? contextTargetDirectoryURL() ?? rootURL
        let createdURL = try WorkspaceFileOperations.createFile(
            named: name,
            in: targetDir,
            workspaceRoot: rootURL
        )
        refreshTreeFromDisk()
        onOpenFile?(createdURL)
        return createdURL
    }

    @discardableResult
    public func createNewFolder(named name: String, in directoryURL: URL? = nil) throws -> URL {
        guard let rootURL = workspaceRootURL else {
            throw WorkspaceFileOperationError.notFound
        }
        let targetDir = directoryURL ?? contextTargetDirectoryURL() ?? rootURL
        let createdURL = try WorkspaceFileOperations.createDirectory(
            named: name,
            in: targetDir,
            workspaceRoot: rootURL
        )
        refreshTreeFromDisk()
        return createdURL
    }

    @discardableResult
    public func renameItem(at itemURL: URL, to newName: String) throws -> URL {
        guard let rootURL = workspaceRootURL else {
            throw WorkspaceFileOperationError.notFound
        }
        let oldURL = itemURL.standardizedFileURL
        let newURL = try WorkspaceFileOperations.renameItem(
            at: oldURL,
            to: newName,
            workspaceRoot: rootURL
        )
        refreshTreeFromDisk()
        onItemRenamed?(oldURL, newURL)
        return newURL
    }

    public func trashItem(at itemURL: URL) throws {
        guard let rootURL = workspaceRootURL else {
            throw WorkspaceFileOperationError.notFound
        }
        let standardized = itemURL.standardizedFileURL
        _ = try WorkspaceFileOperations.trashItem(at: standardized, workspaceRoot: rootURL)
        refreshTreeFromDisk()
        onItemTrashed?(standardized)
    }

    public func revealInFinder(url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func contextMenuNewFile(_ sender: Any?) {
        guard let directoryURL = contextTargetDirectoryURL() else { return }
        guard let name = promptForName(
            title: "New File",
            message: "Enter a name for the new file in “\(directoryURL.lastPathComponent)”.",
            initialValue: "",
            confirmTitle: "Create"
        ) else {
            return
        }
        do {
            _ = try createNewFile(named: name, in: directoryURL)
        } catch {
            presentError(error, title: "Unable to Create File")
        }
    }

    @objc private func contextMenuNewFolder(_ sender: Any?) {
        guard let directoryURL = contextTargetDirectoryURL() else { return }
        guard let name = promptForName(
            title: "New Folder",
            message: "Enter a name for the new folder in “\(directoryURL.lastPathComponent)”.",
            initialValue: "",
            confirmTitle: "Create"
        ) else {
            return
        }
        do {
            _ = try createNewFolder(named: name, in: directoryURL)
        } catch {
            presentError(error, title: "Unable to Create Folder")
        }
    }

    @objc private func contextMenuRename(_ sender: Any?) {
        guard let node = contextTargetNode() else { return }
        let currentName = node.fileNode.name
        guard let newName = promptForName(
            title: "Rename",
            message: "Enter a new name for “\(currentName)”.",
            initialValue: currentName,
            confirmTitle: "Rename"
        ), newName != currentName else {
            return
        }
        do {
            _ = try renameItem(at: node.fileNode.url, to: newName)
        } catch {
            presentError(error, title: "Unable to Rename Item")
        }
    }

    @objc private func contextMenuRevealInFinder(_ sender: Any?) {
        guard let targetURL = contextTargetNode()?.fileNode.url ?? workspaceRootURL else { return }
        revealInFinder(url: targetURL)
    }

    @objc private func contextMenuMoveToTrash(_ sender: Any?) {
        guard let node = contextTargetNode() else { return }
        guard confirmMoveToTrash(name: node.fileNode.name) else { return }
        do {
            try trashItem(at: node.fileNode.url)
        } catch {
            presentError(error, title: "Unable to Move Item to Trash")
        }
    }

    private func contextTargetNode() -> OutlineNode? {
        let row = outlineView.clickedRow >= 0 ? outlineView.clickedRow : outlineView.selectedRow
        guard row >= 0 else { return nil }
        return outlineView.item(atRow: row) as? OutlineNode
    }

    private func contextTargetDirectoryURL() -> URL? {
        guard let rootURL = workspaceRootURL else { return nil }
        guard let node = contextTargetNode() else { return rootURL }
        if node.fileNode.kind == .directory {
            return node.fileNode.url
        }
        return node.fileNode.url.deletingLastPathComponent()
    }

    private func refreshTreeFromDisk() {
        if let rootURL = workspaceRootURL,
           let updated = try? DirectoryScanner.scan(rootURL: rootURL)
        {
            reload(projectIndex: updated, gitStatus: currentGitStatus, theme: currentTheme)
        }
        onRequestRefresh?()
    }

    private func promptForName(
        title: String,
        message: String,
        initialValue: String,
        confirmTitle: String
    ) -> String? {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "Cancel")

        let inputField = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        inputField.stringValue = initialValue
        alert.accessoryView = inputField
        alert.window.initialFirstResponder = inputField

        guard alert.runModal() == .alertFirstButtonReturn else {
            return nil
        }
        return inputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func confirmMoveToTrash(name: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move “\(name)” to the Trash?"
        alert.informativeText = "You can recover this item from the Trash."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func presentError(_ error: Error, title: String) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    @objc private func handleRowClick(_ sender: Any?) {
        let row = outlineView.clickedRow
        guard row >= 0 else { return }
        activateRow(row)
    }

    private func activateSelectedRow() {
        let row = outlineView.selectedRow
        guard row >= 0 else { return }
        activateRow(row)
    }

    private func activateRow(_ row: Int) {
        guard let node = outlineView.item(atRow: row) as? OutlineNode else { return }
        if node.fileNode.kind == .directory {
            if outlineView.isItemExpanded(node) {
                outlineView.collapseItem(node)
            } else {
                outlineView.expandItem(node)
            }
        } else {
            onOpenFile?(node.fileNode.url)
        }
    }

    private func collectExpandedPaths(from nodes: [OutlineNode], into result: inout Set<String>) {
        for node in nodes where node.fileNode.kind == .directory {
            if outlineView.isItemExpanded(node) {
                result.insert(node.fileNode.relativePath)
                collectExpandedPaths(from: node.children, into: &result)
            }
        }
    }

    private func restoreExpandedPaths(_ paths: Set<String>, in nodes: [OutlineNode]) {
        guard !paths.isEmpty else { return }
        for node in nodes where node.fileNode.kind == .directory {
            if paths.contains(node.fileNode.relativePath) {
                outlineView.expandItem(node)
                restoreExpandedPaths(paths, in: node.children)
            }
        }
    }

    private func makeCellView() -> FileTreeCellView {
        let cell = FileTreeCellView()
        cell.identifier = Self.cellIdentifier

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyDown

        let label = NSTextField(labelWithString: "")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let badge = cell.gitBadgeLabel
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
        badge.alignment = .right
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        badge.isHidden = true

        cell.addSubview(icon)
        cell.addSubview(label)
        cell.addSubview(badge)
        cell.imageView = icon
        cell.textField = label

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 15),
            icon.heightAnchor.constraint(equalToConstant: 15),

            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),

            badge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 12),
        ])

        return cell
    }

    private func gitColor(for status: GitFileStatus, theme: EditorTheme) -> NSColor {
        switch status {
        case .added, .untracked:
            return Self.nsColor(theme.gitAdded)
        case .modified, .renamed, .copied:
            return Self.nsColor(theme.gitModified)
        case .deleted, .conflicted:
            return Self.nsColor(theme.gitDeleted)
        }
    }

    private func applyTheme(_ theme: EditorTheme) {
        view.layer?.backgroundColor = Self.nsColor(theme.gutterBackground).cgColor
        headerView.layer?.backgroundColor = Self.nsColor(theme.gutterBackground).cgColor
        headerSeparator.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).cgColor
        rightBorder.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).cgColor
        headerLabel.textColor = Self.nsColor(theme.activeLineNumber)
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
