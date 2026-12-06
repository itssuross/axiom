import AppKit
import AxiomCore
import AxiomLSP
import AxiomRender

@MainActor
public final class StatusBarView: NSView {
    public static let height: CGFloat = 28.0

    public let gitBranchLabel: NSTextField
    public let fileLabel: NSTextField
    public let diagnosticsLabel: NSTextField
    public let cursorLabel: NSTextField
    public let indentationLabel: NSTextField
    public let encodingLabel: NSTextField
    public let themeLabel: NSTextField

    private let glassView = NSGlassEffectView(chromeCornerRadius: 10)

    public override init(frame frameRect: NSRect = .zero) {
        self.gitBranchLabel = Self.makeLabel(alignment: .left)
        self.fileLabel = Self.makeLabel(alignment: .left)
        self.diagnosticsLabel = Self.makeLabel(alignment: .right)
        self.cursorLabel = Self.makeLabel(alignment: .right)
        self.indentationLabel = Self.makeLabel(alignment: .right)
        self.encodingLabel = Self.makeLabel(alignment: .right)
        self.themeLabel = Self.makeLabel(alignment: .right)

        super.init(frame: frameRect)
        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)
        let content = NSView()
        content.autoresizingMask = [.width, .height]
        glassView.contentView = content
        let cornerSafeArea = content.layoutGuide(for: .safeArea(cornerAdaptation: .horizontal))

        gitBranchLabel.isHidden = true
        gitBranchLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        gitBranchLabel.setContentHuggingPriority(.required, for: .horizontal)
        gitBranchLabel.lineBreakMode = .byTruncatingMiddle
        gitBranchLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        fileLabel.lineBreakMode = .byTruncatingMiddle
        fileLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let leftStack = NSStackView(views: [gitBranchLabel, fileLabel])
        leftStack.orientation = .horizontal
        leftStack.alignment = .centerY
        leftStack.spacing = 10
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        leftStack.setVisibilityPriority(.detachOnlyIfNecessary, for: gitBranchLabel)
        content.addSubview(leftStack)

        diagnosticsLabel.isHidden = true

        let rightStack = NSStackView(views: [
            diagnosticsLabel,
            cursorLabel,
            indentationLabel,
            encodingLabel,
            themeLabel,
        ])
        rightStack.orientation = .horizontal
        rightStack.alignment = .centerY
        rightStack.spacing = 10
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightStack.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        for label in [diagnosticsLabel, cursorLabel, indentationLabel, encodingLabel, themeLabel] {
            label.lineBreakMode = .byTruncatingTail
        }
        rightStack.setVisibilityPriority(.init(rawValue: 850), for: themeLabel)
        rightStack.setVisibilityPriority(.init(rawValue: 875), for: encodingLabel)
        rightStack.setVisibilityPriority(.detachOnlyIfNecessary, for: indentationLabel)
        rightStack.setContentHuggingPriority(.required, for: .horizontal)
        content.addSubview(rightStack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),

            glassView.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            leftStack.leadingAnchor.constraint(equalTo: cornerSafeArea.leadingAnchor, constant: 12),
            leftStack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -12),

            rightStack.trailingAnchor.constraint(equalTo: cornerSafeArea.trailingAnchor, constant: -12),
            rightStack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func update(
        controller: EditorController,
        diagnostics: [LSPDiagnostic] = [],
        branchName: String? = nil,
        workspaceRoot: URL? = nil
    ) {
        if let branchName, !branchName.isEmpty {
            gitBranchLabel.stringValue = "git: \(branchName)"
            gitBranchLabel.isHidden = false
        } else {
            gitBranchLabel.stringValue = ""
            gitBranchLabel.isHidden = true
        }

        let baseName: String
        if let fileURL = controller.fileURL {
            let path = fileURL.standardizedFileURL.path
            if let workspaceRoot {
                let rootPath = workspaceRoot.standardizedFileURL.path
                let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                baseName = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : fileURL.lastPathComponent
            } else {
                baseName = fileURL.lastPathComponent
            }
        } else {
            baseName = "Untitled"
        }
        fileLabel.toolTip = controller.fileURL?.path
        fileLabel.stringValue = controller.document.isDirty ? "\(baseName) • Modified" : baseName

        let errorCount = diagnostics.reduce(into: 0) { count, diag in
            if diag.severity == .error {
                count += 1
            }
        }
        let warningCount = diagnostics.count - errorCount
        if diagnostics.isEmpty {
            diagnosticsLabel.stringValue = ""
            diagnosticsLabel.isHidden = true
        } else {
            diagnosticsLabel.stringValue = "E:\(errorCount) W:\(warningCount)"
            diagnosticsLabel.isHidden = false
        }

        let rope = controller.document.rope
        let head = min(max(controller.document.selections.primary.head, 0), rope.byteCount)
        let point = rope.point(forByteOffset: head)
        let selectionCount = controller.document.selections.selections.count
        if selectionCount > 1 {
            cursorLabel.stringValue = "Ln \(point.line + 1), Col \(point.utf8Column + 1) (\(selectionCount) selections)"
        } else {
            cursorLabel.stringValue = "Ln \(point.line + 1), Col \(point.utf8Column + 1)"
        }

        let indentKind = controller.document.insertSpaces ? "Spaces" : "Tabs"
        indentationLabel.stringValue = "\(indentKind): \(controller.document.tabWidth)"
        encodingLabel.stringValue = "UTF-8"
        let theme = controller.theme
        switch theme.name {
        case "axiom-dark": themeLabel.stringValue = "Axiom Dark"
        case "axiom-light": themeLabel.stringValue = "Axiom Light"
        default: themeLabel.stringValue = theme.name
        }
        themeLabel.toolTip = themeLabel.stringValue

        applyTheme(controller.theme, hasErrors: errorCount > 0)
    }

    private func applyTheme(_ theme: EditorTheme, hasErrors: Bool) {
        glassView.applyChromeTheme(theme)
        let primaryText = NSColor(themeColor: theme.foreground)
        let secondaryText = NSColor(themeColor: theme.activeLineNumber)
        gitBranchLabel.textColor = NSColor(themeColor: theme.uiAccent)
        fileLabel.textColor = primaryText
        diagnosticsLabel.textColor = Self.nsColor(hasErrors ? theme.diagnosticError : theme.diagnosticWarning)
        cursorLabel.textColor = primaryText
        indentationLabel.textColor = secondaryText
        encodingLabel.textColor = secondaryText
        themeLabel.textColor = secondaryText
    }

    private static func makeLabel(alignment: NSTextAlignment) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.alignment = alignment
        label.isEditable = false
        label.isBordered = false
        label.drawsBackground = false
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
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
