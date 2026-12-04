import AppKit
import AxiomCore
import AxiomRender

@MainActor
public final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private static let defaultWindowSize = NSSize(width: 1100, height: 760)

    public let controller: EditorController
    public let editorView: EditorView
    public let statusBarView: StatusBarView
    public var onWindowWillClose: ((EditorWindowController) -> Void)?

    public init(controller: EditorController = EditorController()) {
        self.controller = controller
        let initialRect = NSRect(origin: .zero, size: Self.defaultWindowSize)
        self.editorView = EditorView(controller: controller, frame: initialRect)
        self.statusBarView = StatusBarView(frame: NSRect(x: 0, y: 0, width: initialRect.width, height: StatusBarView.height))

        let containerView = NSView(frame: initialRect)
        editorView.translatesAutoresizingMaskIntoConstraints = false
        statusBarView.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(editorView)
        containerView.addSubview(statusBarView)

        NSLayoutConstraint.activate([
            editorView.topAnchor.constraint(equalTo: containerView.topAnchor),
            editorView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            editorView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            editorView.bottomAnchor.constraint(equalTo: statusBarView.topAnchor),

            statusBarView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
            statusBarView.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
            statusBarView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
        ])

        let window = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = containerView
        window.titlebarAppearsTransparent = true
        window.tabbingMode = .preferred
        window.minSize = NSSize(width: 480, height: 320)
        window.center()

        super.init(window: window)
        window.delegate = self

        controller.onStateChanged = { [weak self] in
            self?.syncWindowMetadata()
        }
        editorView.onSelectionChanged = { [weak self] in
            guard let self else { return }
            self.statusBarView.update(controller: self.controller)
        }
        syncWindowMetadata()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func openFile(at url: URL) {
        do {
            try controller.open(url: url)
            editorView.reloadFromController()
        } catch {
            presentErrorAlert(title: "Unable to Open File", error: error)
        }
    }

    @objc public func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let currentDir = controller.fileURL?.deletingLastPathComponent() {
            panel.directoryURL = currentDir
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openFile(at: url)
    }

    @objc public func saveDocument(_ sender: Any?) {
        _ = performSave()
    }

    @objc public func saveDocumentAs(_ sender: Any?) {
        _ = performSaveAs()
    }

    @objc public func undo(_ sender: Any?) {
        guard controller.document.undo() else { return }
        controller.notifyStateChanged()
        editorView.reloadFromController()
    }

    @objc public func redo(_ sender: Any?) {
        guard controller.document.redo() else { return }
        controller.notifyStateChanged()
        editorView.reloadFromController()
    }

    @objc public func toggleTheme(_ sender: Any?) {
        controller.toggleTheme()
        editorView.requestRender()
    }

    @objc public func zoomIn(_ sender: Any?) {
        editorView.zoomIn()
    }

    @objc public func zoomOut(_ sender: Any?) {
        editorView.zoomOut()
    }

    @objc public func resetZoom(_ sender: Any?) {
        editorView.resetZoom()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard controller.document.isDirty else {
            return true
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Do you want to save the changes made to “\(controller.displayTitle)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don’t Save")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return performSave()
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    public func windowWillClose(_ notification: Notification) {
        onWindowWillClose?(self)
    }

    @discardableResult
    private func performSave() -> Bool {
        if controller.fileURL == nil {
            return performSaveAs()
        }
        do {
            try controller.save()
            return true
        } catch {
            presentErrorAlert(title: "Unable to Save File", error: error)
            return false
        }
    }

    @discardableResult
    private func performSaveAs() -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = controller.fileURL?.lastPathComponent ?? "Untitled.txt"
        if let currentDir = controller.fileURL?.deletingLastPathComponent() {
            panel.directoryURL = currentDir
        }
        guard panel.runModal() == .OK, let url = panel.url else {
            return false
        }
        do {
            try controller.saveAs(url: url)
            return true
        } catch {
            presentErrorAlert(title: "Unable to Save File", error: error)
            return false
        }
    }

    private func syncWindowMetadata() {
        statusBarView.update(controller: controller)
        guard let window else { return }
        window.title = controller.displayTitle
        window.isDocumentEdited = controller.document.isDirty
        window.representedURL = controller.fileURL
        let appearanceName: NSAppearance.Name = controller.theme.isDark ? .darkAqua : .aqua
        if window.appearance?.name != appearanceName {
            window.appearance = NSAppearance(named: appearanceName)
        }
        let bg = controller.theme.background
        window.backgroundColor = NSColor(
            srgbRed: CGFloat(bg.r),
            green: CGFloat(bg.g),
            blue: CGFloat(bg.b),
            alpha: CGFloat(bg.a)
        )
    }

    private func presentErrorAlert(title: String, error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}
