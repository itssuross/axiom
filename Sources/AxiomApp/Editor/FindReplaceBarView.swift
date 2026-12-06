import AppKit
import AxiomCore
import AxiomRender

@MainActor
public final class FindReplaceBarView: NSView, NSSearchFieldDelegate, NSTextFieldDelegate {
    public var onQueryChanged: ((String, BufferSearchOptions) -> Void)?
    public var onNextMatch: (() -> Void)?
    public var onPreviousMatch: (() -> Void)?
    public var onReplaceCurrent: ((String) -> Void)?
    public var onReplaceAll: ((String) -> Void)?
    public var onDismiss: (() -> Void)?

    public private(set) var isReplaceExpanded: Bool = false {
        didSet {
            replaceRow.isHidden = !isReplaceExpanded
            updateReplaceToggleIcon()
        }
    }

    public var query: String {
        searchField.stringValue
    }

    public var replacementText: String {
        replaceField.stringValue
    }

    public var searchOptions: BufferSearchOptions {
        BufferSearchOptions(
            isCaseSensitive: caseSensitiveButton.state == .on,
            isWholeWord: wholeWordButton.state == .on,
            isRegex: regexButton.state == .on
        )
    }

    private let rootStack = NSStackView()
    private let findRow = NSStackView()
    private let replaceRow = NSStackView()

    private let replaceToggleButton = NSButton()
    private let searchField = NSSearchField()
    private let statusLabel = NSTextField(labelWithString: "")
    private let caseSensitiveButton = NSButton()
    private let wholeWordButton = NSButton()
    private let regexButton = NSButton()
    private let previousButton = NSButton()
    private let nextButton = NSButton()
    private let closeButton = NSButton()

    private let replaceLeadingSpacer = NSView()
    private let replaceField = NSTextField()
    private let replaceButton = NSButton()
    private let replaceAllButton = NSButton()

    private let glassView = NSGlassEffectView(chromeCornerRadius: 14)
    private var currentTheme: EditorTheme = .axiomDark

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
        applyTheme(.axiomDark)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func focusSearchField(prefill: String?, expandReplace: Bool) {
        if let prefill, !prefill.isEmpty {
            searchField.stringValue = prefill
        }
        if expandReplace {
            isReplaceExpanded = true
        }
        window?.makeFirstResponder(searchField)
        if let editor = searchField.currentEditor() {
            editor.selectAll(nil)
        }
    }

    public func update(
        matchIndex: Int?,
        totalMatches: Int,
        isInvalidRegex: Bool,
        theme: EditorTheme
    ) {
        currentTheme = theme
        applyTheme(theme)

        if isInvalidRegex {
            statusLabel.stringValue = "Invalid regex"
            statusLabel.textColor = nsColor(theme.diagnosticError)
        } else if searchField.stringValue.isEmpty {
            statusLabel.stringValue = ""
            statusLabel.textColor = .secondaryLabelColor
        } else if totalMatches == 0 {
            statusLabel.stringValue = "No results"
            statusLabel.textColor = .secondaryLabelColor
        } else {
            let displayIndex = (matchIndex ?? 0) + 1
            statusLabel.stringValue = "\(displayIndex) of \(totalMatches)"
            statusLabel.textColor = nsColor(theme.activeLineNumber)
        }

        let hasMatches = !isInvalidRegex && totalMatches > 0
        previousButton.isEnabled = hasMatches
        nextButton.isEnabled = hasMatches
        replaceButton.isEnabled = hasMatches
        replaceAllButton.isEnabled = hasMatches
    }

    public override func cancelOperation(_ sender: Any?) {
        // Escape from any control inside the bar dismisses it and restores editor focus.
        onDismiss?()
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as AnyObject?) === searchField else { return }
        notifyQueryChanged()
    }

    public func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let shiftHeld = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            if shiftHeld {
                onPreviousMatch?()
            } else if control === replaceField {
                onReplaceCurrent?(replaceField.stringValue)
            } else {
                onNextMatch?()
            }
            return true
        }

        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onDismiss?()
            return true
        }

        return false
    }

    private func setupViews() {
        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)
        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView = content

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 6
        rootStack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(rootStack)

        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.topAnchor.constraint(equalTo: glassView.topAnchor),
            content.leadingAnchor.constraint(equalTo: glassView.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: glassView.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: glassView.bottomAnchor),
            rootStack.topAnchor.constraint(equalTo: content.topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        findRow.orientation = .horizontal
        findRow.alignment = .centerY
        findRow.spacing = 4

        replaceRow.orientation = .horizontal
        replaceRow.alignment = .centerY
        replaceRow.spacing = 4
        replaceRow.isHidden = true

        configureIconButton(
            replaceToggleButton,
            symbolName: "chevron.right",
            accessibilityLabel: "Toggle Replace",
            toolTip: "Toggle Replace",
            action: #selector(handleToggleReplace(_:)),
            width: 22
        )

        searchField.placeholderString = "Find"
        searchField.font = NSFont.systemFont(ofSize: 12)
        searchField.controlSize = .small
        searchField.focusRingType = .none
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.widthAnchor.constraint(equalToConstant: 185).isActive = true

        statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.widthAnchor.constraint(equalToConstant: 76).isActive = true

        configureToggleButton(
            caseSensitiveButton,
            symbolName: "textformat",
            accessibilityLabel: "Match Case",
            toolTip: "Match Case",
            action: #selector(handleOptionToggled(_:)),
            width: 26
        )
        configureToggleButton(
            wholeWordButton,
            symbolName: "textformat.abc",
            accessibilityLabel: "Match Whole Word",
            toolTip: "Match Whole Word",
            action: #selector(handleOptionToggled(_:)),
            width: 26
        )
        configureToggleButton(
            regexButton,
            symbolName: "asterisk",
            accessibilityLabel: "Use Regular Expression",
            toolTip: "Use Regular Expression",
            action: #selector(handleOptionToggled(_:)),
            width: 26
        )

        configureIconButton(
            previousButton,
            symbolName: "chevron.up",
            accessibilityLabel: "Previous Match",
            toolTip: "Previous Match (Shift+Return)",
            action: #selector(handlePreviousMatch(_:)),
            width: 24
        )
        configureIconButton(
            nextButton,
            symbolName: "chevron.down",
            accessibilityLabel: "Next Match",
            toolTip: "Next Match (Return)",
            action: #selector(handleNextMatch(_:)),
            width: 24
        )
        configureIconButton(
            closeButton,
            symbolName: "xmark",
            accessibilityLabel: "Close Find Bar",
            toolTip: "Close (Escape)",
            action: #selector(handleDismiss(_:)),
            width: 22
        )

        findRow.addArrangedSubview(replaceToggleButton)
        findRow.addArrangedSubview(searchField)
        findRow.addArrangedSubview(statusLabel)
        findRow.addArrangedSubview(caseSensitiveButton)
        findRow.addArrangedSubview(wholeWordButton)
        findRow.addArrangedSubview(regexButton)
        findRow.addArrangedSubview(previousButton)
        findRow.addArrangedSubview(nextButton)
        findRow.addArrangedSubview(closeButton)

        replaceLeadingSpacer.translatesAutoresizingMaskIntoConstraints = false
        replaceLeadingSpacer.widthAnchor.constraint(equalToConstant: 22).isActive = true
        replaceLeadingSpacer.heightAnchor.constraint(equalToConstant: 1).isActive = true

        replaceField.placeholderString = "Replace"
        replaceField.font = NSFont.systemFont(ofSize: 12)
        replaceField.controlSize = .small
        replaceField.delegate = self
        replaceField.translatesAutoresizingMaskIntoConstraints = false
        replaceField.widthAnchor.constraint(equalToConstant: 185).isActive = true

        configureActionButton(
            replaceButton,
            title: "Replace",
            toolTip: "Replace Current Match",
            action: #selector(handleReplaceCurrent(_:))
        )
        configureActionButton(
            replaceAllButton,
            title: "Replace All",
            toolTip: "Replace All Matches",
            action: #selector(handleReplaceAll(_:))
        )

        replaceRow.addArrangedSubview(replaceLeadingSpacer)
        replaceRow.addArrangedSubview(replaceField)
        replaceRow.addArrangedSubview(replaceButton)
        replaceRow.addArrangedSubview(replaceAllButton)

        rootStack.addArrangedSubview(findRow)
        rootStack.addArrangedSubview(replaceRow)
    }

    private func configureToggleButton(
        _ button: NSButton,
        symbolName: String,
        accessibilityLabel: String,
        toolTip: String,
        action: Selector,
        width: CGFloat
    ) {
        button.title = ""
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(accessibilityLabel)
        button.toolTip = toolTip
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .recessed
        button.isBordered = true
        button.controlSize = .small
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    private func configureIconButton(
        _ button: NSButton,
        symbolName: String,
        accessibilityLabel: String,
        toolTip: String,
        action: Selector,
        width: CGFloat
    ) {
        button.title = ""
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(accessibilityLabel)
        button.toolTip = toolTip
        button.bezelStyle = .recessed
        button.showsBorderOnlyWhileMouseInside = true
        button.isBordered = true
        button.controlSize = .small
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    private func updateReplaceToggleIcon() {
        let symbolName = isReplaceExpanded ? "chevron.down" : "chevron.right"
        replaceToggleButton.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Toggle Replace")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
    }

    private func configureActionButton(
        _ button: NSButton,
        title: String,
        toolTip: String,
        action: Selector
    ) {
        button.title = title
        button.toolTip = toolTip
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        button.target = self
        button.action = action
    }

    private func applyTheme(_ theme: EditorTheme) {
        appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        glassView.applyChromeTheme(theme)
        let activeTint = NSColor(themeColor: theme.uiAccent)
        for button in [caseSensitiveButton, wholeWordButton, regexButton] {
            let isActive = button.state == .on
            button.contentTintColor = isActive ? activeTint : NSColor(themeColor: theme.foreground)
        }
        for button in [replaceToggleButton, previousButton, nextButton, closeButton] {
            button.contentTintColor = nsColor(theme.foreground)
        }
    }

    private func nsColor(_ rgba: RGBAColor) -> NSColor {
        NSColor(
            srgbRed: CGFloat(rgba.r),
            green: CGFloat(rgba.g),
            blue: CGFloat(rgba.b),
            alpha: CGFloat(rgba.a)
        )
    }

    private func notifyQueryChanged() {
        applyTheme(currentTheme)
        onQueryChanged?(searchField.stringValue, searchOptions)
    }

    @objc private func handleToggleReplace(_ sender: Any?) {
        isReplaceExpanded.toggle()
        if isReplaceExpanded {
            window?.makeFirstResponder(replaceField)
        } else {
            window?.makeFirstResponder(searchField)
        }
    }

    @objc private func handleOptionToggled(_ sender: Any?) {
        notifyQueryChanged()
    }

    @objc private func handlePreviousMatch(_ sender: Any?) {
        onPreviousMatch?()
    }

    @objc private func handleNextMatch(_ sender: Any?) {
        onNextMatch?()
    }

    @objc private func handleReplaceCurrent(_ sender: Any?) {
        onReplaceCurrent?(replaceField.stringValue)
    }

    @objc private func handleReplaceAll(_ sender: Any?) {
        onReplaceAll?(replaceField.stringValue)
    }

    @objc private func handleDismiss(_ sender: Any?) {
        onDismiss?()
    }
}
