import AppKit
import AxiomLSP
import AxiomRender

@MainActor
public final class HoverPopoverController {
    private static let maxWidth: CGFloat = 460
    private static let minWidth: CGFloat = 180
    private static let maxHeight: CGFloat = 260
    private static let minHeight: CGFloat = 36
    private static let padding: CGFloat = 12

    private let glassView = NSGlassEffectView(chromeCornerRadius: 12)
    private let popover: NSPopover
    private let contentController: NSViewController
    private let scrollView: NSScrollView
    private let textView: NSTextView

    public var isShown: Bool {
        popover.isShown
    }

    public init() {
        self.popover = NSPopover()
        self.contentController = NSViewController()
        self.scrollView = NSScrollView()
        self.textView = NSTextView()

        popover.behavior = .transient
        popover.animates = false

        setupUI()
        popover.contentViewController = contentController
    }

    public func show(
        hover: LSPHover,
        relativeTo positioningRect: NSRect,
        of positioningView: NSView,
        theme: EditorTheme
    ) {
        let content = hover.contents.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, positioningView.window != nil else {
            dismiss()
            return
        }

        applyTheme(theme)

        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: Self.nsColor(theme.foreground),
        ]
        let attributed = NSAttributedString(string: content, attributes: attributes)
        textView.textStorage?.setAttributedString(attributed)

        let maxTextWidth = Self.maxWidth - (Self.padding * 2)
        let bounding = attributed.boundingRect(
            with: NSSize(width: maxTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )

        let width = min(Self.maxWidth, max(Self.minWidth, ceil(bounding.width) + Self.padding * 2 + 8))
        let height = min(Self.maxHeight, max(Self.minHeight, ceil(bounding.height) + Self.padding * 2 + 4))
        let contentSize = NSSize(width: width, height: height)

        textView.frame = NSRect(origin: .zero, size: NSSize(width: width - Self.padding * 2, height: height))
        popover.contentSize = contentSize
        contentController.preferredContentSize = contentSize

        let clampedRect = positioningRect.intersection(positioningView.bounds)
        let anchorRect = clampedRect.isNull || clampedRect.isEmpty ? positioningRect : clampedRect
        popover.show(relativeTo: anchorRect, of: positioningView, preferredEdge: .maxY)
    }

    public func dismiss() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    private func setupUI() {
        let rootView = NSView(frame: NSRect(x: 0, y: 0, width: Self.maxWidth, height: Self.minHeight))
        glassView.frame = rootView.frame
        rootView.autoresizingMask = [.width, .height]
        glassView.contentView = rootView

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: Self.padding, height: Self.padding)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.documentView = textView

        rootView.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: rootView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])

        contentController.view = glassView
    }

    func applyTheme(_ theme: EditorTheme) {
        let appearanceName: NSAppearance.Name = theme.isDark ? .darkAqua : .aqua
        let appearance = NSAppearance(named: appearanceName)
        popover.appearance = appearance
        contentController.view.appearance = appearance
        glassView.applyChromeTheme(theme)
        textView.textColor = Self.nsColor(theme.foreground)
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
