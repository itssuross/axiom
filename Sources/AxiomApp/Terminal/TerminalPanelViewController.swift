import AppKit
import AxiomCore
import AxiomLSP
import AxiomRender
import AxiomTerminal
import Foundation

@MainActor
public final class TerminalPanelViewController: NSViewController, NSSearchFieldDelegate {
    public enum Mode: Int, Sendable, Equatable {
        case terminal = 0
        case problems = 1
    }

    public static let defaultHeight: CGFloat = 240.0
    public static let minimumHeight: CGFloat = 140.0
    public static let headerHeight: CGFloat = 28.0

    private struct SessionEntry {
        let id: UUID
        let session: PTYSession
        var title: String
    }

    public var onRequestHide: (() -> Void)?
    public var onOpenFileLocation: ((FileLineLocation) -> Void)?
    public var defaultWorkingDirectory: URL?

    public let terminalView: TerminalView
    public let problemsPanelController: ProblemsPanelViewController
    public private(set) var activeMode: Mode = .terminal
    public private(set) var isFindBarVisible: Bool = false
    public private(set) var searchMatches: [TerminalSearchMatch] = []
    public private(set) var activeSearchMatchIndex: Int?

    public let findSearchField = NSSearchField()
    public let findMatchCountLabel = NSTextField(labelWithString: "")

    public var hasActiveSessions: Bool {
        !sessions.isEmpty
    }

    public var sessionCount: Int {
        sessions.count
    }

    public private(set) var activeSessionIndex: Int = 0

    private var theme: EditorTheme
    private var currentConfig: AxiomConfig = .default
    private var sessions: [SessionEntry] = []

    private let headerGlassView = NSGlassEffectView(chromeCornerRadius: 10)
    private let headerBar = NSView()
    private let headerBottomBorder = NSView()
    private let modeControl: NSSegmentedControl
    private let modeSeparator = NSView()
    private let tabScrollView = NSScrollView()
    private let tabStackView = NSStackView()
    private let actionsStackView = NSStackView()
    private let newSessionButton = NSButton()
    private let closeSessionButton = NSButton()
    private let clearScrollbackButton = NSButton()
    private let hidePanelButton = NSButton()
    private let findBarGlassView = NSGlassEffectView(chromeCornerRadius: 10)
    private let findBarContainer = NSView()
    private let findPreviousButton = NSButton()
    private let findNextButton = NSButton()
    private let findCloseButton = NSButton()

    private final class SessionTabButton: NSView {
        private let index: Int
        private let onSelect: (Int) -> Void
        private let titleLabel = NSTextField(labelWithString: "")

        init(
            index: Int,
            title: String,
            isActive: Bool,
            theme: EditorTheme,
            onSelect: @escaping (Int) -> Void
        ) {
            self.index = index
            self.onSelect = onSelect
            super.init(frame: .zero)

            wantsLayer = true
            translatesAutoresizingMaskIntoConstraints = false
            layer?.cornerRadius = 10

            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.stringValue = title
            titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: isActive ? .medium : .regular)
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            addSubview(titleLabel)

            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: TerminalPanelViewController.headerHeight - 6),
                widthAnchor.constraint(greaterThanOrEqualToConstant: 68),
                widthAnchor.constraint(lessThanOrEqualToConstant: 180),

                titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])

            let accent = NSColor(themeColor: theme.uiAccent)
            layer?.backgroundColor = isActive ? accent.withAlphaComponent(0.16).cgColor : nil
            titleLabel.textColor = isActive
                ? TerminalPanelViewController.nsColor(theme.foreground)
                : TerminalPanelViewController.nsColor(theme.activeLineNumber)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func mouseDown(with event: NSEvent) {
            onSelect(index)
        }
    }

    public init(theme: EditorTheme = .axiomDark, config: AxiomConfig = .default) {
        self.theme = theme
        self.currentConfig = config
        self.terminalView = TerminalView(theme: theme, config: config)
        self.problemsPanelController = ProblemsPanelViewController(theme: theme)
        self.modeControl = NSSegmentedControl(
            labels: ["Terminal", "Problems (0)"],
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        super.init(nibName: nil, bundle: nil)
        self.terminalView.onOpenFileLocation = { [weak self] location in
            self?.onOpenFileLocation?(location)
        }
        self.terminalView.onRequestFind = { [weak self] in
            self?.showFindBar()
        }
        self.terminalView.onFindNext = { [weak self] in
            self?.findNextMatch()
        }
        self.terminalView.onFindPrevious = { [weak self] in
            self?.findPreviousMatch()
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: Self.defaultHeight))
        container.wantsLayer = true
        self.view = container

        headerGlassView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(headerGlassView)

        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerGlassView.contentView = headerBar

        headerBottomBorder.translatesAutoresizingMaskIntoConstraints = false
        headerBottomBorder.wantsLayer = true
        container.addSubview(headerBottomBorder)

        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.segmentStyle = .rounded
        modeControl.controlSize = .small
        modeControl.selectedSegment = activeMode.rawValue
        modeControl.target = self
        modeControl.action = #selector(modeSegmentChanged(_:))
        modeControl.setContentHuggingPriority(.required, for: .horizontal)
        modeControl.setContentCompressionResistancePriority(.required, for: .horizontal)
        headerBar.addSubview(modeControl)

        modeSeparator.translatesAutoresizingMaskIntoConstraints = false
        modeSeparator.wantsLayer = true
        headerBar.addSubview(modeSeparator)

        tabStackView.orientation = .horizontal
        tabStackView.alignment = .centerY
        tabStackView.spacing = 4
        tabStackView.translatesAutoresizingMaskIntoConstraints = false

        let clipContainer = NSView()
        clipContainer.translatesAutoresizingMaskIntoConstraints = false
        clipContainer.addSubview(tabStackView)

        tabScrollView.translatesAutoresizingMaskIntoConstraints = false
        tabScrollView.borderType = .noBorder
        tabScrollView.drawsBackground = false
        tabScrollView.hasVerticalScroller = false
        tabScrollView.hasHorizontalScroller = false
        tabScrollView.documentView = clipContainer
        headerBar.addSubview(tabScrollView)

        configureHeaderButton(
            newSessionButton,
            symbolName: "plus",
            accessibilityLabel: "New Terminal",
            toolTip: "New Terminal",
            action: #selector(handleNewSessionButton(_:))
        )
        configureHeaderButton(
            closeSessionButton,
            symbolName: "xmark",
            accessibilityLabel: "Close Terminal",
            toolTip: "Close Terminal",
            action: #selector(handleCloseSessionButton(_:))
        )
        configureHeaderButton(
            clearScrollbackButton,
            symbolName: "trash",
            accessibilityLabel: "Clear Terminal Scrollback",
            toolTip: "Clear Terminal Scrollback",
            action: #selector(handleClearScrollbackButton(_:))
        )
        configureHeaderButton(
            hidePanelButton,
            symbolName: "chevron.down",
            accessibilityLabel: "Hide Terminal Panel",
            toolTip: "Hide Terminal Panel",
            action: #selector(handleHidePanelButton(_:))
        )

        actionsStackView.orientation = .horizontal
        actionsStackView.alignment = .centerY
        actionsStackView.spacing = 4
        actionsStackView.translatesAutoresizingMaskIntoConstraints = false
        actionsStackView.addArrangedSubview(newSessionButton)
        actionsStackView.addArrangedSubview(closeSessionButton)
        actionsStackView.addArrangedSubview(clearScrollbackButton)
        actionsStackView.addArrangedSubview(hidePanelButton)
        headerBar.addSubview(actionsStackView)

        terminalView.translatesAutoresizingMaskIntoConstraints = false
        terminalView.onSessionOutput = { [weak self] in
            self?.refreshActiveSessionTitle()
            if self?.isFindBarVisible == true {
                self?.refreshActiveSearch(scrollToActive: false)
            }
        }
        container.addSubview(terminalView)

        findBarGlassView.translatesAutoresizingMaskIntoConstraints = false
        findBarGlassView.isHidden = true
        container.addSubview(findBarGlassView)

        findBarContainer.translatesAutoresizingMaskIntoConstraints = false
        findBarGlassView.contentView = findBarContainer

        findSearchField.translatesAutoresizingMaskIntoConstraints = false
        findSearchField.controlSize = .small
        findSearchField.placeholderString = "Find in terminal"
        findSearchField.sendsSearchStringImmediately = true
        findSearchField.sendsWholeSearchString = false
        findSearchField.delegate = self

        findMatchCountLabel.translatesAutoresizingMaskIntoConstraints = false
        findMatchCountLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        findMatchCountLabel.alignment = .right
        findMatchCountLabel.setContentHuggingPriority(.required, for: .horizontal)

        configureHeaderButton(
            findPreviousButton,
            symbolName: "chevron.up",
            accessibilityLabel: "Previous Match",
            toolTip: "Previous Match",
            action: #selector(handleFindPreviousButton(_:))
        )
        configureHeaderButton(
            findNextButton,
            symbolName: "chevron.down",
            accessibilityLabel: "Next Match",
            toolTip: "Next Match",
            action: #selector(handleFindNextButton(_:))
        )
        configureHeaderButton(
            findCloseButton,
            symbolName: "xmark",
            accessibilityLabel: "Close Find Bar",
            toolTip: "Close Find Bar",
            action: #selector(handleFindCloseButton(_:))
        )

        let findStack = NSStackView(views: [
            findSearchField,
            findMatchCountLabel,
            findPreviousButton,
            findNextButton,
            findCloseButton,
        ])
        findStack.orientation = .horizontal
        findStack.alignment = .centerY
        findStack.spacing = 4
        findStack.translatesAutoresizingMaskIntoConstraints = false
        findBarContainer.addSubview(findStack)

        addChild(problemsPanelController)
        let problemsView = problemsPanelController.view
        problemsView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(problemsView)

        NSLayoutConstraint.activate([
            headerGlassView.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
            headerGlassView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 3),
            headerGlassView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -3),
            headerGlassView.heightAnchor.constraint(equalToConstant: Self.headerHeight),

            headerBar.topAnchor.constraint(equalTo: headerGlassView.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: headerGlassView.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: headerGlassView.trailingAnchor),
            headerBar.bottomAnchor.constraint(equalTo: headerGlassView.bottomAnchor),

            headerBottomBorder.topAnchor.constraint(equalTo: headerGlassView.bottomAnchor, constant: 1),
            headerBottomBorder.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            headerBottomBorder.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            headerBottomBorder.heightAnchor.constraint(equalToConstant: 0.5),

            modeControl.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 8),
            modeControl.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            modeSeparator.leadingAnchor.constraint(equalTo: modeControl.trailingAnchor, constant: 8),
            modeSeparator.topAnchor.constraint(equalTo: headerBar.topAnchor, constant: 6),
            modeSeparator.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor, constant: -6),
            modeSeparator.widthAnchor.constraint(equalToConstant: 0.5),

            tabScrollView.topAnchor.constraint(equalTo: headerBar.topAnchor),
            tabScrollView.leadingAnchor.constraint(equalTo: modeSeparator.trailingAnchor, constant: 6),
            tabScrollView.trailingAnchor.constraint(equalTo: actionsStackView.leadingAnchor, constant: -8),
            tabScrollView.bottomAnchor.constraint(equalTo: headerBar.bottomAnchor),

            clipContainer.topAnchor.constraint(equalTo: tabScrollView.contentView.topAnchor),
            clipContainer.bottomAnchor.constraint(equalTo: tabScrollView.contentView.bottomAnchor),
            clipContainer.leadingAnchor.constraint(equalTo: tabScrollView.contentView.leadingAnchor),
            clipContainer.heightAnchor.constraint(equalTo: tabScrollView.heightAnchor),

            tabStackView.topAnchor.constraint(equalTo: clipContainer.topAnchor),
            tabStackView.leadingAnchor.constraint(equalTo: clipContainer.leadingAnchor),
            tabStackView.trailingAnchor.constraint(equalTo: clipContainer.trailingAnchor),
            tabStackView.bottomAnchor.constraint(equalTo: clipContainer.bottomAnchor),

            actionsStackView.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -8),
            actionsStackView.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            terminalView.topAnchor.constraint(equalTo: headerBottomBorder.bottomAnchor),
            terminalView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            terminalView.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            findBarGlassView.topAnchor.constraint(equalTo: terminalView.topAnchor, constant: 6),
            findBarGlassView.trailingAnchor.constraint(equalTo: terminalView.trailingAnchor, constant: -10),
            findBarGlassView.heightAnchor.constraint(equalToConstant: 30),

            findBarContainer.topAnchor.constraint(equalTo: findBarGlassView.topAnchor),
            findBarContainer.leadingAnchor.constraint(equalTo: findBarGlassView.leadingAnchor),
            findBarContainer.trailingAnchor.constraint(equalTo: findBarGlassView.trailingAnchor),
            findBarContainer.bottomAnchor.constraint(equalTo: findBarGlassView.bottomAnchor),

            findStack.topAnchor.constraint(equalTo: findBarContainer.topAnchor, constant: 4),
            findStack.bottomAnchor.constraint(equalTo: findBarContainer.bottomAnchor, constant: -4),
            findStack.leadingAnchor.constraint(equalTo: findBarContainer.leadingAnchor, constant: 8),
            findStack.trailingAnchor.constraint(equalTo: findBarContainer.trailingAnchor, constant: -6),
            findSearchField.widthAnchor.constraint(equalToConstant: 180),
            findMatchCountLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 46),

            problemsView.topAnchor.constraint(equalTo: headerBottomBorder.bottomAnchor),
            problemsView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            problemsView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            problemsView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        applyThemeStyling()
        rebuildTabBar()
        updateProblemsSegmentLabel()
        applyModeVisibility()
    }

    public func showTerminal() {
        _ = view
        activeMode = .terminal
        modeControl.selectedSegment = Mode.terminal.rawValue
        applyModeVisibility()
    }

    public func showProblems() {
        _ = view
        activeMode = .problems
        modeControl.selectedSegment = Mode.problems.rawValue
        applyModeVisibility()
        problemsPanelController.focusTable()
    }

    public func updateDiagnostics(_ diagnosticsByURL: [URL: [LSPDiagnostic]], workspaceRoot: URL?) {
        problemsPanelController.updateDiagnostics(diagnosticsByURL, workspaceRoot: workspaceRoot)
        updateProblemsSegmentLabel()
    }

    public func createNewSession(workingDirectory: URL?) {
        _ = view
        let effectiveDir = workingDirectory ?? defaultWorkingDirectory
        if let workingDirectory {
            defaultWorkingDirectory = workingDirectory
        }

        let dims: (columns: Int, rows: Int)
        if terminalView.bounds.width >= 10 && terminalView.bounds.height >= 10 {
            dims = terminalView.currentGridDimensions()
        } else {
            dims = (columns: 80, rows: 24)
        }

        let entryID = UUID()
        let session = PTYSession(
            columns: dims.columns,
            rows: dims.rows,
            workingDirectory: effectiveDir,
            executable: currentConfig.terminalShell,
            shellArgs: currentConfig.terminalShellArgs.isEmpty ? ["-l"] : currentConfig.terminalShellArgs,
            extraEnvironment: currentConfig.terminalEnv
        )
        session.onExit = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSessionExited(id: entryID)
            }
        }

        do {
            try session.start()
        } catch {
            return
        }

        sessions.append(SessionEntry(id: entryID, session: session, title: "zsh"))
        activeSessionIndex = sessions.count - 1
        terminalView.session = session
        rebuildTabBar()
    }

    public func selectSession(at index: Int) {
        guard sessions.indices.contains(index) else { return }
        activeSessionIndex = index
        terminalView.session = sessions[index].session
        rebuildTabBar()
        if isFindBarVisible {
            refreshActiveSearch(scrollToActive: true)
        }
    }

    public func clearActiveTerminalScrollback() {
        terminalView.clearScrollback()
        if isFindBarVisible {
            refreshActiveSearch(scrollToActive: false)
        }
    }

    public func showFindBar() {
        _ = view
        showTerminal()
        isFindBarVisible = true
        findBarGlassView.isHidden = false
        view.window?.makeFirstResponder(findSearchField)
        refreshActiveSearch(scrollToActive: true)
    }

    public func dismissFindBar() {
        isFindBarVisible = false
        findBarGlassView.isHidden = true
        searchMatches = []
        activeSearchMatchIndex = nil
        findMatchCountLabel.stringValue = ""
        terminalView.searchMatches = []
        terminalView.activeSearchMatch = nil
        focusTerminal()
    }

    public func updateSearchQuery(_ query: String) {
        _ = view
        findSearchField.stringValue = query
        if !isFindBarVisible {
            isFindBarVisible = true
            findBarGlassView.isHidden = false
        }
        refreshActiveSearch(scrollToActive: true)
    }

    public func findNextMatch() {
        guard isFindBarVisible || !findSearchField.stringValue.isEmpty else {
            showFindBar()
            return
        }
        if searchMatches.isEmpty {
            refreshActiveSearch(scrollToActive: true)
            return
        }
        let nextIndex: Int
        if let current = activeSearchMatchIndex {
            nextIndex = (current + 1) % searchMatches.count
        } else {
            nextIndex = 0
        }
        selectSearchMatch(at: nextIndex, scrollToMatch: true)
    }

    public func findPreviousMatch() {
        guard isFindBarVisible || !findSearchField.stringValue.isEmpty else {
            showFindBar()
            return
        }
        if searchMatches.isEmpty {
            refreshActiveSearch(scrollToActive: true)
            return
        }
        let previousIndex: Int
        if let current = activeSearchMatchIndex {
            previousIndex = (current - 1 + searchMatches.count) % searchMatches.count
        } else {
            previousIndex = searchMatches.count - 1
        }
        selectSearchMatch(at: previousIndex, scrollToMatch: true)
    }

    @discardableResult
    public func jumpToPreviousPrompt() -> Bool {
        terminalView.jumpToPreviousPrompt()
    }

    @discardableResult
    public func jumpToNextPrompt() -> Bool {
        terminalView.jumpToNextPrompt()
    }

    public func isResponderInTerminal(_ responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView else { return false }
        return view === terminalView
            || view.isDescendant(of: terminalView)
            || view === findSearchField
            || view.isDescendant(of: findSearchField)
            || view.isDescendant(of: findBarGlassView)
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard let control = obj.object as? NSControl, control === findSearchField else { return }
        refreshActiveSearch(scrollToActive: true)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === findSearchField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            dismissFindBar()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if NSApp?.currentEvent?.modifierFlags.contains(.shift) == true {
                findPreviousMatch()
            } else {
                findNextMatch()
            }
            return true
        }
        return false
    }

    private func refreshActiveSearch(scrollToActive: Bool) {
        let query = findSearchField.stringValue
        guard !query.isEmpty, let session = terminalView.session else {
            searchMatches = []
            activeSearchMatchIndex = nil
            findMatchCountLabel.stringValue = ""
            terminalView.searchMatches = []
            terminalView.activeSearchMatch = nil
            return
        }

        let matches = session.search(query, caseSensitive: false)
        searchMatches = matches
        terminalView.searchMatches = matches

        guard !matches.isEmpty else {
            activeSearchMatchIndex = nil
            findMatchCountLabel.stringValue = "0/0"
            terminalView.activeSearchMatch = nil
            return
        }

        let targetIndex: Int
        if let existing = activeSearchMatchIndex, matches.indices.contains(existing) {
            targetIndex = existing
        } else {
            targetIndex = matches.count - 1
        }
        selectSearchMatch(at: targetIndex, scrollToMatch: scrollToActive)
    }

    private func selectSearchMatch(at index: Int, scrollToMatch: Bool) {
        guard searchMatches.indices.contains(index) else { return }
        activeSearchMatchIndex = index
        let match = searchMatches[index]
        findMatchCountLabel.stringValue = "\(index + 1)/\(searchMatches.count)"
        terminalView.activeSearchMatch = match
        if scrollToMatch {
            terminalView.session?.scrollToHistoryRow(match.historyRow)
            terminalView.requestRender()
        }
    }

    public func closeActiveSession() {
        guard sessions.indices.contains(activeSessionIndex) else { return }
        let removed = sessions.remove(at: activeSessionIndex)
        removed.session.onExit = nil
        removed.session.onOutput = nil
        removed.session.terminate()

        if sessions.isEmpty {
            activeSessionIndex = 0
            terminalView.session = nil
            rebuildTabBar()
            if activeMode == .terminal {
                onRequestHide?()
            }
        } else {
            activeSessionIndex = min(activeSessionIndex, sessions.count - 1)
            terminalView.session = sessions[activeSessionIndex].session
            rebuildTabBar()
        }
    }

    public func updateAppearance(theme: EditorTheme, config: AxiomConfig) {
        self.theme = theme
        self.currentConfig = config
        terminalView.theme = theme
        terminalView.updateFont(
            name: config.terminalFontFamily ?? config.fontFamily,
            size: CGFloat(config.terminalFontSize ?? config.fontSize),
            lineHeightMultiplier: CGFloat(config.lineHeightMultiplier)
        )
        problemsPanelController.updateTheme(theme)
        if isViewLoaded {
            applyThemeStyling()
            rebuildTabBar()
        }
    }

    public func focusTerminal() {
        _ = view
        view.window?.makeFirstResponder(terminalView)
    }

    public func runCommand(_ command: String) {
        _ = view
        if !hasActiveSessions {
            createNewSession(workingDirectory: defaultWorkingDirectory)
        }
        guard sessions.indices.contains(activeSessionIndex) else { return }
        sessions[activeSessionIndex].session.write("\(command)\n")
    }

    public func shutdownAllSessions() {
        let allSessions = sessions
        sessions.removeAll()
        activeSessionIndex = 0
        terminalView.session = nil

        for entry in allSessions {
            entry.session.onExit = nil
            entry.session.onOutput = nil
            entry.session.terminate()
        }

        if isViewLoaded {
            rebuildTabBar()
        }
    }

    private func handleSessionExited(id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else {
            return
        }
        let removed = sessions.remove(at: index)
        removed.session.onExit = nil
        removed.session.onOutput = nil

        if sessions.isEmpty {
            activeSessionIndex = 0
            terminalView.session = nil
            rebuildTabBar()
            if activeMode == .terminal {
                onRequestHide?()
            }
            return
        }

        if index < activeSessionIndex {
            activeSessionIndex -= 1
        } else if activeSessionIndex >= sessions.count {
            activeSessionIndex = sessions.count - 1
        }
        terminalView.session = sessions[activeSessionIndex].session
        rebuildTabBar()
    }

    private func refreshActiveSessionTitle() {
        guard sessions.indices.contains(activeSessionIndex) else { return }
        let rawTitle = sessions[activeSessionIndex].session.title
        let resolvedTitle: String
        if let rawTitle {
            let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            resolvedTitle = trimmed.isEmpty ? "zsh" : trimmed
        } else {
            resolvedTitle = "zsh"
        }
        if sessions[activeSessionIndex].title != resolvedTitle {
            sessions[activeSessionIndex].title = resolvedTitle
            rebuildTabBar()
        }
    }

    private func configureHeaderButton(
        _ button: NSButton,
        symbolName: String,
        accessibilityLabel: String,
        toolTip: String,
        action: Selector,
        width: CGFloat = 22
    ) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.title = ""
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(accessibilityLabel)
        button.toolTip = toolTip
        button.isBordered = false
        button.bezelStyle = .inline
        button.target = self
        button.action = action
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: width),
            button.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    private func applyThemeStyling() {
        view.layer?.backgroundColor = Self.nsColor(theme.terminalBackground).cgColor
        headerGlassView.applyChromeTheme(theme)
        let separator = Self.nsColor(theme.gutterSeparator).withAlphaComponent(0.5).cgColor
        headerBottomBorder.layer?.backgroundColor = separator
        modeSeparator.layer?.backgroundColor = separator

        let buttonTint = Self.nsColor(theme.foreground)
        newSessionButton.contentTintColor = buttonTint
        closeSessionButton.contentTintColor = buttonTint
        clearScrollbackButton.contentTintColor = buttonTint
        hidePanelButton.contentTintColor = buttonTint
        findBarGlassView.applyChromeTheme(theme)
        findMatchCountLabel.textColor = Self.nsColor(theme.activeLineNumber)
        findPreviousButton.contentTintColor = buttonTint
        findNextButton.contentTintColor = buttonTint
        findCloseButton.contentTintColor = buttonTint
    }

    private func applyModeVisibility() {
        let showingTerminal = activeMode == .terminal
        terminalView.isHidden = !showingTerminal
        findBarGlassView.isHidden = !(showingTerminal && isFindBarVisible)
        problemsPanelController.view.isHidden = showingTerminal
        modeSeparator.isHidden = !showingTerminal
        tabScrollView.isHidden = !showingTerminal
        newSessionButton.isHidden = !showingTerminal
        closeSessionButton.isHidden = !showingTerminal
        clearScrollbackButton.isHidden = !showingTerminal
    }

    private func updateProblemsSegmentLabel() {
        let count = problemsPanelController.totalProblemCount
        modeControl.setLabel("Problems (\(count))", forSegment: Mode.problems.rawValue)
    }

    @objc private func modeSegmentChanged(_ sender: NSSegmentedControl) {
        switch Mode(rawValue: sender.selectedSegment) {
        case .problems:
            showProblems()
        case .terminal, .none:
            showTerminal()
            if !hasActiveSessions {
                createNewSession(workingDirectory: defaultWorkingDirectory)
            }
            focusTerminal()
        }
    }

    private func rebuildTabBar() {
        for subview in tabStackView.arrangedSubviews {
            tabStackView.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        for (index, entry) in sessions.enumerated() {
            let item = SessionTabButton(
                index: index,
                title: entry.title,
                isActive: index == activeSessionIndex,
                theme: theme
            ) { [weak self] selectedIndex in
                self?.selectSession(at: selectedIndex)
                self?.focusTerminal()
            }
            tabStackView.addArrangedSubview(item)
        }

        closeSessionButton.isEnabled = hasActiveSessions
        clearScrollbackButton.isEnabled = hasActiveSessions
    }

    @objc private func handleNewSessionButton(_ sender: Any?) {
        createNewSession(workingDirectory: defaultWorkingDirectory)
        focusTerminal()
    }

    @objc private func handleCloseSessionButton(_ sender: Any?) {
        closeActiveSession()
    }

    @objc private func handleClearScrollbackButton(_ sender: Any?) {
        clearActiveTerminalScrollback()
    }

    @objc private func handleHidePanelButton(_ sender: Any?) {
        onRequestHide?()
    }

    @objc private func handleFindPreviousButton(_ sender: Any?) {
        findPreviousMatch()
    }

    @objc private func handleFindNextButton(_ sender: Any?) {
        findNextMatch()
    }

    @objc private func handleFindCloseButton(_ sender: Any?) {
        dismissFindBar()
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
