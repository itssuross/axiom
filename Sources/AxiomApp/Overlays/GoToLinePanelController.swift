import AppKit
import AxiomCore
import AxiomRender

@MainActor
public final class GoToLinePanelController: NSViewController, NSSearchFieldDelegate, NSWindowDelegate {
    private static let panelSize = NSSize(width: 460, height: 64)

    public var onJumpToLocation: ((Int, Int) -> Void)?
    public var isPresented: Bool { panel.isVisible }

    let panel: SymbolPalettePanel
    private let glassView = NSGlassEffectView(chromeCornerRadius: 16)
    public let locationField = NSSearchField()
    private var rope = Rope()

    public init() {
        panel = SymbolPalettePanel(contentRect: NSRect(origin: .zero, size: Self.panelSize))
        super.init(nibName: nil, bundle: nil)
        panel.delegate = self
        panel.contentView = view
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func loadView() {
        glassView.frame = NSRect(origin: .zero, size: Self.panelSize)

        let contentView = NSView(frame: glassView.bounds)
        contentView.autoresizingMask = [.width, .height]
        glassView.contentView = contentView

        locationField.font = .systemFont(ofSize: 15, weight: .regular)
        locationField.focusRingType = .none
        locationField.sendsSearchStringImmediately = true
        locationField.sendsWholeSearchString = false
        locationField.delegate = self
        locationField.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(locationField)

        NSLayoutConstraint.activate([
            locationField.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            locationField.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            locationField.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            locationField.heightAnchor.constraint(equalToConstant: 28),
        ])
        view = glassView
    }

    public func present(in rope: Rope, relativeTo parentWindow: NSWindow?) {
        self.rope = rope
        let prompt = "Go to line[:column] (1–\(rope.lineCount))…"
        locationField.placeholderString = prompt
        locationField.setAccessibilityLabel(prompt)
        locationField.stringValue = ""

        if let parentWindow {
            panel.appearance = parentWindow.effectiveAppearance
            let frame = parentWindow.frame
            let x = frame.midX - Self.panelSize.width / 2
            let y = frame.maxY - Self.panelSize.height - 64
            panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
        } else {
            panel.center()
        }

        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(locationField)
    }

    func applyTheme(_ theme: EditorTheme) {
        let appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        panel.appearance = appearance
        view.appearance = appearance
        glassView.applyChromeTheme(theme)
        locationField.textColor = .controlTextColor
    }

    public func dismiss() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }

    public func windowDidResignKey(_ notification: Notification) {
        dismiss()
    }

    public func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            if let location = Self.parseLocation(textView.string, in: rope) {
                dismiss()
                onJumpToLocation?(location.line, location.column)
            } else {
                NSSound.beep()
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss()
            return true
        default:
            return false
        }
    }

    public static func parseLocation(_ query: String, in rope: Rope) -> (line: Int, column: Int)? {
        let parts = query.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              let lineNumber = Int(parts[0].trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }

        let columnNumber: Int
        if parts.count == 2 {
            guard let parsed = Int(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            columnNumber = parsed
        } else {
            columnNumber = 1
        }

        let line = min(max(1, lineNumber), rope.lineCount) - 1
        let text = rope.line(at: line)
        let terminatorLength = line < rope.newlineCount && text.utf8.last == 0x0D ? 1 : 0
        let column = min(max(1, columnNumber) - 1, text.utf16.count - terminatorLength)
        return (line, column)
    }
}
