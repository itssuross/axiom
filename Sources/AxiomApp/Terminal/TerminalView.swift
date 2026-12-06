import AppKit
import AxiomCore
import AxiomRender
import AxiomTerminal
import Dispatch
import Metal
import QuartzCore

@MainActor
public final class TerminalView: NSView, NSUserInterfaceValidations {
    private struct Selection {
        let range: TerminalSelectionRange
        let isAlternateScreen: Bool
    }

    private static let padding: CGFloat = 8.0

    public var session: PTYSession? {
        didSet {
            if oldValue === session {
                return
            }
            oldValue?.onOutput = nil
            outputSource?.cancel()
            outputSource = nil
            clearSelection()
            scrollAccumulatorY = 0
            lastSyncedGridSize = nil
            if let session {
                session.scrollToBottom()
                let source = DispatchSource.makeUserDataAddSource(queue: .main)
                source.setEventHandler { [weak self, weak session] in
                    MainActor.assumeIsolated {
                        guard let self, let session, self.session === session else { return }
                        self.handleSessionOutput()
                    }
                }
                outputSource = source
                source.activate()
                session.onOutput = { source.add(data: 1) }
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
    public var onOpenURL: ((URL) -> Void)?
    public var onRequestFind: (() -> Void)?
    public var onFindNext: (() -> Void)?
    public var onFindPrevious: (() -> Void)?

    public var searchMatches: [TerminalSearchMatch] = [] {
        didSet {
            if oldValue != searchMatches {
                requestRender()
            }
        }
    }

    public var activeSearchMatch: TerminalSearchMatch? = nil {
        didSet {
            if oldValue != activeSearchMatch {
                requestRender()
            }
        }
    }

    public var scrollbackOffset: Int {
        session?.viewportScrollOffset ?? 0
    }

    private var outputSource: (any DispatchSourceUserDataAdd)?
    private var renderer: MetalTerminalRenderer?
    private var displayLinkPacer: MetalDisplayLinkPacer?
    private var needsRender: Bool = false
    private var preferImmediatePresentation: Bool = false
    private var scrollAccumulatorY: CGFloat = 0
    private var selection: Selection?
    private var selectionAnchor: Selection?
    private var lastSyncedGridSize: (columns: Int, rows: Int)?
    private var windowLifecycleObservers: [NSObjectProtocol] = []
    private var appLifecycleObservers: [NSObjectProtocol] = []
    private var isWindowMiniaturizedState: Bool = false
    private var isApplicationHiddenState: Bool = false
    private var hoverTrackingArea: NSTrackingArea?
    private var isShowingLinkCursor: Bool = false

    internal var hasPendingRender: Bool { needsRender }
    internal var isDisplayLinkPaused: Bool { displayLinkPacer?.isPaused ?? true }
    internal var displayLinkTickCount: Int { displayLinkPacer?.tickCount ?? 0 }
    internal var displayLinkFrameRateRange: CAFrameRateRange? { displayLinkPacer?.preferredFrameRateRange }
    internal var displayLinkFrameLatency: Float? { displayLinkPacer?.preferredFrameLatency }
    internal var metalRenderContext: MetalRenderContext? { renderer?.context }
    internal var glyphAtlas: GlyphAtlas? { renderer?.glyphAtlas }
    internal var nextDrawableProvider: ((CAMetalDrawable) -> CAMetalDrawable?)?
    internal private(set) var renderedFrameCount: Int = 0
    internal private(set) var lastTargetPresentationTimestamp: CFTimeInterval = 0

    private var isWindowOrAppSuspended: Bool {
        window?.isMiniaturized == true
            || NSApp?.isHidden == true
            || isWindowMiniaturizedState
            || isApplicationHiddenState
    }

    internal var canRender: Bool {
        window != nil
            && !isHiddenOrHasHiddenAncestor
            && !isWindowOrAppSuspended
            && bounds.width > 0
            && bounds.height > 0
    }

    public init(
        theme: EditorTheme = .axiomDark,
        config: AxiomConfig = .default,
        frame frameRect: NSRect = .zero
    ) {
        self.theme = theme
        let initialMetrics = FontMetrics(terminalConfig: config)
        if let context = try? MetalRenderContext.shared() {
            self.renderer = MetalTerminalRenderer(context: context, metrics: initialMetrics)
        }
        super.init(frame: frameRect)
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        removeLifecycleObservers()
        session?.onOutput = nil
        outputSource?.cancel()
        displayLinkPacer?.invalidate()
    }

    public override var acceptsFirstResponder: Bool {
        true
    }

    public override func makeBackingLayer() -> CALayer {
        let metalLayer = CAMetalLayer()
        metalLayer.device = renderer?.device ?? MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.displaySyncEnabled = true
        metalLayer.allowsNextDrawableTimeout = false
        metalLayer.contentsScale = window?.backingScaleFactor ?? 2.0
        return metalLayer
    }

    private var metalLayer: CAMetalLayer? {
        layer as? CAMetalLayer
    }

    private var lineHeight: CGFloat {
        max(1.0, renderer?.metrics.lineHeightPoints ?? 16.0)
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

    public func updateFont(name: String, size: CGFloat, lineHeightMultiplier: CGFloat? = nil) {
        renderer?.updateFont(
            name: name,
            size: size,
            backingScaleFactor: currentBackingScale,
            lineHeightMultiplier: lineHeightMultiplier
        )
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
        let encoded = TerminalKeyEncoder.encodePaste(
            text,
            bracketedPasteEnabled: session.bracketedPasteEnabled
        )
        sendInput(encoded, to: session)
    }

    public func clearTerminal() {
        guard let session else { return }
        sendInput(Data([0x0C]), to: session)
    }

    public func selectedText() -> String? {
        guard let session, let selection else { return nil }
        let range = selection.range
        guard let rows = session.selectionRows(
            range.startRow...range.endRow,
            isAlternateScreen: selection.isAlternateScreen
        ) else { return nil }

        let lines = rows.enumerated().map { index, cells in
            let columns = range.columns(in: range.startRow + index, columnCount: cells.count)
            var text = ""
            for cell in cells[columns] where cell.width > 0 {
                text.unicodeScalars.append(cell.scalar)
            }
            while text.last?.isWhitespace == true {
                text.removeLast()
            }
            return text
        }
        let text = lines.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    @objc public func copy(_ sender: Any?) {
        guard let text = selectedText() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc public func paste(_ sender: Any?) {
        pasteFromClipboard()
    }

    @objc public func clearTerminal(_ sender: Any?) {
        clearTerminal()
    }

    @objc public func clearScrollback() {
        session?.clearScrollback()
        scrollAccumulatorY = 0
        clearSelection()
        requestRender()
    }

    @discardableResult
    public func jumpToPreviousPrompt() -> Bool {
        guard let session, session.jumpToPreviousPrompt() else { return false }
        scrollAccumulatorY = 0
        requestRender()
        return true
    }

    @discardableResult
    public func jumpToNextPrompt() -> Bool {
        guard let session, session.jumpToNextPrompt() else { return false }
        scrollAccumulatorY = 0
        requestRender()
        return true
    }

    public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)):
            return selectedText() != nil
        case #selector(paste(_:)):
            return session != nil && NSPasteboard.general.availableType(from: [.string]) != nil
        case #selector(clearTerminal(_:)):
            return session != nil
        default:
            return true
        }
    }

    public func requestRender() {
        requestRender(immediatePresentation: false)
    }

    private func requestRender(immediatePresentation: Bool) {
        if immediatePresentation {
            preferImmediatePresentation = true
        }
        needsRender = true
        guard canRender else {
            displayLinkPacer?.pause()
            return
        }
        ensureDisplayLink()?.requestFrame()
    }

    public override func viewDidHide() {
        super.viewDidHide()
        displayLinkPacer?.pause()
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        guard canRender else { return }
        updateDrawableSize()
        syncSessionSize()
        if needsRender {
            ensureDisplayLink()?.requestFrame()
        } else {
            requestRender()
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        removeLifecycleObservers()
        if newWindow == nil {
            isWindowMiniaturizedState = false
            displayLinkPacer?.pause()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            isWindowMiniaturizedState = false
            displayLinkPacer?.pause()
            return
        }
        isWindowMiniaturizedState = window.isMiniaturized
        isApplicationHiddenState = NSApp?.isHidden == true
        installLifecycleObservers(for: window)
        syncBackingScale()
        updateDrawableSize()
        syncSessionSize()
        _ = ensureDisplayLink()
        if needsRender && canRender {
            ensureDisplayLink()?.requestFrame()
        } else {
            requestRender()
        }
    }

    internal func suspendForWindowState() {
        displayLinkPacer?.pause()
    }

    internal func resumeFromWindowState() {
        guard canRender else { return }
        updateDrawableSize()
        syncSessionSize()
        if needsRender {
            ensureDisplayLink()?.requestFrame()
        } else {
            requestRender()
        }
    }

    private func installLifecycleObservers(for window: NSWindow) {
        removeLifecycleObservers()
        let center = NotificationCenter.default
        windowLifecycleObservers = [
            center.addObserver(forName: NSWindow.willMiniaturizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isWindowMiniaturizedState = true
                    self.suspendForWindowState()
                }
            },
            center.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isWindowMiniaturizedState = true
                    self.suspendForWindowState()
                }
            },
            center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isWindowMiniaturizedState = false
                    self.resumeFromWindowState()
                }
            },
        ]
        appLifecycleObservers = [
            center.addObserver(forName: NSApplication.willHideNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isApplicationHiddenState = true
                    self.suspendForWindowState()
                }
            },
            center.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isApplicationHiddenState = true
                    self.suspendForWindowState()
                }
            },
            center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isApplicationHiddenState = false
                    self.resumeFromWindowState()
                }
            },
        ]
    }

    private func removeLifecycleObservers() {
        let center = NotificationCenter.default
        for observer in windowLifecycleObservers {
            center.removeObserver(observer)
        }
        windowLifecycleObservers.removeAll(keepingCapacity: true)
        for observer in appLifecycleObservers {
            center.removeObserver(observer)
        }
        appLifecycleObservers.removeAll(keepingCapacity: true)
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncBackingScale()
        updateDrawableSize()
        syncSessionSize()
        requestRender()
    }

    public override func layout() {
        super.layout()
        updateDrawableSize()
        syncSessionSize()
        requestRender()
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
        clearSelection()
        requestRender()

        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) {
            if let url = urlLink(at: point) {
                if let onOpenURL {
                    onOpenURL(url)
                } else {
                    NSWorkspace.shared.open(url)
                }
                return
            }
            if let location = fileLineLocation(at: point) {
                onOpenFileLocation?(location)
                return
            }
        }

        guard let snapshot = session?.viewportSnapshot(),
              let target = selectionAt(point, clickCount: event.clickCount, snapshot: snapshot)
        else { return }
        selectionAnchor = target
        if event.clickCount > 1 {
            selection = target
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let anchor = selectionAnchor,
              let snapshot = session?.viewportSnapshot(),
              anchor.isAlternateScreen == snapshot.isAlternateScreen,
              let target = selectionAt(point, clickCount: event.clickCount, snapshot: snapshot)
        else { return }

        let first = anchor.range
        let last = target.range
        let firstStart = (first.startRow, first.startCol)
        let lastStart = (last.startRow, last.startCol)
        let firstEnd = (first.endRow, first.endCol)
        let lastEnd = (last.endRow, last.endCol)
        let start = firstStart <= lastStart ? firstStart : lastStart
        let end = firstEnd >= lastEnd ? firstEnd : lastEnd
        selection = Selection(
            range: TerminalSelectionRange(startRow: start.0, startCol: start.1, endRow: end.0, endCol: end.1),
            isAlternateScreen: anchor.isAlternateScreen
        )
        requestRender()
    }

    public override func mouseUp(with event: NSEvent) {
        selectionAnchor = nil
    }

    private func selectionAt(
        _ point: NSPoint,
        clickCount: Int,
        snapshot: TerminalSnapshot
    ) -> Selection? {
        let row = max(0, min(snapshot.cells.count - 1, viewportRow(at: point)))
        guard snapshot.cells.indices.contains(row) else { return nil }
        let cells = snapshot.cells[row]
        guard !cells.isEmpty else { return nil }

        let cellWidth = max(1.0, renderer?.metrics.cellWidthPoints ?? 8.0)
        let column = Int(floor((point.x - bounds.minX - Self.padding) / cellWidth))
        var first = max(0, min(cells.count - 1, column))
        if first > 0 && cells[first].width == 0 {
            first -= 1
        }
        var last = first

        if clickCount >= 3 {
            first = 0
            last = cells.count - 1
        } else if clickCount == 2 {
            let isSpace = CharacterSet.whitespacesAndNewlines.contains(cells[first].scalar)
            while first > 0 && Self.isPartOfWord(cells[first - 1], isSpace: isSpace) {
                first -= 1
            }
            while last < cells.count - 1 && Self.isPartOfWord(cells[last + 1], isSpace: isSpace) {
                last += 1
            }
        }

        let historyRow = snapshot.liveRow + row - snapshot.viewportScrollOffset
        return Selection(
            range: TerminalSelectionRange(startRow: historyRow, startCol: first, endRow: historyRow, endCol: last),
            isAlternateScreen: snapshot.isAlternateScreen
        )
    }

    private static func isPartOfWord(_ cell: TerminalCell, isSpace: Bool) -> Bool {
        cell.width == 0 || CharacterSet.whitespacesAndNewlines.contains(cell.scalar) == isSpace
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    public override func mouseMoved(with event: NSEvent) {
        updateHoverCursor(at: convert(event.locationInWindow, from: nil), modifiers: event.modifierFlags)
    }

    public override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            updateHoverCursor(at: point, modifiers: event.modifierFlags)
        }
    }

    public override func mouseExited(with event: NSEvent) {
        if isShowingLinkCursor {
            isShowingLinkCursor = false
            NSCursor.arrow.set()
        }
    }

    private func updateHoverCursor(at localPoint: NSPoint, modifiers: NSEvent.ModifierFlags) {
        let shouldShowHand = bounds.contains(localPoint)
            && modifiers.contains(.command)
            && (urlLink(at: localPoint) != nil || fileLineLocation(at: localPoint) != nil)
        if shouldShowHand != isShowingLinkCursor {
            isShowingLinkCursor = shouldShowHand
            if shouldShowHand {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
    }

    private func viewportRow(at point: NSPoint) -> Int {
        Int(floor((bounds.maxY - point.y - Self.padding) / lineHeight))
    }

    private func viewportColumn(at point: NSPoint) -> Int {
        let cellWidth = max(1.0, renderer?.metrics.cellWidthPoints ?? 8.0)
        return Int(floor((point.x - bounds.minX - Self.padding) / cellWidth))
    }

    public func urlLink(at localPoint: NSPoint) -> URL? {
        guard let snapshot = session?.viewportSnapshot() else { return nil }
        let rowIndex = viewportRow(at: localPoint)
        guard snapshot.cells.indices.contains(rowIndex) else { return nil }
        let cells = snapshot.cells[rowIndex]
        let col = viewportColumn(at: localPoint)
        guard col >= 0 && col < cells.count else { return nil }
        return TerminalGrid.detectURL(in: cells, at: col, hyperlinks: snapshot.hyperlinks)
    }

    public func fileLineLocation(at localPoint: NSPoint) -> FileLineLocation? {
        guard let snapshot = session?.viewportSnapshot() else { return nil }
        let rowIndex = viewportRow(at: localPoint)
        guard snapshot.cells.indices.contains(rowIndex) else { return nil }

        var rowText = ""
        rowText.reserveCapacity(snapshot.cells[rowIndex].count)
        for cell in snapshot.cells[rowIndex] where cell.width > 0 {
            rowText.unicodeScalars.append(cell.scalar)
        }
        return WorkspaceTaskResolver.extractFileLineLocation(from: rowText)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        if modifiers == .command {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "f" {
                onRequestFind?()
                return true
            }
            if key == "g" {
                onFindNext?()
                return true
            }
            if let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first {
                if Int(scalar.value) == NSUpArrowFunctionKey {
                    _ = jumpToPreviousPrompt()
                    return true
                }
                if Int(scalar.value) == NSDownArrowFunctionKey {
                    _ = jumpToNextPrompt()
                    return true
                }
            }
        } else if modifiers == [.command, .shift],
                  event.charactersIgnoringModifiers?.lowercased() == "g"
        {
            onFindPrevious?()
            return true
        }
        guard modifiers == .control,
              let session, let encoded = encodedInput(for: event)
        else { return super.performKeyEquivalent(with: event) }
        sendInput(encoded, to: session)
        return true
    }

    public override func keyDown(with event: NSEvent) {
        guard let encoded = encodedInput(for: event) else {
            super.keyDown(with: event)
            return
        }

        if let session {
            sendInput(encoded, to: session)
        }
    }

    private func encodedInput(for event: NSEvent) -> Data? {
        TerminalKeyEncoder.encodeKey(
            keyCode: event.keyCode,
            characters: event.characters,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifierFlags: event.modifierFlags
        )
    }

    public override func insertText(_ insertString: Any) {
        let text = (insertString as? NSAttributedString)?.string ?? (insertString as? String)
        guard let session, let text, !text.isEmpty else { return }
        sendInput(Data(text.utf8), to: session)
    }

    public override func scrollWheel(with event: NSEvent) {
        guard let session, !session.isAlternateScreen else {
            scrollAccumulatorY = 0
            return
        }
        let deltaLines: Int

        if event.hasPreciseScrollingDeltas {
            if event.phase == .began {
                scrollAccumulatorY = 0
            }
            scrollAccumulatorY += event.scrollingDeltaY
            deltaLines = Int(scrollAccumulatorY / lineHeight)
            scrollAccumulatorY -= CGFloat(deltaLines) * lineHeight
        } else {
            scrollAccumulatorY = 0
            let raw = event.scrollingDeltaY
            guard raw != 0 else { return }
            deltaLines = raw > 0 ? max(1, Int(round(raw))) : min(-1, Int(round(raw)))
        }

        guard deltaLines != 0 else { return }
        session.scrollViewport(byDeltaLines: deltaLines)
        requestRender()
    }

    private func sendInput(_ data: Data, to session: PTYSession) {
        session.scrollToBottom()
        scrollAccumulatorY = 0
        clearSelection()
        session.write(data)
        requestRender(immediatePresentation: true)
    }

    private func clearSelection() {
        selection = nil
        selectionAnchor = nil
    }

    private func handleSessionOutput() {
        if let selection = selection ?? selectionAnchor, selection.isAlternateScreen != session?.isAlternateScreen {
            clearSelection()
        }
        onSessionOutput?()
        requestRender()
    }

    private func syncBackingScale() {
        let scale = currentBackingScale
        metalLayer?.contentsScale = scale
        renderer?.syncBackingScaleFactor(scale)
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        guard let metalLayer else { return }
        let scale = currentBackingScale
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(
            width: max(1.0, round(bounds.width * scale)),
            height: max(1.0, round(bounds.height * scale))
        )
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
        clearSelection()
        session.resize(columns: dims.columns, rows: dims.rows)
    }

    private func ensureDisplayLink() -> MetalDisplayLinkPacer? {
        if let pacer = displayLinkPacer, !pacer.isInvalidated {
            return pacer
        }
        guard let metalLayer else { return nil }
        let pacer = MetalDisplayLinkPacer(metalLayer: metalLayer) { [weak self] update in
            guard let self else { return true }
            return self.handleDisplayLinkUpdate(update)
        }
        displayLinkPacer = pacer
        return pacer
    }

    private func handleDisplayLinkUpdate(_ update: CAMetalDisplayLink.Update) -> Bool {
        guard needsRender, canRender else {
            return true
        }
        let drawable: CAMetalDrawable?
        if let nextDrawableProvider {
            drawable = nextDrawableProvider(update.drawable)
        } else {
            drawable = update.drawable
        }
        guard let drawable else {
            needsRender = true
            return false
        }
        lastTargetPresentationTimestamp = update.targetPresentationTimestamp
        // CAMetalDisplayLink paces presentation to targetPresentationTimestamp automatically; present(atTime:) is forbidden on its drawables.
        return renderFrame(explicitDrawable: drawable, presentationTimestamp: nil)
    }

    @discardableResult
    private func renderFrame(
        explicitDrawable: CAMetalDrawable?,
        presentationTimestamp: CFTimeInterval?
    ) -> Bool {
        guard canRender,
              let renderer,
              let metalLayer
        else {
            return false
        }

        let snapshot: TerminalSnapshot
        if let session {
            snapshot = session.viewportSnapshot()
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

        let offset = snapshot.viewportScrollOffset
        let visibleSelection: TerminalSelectionRange?
        if let selection, selection.isAlternateScreen == snapshot.isAlternateScreen,
           selection.range.startRow >= snapshot.liveRow - snapshot.scrollbackCount {
            let range = selection.range
            visibleSelection = TerminalSelectionRange(
                startRow: range.startRow - snapshot.liveRow + offset,
                startCol: range.startCol,
                endRow: range.endRow - snapshot.liveRow + offset,
                endCol: range.endCol
            )
        } else {
            visibleSelection = nil
        }
        let isFocused = window?.firstResponder === self
        let rendered = renderer.render(
            snapshot: snapshot,
            scrollbackOffset: offset,
            theme: theme,
            viewportSize: bounds.size,
            backingScaleFactor: currentBackingScale,
            showCursor: isFocused && offset == 0,
            selection: visibleSelection,
            searchMatches: searchMatches,
            activeSearchMatch: activeSearchMatch,
            in: metalLayer,
            drawable: explicitDrawable,
            presentationTimestamp: presentationTimestamp
        )
        if rendered {
            renderedFrameCount += 1
            needsRender = false
            preferImmediatePresentation = false
        } else {
            updateDrawableSize()
            needsRender = true
        }
        return rendered
    }
}
