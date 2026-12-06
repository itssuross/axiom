import AppKit
import AxiomLSP

@MainActor
final class SignatureHelpPopoverController {
    private let popover = NSPopover()
    private let label = NSTextField(wrappingLabelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let previous = NSButton(title: "Previous", target: nil, action: nil)
    private let next = NSButton(title: "Next", target: nil, action: nil)
    private var help: LSPSignatureHelp?
    private var selectedIndex = 0

    var isShown: Bool { popover.isShown }

    init() {
        previous.target = self
        previous.action = #selector(selectPrevious)
        next.target = self
        next.action = #selector(selectNext)
        let controls = NSStackView(views: [previous, countLabel, next])
        let content = NSStackView(views: [label, controls])
        content.orientation = .vertical
        content.alignment = .leading
        content.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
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
        popover.behavior = .transient
        popover.animates = false
    }

    func show(_ help: LSPSignatureHelp, in editor: EditorView) {
        guard editor.window != nil, !help.signatures.isEmpty else { dismiss(); return }
        self.help = help
        selectedIndex = help.signatures.indices.contains(help.activeSignature ?? 0) ? help.activeSignature ?? 0 : 0
        update()
        popover.show(relativeTo: editor.primaryCaretViewRect(), of: editor, preferredEdge: .maxY)
    }

    func dismiss() {
        popover.performClose(nil)
        help = nil
    }

    func cycle(by delta: Int) {
        guard let count = help?.signatures.count, count > 1 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
        update()
    }

    @objc private func selectPrevious() { cycle(by: -1) }
    @objc private func selectNext() { cycle(by: 1) }

    private func update() {
        guard let help else { return }
        let signature = help.signatures[selectedIndex]
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let attributed = NSMutableAttributedString(string: signature.label, attributes: [.font: font])
        if let range = Self.activeParameterRange(in: signature, fallback: help.activeParameter) {
            attributed.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 12, weight: .bold), range: range)
            attributed.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: range)
        }
        label.attributedStringValue = attributed
        countLabel.stringValue = "\(selectedIndex + 1) of \(help.signatures.count)"
        for control in [previous, countLabel, next] { control.isHidden = help.signatures.count < 2 }
        let textBounds = attributed.boundingRect(with: NSSize(width: 416, height: 260), options: [.usesLineFragmentOrigin])
        popover.contentSize = NSSize(width: 440, height: max(44, ceil(textBounds.height) + (previous.isHidden ? 22 : 55)))
    }

    static func activeParameterRange(in signature: LSPSignatureInformation, fallback: Int?) -> NSRange? {
        let index = signature.activeParameter ?? fallback ?? 0
        guard let parameters = signature.parameters, parameters.indices.contains(index) else { return nil }
        switch parameters[index].label {
        case .text(let text):
            let range = (signature.label as NSString).range(of: text)
            return range.location == NSNotFound ? nil : range
        case .offsets(let start, let end):
            guard end <= signature.label.utf16.count else { return nil }
            return NSRange(location: start, length: end - start)
        }
    }
}
