import AppKit
import AxiomCore
import AxiomRender
import Foundation

@MainActor
public final class SettingsWindowController: NSWindowController, NSToolbarDelegate, NSTextFieldDelegate {
    public enum Pane: String, CaseIterable, Sendable {
        case general
        case editor
        case terminal
        case tasksAndLSP

        public var title: String {
            switch self {
            case .general: return "General"
            case .editor: return "Editor"
            case .terminal: return "Terminal"
            case .tasksAndLSP: return "Tasks & LSP"
            }
        }

        fileprivate var toolbarIdentifier: NSToolbarItem.Identifier {
            NSToolbarItem.Identifier("axiom.settings.pane.\(rawValue)")
        }

        fileprivate var symbolName: String {
            switch self {
            case .general: return "gearshape"
            case .editor: return "doc.text"
            case .terminal: return "terminal"
            case .tasksAndLSP: return "wrench.and.screwdriver"
            }
        }
    }

    private static let builtInThemes = ["axiom-dark", "axiom-light"]
    private static let standardTabWidths = [2, 4, 8]
    private static let fontSizeRange: ClosedRange<Double> = 8.0...48.0
    private static let windowWidth: CGFloat = 540

    private static let sessionModes: [(mode: WorkspaceSessionMode, title: String)] = [
        (.auto, "Auto (Follow macOS)"),
        (.always, "Always Restore"),
        (.never, "Never Restore"),
    ]

    private static let wordWrapModes: [(mode: WordWrapMode, title: String)] = [
        (.off, "Off"),
        (.viewport, "Viewport Width"),
        (.column, "Wrap at Column"),
    ]

    private static let whitespaceModes: [(mode: RenderWhitespaceMode, title: String)] = [
        (.none, "None"),
        (.selection, "Selection"),
        (.trailing, "Trailing"),
        (.all, "All"),
    ]

    public let configFileURL: URL
    public let themesDirectory: URL
    public private(set) var currentConfig: AxiomConfig
    public private(set) var activePane: Pane = .general

    public var onConfigChanged: ((AxiomConfig) -> Void)?
    public var onOpenConfigFile: ((URL) -> Void)?

    public let themePopUp: NSPopUpButton
    public let restoreSessionPopUp: NSPopUpButton

    public let fontFamilyField: NSTextField
    public let fontSizeField: NSTextField
    public let fontSizeStepper: NSStepper
    public let tabWidthPopUp: NSPopUpButton
    public let wordWrapPopUp: NSPopUpButton
    public let wordWrapColumnField: NSTextField
    public let renderWhitespacePopUp: NSPopUpButton
    public let rulerColumnField: NSTextField
    public let insertSpacesCheckbox: NSButton
    public let showLineNumbersCheckbox: NSButton
    public let showIndentGuidesCheckbox: NSButton
    public let showInlayHintsCheckbox: NSButton
    public let semanticHighlightingCheckbox: NSButton
    public let showInlineDiagnosticsCheckbox: NSButton
    public let highlightCurrentLineCheckbox: NSButton
    public let autoCloseBracketsCheckbox: NSButton
    public let formatOnSaveCheckbox: NSButton
    public let insertFinalNewlineCheckbox: NSButton
    public let trimTrailingWhitespaceCheckbox: NSButton

    public let terminalShellField: NSTextField
    public let terminalShellArgsField: NSTextField
    public let terminalFontFamilyField: NSTextField
    public let terminalFontSizeField: NSTextField
    public let terminalFontSizeStepper: NSStepper

    public let buildCommandField: NSTextField
    public let testCommandField: NSTextField
    public let lspServersField: NSTextField

    public let openConfigButton: NSButton
    public let resetDefaultsButton: NSButton

    private let paneContainerView = NSView()
    private var paneViews: [Pane: NSView] = [:]
    private let toolbar: NSToolbar

    // Guards against write-back loops when syncing UI controls from disk or external config updates.
    private var isApplyingExternalUpdate = false

    public init(
        configFileURL: URL = AxiomConfig.defaultConfigURL,
        themesDirectory: URL = EditorTheme.defaultThemesDirectory,
        fallbackConfig: AxiomConfig = .default
    ) {
        self.configFileURL = configFileURL
        self.themesDirectory = themesDirectory
        self.currentConfig = EditorController.loadConfigIfValid(from: configFileURL) ?? fallbackConfig

        self.themePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
        self.restoreSessionPopUp = NSPopUpButton(frame: .zero, pullsDown: false)

        self.fontFamilyField = NSTextField(string: "")
        self.fontSizeField = NSTextField(string: "")
        self.fontSizeStepper = NSStepper()
        self.tabWidthPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
        self.wordWrapPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
        self.wordWrapColumnField = NSTextField(string: "")
        self.renderWhitespacePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
        self.rulerColumnField = NSTextField(string: "")
        self.insertSpacesCheckbox = NSButton(checkboxWithTitle: "Insert spaces instead of tabs", target: nil, action: nil)
        self.showLineNumbersCheckbox = NSButton(checkboxWithTitle: "Show line numbers", target: nil, action: nil)
        self.showIndentGuidesCheckbox = NSButton(checkboxWithTitle: "Show indent guides", target: nil, action: nil)
        self.showInlayHintsCheckbox = NSButton(checkboxWithTitle: "Show inlay hints", target: nil, action: nil)
        self.semanticHighlightingCheckbox = NSButton(checkboxWithTitle: "Semantic highlighting", target: nil, action: nil)
        self.showInlineDiagnosticsCheckbox = NSButton(checkboxWithTitle: "Show inline diagnostics", target: nil, action: nil)
        self.highlightCurrentLineCheckbox = NSButton(checkboxWithTitle: "Highlight current line", target: nil, action: nil)
        self.autoCloseBracketsCheckbox = NSButton(checkboxWithTitle: "Auto-close brackets and quotes", target: nil, action: nil)
        self.formatOnSaveCheckbox = NSButton(checkboxWithTitle: "Format on save", target: nil, action: nil)
        self.insertFinalNewlineCheckbox = NSButton(checkboxWithTitle: "Insert final newline on save", target: nil, action: nil)
        self.trimTrailingWhitespaceCheckbox = NSButton(checkboxWithTitle: "Trim trailing whitespace on save", target: nil, action: nil)

        self.terminalShellField = NSTextField(string: "")
        self.terminalShellArgsField = NSTextField(string: "")
        self.terminalFontFamilyField = NSTextField(string: "")
        self.terminalFontSizeField = NSTextField(string: "")
        self.terminalFontSizeStepper = NSStepper()

        self.buildCommandField = NSTextField(string: "")
        self.testCommandField = NSTextField(string: "")
        self.lspServersField = NSTextField(string: "")

        self.openConfigButton = NSButton(title: "Open config.toml", target: nil, action: nil)
        self.resetDefaultsButton = NSButton(title: "Reset Defaults", target: nil, action: nil)

        self.toolbar = NSToolbar(identifier: NSToolbar.Identifier("AxiomSettingsToolbar"))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: 320),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = Pane.general.title
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)

        configureToolbar(for: window)
        configureControls()
        buildLayout(in: window)
        applyExternalConfig(currentConfig)
        selectPane(.general)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func availableThemeNames() -> [String] {
        var names = Self.builtInThemes
        var seen = Set(names)

        if let contents = try? FileManager.default.contentsOfDirectory(
            at: themesDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            let custom = contents
                .filter { $0.pathExtension.lowercased() == "toml" }
                .map { $0.deletingPathExtension().lastPathComponent }
                .filter { !$0.isEmpty }
                .sorted()
            for name in custom where seen.insert(name).inserted {
                names.append(name)
            }
        }

        if !currentConfig.theme.isEmpty, seen.insert(currentConfig.theme).inserted {
            names.append(currentConfig.theme)
        }
        return names
    }

    public func selectPane(_ pane: Pane) {
        activePane = pane
        toolbar.selectedItemIdentifier = pane.toolbarIdentifier
        window?.title = pane.title

        for subview in paneContainerView.subviews {
            subview.removeFromSuperview()
        }
        guard let targetView = paneViews[pane] else { return }
        targetView.translatesAutoresizingMaskIntoConstraints = false
        paneContainerView.addSubview(targetView)
        NSLayoutConstraint.activate([
            targetView.topAnchor.constraint(equalTo: paneContainerView.topAnchor),
            targetView.leadingAnchor.constraint(equalTo: paneContainerView.leadingAnchor),
            targetView.trailingAnchor.constraint(equalTo: paneContainerView.trailingAnchor),
            targetView.bottomAnchor.constraint(equalTo: paneContainerView.bottomAnchor),
        ])

        resizeWindowToFitContent()
    }

    public func reloadFromDisk() {
        guard let loaded = EditorController.loadConfigIfValid(from: configFileURL) else { return }
        applyExternalConfig(loaded)
    }

    public func applyExternalConfig(_ config: AxiomConfig) {
        isApplyingExternalUpdate = true
        defer { isApplyingExternalUpdate = false }

        currentConfig = config
        syncControls(with: config)
    }

    public func resetToDefaults() {
        let defaults = AxiomConfig.default
        isApplyingExternalUpdate = true
        currentConfig = defaults
        syncControls(with: defaults)
        isApplyingExternalUpdate = false

        persistCurrentConfig()
        onConfigChanged?(currentConfig)
    }

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Pane.allCases.map(\.toolbarIdentifier)
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Pane.allCases.map(\.toolbarIdentifier)
    }

    public func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Pane.allCases.map(\.toolbarIdentifier)
    }

    public func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let pane = Pane.allCases.first(where: { $0.toolbarIdentifier == itemIdentifier }) else {
            return nil
        }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = pane.title
        item.paletteLabel = pane.title
        item.image = NSImage(systemSymbolName: pane.symbolName, accessibilityDescription: pane.title)
        item.target = self
        item.action = #selector(toolbarItemSelected(_:))
        return item
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        commitTextField(field)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === lspServersField && commandSelector == #selector(NSResponder.insertNewline(_:)) {
            textView.insertNewlineIgnoringFieldEditor(nil)
            return true
        }
        return false
    }

    private func configureToolbar(for window: NSWindow) {
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window.toolbar = toolbar
    }

    private func configureControls() {
        themePopUp.target = self
        themePopUp.action = #selector(themeChanged(_:))

        restoreSessionPopUp.removeAllItems()
        for entry in Self.sessionModes {
            restoreSessionPopUp.addItem(withTitle: entry.title)
            restoreSessionPopUp.lastItem?.representedObject = entry.mode.rawValue
        }
        restoreSessionPopUp.target = self
        restoreSessionPopUp.action = #selector(restoreSessionChanged(_:))

        fontFamilyField.placeholderString = "SF Mono"
        fontFamilyField.delegate = self
        fontFamilyField.target = self
        fontFamilyField.action = #selector(textFieldCommitted(_:))

        fontSizeField.placeholderString = "13"
        fontSizeField.alignment = .right
        fontSizeField.delegate = self
        fontSizeField.target = self
        fontSizeField.action = #selector(textFieldCommitted(_:))

        fontSizeStepper.minValue = Self.fontSizeRange.lowerBound
        fontSizeStepper.maxValue = Self.fontSizeRange.upperBound
        fontSizeStepper.increment = 1.0
        fontSizeStepper.valueWraps = false
        fontSizeStepper.target = self
        fontSizeStepper.action = #selector(fontSizeStepperChanged(_:))

        tabWidthPopUp.target = self
        tabWidthPopUp.action = #selector(tabWidthChanged(_:))

        wordWrapPopUp.removeAllItems()
        for entry in Self.wordWrapModes {
            wordWrapPopUp.addItem(withTitle: entry.title)
            wordWrapPopUp.lastItem?.representedObject = entry.mode.rawValue
        }
        wordWrapPopUp.target = self
        wordWrapPopUp.action = #selector(wordWrapChanged(_:))

        wordWrapColumnField.placeholderString = "80"
        wordWrapColumnField.alignment = .right
        wordWrapColumnField.delegate = self
        wordWrapColumnField.target = self
        wordWrapColumnField.action = #selector(textFieldCommitted(_:))

        renderWhitespacePopUp.removeAllItems()
        for entry in Self.whitespaceModes {
            renderWhitespacePopUp.addItem(withTitle: entry.title)
            renderWhitespacePopUp.lastItem?.representedObject = entry.mode.rawValue
        }
        renderWhitespacePopUp.target = self
        renderWhitespacePopUp.action = #selector(renderWhitespaceChanged(_:))

        rulerColumnField.placeholderString = "Off"
        rulerColumnField.alignment = .right
        rulerColumnField.delegate = self
        rulerColumnField.target = self
        rulerColumnField.action = #selector(textFieldCommitted(_:))

        insertSpacesCheckbox.target = self
        insertSpacesCheckbox.action = #selector(checkboxChanged(_:))

        showLineNumbersCheckbox.target = self
        showLineNumbersCheckbox.action = #selector(checkboxChanged(_:))

        showIndentGuidesCheckbox.target = self
        showIndentGuidesCheckbox.action = #selector(checkboxChanged(_:))

        showInlayHintsCheckbox.target = self
        showInlayHintsCheckbox.action = #selector(checkboxChanged(_:))

        semanticHighlightingCheckbox.target = self
        semanticHighlightingCheckbox.action = #selector(checkboxChanged(_:))

        showInlineDiagnosticsCheckbox.target = self
        showInlineDiagnosticsCheckbox.action = #selector(checkboxChanged(_:))

        highlightCurrentLineCheckbox.target = self
        highlightCurrentLineCheckbox.action = #selector(checkboxChanged(_:))

        autoCloseBracketsCheckbox.target = self
        autoCloseBracketsCheckbox.action = #selector(checkboxChanged(_:))

        formatOnSaveCheckbox.target = self
        formatOnSaveCheckbox.action = #selector(checkboxChanged(_:))

        insertFinalNewlineCheckbox.target = self
        insertFinalNewlineCheckbox.action = #selector(checkboxChanged(_:))

        trimTrailingWhitespaceCheckbox.target = self
        trimTrailingWhitespaceCheckbox.action = #selector(checkboxChanged(_:))

        terminalShellField.placeholderString = "/bin/zsh"
        terminalShellArgsField.placeholderString = "-l (default login shell)"
        for field in [terminalShellField, terminalShellArgsField, terminalFontFamilyField] {
            field.delegate = self
            field.target = self
            field.action = #selector(textFieldCommitted(_:))
        }

        terminalFontSizeField.placeholderString = "Inherit"
        terminalFontSizeField.alignment = .right
        terminalFontSizeField.delegate = self
        terminalFontSizeField.target = self
        terminalFontSizeField.action = #selector(textFieldCommitted(_:))

        terminalFontSizeStepper.minValue = Self.fontSizeRange.lowerBound
        terminalFontSizeStepper.maxValue = Self.fontSizeRange.upperBound
        terminalFontSizeStepper.increment = 1.0
        terminalFontSizeStepper.valueWraps = false
        terminalFontSizeStepper.target = self
        terminalFontSizeStepper.action = #selector(terminalFontSizeStepperChanged(_:))

        buildCommandField.placeholderString = "swift build"
        buildCommandField.delegate = self
        buildCommandField.target = self
        buildCommandField.action = #selector(textFieldCommitted(_:))

        testCommandField.placeholderString = "swift test"
        testCommandField.delegate = self
        testCommandField.target = self
        testCommandField.action = #selector(textFieldCommitted(_:))

        lspServersField.placeholderString = "swift = sourcekit-lsp\nrust = rust-analyzer"
        lspServersField.usesSingleLineMode = false
        lspServersField.lineBreakMode = .byWordWrapping
        lspServersField.maximumNumberOfLines = 0
        lspServersField.font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        lspServersField.delegate = self
        lspServersField.target = self
        lspServersField.action = #selector(textFieldCommitted(_:))

        openConfigButton.bezelStyle = .rounded
        openConfigButton.target = self
        openConfigButton.action = #selector(openConfigClicked(_:))

        resetDefaultsButton.bezelStyle = .rounded
        resetDefaultsButton.target = self
        resetDefaultsButton.action = #selector(resetDefaultsClicked(_:))
    }

    private func buildLayout(in window: NSWindow) {
        paneViews[.general] = makeGeneralPane()
        paneViews[.editor] = makeEditorPane()
        paneViews[.terminal] = makeTerminalPane()
        paneViews[.tasksAndLSP] = makeTasksAndLSPPane()

        let contentView = NSView()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = contentView

        paneContainerView.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let footerStack = NSStackView(views: [resetDefaultsButton, spacer, openConfigButton])
        footerStack.orientation = .horizontal
        footerStack.alignment = .centerY
        footerStack.spacing = 12
        footerStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(paneContainerView)
        contentView.addSubview(separator)
        contentView.addSubview(footerStack)

        NSLayoutConstraint.activate([
            paneContainerView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            paneContainerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            paneContainerView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
            paneContainerView.widthAnchor.constraint(equalToConstant: Self.windowWidth - 48),

            separator.topAnchor.constraint(equalTo: paneContainerView.bottomAnchor, constant: 20),
            separator.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),

            footerStack.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 12),
            footerStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            footerStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            footerStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
        ])
    }

    private func makeGeneralPane() -> NSView {
        themePopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        restoreSessionPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true

        return makeSettingsGrid(rows: [
            [makeLabel("Theme:"), themePopUp],
            [makeLabel("Session Restoration:"), restoreSessionPopUp],
        ])
    }

    private func makeEditorPane() -> NSView {
        fontFamilyField.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        fontSizeField.widthAnchor.constraint(equalToConstant: 64).isActive = true
        tabWidthPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        wordWrapPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        wordWrapColumnField.widthAnchor.constraint(equalToConstant: 64).isActive = true
        renderWhitespacePopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        rulerColumnField.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let fontSizeStack = NSStackView(views: [fontSizeField, fontSizeStepper])
        fontSizeStack.orientation = .horizontal
        fontSizeStack.alignment = .centerY
        fontSizeStack.spacing = 6

        let wordWrapStack = NSStackView(views: [wordWrapPopUp, wordWrapColumnField])
        wordWrapStack.orientation = .horizontal
        wordWrapStack.alignment = .centerY
        wordWrapStack.spacing = 8

        return makeSettingsGrid(rows: [
            [makeLabel("Font Family:"), fontFamilyField],
            [makeLabel("Font Size:"), fontSizeStack],
            [makeLabel("Tab Width:"), tabWidthPopUp],
            [makeLabel("Word Wrap:"), wordWrapStack],
            [makeLabel("Whitespace:"), renderWhitespacePopUp],
            [makeLabel("Column Ruler:"), rulerColumnField],
            [makeLabel("Options:"), insertSpacesCheckbox],
            [NSGridCell.emptyContentView, showLineNumbersCheckbox],
            [NSGridCell.emptyContentView, showIndentGuidesCheckbox],
            [NSGridCell.emptyContentView, showInlayHintsCheckbox],
            [NSGridCell.emptyContentView, semanticHighlightingCheckbox],
            [NSGridCell.emptyContentView, showInlineDiagnosticsCheckbox],
            [NSGridCell.emptyContentView, highlightCurrentLineCheckbox],
            [NSGridCell.emptyContentView, autoCloseBracketsCheckbox],
            [NSGridCell.emptyContentView, formatOnSaveCheckbox],
            [NSGridCell.emptyContentView, insertFinalNewlineCheckbox],
            [NSGridCell.emptyContentView, trimTrailingWhitespaceCheckbox],
        ])
    }

    private func makeTerminalPane() -> NSView {
        for field in [terminalShellField, terminalShellArgsField, terminalFontFamilyField] {
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        }
        terminalFontSizeField.widthAnchor.constraint(equalToConstant: 72).isActive = true

        let fontSizeStack = NSStackView(views: [terminalFontSizeField, terminalFontSizeStepper])
        fontSizeStack.orientation = .horizontal
        fontSizeStack.alignment = .centerY
        fontSizeStack.spacing = 6

        return makeSettingsGrid(rows: [
            [makeLabel("Shell Executable:"), terminalShellField],
            [makeLabel("Shell Arguments:"), terminalShellArgsField],
            [makeLabel("Terminal Font Family:"), terminalFontFamilyField],
            [makeLabel("Terminal Font Size:"), fontSizeStack],
        ])
    }

    private func makeTasksAndLSPPane() -> NSView {
        buildCommandField.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        testCommandField.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        lspServersField.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        lspServersField.heightAnchor.constraint(greaterThanOrEqualToConstant: 84).isActive = true

        let lspHint = NSTextField(labelWithString: "One per line: language = command [args…]")
        lspHint.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        lspHint.textColor = .secondaryLabelColor

        let lspStack = NSStackView(views: [lspServersField, lspHint])
        lspStack.orientation = .vertical
        lspStack.alignment = .leading
        lspStack.spacing = 4

        return makeSettingsGrid(rows: [
            [makeLabel("Build Command:"), buildCommandField],
            [makeLabel("Test Command:"), testCommandField],
            [makeLabel("Language Servers:"), lspStack],
        ])
    }

    private func makeSettingsGrid(rows: [[NSView]]) -> NSGridView {
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 12
        grid.columnSpacing = 12
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        return grid
    }

    private func makeLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.alignment = .right
        return label
    }

    private func resizeWindowToFitContent() {
        guard let window, let contentView = window.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let fittingHeight = contentView.fittingSize.height
        let targetSize = NSSize(width: Self.windowWidth, height: max(180, fittingHeight))
        var frame = window.frame
        let newFrameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: targetSize)).size
        frame.origin.y += frame.size.height - newFrameSize.height
        frame.size = newFrameSize
        window.setFrame(frame, display: true)
    }

    private func syncControls(with config: AxiomConfig) {
        let themes = availableThemeNames()
        themePopUp.removeAllItems()
        themePopUp.addItems(withTitles: ["auto"] + themes.filter { $0 != "auto" })
        themePopUp.item(at: 0)?.toolTip = "Follow macOS appearance"
        themePopUp.selectItem(withTitle: config.theme.isEmpty ? "auto" : config.theme)

        if let modeIndex = Self.sessionModes.firstIndex(where: { $0.mode == config.restoreSession }) {
            restoreSessionPopUp.selectItem(at: modeIndex)
        }

        fontFamilyField.stringValue = config.fontFamily
        let clampedFontSize = Self.clamp(config.fontSize, to: Self.fontSizeRange)
        fontSizeField.stringValue = Self.formatFontSize(clampedFontSize)
        fontSizeStepper.doubleValue = clampedFontSize

        var tabWidths = Self.standardTabWidths
        if !tabWidths.contains(config.tabWidth) {
            tabWidths.append(config.tabWidth)
            tabWidths.sort()
        }
        tabWidthPopUp.removeAllItems()
        for width in tabWidths {
            tabWidthPopUp.addItem(withTitle: "\(width)")
            tabWidthPopUp.lastItem?.tag = width
        }
        tabWidthPopUp.selectItem(withTag: config.tabWidth)

        if let wrapIndex = Self.wordWrapModes.firstIndex(where: { $0.mode == config.wordWrap }) {
            wordWrapPopUp.selectItem(at: wrapIndex)
        }
        wordWrapColumnField.stringValue = "\(config.wordWrapColumn)"
        wordWrapColumnField.isEnabled = config.wordWrap == .column

        if let whitespaceIndex = Self.whitespaceModes.firstIndex(where: { $0.mode == config.renderWhitespace }) {
            renderWhitespacePopUp.selectItem(at: whitespaceIndex)
        }
        rulerColumnField.stringValue = config.rulerColumn.map(String.init) ?? ""

        insertSpacesCheckbox.state = config.insertSpaces ? .on : .off
        showLineNumbersCheckbox.state = config.showLineNumbers ? .on : .off
        showIndentGuidesCheckbox.state = config.showIndentGuides ? .on : .off
        showInlayHintsCheckbox.state = config.showInlayHints ? .on : .off
        semanticHighlightingCheckbox.state = config.semanticHighlighting ? .on : .off
        showInlineDiagnosticsCheckbox.state = config.showInlineDiagnostics ? .on : .off
        highlightCurrentLineCheckbox.state = config.highlightCurrentLine ? .on : .off
        autoCloseBracketsCheckbox.state = config.autoCloseBrackets ? .on : .off
        formatOnSaveCheckbox.state = config.formatOnSave ? .on : .off
        insertFinalNewlineCheckbox.state = config.insertFinalNewline ? .on : .off
        trimTrailingWhitespaceCheckbox.state = config.trimTrailingWhitespace ? .on : .off

        terminalShellField.stringValue = config.terminalShell ?? ""
        terminalShellArgsField.stringValue = config.terminalShellArgs.joined(separator: " ")
        terminalFontFamilyField.stringValue = config.terminalFontFamily ?? ""
        terminalFontFamilyField.placeholderString = config.fontFamily
        if let termSize = config.terminalFontSize {
            let clampedTermSize = Self.clamp(termSize, to: Self.fontSizeRange)
            terminalFontSizeField.stringValue = Self.formatFontSize(clampedTermSize)
            terminalFontSizeStepper.doubleValue = clampedTermSize
        } else {
            terminalFontSizeField.stringValue = ""
            terminalFontSizeStepper.doubleValue = clampedFontSize
        }

        buildCommandField.stringValue = config.buildCommand ?? ""
        testCommandField.stringValue = config.testCommand ?? ""
        lspServersField.stringValue = Self.formatLSPServers(config.lspServers)
    }

    private func applyUserMutation(_ mutate: (inout AxiomConfig) -> Void) {
        guard !isApplyingExternalUpdate else { return }
        var updated = currentConfig
        mutate(&updated)
        guard updated != currentConfig else { return }
        currentConfig = updated
        persistCurrentConfig()
        onConfigChanged?(currentConfig)
    }

    private func persistCurrentConfig() {
        let parentDirectory = configFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        let data = Data(currentConfig.serializedTOML().utf8)
        try? data.write(to: configFileURL, options: .atomic)
    }

    private func commitTextField(_ field: NSTextField) {
        guard !isApplyingExternalUpdate else { return }

        if field === fontFamilyField {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = trimmed.isEmpty ? AxiomConfig.default.fontFamily : trimmed
            field.stringValue = resolved
            terminalFontFamilyField.placeholderString = resolved
            applyUserMutation { $0.fontFamily = resolved }
        } else if field === fontSizeField {
            let parsed = Double(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? currentConfig.fontSize
            let clamped = Self.clamp(parsed, to: Self.fontSizeRange)
            field.stringValue = Self.formatFontSize(clamped)
            fontSizeStepper.doubleValue = clamped
            applyUserMutation { $0.fontSize = clamped }
        } else if field === wordWrapColumnField {
            let parsed = Int(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? currentConfig.wordWrapColumn
            let clamped = min(max(parsed, 1), 500)
            field.stringValue = "\(clamped)"
            applyUserMutation { $0.wordWrapColumn = clamped }
        } else if field === rulerColumnField {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                applyUserMutation { $0.rulerColumn = nil }
            } else if let parsed = Int(trimmed), parsed > 0 {
                let clamped = min(max(parsed, 1), 500)
                field.stringValue = "\(clamped)"
                applyUserMutation { $0.rulerColumn = clamped }
            } else {
                field.stringValue = currentConfig.rulerColumn.map(String.init) ?? ""
            }
        } else if field === terminalShellField {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved: String? = trimmed.isEmpty ? nil : trimmed
            field.stringValue = resolved ?? ""
            applyUserMutation { $0.terminalShell = resolved }
        } else if field === terminalShellArgsField {
            guard field.stringValue != currentConfig.terminalShellArgs.joined(separator: " ") else { return }
            let arguments = field.stringValue.split(whereSeparator: \.isWhitespace).map(String.init)
            field.stringValue = arguments.joined(separator: " ")
            applyUserMutation { $0.terminalShellArgs = arguments }
        } else if field === terminalFontFamilyField {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            field.stringValue = trimmed
            applyUserMutation { $0.terminalFontFamily = trimmed.isEmpty ? nil : trimmed }
        } else if field === terminalFontSizeField {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                terminalFontSizeStepper.doubleValue = Self.clamp(currentConfig.fontSize, to: Self.fontSizeRange)
                applyUserMutation { $0.terminalFontSize = nil }
            } else if let parsed = Double(trimmed) {
                let clamped = Self.clamp(parsed, to: Self.fontSizeRange)
                field.stringValue = Self.formatFontSize(clamped)
                terminalFontSizeStepper.doubleValue = clamped
                applyUserMutation { $0.terminalFontSize = clamped }
            } else {
                field.stringValue = currentConfig.terminalFontSize.map(Self.formatFontSize) ?? ""
            }
        } else if field === buildCommandField {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved: String? = trimmed.isEmpty ? nil : trimmed
            field.stringValue = resolved ?? ""
            applyUserMutation { $0.buildCommand = resolved }
        } else if field === testCommandField {
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved: String? = trimmed.isEmpty ? nil : trimmed
            field.stringValue = resolved ?? ""
            applyUserMutation { $0.testCommand = resolved }
        } else if field === lspServersField {
            let parsed = Self.parseLSPServers(field.stringValue)
            field.stringValue = Self.formatLSPServers(parsed)
            applyUserMutation { $0.lspServers = parsed }
        }
    }

    @objc private func toolbarItemSelected(_ sender: NSToolbarItem) {
        guard let pane = Pane.allCases.first(where: { $0.toolbarIdentifier == sender.itemIdentifier }) else {
            return
        }
        selectPane(pane)
    }

    @objc private func themeChanged(_ sender: NSPopUpButton) {
        guard let title = sender.selectedItem?.title, !title.isEmpty else { return }
        applyUserMutation { $0.theme = title }
    }

    @objc private func restoreSessionChanged(_ sender: NSPopUpButton) {
        guard let rawValue = sender.selectedItem?.representedObject as? String,
              let mode = WorkspaceSessionMode(rawValue: rawValue)
        else {
            return
        }
        applyUserMutation { $0.restoreSession = mode }
    }

    @objc private func fontSizeStepperChanged(_ sender: NSStepper) {
        let clamped = Self.clamp(sender.doubleValue, to: Self.fontSizeRange)
        fontSizeField.stringValue = Self.formatFontSize(clamped)
        applyUserMutation { $0.fontSize = clamped }
    }

    @objc private func tabWidthChanged(_ sender: NSPopUpButton) {
        guard let tag = sender.selectedItem?.tag, tag > 0 else { return }
        applyUserMutation { $0.tabWidth = tag }
    }

    @objc private func wordWrapChanged(_ sender: NSPopUpButton) {
        guard let rawValue = sender.selectedItem?.representedObject as? String,
              let mode = WordWrapMode(rawValue: rawValue)
        else {
            return
        }
        wordWrapColumnField.isEnabled = mode == .column
        applyUserMutation { $0.wordWrap = mode }
    }

    @objc private func renderWhitespaceChanged(_ sender: NSPopUpButton) {
        guard let rawValue = sender.selectedItem?.representedObject as? String,
              let mode = RenderWhitespaceMode(rawValue: rawValue)
        else {
            return
        }
        applyUserMutation { $0.renderWhitespace = mode }
    }

    @objc private func checkboxChanged(_ sender: NSButton) {
        let enabled = sender.state == .on
        if sender === insertSpacesCheckbox {
            applyUserMutation { $0.insertSpaces = enabled }
        } else if sender === showLineNumbersCheckbox {
            applyUserMutation { $0.showLineNumbers = enabled }
        } else if sender === showIndentGuidesCheckbox {
            applyUserMutation { $0.showIndentGuides = enabled }
        } else if sender === showInlayHintsCheckbox {
            applyUserMutation { $0.showInlayHints = enabled }
        } else if sender === semanticHighlightingCheckbox {
            applyUserMutation { $0.semanticHighlighting = enabled }
        } else if sender === showInlineDiagnosticsCheckbox {
            applyUserMutation { $0.showInlineDiagnostics = enabled }
        } else if sender === highlightCurrentLineCheckbox {
            applyUserMutation { $0.highlightCurrentLine = enabled }
        } else if sender === autoCloseBracketsCheckbox {
            applyUserMutation { $0.autoCloseBrackets = enabled }
        } else if sender === formatOnSaveCheckbox {
            applyUserMutation { $0.formatOnSave = enabled }
        } else if sender === insertFinalNewlineCheckbox {
            applyUserMutation { $0.insertFinalNewline = enabled }
        } else if sender === trimTrailingWhitespaceCheckbox {
            applyUserMutation { $0.trimTrailingWhitespace = enabled }
        }
    }

    @objc private func terminalFontSizeStepperChanged(_ sender: NSStepper) {
        let clamped = Self.clamp(sender.doubleValue, to: Self.fontSizeRange)
        terminalFontSizeField.stringValue = Self.formatFontSize(clamped)
        applyUserMutation { $0.terminalFontSize = clamped }
    }

    @objc private func textFieldCommitted(_ sender: NSTextField) {
        commitTextField(sender)
    }

    @objc private func openConfigClicked(_ sender: NSButton) {
        if !FileManager.default.fileExists(atPath: configFileURL.path) {
            persistCurrentConfig()
        }
        onOpenConfigFile?(configFileURL)
    }

    @objc private func resetDefaultsClicked(_ sender: NSButton) {
        resetToDefaults()
    }

    private static func formatFontSize(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }

    private static func formatLSPServers(_ servers: [String: [String]]) -> String {
        servers.keys.sorted().compactMap { language in
            guard let command = servers[language], !command.isEmpty else { return nil }
            let formattedCommand = command.map { token -> String in
                if token.contains(where: { $0.isWhitespace || $0 == "\"" }) {
                    let escaped = token.replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "\"", with: "\\\"")
                    return "\"\(escaped)\""
                }
                return token
            }.joined(separator: " ")
            return "\(language) = \(formattedCommand)"
        }.joined(separator: "\n")
    }

    private static func parseLSPServers(_ text: String) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"),
                  let eqIndex = line.firstIndex(of: "=")
            else {
                continue
            }
            let language = line[..<eqIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let rhs = line[line.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)
            guard !language.isEmpty, !rhs.isEmpty else { continue }

            if rhs.hasPrefix("["), rhs.hasSuffix("]"),
               let parsed = try? TOMLParser.parse("cmd = \(rhs)"),
               let array = parsed["cmd"]?.arrayValue
            {
                let tokens = array.compactMap(\.stringValue).filter { !$0.isEmpty }
                if !tokens.isEmpty {
                    result[language] = tokens
                }
                continue
            }

            let tokens = splitCommandTokens(rhs)
            if !tokens.isEmpty {
                result[language] = tokens
            }
        }
        return result
    }

    private static func splitCommandTokens(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        var escaping = false

        for ch in input {
            if escaping {
                current.append(ch)
                escaping = false
            } else if ch == "\\" && inQuotes {
                escaping = true
            } else if ch == "\"" {
                inQuotes.toggle()
            } else if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
