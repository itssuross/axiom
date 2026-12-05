import AppKit
import AxiomCore

@MainActor
public final class AboutAxiomWindowController: NSWindowController {
    public init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 310),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "About Axiom"
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)

        let icon = NSImageView()
        icon.image = NSApp?.applicationIconImage
            ?? NSImage(systemSymbolName: "chevron.left.forwardslash.chevron.right", accessibilityDescription: "Axiom")
        icon.imageScaling = .scaleProportionallyUpOrDown

        let title = NSTextField(labelWithString: "Axiom")
        title.font = .systemFont(ofSize: 28, weight: .bold)
        let version = NSTextField(labelWithString: "Version \(AxiomVersion.current)")
        version.textColor = .secondaryLabelColor
        let description = NSTextField(labelWithString: "Native macOS code editor built in Swift and Metal.")
        let license = NSTextField(labelWithString: "MIT License")
        license.textColor = .secondaryLabelColor
        let repository = NSButton(
            title: "Open GitHub Repository",
            target: self,
            action: #selector(openRepository(_:))
        )
        repository.bezelStyle = .rounded

        let stack = NSStackView(views: [icon, title, version, description, license, repository])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(16, after: version)
        stack.setCustomSpacing(16, after: license)
        stack.translatesAutoresizingMaskIntoConstraints = false

        if let content = window.contentView {
            content.addSubview(stack)
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: 80),
                icon.heightAnchor.constraint(equalToConstant: 80),
                stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: content.centerYAnchor)
            ])
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func openRepository(_ sender: Any?) {
        guard let url = URL(string: "https://github.com/itssuross/axiom") else { return }
        NSWorkspace.shared.open(url)
    }
}
