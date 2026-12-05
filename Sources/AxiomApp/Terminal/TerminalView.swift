import AppKit
import AxiomCore
import AxiomRender
import AxiomTerminal
import Dispatch
import Metal
import QuartzCore

@MainActor
public final class TerminalView: NSView {
    public var session: PTYSession? {
        didSet {
            if oldValue === session {
                return
            }
            oldValue?.onOutput = nil
            scrollbackOffset = 0
            scrollAccumulatorY = 0
            lastSyncedGridSize = nil
            if let session {
                session.onOutput = { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.handleSessionOutput()
                    }
                }
                syncSessionSize()
            }
            requestRender()
        }
    }

    public var theme: EditorTheme {
        didSet {
            if oldValue != theme {
                requestRender()
            }
        }
    }

    public var onDidBecomeFirstResponder: (() -> Void)?
    public var onSessionOutput: (() -> Void)?
    public var onOpenFileLocation: ((FileLineLocation) -> Void)?

    public private(set) var scrollbackOffset: Int = 0

    private var renderer: MetalTerminalRenderer?
    private var needsRender: Bool = false
    private var scrollAccumulatorY: CGFloat = 0
    private var lastSyncedGridSize: (columns: Int, rows: Int)?

    public init(
        theme: EditorTheme = .axiomDark,
        config: AxiomConfig = .default,
        frame frameRect: NSRect = .zero
    ) {
        self.theme = theme
        let initialMetrics = FontMetrics(config: config, backingScaleFactor: 2.0)
        if let device = MTLCreateSystemDefaultDevice() {
            self.renderer = try? MetalTerminalRenderer(device: device, metrics: initialMetrics)
        }
        super.init(frame: frameRect)
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override var acceptsFirstResponder: Bool {
        true
    }

    public override func makeBackingLayer() -> CALayer {
        let metalLayer = CAMetalLayer()
        metalLayer.device = renderer?.device ?? MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.displaySyncEnabled = true
        metalLayer.contentsScale = window?.backingScaleFactor ?? 2.0
        return metalLayer
    }

    private var metalLayer: CAMetalLayer? {
        layer as? CAMetalLayer
    }

    private var currentBackingScale: CGFloat {
        window?.backingScaleFactor ?? renderer?.metrics.backingScaleFactor ?? 2.0
    }

    public func currentGridDimensions() -> (columns: Int, rows: Int) {
        if let renderer {
            return renderer.gridDimensions(for: bounds.size)
        }
        return (columns: 80, rows: 24)
    }

    public func updateFont(name: String, size: CGFloat) {
        renderer?.updateFont(name: name, size: size, backingScaleFactor: currentBackingScale)
        lastSyncedGridSize = nil
        syncSessionSize()
        requestRender()
    }

    public func pasteFromClipboard() {
        guard let session,
              let text = NSPasteboard.general.string(forType: .string),
              !text.isEmpty
        else {
            return
        }
        let snapshot = session.snapshot(scrollbackOffset: 0)
        let encoded = TerminalKeyEncoder.encodePaste(
            text,
            bracketedPasteEnabled: snapshot.bracketedPasteEnabled
        )
        scrollbackOffset = 0
        scrollAccumulatorY = 0
        session.write(encoded)
        requestRender()
    }

    public func clearTerminal() {
        guard let session else { return }
        scrollbackOffset = 0
        scrollAccumulatorY = 0
        session.write(Data([0x0C]))
        requestRender()
    }

    @objc public func paste(_ sender: Any?) {
        pasteFromClipboard()
    }

    @objc public func clearTerminal(_ sender: Any?) {
        clearTerminal()
    }

    public func requestRender() {
        guard !needsRender else { return }
        needsRender = true
        Task { @MainActor [weak self] in
            self?.renderIfNeeded()
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        syncBackingScale()
        syncSessionSize()
        requestRender()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncBackingScale()
        syncSessionSize()
        requestRender()
    }

    public override func layout() {
        super.layout()
        syncSessionSize()
        renderNow()
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onDidBecomeFirstResponder?()
            requestRender()
        }
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            requestRender()
        }
        return resigned
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.modifierFlags.contains(.command) {
            let localPoint = convert(event.locationInWindow, from: nil)
            if let location = fileLineLocation(at: localPoint) {
                onOpenFileLocation?(location)
            }
        }
    }

    public func fileLineLocation(at localPoint: NSPoint) -> FileLineLocation? {
        guard let session else { return nil }
        let lineHeight = max(1.0, renderer?.metrics.lineHeightPoints ?? 16.0)
        let padding: CGFloat = 8.0
        // NSView uses bottom-left origin while MetalTerminalRenderer lays out rows top-down from padding.
        let topDownY = bounds.height - localPoint.y
        let rowIndex = Int(floor((topDownY - padding) / lineHeight))
        let snapshot = session.snapshot(scrollbackOffset: scrollbackOffset)
        guard snapshot.cells.indices.contains(rowIndex) else {
            return nil
        }

        var rowText = ""
        rowText.reserveCapacity(snapshot.cells[rowIndex].count)
        for cell in snapshot.cells[rowIndex] where cell.width > 0 {
            rowText.unicodeScalars.append(cell.scalar)
        }
        return WorkspaceTaskResolver.extractFileLineLocation(from: rowText)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Intercept terminal-local Cmd shortcuts while letting all other menu shortcuts route normally.
        if flags == .command {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "v" {
                pasteFromClipboard()
                return true
            }
            if key == "k" {
                clearTerminal()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "v" {
                pasteFromClipboard()
                return
            }
            if key == "k" {
                clearTerminal()
                return
            }
            super.keyDown(with: event)
            return
        }

        guard let encoded = TerminalKeyEncoder.encodeKey(
            keyCode: event.keyCode,
            characters: event.characters,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifierFlags: event.modifierFlags
        ) else {
            super.keyDown(with: event)
            return
        }

        scrollbackOffset = 0
        scrollAccumulatorY = 0
        session?.write(encoded)
    }

    public override func scrollWheel(with event: NSEvent) {
        guard let session else { return }
        let lineHeight = max(1.0, renderer?.metrics.lineHeightPoints ?? 16.0)
        let deltaLines: Int

        if event.hasPreciseScrollingDeltas {
            scrollAccumulatorY += event.scrollingDeltaY
            let wholeLines = Int(scrollAccumulatorY / lineHeight)
            if wholeLines == 0 {
                return
            }
            scrollAccumulatorY -= CGFloat(wholeLines) * lineHeight
            deltaLines = wholeLines
        } else {
            let raw = event.scrollingDeltaY
            guard raw != 0 else { return }
            deltaLines = raw > 0 ? max(1, Int(round(raw))) : min(-1, Int(round(raw)))
        }

        let maxScrollback = session.snapshot(scrollbackOffset: 0).scrollbackCount
        let updated = max(0, min(maxScrollback, scrollbackOffset + deltaLines))
        if updated != scrollbackOffset {
            scrollbackOffset = updated
            requestRender()
        }
    }

    private func handleSessionOutput() {
        if let session {
            if scrollbackOffset > 0 {
                let maxScrollback = session.snapshot(scrollbackOffset: 0).scrollbackCount
                scrollbackOffset = min(scrollbackOffset, maxScrollback)
            }
        } else {
            scrollbackOffset = 0
        }
        onSessionOutput?()
        requestRender()
    }

    private func syncBackingScale() {
        let scale = currentBackingScale
        metalLayer?.contentsScale = scale
    }

    private func syncSessionSize() {
        guard bounds.width > 0, bounds.height > 0, let session else {
            return
        }
        let dims = currentGridDimensions()
        if let last = lastSyncedGridSize, last.columns == dims.columns, last.rows == dims.rows {
            return
        }
        lastSyncedGridSize = dims
        session.resize(columns: dims.columns, rows: dims.rows)
    }

    private func renderIfNeeded() {
        guard needsRender else { return }
        needsRender = false
        renderNow()
    }

    private func renderNow() {
        guard let renderer,
              let metalLayer,
              bounds.width > 0,
              bounds.height > 0
        else {
            return
        }

        let snapshot: TerminalSnapshot
        if let session {
            snapshot = session.snapshot(scrollbackOffset: scrollbackOffset)
        } else {
            let dims = currentGridDimensions()
            let emptyGrid = TerminalGrid(columns: dims.columns, rows: dims.rows)
            snapshot = TerminalSnapshot(
                columns: emptyGrid.columns,
                rows: emptyGrid.rows,
                cells: emptyGrid.visibleRows(scrollbackOffset: 0),
                cursor: TerminalCursorState(row: 0, column: 0, isVisible: false),
                scrollbackCount: 0,
                title: nil,
                bracketedPasteEnabled: false
            )
        }

        let isFocused = window?.firstResponder === self
        renderer.render(
            snapshot: snapshot,
            scrollbackOffset: scrollbackOffset,
            theme: theme,
            viewportSize: bounds.size,
            backingScaleFactor: currentBackingScale,
            showCursor: isFocused && scrollbackOffset == 0,
            in: metalLayer
        )
    }
}
