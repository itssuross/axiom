import AppKit
import AxiomFS

@MainActor
final class GitHunkPopoverController {
    enum Action {
        case previous, next, stage, revert
    }

    private let popover = NSPopover()
    private let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 244))
    private var onAction: ((Action) -> Void)?

    init() {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isEditable = false
        textView.drawsBackground = false
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 8, height: 8)

        let controls = NSStackView(views: [
            NSButton(title: "Previous Hunk", target: self, action: #selector(previous)),
            NSButton(title: "Next Hunk", target: self, action: #selector(next)),
            NSButton(title: "Stage Hunk", target: self, action: #selector(stage)),
            NSButton(title: "Revert Hunk", target: self, action: #selector(revert)),
        ])
        controls.distribution = .fillEqually
        let content = NSStackView(views: [scroll, controls])
        content.orientation = .vertical
        content.alignment = .width
        content.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        content.translatesAutoresizingMaskIntoConstraints = false

        let glass = NSGlassEffectView()
        glass.cornerRadius = 12
        glass.contentView = content
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            content.topAnchor.constraint(equalTo: glass.topAnchor),
            content.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        let controller = NSViewController()
        controller.view = glass
        popover.contentViewController = controller
        popover.contentSize = NSSize(width: 500, height: 284)
        popover.behavior = .transient
    }

    func show(_ hunk: GitDiffHunk, in editor: EditorView, at line: Int, onAction: @escaping (Action) -> Void) {
        guard let anchor = editor.gitHunkAnchor(for: line), editor.window != nil else { return }
        self.onAction = onAction
        let body = NSMutableAttributedString()
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        for line in [hunk.header] + hunk.lines {
            let color: NSColor
            switch line.first {
            case "+": color = .systemGreen
            case "-": color = .systemRed
            default: color = .labelColor
            }
            body.append(NSAttributedString(string: line + "\n", attributes: [.font: font, .foregroundColor: color]))
        }
        textView.textStorage?.setAttributedString(body)
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        popover.show(relativeTo: anchor, of: editor, preferredEdge: .maxX)
    }

    func dismiss() {
        popover.performClose(nil)
        onAction = nil
    }

    @objc private func previous() { onAction?(.previous) }
    @objc private func next() { onAction?(.next) }
    @objc private func stage() { onAction?(.stage) }
    @objc private func revert() { onAction?(.revert) }
}
