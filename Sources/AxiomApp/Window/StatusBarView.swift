import AppKit
import AxiomCore
import AxiomLSP
import AxiomRender

@MainActor
public final class StatusBarView: NSView {
    public static let height: CGFloat = 24.0

    public let fileLabel: NSTextField
    public let diagnosticsLabel: NSTextField
    public let cursorLabel: NSTextField
    public let indentationLabel: NSTextField
    public let encodingLabel: NSTextField
    public let themeLabel: NSTextField

    private let separatorView: NSView

    public override init(frame frameRect: NSRect = .zero) {
        self.separatorView = NSView()
        self.fileLabel = Self.makeLabel(alignment: .left)
        self.diagnosticsLabel = Self.makeLabel(alignment: .right)
        self.cursorLabel = Self.makeLabel(alignment: .right)
        self.indentationLabel = Self.makeLabel(alignment: .right)
        self.encodingLabel = Self.makeLabel(alignment: .right)
        self.themeLabel = Self.makeLabel(alignment: .right)

        super.init(frame: frameRect)
        wantsLayer = true

        separatorView.translatesAutoresizingMaskIntoConstraints = false
        separatorView.wantsLayer = true
        addSubview(separatorView)

        fileLabel.lineBreakMode = .byTruncatingMiddle
        fileLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(fileLabel)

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
        rightStack.spacing = 14
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        rightStack.setContentHuggingPriority(.required, for: .horizontal)
        addSubview(rightStack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),

            separatorView.topAnchor.constraint(equalTo: topAnchor),
            separatorView.leadingAnchor.constraint(equalTo: leadingAnchor),
            separatorView.trailingAnchor.constraint(equalTo: trailingAnchor),
            separatorView.heightAnchor.constraint(equalToConstant: 1),

            fileLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            fileLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            fileLabel.trailingAnchor.constraint(lessThanOrEqualTo: rightStack.leadingAnchor, constant: -12),

            rightStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            rightStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func update(controller: EditorController, diagnostics: [LSPDiagnostic] = []) {
        let baseName = controller.fileURL?.path ?? "Untitled"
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
        let cursorCount = controller.document.selections.selections.count
        if cursorCount > 1 {
            cursorLabel.stringValue = "Ln \(point.line + 1), Col \(point.utf8Column + 1) (\(cursorCount) cursors)"
        } else {
            cursorLabel.stringValue = "Ln \(point.line + 1), Col \(point.utf8Column + 1)"
        }

        let indentKind = controller.document.insertSpaces ? "Spaces" : "Tabs"
        indentationLabel.stringValue = "\(indentKind): \(controller.document.tabWidth)"
        encodingLabel.stringValue = "UTF-8"
        themeLabel.stringValue = controller.theme.isDark ? "Axiom Dark" : "Axiom Light"

        applyTheme(controller.theme, hasErrors: errorCount > 0)
    }

    private func applyTheme(_ theme: EditorTheme, hasErrors: Bool) {
        layer?.backgroundColor = Self.nsColor(theme.gutterBackground).cgColor
        separatorView.layer?.backgroundColor = Self.nsColor(theme.gutterSeparator).cgColor

        let primaryText = Self.nsColor(theme.activeLineNumber)
        let secondaryText: NSColor = theme.isDark
            ? NSColor(srgbRed: 0.596, green: 0.635, blue: 0.722, alpha: 1.0)
            : NSColor(srgbRed: 0.294, green: 0.333, blue: 0.408, alpha: 1.0)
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
