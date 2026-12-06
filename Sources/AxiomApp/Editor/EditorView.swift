import AppKit
import AxiomCore
import AxiomFS
import AxiomLSP
import AxiomRender
import AxiomSyntax
import Dispatch
import Metal
import QuartzCore

@MainActor
public final class EditorView: NSView, @MainActor NSTextInputClient {
    private static let cursorBlinkInterval: TimeInterval = 0.53
    private static let minFontSize: Double = 8.0
    private static let maxFontSize: Double = 72.0

    private final class EditorScroller: NSScroller {
        var vertical = false
        private var grabOffset: CGFloat?

        override func mouseDown(with event: NSEvent) {
            let coordinate = axisPosition(of: convert(event.locationInWindow, from: nil))
            let knob = axisRange(of: rect(for: .knob))
            if knob.contains(coordinate) {
                grabOffset = coordinate - knob.lowerBound
            } else {
                let center = (knob.upperBound - knob.lowerBound) / 2
                grabOffset = center
                moveKnob(to: coordinate - center)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let grabOffset else { return }
            moveKnob(to: axisPosition(of: convert(event.locationInWindow, from: nil)) - grabOffset)
        }

        override func mouseUp(with event: NSEvent) {
            grabOffset = nil
        }

        private func axisPosition(of point: NSPoint) -> CGFloat {
            if !vertical { return point.x }
            return isFlipped ? point.y : -point.y
        }

        private func axisRange(of rect: NSRect) -> Range<CGFloat> {
            if !vertical { return rect.minX..<rect.maxX }
            return isFlipped ? rect.minY..<rect.maxY : -rect.maxY ..< -rect.minY
        }

        private func moveKnob(to position: CGFloat) {
            let track = axisRange(of: rect(for: .knobSlot))
            let knob = axisRange(of: rect(for: .knob))
            let travel = (track.upperBound - track.lowerBound) - (knob.upperBound - knob.lowerBound)
            guard travel > 0 else { return }
            doubleValue = min(max((position - track.lowerBound) / travel, 0), 1)
            _ = sendAction(action, to: target)
        }
    }

    public let controller: EditorController
    var commandRegistry: CommandRegistry?
    private struct IntelligenceDocument: Equatable {
        let url: URL
        let version: Int
        let manager: ObjectIdentifier
        let generation: UInt64
        let showHints: Bool
        let showSemanticTokens: Bool
    }

    weak var intelligenceWorkspace: WorkspaceController?
    var onSignatureInput: ((String) -> Void)?
    private var intelligenceDocument: IntelligenceDocument?
    private var intelligenceRange: Range<Int>?
    private var intelligenceTask: Task<Void, Never>?
    private var semanticTokens: [Int: [SyntaxToken]] = [:]
    private var hasFullSemanticTokens = false

    private func refreshIntelligence() {
        let config = controller.config
        guard let workspace = intelligenceWorkspace, let url = controller.fileURL?.standardizedFileURL,
              let version = workspace.documentVersion(for: url),
              config.showInlayHints || config.semanticHighlighting else {
            intelligenceTask?.cancel()
            intelligenceDocument = nil
            intelligenceRange = nil
            viewport.inlayHints = [:]
            semanticTokens = [:]
            return
        }
        let document = IntelligenceDocument(
            url: url, version: version, manager: ObjectIdentifier(workspace.lspManager),
            generation: workspace.intelligenceGeneration, showHints: config.showInlayHints,
            showSemanticTokens: config.semanticHighlighting
        )
        let rope = controller.document.rope
        let lines = viewport.visibleWrappedLines(in: rope, tabWidth: controller.document.tabWidth).lines
        if document != intelligenceDocument {
            intelligenceDocument = document
            intelligenceRange = nil
            viewport.inlayHints = [:]
            semanticTokens = [:]
            hasFullSemanticTokens = false
        }
        guard !lines.isEmpty, lines != intelligenceRange else { return }
        intelligenceRange = lines
        intelligenceTask?.cancel()
        let range = LSPRange(
            start: LSPPosition(line: lines.lowerBound, character: 0),
            end: LSPPosition(line: lines.upperBound - 1, character: rope.utf16Location(
                forByteOffset: rope.byteOffset(atLine: lines.upperBound - 1, utf16Column: .max)
            ).column)
        )
        let fetchTokens = document.showSemanticTokens && !hasFullSemanticTokens
        intelligenceTask = Task { [weak self, weak workspace] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let workspace,
                  let manager = await workspace.synchronizedLSP(for: url, version: version) else { return }
            async let hints = document.showHints ? manager.inlayHints(for: url, version: version, range: range) : []
            async let semantic = fetchTokens
                ? manager.semanticTokens(for: url, version: version, range: range, rope: rope) : nil
            let (newHints, newTokens) = await (hints, semantic)
            guard let self, !Task.isCancelled, self.intelligenceDocument == document,
                  self.intelligenceRange == lines, workspace.documentVersion(for: url) == version,
                  workspace.intelligenceGeneration == document.generation,
                  self.controller.document.rope.sharesStorage(with: rope) else { return }
            let grouped = Dictionary(grouping: newHints.filter {
                lines.contains($0.position.line) && $0.position.character >= 0
            }, by: { $0.position.line })
            self.viewport.inlayHints = grouped.mapValues {
                $0.enumerated().sorted { lhs, rhs in
                    let left = lhs.element.position.character
                    let right = rhs.element.position.character
                    return left == right ? lhs.offset < rhs.offset : left < right
                }.map(\.element)
            }
            if let newTokens {
                self.semanticTokens = newTokens.tokens
                self.hasFullSemanticTokens = newTokens.isFull
            }
            self.requestRender()
        }
    }

    public private(set) var viewport: EditorViewport
    public var bottomContentInset: CGFloat = 6.0 {
        didSet {
            let clamped = max(0, bottomContentInset)
            if bottomContentInset != clamped {
                bottomContentInset = clamped
                return
            }
            if oldValue != bottomContentInset {
                syncBottomPadding()
                requestRender()
            }
        }
    }
    public var diagnostics: [LSPDiagnostic] {
        get { diagnosticIndex.diagnostics }
        set {
            if diagnostics != newValue {
                diagnosticIndex = newValue.isEmpty ? .empty : LSPDiagnosticIndex(newValue)
            }
        }
    }
    package var diagnosticIndex: LSPDiagnosticIndex = .empty {
        didSet {
            if oldValue !== diagnosticIndex {
                requestRender()
            }
        }
    }
    public var gitLineStatuses: [Int: GitLineStatus] = [:] {
        didSet {
            if oldValue != gitLineStatuses {
                requestRender()
            }
        }
    }
    public var searchMatchRanges: [AxiomCore.TextRange] = [] {
        didSet {
            if oldValue != searchMatchRanges {
                requestRender()
            }
        }
    }
    public var activeSearchMatchRange: AxiomCore.TextRange? = nil {
        didSet {
            if oldValue != activeSearchMatchRange {
                requestRender()
            }
        }
    }
    public var onDidBecomeFirstResponder: (() -> Void)?
    public var onSelectionChanged: (() -> Void)?
    public var onTextEdited: (() -> Void)?
    public var onRequestCompletion: (() -> Void)?
    public var onRequestHover: (() -> Void)?
    public var onRequestDefinition: (() -> Void)?
    public var onInspectLineDiagnostics: ((Int) -> Void)?
    public var onKeyEventInterceptor: ((NSEvent) -> Bool)?

    private let verticalScroller = EditorScroller(frame: NSRect(x: 0, y: 0, width: 12, height: 100))
    private let horizontalScroller = EditorScroller(frame: NSRect(x: 0, y: 0, width: 100, height: 12))
    private var widthCache: (
        rope: Rope, metrics: FontMetrics, tabWidth: Int, measurer: RopeLineWidthMeasurer, columns: Int
    )?

    private var renderer: MetalEditorRenderer?
    private var displayLinkPacer: MetalDisplayLinkPacer?
    private var highlighter = SyntaxHighlighter()
    private var defaultFontSize: Double
    private var cursorVisible: Bool = false
    private var blinkTimer: Timer?
    private var needsRender: Bool = false
    private var preferImmediatePresentation: Bool = false
    private var pendingCursorBlinkOnly: Bool = false
    private var windowLifecycleObservers: [NSObjectProtocol] = []
    private var appLifecycleObservers: [NSObjectProtocol] = []
    private var isWindowMiniaturizedState: Bool = false
    private var isApplicationHiddenState: Bool = false

    internal var isCursorVisible: Bool { cursorVisible }
    internal var isCursorBlinkActive: Bool { blinkTimer?.isValid == true }
    internal var lastRenderUsedCursorBlinkFastPath: Bool { renderer?.lastFrameWasCursorBlinkFastPath ?? false }
    internal var hasPendingRender: Bool { needsRender }
    internal var isDisplayLinkPaused: Bool { displayLinkPacer?.isPaused ?? true }
    internal var displayLinkTickCount: Int { displayLinkPacer?.tickCount ?? 0 }
    internal var displayLinkFrameRateRange: CAFrameRateRange? { displayLinkPacer?.preferredFrameRateRange }
    internal var displayLinkFrameLatency: Float? { displayLinkPacer?.preferredFrameLatency }
    internal var metalRenderContext: MetalRenderContext? { renderer?.context }
    internal var glyphAtlas: GlyphAtlas? { renderer?.atlas }
    internal private(set) var renderedFrameCount: Int = 0
    internal private(set) var lastTargetPresentationTimestamp: CFTimeInterval = 0
    internal var nextDrawableProvider: ((CAMetalDrawable) -> CAMetalDrawable?)?
    private var isFocusedInWindow: Bool { window?.firstResponder === self }
    private var isWindowOrAppSuspended: Bool {
        window?.isMiniaturized == true
            || NSApp?.isHidden == true
            || isWindowMiniaturizedState
            || isApplicationHiddenState
    }
    private var canBlinkCursor: Bool {
        window != nil && !isHiddenOrHasHiddenAncestor && !isWindowOrAppSuspended
    }
    internal var canRender: Bool {
        window != nil
            && !isHiddenOrHasHiddenAncestor
            && !isWindowOrAppSuspended
            && bounds.width > 0
            && bounds.height > 0
    }

    private var dragAnchorOffset: Int?
    private var isOptionDrag: Bool = false
    private var wordWrapOverride: WordWrapMode?
    private var preferredWrappedVisualColumn: Int?

    private var markedTextByteRange: Range<Int>?
    private var markedRangeUTF16: NSRange = NSRange(location: NSNotFound, length: 0)

    public init(controller: EditorController, frame frameRect: NSRect = .zero) {
        self.controller = controller
        self.defaultFontSize = controller.config.fontSize
        let initialMetrics = FontMetrics(config: controller.config, backingScaleFactor: 2.0)
        self.viewport = EditorViewport(
            viewportSize: frameRect.size,
            scrollOffset: .zero,
            metrics: initialMetrics,
            showLineNumbers: controller.config.showLineNumbers,
            highlightCurrentLine: controller.config.highlightCurrentLine,
            bottomPadding: bottomContentInset,
            wordWrap: controller.config.wordWrap,
            wordWrapColumn: controller.config.wordWrapColumn
        )

        if let context = try? MetalRenderContext.shared() {
            self.renderer = MetalEditorRenderer(context: context, metrics: initialMetrics)
        }

        super.init(frame: frameRect)
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .duringViewResize
        verticalScroller.vertical = true
        for scroller in [verticalScroller, horizontalScroller] {
            scroller.scrollerStyle = .overlay
            scroller.controlSize = .small
            scroller.target = self
            scroller.action = #selector(scrollbarDidMove(_:))
            scroller.isEnabled = true
            scroller.isHidden = true
            addSubview(scroller)
        }
        syncBottomPadding()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        removeLifecycleObservers()
        intelligenceTask?.cancel()
        stopBlinkTimer()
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

    public override func viewDidHide() {
        super.viewDidHide()
        stopBlinkTimer()
        displayLinkPacer?.pause()
    }

    public override func viewDidUnhide() {
        super.viewDidUnhide()
        if isFocusedInWindow && canBlinkCursor {
            resetCursorBlink()
        }
        guard canRender else { return }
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
            stopBlinkTimer()
            displayLinkPacer?.pause()
            cursorVisible = false
        }
        super.viewWillMove(toWindow: newWindow)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            isWindowMiniaturizedState = false
            stopBlinkTimer()
            displayLinkPacer?.pause()
            cursorVisible = false
            return
        }
        isWindowMiniaturizedState = window.isMiniaturized
        isApplicationHiddenState = NSApp?.isHidden == true
        installLifecycleObservers(for: window)
        syncBackingScaleAndMetrics()
        updateDrawableSize()
        _ = ensureDisplayLink()
        resetCursorBlink()
        requestRender()
    }

    internal func suspendForWindowState() {
        stopBlinkTimer()
        displayLinkPacer?.pause()
    }

    internal func resumeFromWindowState() {
        guard !isWindowOrAppSuspended, !isHiddenOrHasHiddenAncestor, window != nil else { return }
        if isFocusedInWindow {
            resetCursorBlink()
        }
        guard canRender else { return }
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
        syncBackingScaleAndMetrics()
        updateDrawableSize()
        requestRender()
    }

    public override func layout() {
        super.layout()
        updateDrawableSize()
        updateScrollbars()
        requestRender()
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onDidBecomeFirstResponder?()
            resetCursorBlink(assumingFocused: true)
            requestRender()
        }
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            stopBlinkTimer()
            cursorVisible = false
            requestRender()
        }
        return resigned
    }

    public func reloadFromController() {
        highlighter.invalidate()
        preferredWrappedVisualColumn = nil
        let rope = controller.document.rope
        let lineCount = rope.lineCount
        let columns = maxLineColumns()
        syncBottomPadding(maxColumns: columns, lineCount: lineCount)
        viewport.scrollOffset = viewport.clampedScrollOffset(
            viewport.scrollOffset,
            in: rope,
            tabWidth: controller.document.tabWidth,
            maxLineColumns: columns
        )
        unmarkText()
        resetCursorBlink()
        requestRender()
    }

    func applyVisualConfiguration(defaultFontSize: Double) {
        self.defaultFontSize = defaultFontSize
        let config = controller.config
        if viewport.metrics.fontFamily != config.fontFamily
            || viewport.metrics.pointSize != config.fontSize
            || viewport.metrics.lineHeightMultiplier != config.lineHeightMultiplier
            || viewport.showLineNumbers != config.showLineNumbers {
            rebuildMetrics(scale: currentBackingScale)
        }
        viewport.highlightCurrentLine = config.highlightCurrentLine
        viewport.wordWrap = wordWrapOverride ?? config.wordWrap
        viewport.wordWrapColumn = config.wordWrapColumn
        let rope = controller.document.rope
        let columns = maxLineColumns()
        syncBottomPadding(maxColumns: columns, lineCount: rope.lineCount)
        viewport.scrollOffset = viewport.clampedScrollOffset(
            viewport.scrollOffset,
            in: rope,
            tabWidth: controller.document.tabWidth,
            maxLineColumns: columns
        )
        updateScrollbars()
    }

    public func toggleWordWrap() {
        let nextMode: WordWrapMode
        if viewport.wordWrap == .off {
            nextMode = controller.config.wordWrap == .off ? .viewport : controller.config.wordWrap
        } else {
            nextMode = .off
        }
        wordWrapOverride = nextMode
        preferredWrappedVisualColumn = nil
        viewport.wordWrap = nextMode
        viewport.wordWrapColumn = controller.config.wordWrapColumn
        let rope = controller.document.rope
        let columns = maxLineColumns()
        syncBottomPadding(maxColumns: columns, lineCount: rope.lineCount)
        viewport.scrollOffset = viewport.clampedScrollOffset(
            CGPoint(x: nextMode == .viewport ? 0 : viewport.scrollOffset.x, y: viewport.scrollOffset.y),
            in: rope,
            tabWidth: controller.document.tabWidth,
            maxLineColumns: columns
        )
        ensurePrimaryCaretVisible()
        updateScrollbars()
        requestRender()
    }

    func scrollToTopLine(_ line: Int) {
        let rope = controller.document.rope
        let lineCount = rope.lineCount
        let clampedLine = min(max(line, 0), lineCount - 1)
        let visualRow = viewport.visualRowStart(forLine: clampedLine, in: rope, tabWidth: controller.document.tabWidth)
        let y = visualRow == 0 ? 0 : viewport.topPadding + CGFloat(visualRow) * viewport.metrics.lineHeightPoints
        viewport.scrollOffset = viewport.clampedScrollOffset(
            CGPoint(x: viewport.scrollOffset.x, y: y),
            in: rope,
            tabWidth: controller.document.tabWidth,
            maxLineColumns: maxLineColumns()
        )
        requestRender()
    }

    public func requestRender() {
        requestRender(immediatePresentation: false)
    }

    private func requestRender(immediatePresentation: Bool) {
        refreshIntelligence()
        pendingCursorBlinkOnly = false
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

    private func requestCursorBlinkRender() {
        if !needsRender, renderer?.canRenderCursorBlinkOnly(for: controller.theme) == true {
            pendingCursorBlinkOnly = true
        } else {
            pendingCursorBlinkOnly = false
        }
        needsRender = true
        guard canRender else {
            displayLinkPacer?.pause()
            return
        }
        ensureDisplayLink()?.requestFrame()
    }

    public func reveal(point: TextPoint, in rope: Rope) {
        let lineCount = max(1, rope.lineCount)
        let clampedLine = max(0, min(lineCount - 1, point.line))
        let lineText = rope.line(at: clampedLine)
        let clampedCol = max(0, min(lineText.utf8.count, point.utf8Column))
        let targetPoint = TextPoint(line: clampedLine, utf8Column: clampedCol)
        let offset = rope.byteOffset(for: targetPoint)
        controller.document.selections = .caret(at: offset)
        let columns = maxLineColumns()
        syncBottomPadding(maxColumns: columns, lineCount: rope.lineCount)
        viewport.ensureVisible(
            point: targetPoint,
            in: rope,
            tabWidth: controller.document.tabWidth,
            maxLineColumns: columns
        )
        resetCursorBlink()
        onSelectionChanged?()
        requestRender()
    }

    public func reveal(line: Int, character: Int) {
        let rope = controller.document.rope
        let lineCount = max(1, rope.lineCount)
        let clampedLine = max(0, min(lineCount - 1, line))
        let lineText = rope.line(at: clampedLine)
        let targetUTF16 = max(0, character)
        var utf16Count = 0
        var utf8Offset = 0
        for scalar in lineText.unicodeScalars {
            if utf16Count >= targetUTF16 {
                break
            }
            utf16Count += scalar.utf16.count
            utf8Offset += scalar.utf8.count
        }
        reveal(point: TextPoint(line: clampedLine, utf8Column: utf8Offset), in: rope)
    }

    public func reveal(byteRange: Range<Int>, select: Bool = false) {
        let rope = controller.document.rope
        let lower = min(max(byteRange.lowerBound, 0), rope.byteCount)
        let upper = min(max(byteRange.upperBound, lower), rope.byteCount)
        let startPoint = rope.point(forByteOffset: lower)
        if select {
            controller.document.selections = SelectionSet(
                [Selection(anchor: lower, head: upper)],
                primaryIndex: 0
            )
            onSelectionChanged?()
        }
        let columns = maxLineColumns()
        syncBottomPadding(maxColumns: columns, lineCount: rope.lineCount)
        viewport.ensureVisible(
            point: startPoint,
            in: rope,
            tabWidth: controller.document.tabWidth,
            maxLineColumns: columns
        )
        requestRender()
    }

    public func primaryCaretViewRect() -> NSRect {
        let rope = controller.document.rope
        let head = min(max(controller.document.selections.primary.head, 0), rope.byteCount)
        let point = rope.point(forByteOffset: head)
        return caretViewRect(at: point, in: rope)
    }

    private func caretViewRect(at point: TextPoint, in rope: Rope) -> NSRect {
        let vpRect = viewport.screenRect(
            for: point,
            in: rope,
            tabWidth: controller.document.tabWidth
        )
        let y = isFlipped ? vpRect.y : bounds.height - (vpRect.y + vpRect.height)
        return NSRect(
            x: vpRect.x,
            y: y,
            width: max(2.0, vpRect.width),
            height: vpRect.height
        )
    }

    public func primaryCaretScreenRect() -> NSRect {
        let viewRect = primaryCaretViewRect()
        let windowRect = convert(viewRect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }

    public func zoomIn() {
        applyFontSize(controller.config.fontSize + 1.0)
    }

    public func zoomOut() {
        applyFontSize(controller.config.fontSize - 1.0)
    }

    public func resetZoom() {
        applyFontSize(defaultFontSize)
    }

    public func selectNextOccurrence() {
        unmarkText()
        controller.document.selectNextOccurrence()
        ensurePrimaryCaretVisible()
        resetCursorBlink()
        onSelectionChanged?()
        requestRender()
    }

    public func selectAllOccurrences() {
        unmarkText()
        controller.document.selectAllOccurrences()
        ensurePrimaryCaretVisible()
        resetCursorBlink()
        onSelectionChanged?()
        requestRender()
    }

    public func toggleLineComment() {
        unmarkText()
        let previousRope = controller.document.rope
        let prefix = controller.language.lineCommentPrefix ?? "//"
        controller.document.toggleLineComment(prefix: prefix)
        ensurePrimaryCaretVisible()
        resetCursorBlink()
        if controller.document.rope != previousRope {
            controller.notifyStateChanged()
            onTextEdited?()
        }
        onSelectionChanged?()
        requestRender()
    }

    public func moveSelectedLinesUp() {
        performLineEdit { $0.moveSelectedLinesUp() }
    }

    public func moveSelectedLinesDown() {
        performLineEdit { $0.moveSelectedLinesDown() }
    }

    public func duplicateSelectedLinesDown() {
        performLineEdit { $0.duplicateSelectedLinesDown() }
    }

    public func duplicateSelectionOrLine() {
        performLineEdit { $0.duplicateSelectionOrLine() }
    }

    public func deleteSelectedLines() {
        performLineEdit { $0.deleteSelectedLines() }
    }

    public func joinLines() {
        performLineEdit { $0.joinLines() }
    }

    public func indentSelectedLines() {
        performLineEdit { $0.indentSelectedLines(tabWidth: $0.tabWidth, insertSpaces: $0.insertSpaces) }
    }

    public func outdentSelectedLines() {
        performLineEdit { $0.outdentSelectedLines(tabWidth: $0.tabWidth) }
    }

    private func performLineEdit(_ edit: (inout TextDocument) -> Void) {
        unmarkText()
        let previousRope = controller.document.rope
        edit(&controller.document)
        ensurePrimaryCaretVisible()
        resetCursorBlink()
        if controller.document.rope != previousRope {
            controller.notifyStateChanged()
            onTextEdited?()
        }
        onSelectionChanged?()
        requestRender()
    }

    private func applyFontSize(_ size: Double) {
        let clamped = min(max(size, Self.minFontSize), Self.maxFontSize)
        guard clamped != controller.config.fontSize else { return }
        controller.config.fontSize = clamped
        rebuildMetrics(scale: currentBackingScale)
        controller.notifyStateChanged()
        requestRender()
    }

    private var currentBackingScale: CGFloat {
        window?.backingScaleFactor ?? viewport.metrics.backingScaleFactor
    }

    private func syncBackingScaleAndMetrics() {
        let scale = currentBackingScale
        metalLayer?.contentsScale = scale
        if scale != viewport.metrics.backingScaleFactor {
            rebuildMetrics(scale: scale)
        }
    }

    private func rebuildMetrics(scale: CGFloat) {
        let newMetrics = FontMetrics(config: controller.config, backingScaleFactor: scale)
        renderer?.updateMetrics(newMetrics)
        let rope = controller.document.rope
        let lineCount = rope.lineCount
        var updated = EditorViewport(
            viewportSize: bounds.size,
            scrollOffset: viewport.scrollOffset,
            metrics: newMetrics,
            showLineNumbers: controller.config.showLineNumbers,
            highlightCurrentLine: controller.config.highlightCurrentLine,
            bottomPadding: bottomContentInset,
            wordWrap: wordWrapOverride ?? controller.config.wordWrap,
            wordWrapColumn: controller.config.wordWrapColumn
        )
        updated.inlayHints = viewport.inlayHints
        viewport = updated
        let columns = maxLineColumns()
        syncBottomPadding(maxColumns: columns, lineCount: lineCount)
        viewport.scrollOffset = viewport.clampedScrollOffset(
            viewport.scrollOffset,
            in: rope,
            tabWidth: controller.document.tabWidth,
            maxLineColumns: columns
        )
    }

    private func updateDrawableSize() {
        viewport.viewportSize = bounds.size
        let rope = controller.document.rope
        let lineCount = rope.lineCount
        let columns = maxLineColumns()
        syncBottomPadding(maxColumns: columns, lineCount: lineCount)
        viewport.scrollOffset = viewport.clampedScrollOffset(
            viewport.scrollOffset,
            in: rope,
            tabWidth: controller.document.tabWidth,
            maxLineColumns: columns
        )

        guard let metalLayer else { return }
        let scale = currentBackingScale
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(
            width: max(1.0, round(bounds.width * scale)),
            height: max(1.0, round(bounds.height * scale))
        )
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
        render(to: drawable, presentationTimestamp: nil)
        return true
    }

    private func render(to drawable: CAMetalDrawable, presentationTimestamp: CFTimeInterval?) {
        guard let renderer else {
            return
        }
        let cursorBlinkOnly = pendingCursorBlinkOnly
        pendingCursorBlinkOnly = false
        needsRender = false
        preferImmediatePresentation = false

        if cursorBlinkOnly,
           renderer.renderCursorBlinkOnly(
               cursorVisible: cursorVisible,
               viewportSize: viewport.viewportSize,
               theme: controller.theme,
               to: drawable,
               presentationTimestamp: presentationTimestamp
           )
        {
            renderedFrameCount += 1
            return
        }

        updateScrollbars()

        let visibleRange = viewport.visibleWrappedLines(
            in: controller.document.rope,
            tabWidth: controller.document.tabWidth
        ).lines
        let syntaxTokens = highlighter.tokens(
            forVisibleLines: visibleRange,
            in: controller.document.rope,
            language: controller.language
        )
        let primaryCaretByteOffset = min(
            max(controller.document.selections.primary.head, 0),
            controller.document.rope.byteCount
        )
        let bracketMatch = BracketMatcher.findMatchingBrackets(
            in: controller.document.rope,
            caretByteOffset: primaryCaretByteOffset
        )

        renderer.render(
            document: controller.document,
            viewport: viewport,
            theme: controller.theme,
            cursorVisible: cursorVisible,
            syntaxTokens: syntaxTokens,
            semanticTokens: semanticTokens,
            diagnosticIndex: diagnosticIndex,
            gitLineStatuses: gitLineStatuses,
            searchMatchRanges: searchMatchRanges,
            activeSearchMatchRange: activeSearchMatchRange,
            bracketMatch: bracketMatch,
            fontLigatures: controller.config.fontLigatures,
            syntaxFontStyles: controller.config.syntaxFontStyles,
            showInlineDiagnostics: controller.config.showInlineDiagnostics,
            showIndentGuides: controller.config.showIndentGuides,
            renderWhitespace: controller.config.renderWhitespace,
            rulerColumn: controller.config.rulerColumn,
            to: drawable,
            presentationTimestamp: presentationTimestamp
        )
        renderedFrameCount += 1
    }

    private func startBlinkTimer() {
        stopBlinkTimer()
        guard canBlinkCursor else { return }
        let timer = Timer(timeInterval: Self.cursorBlinkInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.isFocusedInWindow else {
                    self.stopBlinkTimer()
                    self.cursorVisible = false
                    self.requestRender()
                    return
                }
                guard self.canBlinkCursor else {
                    self.stopBlinkTimer()
                    self.displayLinkPacer?.pause()
                    return
                }
                self.cursorVisible.toggle()
                self.requestCursorBlinkRender()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        blinkTimer = timer
    }

    private func stopBlinkTimer() {
        blinkTimer?.invalidate()
        blinkTimer = nil
    }

    private func resetCursorBlink(assumingFocused: Bool = false) {
        guard assumingFocused || isFocusedInWindow else {
            stopBlinkTimer()
            cursorVisible = false
            return
        }
        cursorVisible = true
        if canBlinkCursor {
            startBlinkTimer()
        } else {
            stopBlinkTimer()
        }
    }

    private func ensurePrimaryCaretVisible() {
        let rope = controller.document.rope
        let head = controller.document.selections.primary.head
        let point = rope.point(forByteOffset: min(max(head, 0), rope.byteCount))
        let columns = maxLineColumns()
        syncBottomPadding(maxColumns: columns, lineCount: rope.lineCount)
        viewport.ensureVisible(
            point: point,
            in: rope,
            tabWidth: controller.document.tabWidth,
            maxLineColumns: columns
        )
    }

    private func syncBottomPadding(maxColumns: Int? = nil, lineCount: Int? = nil) {
        let resolvedLineCount = lineCount ?? controller.document.rope.lineCount
        let resolvedMaxColumns = maxColumns ?? maxLineColumns()
        let hasHorizontalScroll = viewport.maxScrollX(
            maxLineColumns: resolvedMaxColumns,
            lineCount: resolvedLineCount
        ) > 0
        let scrollerClearance = hasHorizontalScroll
            ? NSScroller.scrollerWidth(for: .small, scrollerStyle: .overlay)
            : 0
        viewport.bottomPadding = bottomContentInset + scrollerClearance
    }

    private func maxLineColumns() -> Int {
        let rope = controller.document.rope
        let tabWidth = controller.document.tabWidth
        let metrics = viewport.metrics
        let measurer: RopeLineWidthMeasurer
        if let cache = widthCache, cache.metrics == metrics, cache.tabWidth == tabWidth {
            if cache.rope.sharesStorage(with: rope) { return cache.columns }
            measurer = cache.measurer
        } else {
            let viewport = viewport
            measurer = RopeLineWidthMeasurer { viewport.visualColumn(in: $0, tabWidth: tabWidth) }
        }
        let columns = measurer.maximum(in: rope)
        widthCache = (rope, metrics, tabWidth, measurer, columns)
        return columns
    }

    private func scrollbarLimits() -> CGPoint {
        let rope = controller.document.rope
        let lineCount = rope.lineCount
        let columns = maxLineColumns()
        syncBottomPadding(maxColumns: columns, lineCount: lineCount)
        return CGPoint(
            x: viewport.maxScrollX(maxLineColumns: columns, lineCount: lineCount),
            y: viewport.maxScrollY(in: rope, tabWidth: controller.document.tabWidth)
        )
    }

    private func updateScrollbars() {
        let limits = scrollbarLimits()
        let thickness = NSScroller.scrollerWidth(for: .small, scrollerStyle: .overlay)
        let cornerWidth = limits.y > 0 ? thickness : 0
        let cornerHeight = limits.x > 0 ? thickness : 0
        let textOrigin = viewport.textAreaOriginX(lineCount: controller.document.rope.lineCount)
        verticalScroller.frame = NSRect(
            x: bounds.maxX - thickness, y: bounds.minY + cornerHeight,
            width: thickness, height: max(0, bounds.height - cornerHeight)
        )
        horizontalScroller.frame = NSRect(
            x: bounds.minX + textOrigin, y: bounds.minY,
            width: max(0, bounds.width - textOrigin - cornerWidth), height: thickness
        )
        for (scroller, offset, limit, visibleExtent) in [
            (verticalScroller, viewport.scrollOffset.y, limits.y, bounds.height),
            (horizontalScroller, viewport.scrollOffset.x, limits.x, max(0, bounds.width - textOrigin)),
        ] {
            let hidden = limit <= 0 || visibleExtent <= 0
            scroller.isHidden = hidden
            scroller.isEnabled = !hidden
            guard !hidden else { continue }
            scroller.knobStyle = controller.theme.isDark ? .light : .dark
            scroller.knobProportion = visibleExtent / (visibleExtent + limit)
            scroller.doubleValue = min(max(offset / limit, 0), 1)
        }
    }

    @objc private func scrollbarDidMove(_ sender: NSScroller) {
        let limits = scrollbarLimits()
        if sender === verticalScroller {
            viewport.scrollOffset.y = sender.doubleValue * limits.y
        } else {
            viewport.scrollOffset.x = sender.doubleValue * limits.x
        }
        requestRender()
    }

    // AppKit uses a bottom-left origin; EditorViewport uses a top-left origin.
    private func viewportPoint(fromWindowPoint windowPoint: NSPoint) -> CGPoint {
        let local = convert(windowPoint, from: nil)
        return CGPoint(x: local.x, y: bounds.height - local.y)
    }

    var onGitHunkClick: ((Int) -> Void)?

    func gitHunkAnchor(for line: Int) -> NSRect? {
        let rope = controller.document.rope
        let lineCount = rope.lineCount
        guard (0..<lineCount).contains(line) else { return nil }
        let visualRow = viewport.visualRowStart(forLine: line, in: rope, tabWidth: controller.document.tabWidth)
        let row = viewport.screenRect(forLine: visualRow, columnRange: 0..<1, lineCount: lineCount)
        let gutter = viewport.gutterWidth(lineCount: lineCount)
        let rect = NSRect(x: max(0, gutter - 4), y: bounds.height - row.y - row.height, width: 4, height: row.height)
        return bounds.intersects(rect) ? rect : nil
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        unmarkText()
        preferredWrappedVisualColumn = nil

        let vpPoint = viewportPoint(fromWindowPoint: event.locationInWindow)
        let rope = controller.document.rope
        let textPoint = viewport.textPoint(at: vpPoint, in: rope, tabWidth: controller.document.tabWidth)
        if viewport.showLineNumbers, gitLineStatuses[textPoint.line] != nil,
           let anchor = gitHunkAnchor(for: textPoint.line),
           anchor.insetBy(dx: -3, dy: 0).contains(convert(event.locationInWindow, from: nil)),
           let onGitHunkClick {
            onGitHunkClick(textPoint.line)
            return
        }
        let offset = rope.byteOffset(for: textPoint)

        if event.modifierFlags.contains(.option) {
            controller.document.selections = controller.document.selections.adding(.caret(at: offset))
            dragAnchorOffset = offset
            isOptionDrag = true
        } else if event.clickCount >= 3 {
            let range = rope.lineByteRange(at: textPoint.line)
            controller.document.selections = SelectionSet([Selection(anchor: range.lowerBound, head: range.upperBound)], primaryIndex: 0)
            dragAnchorOffset = nil
            isOptionDrag = false
        } else if event.clickCount == 2 {
            let wordRange = wordByteRange(at: offset, in: rope)
            controller.document.selections = SelectionSet([Selection(anchor: wordRange.lowerBound, head: wordRange.upperBound)], primaryIndex: 0)
            dragAnchorOffset = nil
            isOptionDrag = false
        } else if event.modifierFlags.contains(.shift) {
            let anchor = controller.document.selections.primary.anchor
            controller.document.selections = SelectionSet([Selection(anchor: anchor, head: offset)], primaryIndex: 0)
            dragAnchorOffset = anchor
            isOptionDrag = false
        } else {
            controller.document.selections = .caret(at: offset)
            dragAnchorOffset = offset
            isOptionDrag = false
        }

        resetCursorBlink()
        onSelectionChanged?()
        requestRender()

        if event.modifierFlags.contains(.command) && event.clickCount == 1 {
            onRequestDefinition?()
        } else if event.clickCount == 1,
                  !event.modifierFlags.contains(.option),
                  !event.modifierFlags.contains(.shift),
                  let rect = inlineDiagnosticRect(forLine: textPoint.line),
                  rect.contains(convert(event.locationInWindow, from: nil))
        {
            onInspectLineDiagnostics?(textPoint.line)
        }
    }

    public func diagnostics(onLine line: Int) -> [LSPDiagnostic] {
        diagnosticIndex.starting(on: line)
            .sorted { lhs, rhs in
                let lhsRank = (lhs.severity ?? .warning).rawValue
                let rhsRank = (rhs.severity ?? .warning).rawValue
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
                return lhs.range.start.character < rhs.range.start.character
            }
    }

    public func inlineDiagnosticRect(forLine line: Int) -> NSRect? {
        guard controller.config.showInlineDiagnostics else { return nil }
        let rope = controller.document.rope
        guard (0..<rope.lineCount).contains(line) else { return nil }
        let lineDiagnostics = diagnosticIndex.starting(on: line)
        guard !lineDiagnostics.isEmpty else { return nil }

        let segments = viewport.wrappedSegments(forLine: line, in: rope, tabWidth: controller.document.tabWidth)
        let baseRow = viewport.visualRowStart(forLine: line, in: rope, tabWidth: controller.document.tabWidth)
        let lastSegment = segments.last
        let visualLine = baseRow + (lastSegment?.rowIndexInLine ?? 0)
        let lineColumns = lastSegment.map { max(0, $0.endVisualColumn - $0.startVisualColumn) } ?? viewport.visualColumn(
            at: TextPoint(line: line, utf8Column: rope.line(at: line).utf8.count),
            in: rope, tabWidth: controller.document.tabWidth
        )
        guard let layout = FrameInstanceBuilder.inlineDiagnosticLayout(
            for: lineDiagnostics,
            line: visualLine,
            lineColumns: lineColumns,
            lineCount: rope.lineCount,
            viewport: viewport
        ) else {
            return nil
        }

        let lineHeight = viewport.metrics.lineHeightPoints
        let topY = viewport.topPadding + CGFloat(visualLine) * lineHeight - viewport.scrollOffset.y
        let viewY = bounds.height - topY - lineHeight
        return NSRect(x: layout.pillRect.x, y: viewY, width: layout.pillRect.width, height: lineHeight)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let anchor = dragAnchorOffset else { return }

        let vpPoint = viewportPoint(fromWindowPoint: event.locationInWindow)
        let rope = controller.document.rope
        let textPoint = viewport.textPoint(at: vpPoint, in: rope, tabWidth: controller.document.tabWidth)
        let offset = rope.byteOffset(for: textPoint)

        if isOptionDrag {
            var list = controller.document.selections.selections
            let primaryIndex = controller.document.selections.primaryIndex
            list[primaryIndex] = Selection(anchor: anchor, head: offset)
            controller.document.selections = SelectionSet(list, primaryIndex: primaryIndex)
        } else {
            controller.document.selections = SelectionSet([Selection(anchor: anchor, head: offset)], primaryIndex: 0)
        }

        ensurePrimaryCaretVisible()
        resetCursorBlink()
        onSelectionChanged?()
        requestRender()
    }

    public override func mouseUp(with event: NSEvent) {
        dragAnchorOffset = nil
        isOptionDrag = false
    }

    public override func scrollWheel(with event: NSEvent) {
        let deltaX: CGFloat
        let deltaY: CGFloat
        if event.hasPreciseScrollingDeltas {
            deltaX = -event.scrollingDeltaX
            deltaY = -event.scrollingDeltaY
        } else {
            deltaX = -event.scrollingDeltaX * viewport.metrics.cellWidthPoints * 3.0
            deltaY = -event.scrollingDeltaY * viewport.metrics.lineHeightPoints * 3.0
        }

        let target = CGPoint(
            x: viewport.scrollOffset.x + deltaX,
            y: viewport.scrollOffset.y + deltaY
        )
        let clamped = viewport.clampedScrollOffset(
            target,
            in: controller.document.rope,
            tabWidth: controller.document.tabWidth,
            maxLineColumns: maxLineColumns()
        )
        guard clamped != viewport.scrollOffset else { return }
        viewport.scrollOffset = clamped
        requestRender()
    }

    public override func keyDown(with event: NSEvent) {
        if let onKeyEventInterceptor, onKeyEventInterceptor(event) {
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .control && event.charactersIgnoringModifiers == " " {
            onRequestCompletion?()
            return
        }
        if flags.subtracting(.function).isEmpty,
           let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first
        {
            if Int(scalar.value) == NSF1FunctionKey {
                onRequestHover?()
                return
            }
            if Int(scalar.value) == NSF12FunctionKey {
                onRequestDefinition?()
                return
            }
        }
        if let key = event.charactersIgnoringModifiers?.lowercased(),
           handleLineEditingShortcut(key, flags: flags.subtracting([.numericPad, .function]))
        {
            return
        }

        resetCursorBlink()
        interpretKeyEvents([event])
    }

    private func handleLineEditingShortcut(_ key: String, flags: NSEvent.ModifierFlags) -> Bool {
        let up = UnicodeScalar(NSUpArrowFunctionKey).map(String.init)
        let down = UnicodeScalar(NSDownArrowFunctionKey).map(String.init)
        let command: (id: String, action: () -> Void)
        switch (flags, key) {
        case (.option, _) where key == up:
            command = ("editor.moveLineUp", moveSelectedLinesUp)
        case (.option, _) where key == down:
            command = ("editor.moveLineDown", moveSelectedLinesDown)
        case ([.option, .shift], _) where key == down:
            command = ("edit.duplicateLineDown", duplicateSelectedLinesDown)
        case ([.command, .shift], "d"):
            command = ("editor.duplicateLine", duplicateSelectionOrLine)
        case ([.command, .shift], "k"):
            command = ("editor.deleteLine", deleteSelectedLines)
        case (.control, "j"):
            command = ("editor.joinLines", joinLines)
        case (.command, "]"):
            command = ("editor.indentLines", indentSelectedLines)
        case (.command, "["):
            command = ("editor.outdentLines", outdentSelectedLines)
        default:
            return false
        }

        if let descriptor = commandRegistry?.command(withID: command.id),
           descriptor.activeBinding != descriptor.defaultBinding
        {
            return false
        }
        command.action()
        return true
    }

    @objc public func copy(_ sender: Any?) {
        let rope = controller.document.rope
        let active = controller.document.selections.clamped(to: rope.byteCount).selections
        let nonEmpty = active.filter { !$0.isCaret }
        guard !nonEmpty.isEmpty else { return }

        let joined = nonEmpty.map { rope.slice(byteRange: $0.range) }.joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(joined, forType: .string)
    }

    @objc public func cut(_ sender: Any?) {
        let active = controller.document.selections.clamped(to: controller.document.rope.byteCount).selections
        guard active.contains(where: { !$0.isCaret }) else { return }

        copy(sender)
        controller.document.insertText("", timestampNanoseconds: DispatchTime.now().uptimeNanoseconds)
        ensurePrimaryCaretVisible()
        resetCursorBlink()
        controller.notifyStateChanged()
        onTextEdited?()
        onSelectionChanged?()
        requestRender()
    }

    @objc public func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            return
        }
        unmarkText()

        let now = DispatchTime.now().uptimeNanoseconds
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let selectionCount = controller.document.selections.selections.count

        if selectionCount > 1 && lines.count == selectionCount {
            let clamped = controller.document.selections.clamped(to: controller.document.rope.byteCount)
            var updatedCarets: [Selection] = []
            updatedCarets.reserveCapacity(selectionCount)
            var delta = 0
            for (index, selection) in clamped.selections.enumerated() {
                let shiftedRange = (selection.start + delta)..<(selection.end + delta)
                let replacement = lines[index]
                controller.document.selections = SelectionSet([Selection(anchor: shiftedRange.lowerBound, head: shiftedRange.upperBound)], primaryIndex: 0)
                controller.document.insertText(replacement, timestampNanoseconds: now)
                let newOffset = shiftedRange.lowerBound + replacement.utf8.count
                updatedCarets.append(.caret(at: newOffset))
                delta += replacement.utf8.count - selection.range.count
            }
            controller.document.selections = SelectionSet(updatedCarets, primaryIndex: clamped.primaryIndex)
        } else {
            controller.document.insertText(text, timestampNanoseconds: now)
        }

        ensurePrimaryCaretVisible()
        resetCursorBlink()
        controller.notifyStateChanged()
        onTextEdited?()
        onSelectionChanged?()
        requestRender()
    }

    public override func selectAll(_ sender: Any?) {
        unmarkText()
        controller.document.selectAll()
        resetCursorBlink()
        onSelectionChanged?()
        requestRender()
    }

    public override func doCommand(by selector: Selector) {
        let now = DispatchTime.now().uptimeNanoseconds
        var didMutateDocument = false
        var handled = true

        switch selector {
        case #selector(NSResponder.moveLeft(_:)):
            controller.document.moveLeft(extendingSelection: false)
        case #selector(NSResponder.moveLeftAndModifySelection(_:)):
            controller.document.moveLeft(extendingSelection: true)
        case #selector(NSResponder.moveRight(_:)):
            controller.document.moveRight(extendingSelection: false)
        case #selector(NSResponder.moveRightAndModifySelection(_:)):
            controller.document.moveRight(extendingSelection: true)
        case #selector(NSResponder.moveWordLeft(_:)):
            controller.document.moveWordLeft(extendSelection: false)
        case #selector(NSResponder.moveWordLeftAndModifySelection(_:)):
            controller.document.moveWordLeft(extendSelection: true)
        case #selector(NSResponder.moveWordRight(_:)):
            controller.document.moveWordRight(extendSelection: false)
        case #selector(NSResponder.moveWordRightAndModifySelection(_:)):
            controller.document.moveWordRight(extendSelection: true)
        case #selector(NSResponder.moveUp(_:)):
            if viewport.isSoftWrapEnabled {
                moveSelectionsVertically(direction: -1, extendingSelection: false)
            } else {
                preferredWrappedVisualColumn = nil
                controller.document.moveUp(extendingSelection: false)
            }
        case #selector(NSResponder.moveUpAndModifySelection(_:)):
            if viewport.isSoftWrapEnabled {
                moveSelectionsVertically(direction: -1, extendingSelection: true)
            } else {
                preferredWrappedVisualColumn = nil
                controller.document.moveUp(extendingSelection: true)
            }
        case #selector(NSResponder.moveDown(_:)):
            if viewport.isSoftWrapEnabled {
                moveSelectionsVertically(direction: 1, extendingSelection: false)
            } else {
                preferredWrappedVisualColumn = nil
                controller.document.moveDown(extendingSelection: false)
            }
        case #selector(NSResponder.moveDownAndModifySelection(_:)):
            if viewport.isSoftWrapEnabled {
                moveSelectionsVertically(direction: 1, extendingSelection: true)
            } else {
                preferredWrappedVisualColumn = nil
                controller.document.moveDown(extendingSelection: true)
            }
        case #selector(NSResponder.moveToBeginningOfLine(_:)),
            #selector(NSResponder.moveToLeftEndOfLine(_:)),
            #selector(NSResponder.moveToBeginningOfParagraph(_:)):
            controller.document.moveToLineStart(extendingSelection: false)
        case #selector(NSResponder.moveToBeginningOfLineAndModifySelection(_:)),
            #selector(NSResponder.moveToLeftEndOfLineAndModifySelection(_:)),
            #selector(NSResponder.moveToBeginningOfParagraphAndModifySelection(_:)):
            controller.document.moveToLineStart(extendingSelection: true)
        case #selector(NSResponder.moveToEndOfLine(_:)),
            #selector(NSResponder.moveToRightEndOfLine(_:)),
            #selector(NSResponder.moveToEndOfParagraph(_:)):
            controller.document.moveToLineEnd(extendingSelection: false)
        case #selector(NSResponder.moveToEndOfLineAndModifySelection(_:)),
            #selector(NSResponder.moveToRightEndOfLineAndModifySelection(_:)),
            #selector(NSResponder.moveToEndOfParagraphAndModifySelection(_:)):
            controller.document.moveToLineEnd(extendingSelection: true)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)):
            controller.document.moveToDocumentStart(extendingSelection: false)
        case #selector(NSResponder.moveToBeginningOfDocumentAndModifySelection(_:)):
            controller.document.moveToDocumentStart(extendingSelection: true)
        case #selector(NSResponder.moveToEndOfDocument(_:)):
            controller.document.moveToDocumentEnd(extendingSelection: false)
        case #selector(NSResponder.moveToEndOfDocumentAndModifySelection(_:)):
            controller.document.moveToDocumentEnd(extendingSelection: true)
        case #selector(NSResponder.insertNewline(_:)),
            #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            controller.document.insertNewline(timestampNanoseconds: now)
            didMutateDocument = true
        case #selector(NSResponder.insertTab(_:)),
            #selector(NSResponder.insertTabIgnoringFieldEditor(_:)):
            if controller.document.hasMultilineSelection {
                indentSelectedLines()
                return
            }
            controller.document.insertTab(timestampNanoseconds: now)
            didMutateDocument = true
        case #selector(NSResponder.insertBacktab(_:)):
            outdentSelectedLines()
            return
        case #selector(NSResponder.deleteBackward(_:)):
            if !tryDeleteMatchedBracketPair(timestampNanoseconds: now) {
                controller.document.deleteBackward(timestampNanoseconds: now)
            }
            didMutateDocument = true
        case #selector(NSResponder.deleteForward(_:)):
            controller.document.deleteForward(timestampNanoseconds: now)
            didMutateDocument = true
        case #selector(NSResponder.deleteWordBackward(_:)):
            controller.document.deleteWordBackward(timestampNanoseconds: now)
            didMutateDocument = true
        case #selector(NSResponder.deleteWordForward(_:)):
            controller.document.deleteWordForward(timestampNanoseconds: now)
            didMutateDocument = true
        case #selector(NSResponder.selectAll(_:)):
            controller.document.selectAll()
        case #selector(NSResponder.cancelOperation(_:)):
            let primaryHead = controller.document.selections.primary.head
            controller.document.selections = .caret(at: primaryHead)
        case #selector(NSResponder.pageUp(_:)):
            preferredWrappedVisualColumn = nil
            let target = CGPoint(x: viewport.scrollOffset.x, y: viewport.scrollOffset.y - viewport.viewportSize.height)
            viewport.scrollOffset = viewport.clampedScrollOffset(
                target,
                in: controller.document.rope,
                tabWidth: controller.document.tabWidth,
                maxLineColumns: maxLineColumns()
            )
            requestRender()
            return
        case #selector(NSResponder.pageDown(_:)):
            preferredWrappedVisualColumn = nil
            let target = CGPoint(x: viewport.scrollOffset.x, y: viewport.scrollOffset.y + viewport.viewportSize.height)
            viewport.scrollOffset = viewport.clampedScrollOffset(
                target,
                in: controller.document.rope,
                tabWidth: controller.document.tabWidth,
                maxLineColumns: maxLineColumns()
            )
            requestRender()
            return
        default:
            handled = false
        }

        if handled {
            let isVerticalMove = selector == #selector(NSResponder.moveUp(_:))
                || selector == #selector(NSResponder.moveUpAndModifySelection(_:))
                || selector == #selector(NSResponder.moveDown(_:))
                || selector == #selector(NSResponder.moveDownAndModifySelection(_:))
            if !isVerticalMove {
                preferredWrappedVisualColumn = nil
            }
            ensurePrimaryCaretVisible()
            resetCursorBlink()
            if didMutateDocument {
                controller.notifyStateChanged()
                onTextEdited?()
            }
            onSelectionChanged?()
            requestRender(immediatePresentation: didMutateDocument)
        } else {
            super.doCommand(by: selector)
        }
    }

    private func moveSelectionsVertically(direction: Int, extendingSelection: Bool) {
        let rope = controller.document.rope
        let tabWidth = controller.document.tabWidth
        let clamped = controller.document.selections.clamped(to: rope.byteCount)
        var updated: [Selection] = []
        updated.reserveCapacity(clamped.selections.count)
        var nextPreferredColumn = preferredWrappedVisualColumn

        for (index, selection) in clamped.selections.enumerated() {
            let headPoint = rope.point(forByteOffset: selection.head)
            let preferred = index == clamped.primaryIndex ? preferredWrappedVisualColumn : nil
            let moved = viewport.moveVertically(
                from: headPoint,
                direction: direction,
                preferredVisualColumn: preferred,
                in: rope,
                tabWidth: tabWidth
            )
            if index == clamped.primaryIndex {
                nextPreferredColumn = moved.visualColumn
            }
            let nextHead = rope.byteOffset(for: moved.point)
            if extendingSelection {
                updated.append(Selection(anchor: selection.anchor, head: nextHead))
            } else {
                updated.append(.caret(at: nextHead))
            }
        }
        preferredWrappedVisualColumn = nextPreferredColumn
        controller.document.selections = SelectionSet(updated, primaryIndex: clamped.primaryIndex)
    }

    public func insertText(_ string: Any, replacementRange: NSRange) {
        preferredWrappedVisualColumn = nil
        let text: String
        if let plain = string as? String {
            text = plain
        } else if let attributed = string as? NSAttributedString {
            text = attributed.string
        } else {
            return
        }

        applyReplacementRangeIfNeeded(replacementRange)
        clearMarkedRange()

        let now = DispatchTime.now().uptimeNanoseconds
        if controller.config.autoCloseBrackets, text.count == 1, let typedChar = text.first {
            // Check overtype skip before auto-close so symmetric quotes (" and ') advance past existing closers.
            if trySkipClosingDelimiter(typedChar) {
                ensurePrimaryCaretVisible()
                resetCursorBlink()
                onSelectionChanged?()
                onSignatureInput?(text)
                requestRender(immediatePresentation: true)
                return
            }
            if tryAutoCloseOpeningDelimiter(typedChar, timestampNanoseconds: now) {
                ensurePrimaryCaretVisible()
                resetCursorBlink()
                controller.notifyStateChanged()
                onTextEdited?()
                onSelectionChanged?()
                onSignatureInput?(text)
                requestRender(immediatePresentation: true)
                return
            }
        }

        controller.document.insertText(text, timestampNanoseconds: now)
        ensurePrimaryCaretVisible()
        resetCursorBlink()
        controller.notifyStateChanged()
        onTextEdited?()
        onSelectionChanged?()
        requestRender(immediatePresentation: true)

        onSignatureInput?(text)
        if text == "." {
            onRequestCompletion?()
        } else if text == ":" {
            let head = controller.document.selections.primary.head
            if head >= 2, controller.document.rope.slice(byteRange: (head - 2)..<head) == "::" {
                onRequestCompletion?()
            }
        }
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text: String
        if let plain = string as? String {
            text = plain
        } else if let attributed = string as? NSAttributedString {
            text = attributed.string
        } else {
            return
        }

        applyReplacementRangeIfNeeded(replacementRange)
        let startByteOffset = controller.document.selections.primary.start
        controller.document.insertText(text, timestampNanoseconds: DispatchTime.now().uptimeNanoseconds)

        if text.isEmpty {
            clearMarkedRange()
        } else {
            let endByteOffset = startByteOffset + text.utf8.count
            markedTextByteRange = startByteOffset..<endByteOffset
            let rope = controller.document.rope
            let utf16Start = rope.utf16Offset(forByteOffset: startByteOffset)
            let utf16End = rope.utf16Offset(forByteOffset: endByteOffset)
            markedRangeUTF16 = NSRange(location: utf16Start, length: utf16End - utf16Start)

            if selectedRange.location != NSNotFound {
                let selStartUTF16 = min(utf16End, utf16Start + selectedRange.location)
                let selEndUTF16 = min(utf16End, selStartUTF16 + selectedRange.length)
                let selStartByte = rope.byteOffset(forUTF16Offset: selStartUTF16)
                let selEndByte = rope.byteOffset(forUTF16Offset: selEndUTF16)
                controller.document.selections = SelectionSet([Selection(anchor: selStartByte, head: selEndByte)], primaryIndex: 0)
            }
        }

        ensurePrimaryCaretVisible()
        resetCursorBlink()
        controller.notifyStateChanged()
        onTextEdited?()
        onSelectionChanged?()
        requestRender()
    }

    public func unmarkText() {
        clearMarkedRange()
    }

    public func selectedRange() -> NSRange {
        let rope = controller.document.rope
        let primary = controller.document.selections.primary.clamped(to: rope.byteCount)
        let start = rope.utf16Offset(forByteOffset: primary.start)
        let end = rope.utf16Offset(forByteOffset: primary.end)
        return NSRange(location: start, length: end - start)
    }

    public func markedRange() -> NSRange {
        markedRangeUTF16
    }

    public func hasMarkedText() -> Bool {
        markedTextByteRange != nil
    }

    public func attributedSubstring(
        forProposedRange range: NSRange,
        actualRange: NSRangePointer?
    ) -> NSAttributedString? {
        let rope = controller.document.rope
        let totalUTF16 = rope.utf16Count
        guard range.location != NSNotFound, range.location <= totalUTF16 else {
            return nil
        }

        let startUTF16 = max(0, range.location)
        let endUTF16 = min(totalUTF16, startUTF16 + max(0, range.length))
        actualRange?.pointee = NSRange(location: startUTF16, length: endUTF16 - startUTF16)

        let startByte = rope.byteOffset(forUTF16Offset: startUTF16)
        let endByte = rope.byteOffset(forUTF16Offset: endUTF16)
        return NSAttributedString(string: rope.slice(byteRange: startByte..<endByte))
    }

    public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    public func firstRect(
        forCharacterRange range: NSRange,
        actualRange: NSRangePointer?
    ) -> NSRect {
        let rope = controller.document.rope
        let clampedLocation = min(max(0, range.location == NSNotFound ? 0 : range.location), rope.utf16Count)
        actualRange?.pointee = NSRange(location: clampedLocation, length: 0)

        let byteOffset = rope.byteOffset(forUTF16Offset: clampedLocation)
        let point = rope.point(forByteOffset: byteOffset)
        let viewRect = caretViewRect(at: point, in: rope)
        let windowRect = convert(viewRect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }

    public func characterIndex(for point: NSPoint) -> Int {
        guard let window else { return 0 }
        let windowPoint = window.convertPoint(fromScreen: point)
        let vpPoint = viewportPoint(fromWindowPoint: windowPoint)
        let rope = controller.document.rope
        let textPoint = viewport.textPoint(at: vpPoint, in: rope, tabWidth: controller.document.tabWidth)
        let byteOffset = rope.byteOffset(for: textPoint)
        return rope.utf16Offset(forByteOffset: byteOffset)
    }

    private func applyReplacementRangeIfNeeded(_ replacementRange: NSRange) {
        let rope = controller.document.rope
        if replacementRange.location != NSNotFound {
            let startUTF16 = min(max(0, replacementRange.location), rope.utf16Count)
            let endUTF16 = min(rope.utf16Count, startUTF16 + max(0, replacementRange.length))
            let startByte = rope.byteOffset(forUTF16Offset: startUTF16)
            let endByte = rope.byteOffset(forUTF16Offset: endUTF16)
            controller.document.selections = SelectionSet([Selection(anchor: startByte, head: endByte)], primaryIndex: 0)
        } else if let marked = markedTextByteRange {
            let clampedStart = min(max(0, marked.lowerBound), rope.byteCount)
            let clampedEnd = min(max(clampedStart, marked.upperBound), rope.byteCount)
            controller.document.selections = SelectionSet([Selection(anchor: clampedStart, head: clampedEnd)], primaryIndex: 0)
        }
    }

    private func clearMarkedRange() {
        markedTextByteRange = nil
        markedRangeUTF16 = NSRange(location: NSNotFound, length: 0)
    }

    private func wordByteRange(at offset: Int, in rope: Rope) -> Range<Int> {
        let point = rope.point(forByteOffset: offset)
        let lineRange = rope.lineByteRange(at: point.line)
        let lineText = rope.line(at: point.line)
        let scalars = Array(lineText.unicodeScalars)
        guard !scalars.isEmpty else {
            return offset..<offset
        }

        var byteOffsets: [Int] = []
        byteOffsets.reserveCapacity(scalars.count + 1)
        var running = lineRange.lowerBound
        for scalar in scalars {
            byteOffsets.append(running)
            running += scalar.utf8.count
        }
        byteOffsets.append(running)

        var scalarIndex = 0
        while scalarIndex < scalars.count && byteOffsets[scalarIndex + 1] <= offset {
            scalarIndex += 1
        }
        if scalarIndex >= scalars.count {
            scalarIndex = scalars.count - 1
        }

        let targetIsWord = Self.isWordScalar(scalars[scalarIndex])
        var startIndex = scalarIndex
        while startIndex > 0 && Self.isWordScalar(scalars[startIndex - 1]) == targetIsWord {
            startIndex -= 1
        }
        var endIndex = scalarIndex + 1
        while endIndex < scalars.count && Self.isWordScalar(scalars[endIndex]) == targetIsWord {
            endIndex += 1
        }
        return byteOffsets[startIndex]..<byteOffsets[endIndex]
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || CharacterSet.alphanumerics.contains(scalar)
    }

    private func trySkipClosingDelimiter(_ typedChar: Character) -> Bool {
        guard BracketMatcher.isClosingDelimiter(typedChar) else {
            return false
        }
        if typedChar == "'" && !controller.language.autoClosesSingleQuote {
            return false
        }
        let rope = controller.document.rope
        let active = controller.document.selections.clamped(to: rope.byteCount)
        guard active.selections.allSatisfy(\.isCaret) else {
            return false
        }
        let canSkip = active.selections.allSatisfy { selection in
            guard let next = scalarAfter(selection.start, in: rope) else {
                return false
            }
            return Character(next.scalar) == typedChar
        }
        guard canSkip else {
            return false
        }
        controller.document.moveRight(extendingSelection: false)
        return true
    }

    private func tryAutoCloseOpeningDelimiter(
        _ typedChar: Character,
        timestampNanoseconds now: UInt64
    ) -> Bool {
        if typedChar == "'" && !controller.language.autoClosesSingleQuote {
            return false
        }
        guard let closingChar = BracketMatcher.closingPair(for: typedChar) else {
            return false
        }
        let rope = controller.document.rope
        let active = controller.document.selections.clamped(to: rope.byteCount)
        let openString = String(typedChar)
        let closeString = String(closingChar)
        let openBytes = openString.utf8.count
        let closeBytes = closeString.utf8.count

        if active.selections.contains(where: { !$0.isCaret }) {
            if active.selections.count == 1 {
                let selection = active.selections[0]
                let innerText = rope.slice(byteRange: selection.range)
                controller.document.insertText(openString + innerText + closeString, timestampNanoseconds: now)
                let innerStart = selection.start + openBytes
                let innerEnd = selection.end + openBytes
                let wrapped = selection.isReversed
                    ? Selection(anchor: innerEnd, head: innerStart)
                    : Selection(anchor: innerStart, head: innerEnd)
                controller.document.selections = SelectionSet([wrapped], primaryIndex: 0)
                return true
            }

            var wrappedSelections: [Selection] = []
            wrappedSelections.reserveCapacity(active.selections.count)
            var delta = 0
            for selection in active.selections {
                let shiftedStart = selection.start + delta
                let shiftedEnd = selection.end + delta
                let innerText = controller.document.rope.slice(byteRange: shiftedStart..<shiftedEnd)
                controller.document.selections = SelectionSet(
                    [Selection(anchor: shiftedStart, head: shiftedEnd)],
                    primaryIndex: 0
                )
                controller.document.insertText(openString + innerText + closeString, timestampNanoseconds: now)
                let innerStart = shiftedStart + openBytes
                let innerEnd = innerStart + innerText.utf8.count
                let wrapped = selection.isReversed
                    ? Selection(anchor: innerEnd, head: innerStart)
                    : Selection(anchor: innerStart, head: innerEnd)
                wrappedSelections.append(wrapped)
                delta += openBytes + closeBytes
            }
            controller.document.selections = SelectionSet(wrappedSelections, primaryIndex: active.primaryIndex)
            return true
        }

        let canAutoClose = active.selections.allSatisfy { selection in
            guard let next = scalarAfter(selection.start, in: rope) else {
                return true
            }
            return next.scalar == " "
                || next.scalar == "\t"
                || next.scalar == ")"
                || next.scalar == "]"
                || next.scalar == "}"
        }
        guard canAutoClose else {
            return false
        }

        controller.document.insertText(openString + closeString, timestampNanoseconds: now)
        controller.document.moveLeft(extendingSelection: false)
        return true
    }

    private func tryDeleteMatchedBracketPair(timestampNanoseconds now: UInt64) -> Bool {
        guard controller.config.autoCloseBrackets else {
            return false
        }
        let rope = controller.document.rope
        let active = controller.document.selections.clamped(to: rope.byteCount)
        guard active.selections.allSatisfy(\.isCaret) else {
            return false
        }

        var expanded: [Selection] = []
        expanded.reserveCapacity(active.selections.count)
        var lastEnd = 0
        for selection in active.selections {
            guard let before = scalarBefore(selection.start, in: rope),
                  let after = scalarAfter(selection.start, in: rope),
                  BracketMatcher.closingPair(for: Character(before.scalar)) == Character(after.scalar),
                  before.range.lowerBound >= lastEnd
            else {
                return false
            }
            expanded.append(Selection(anchor: before.range.lowerBound, head: after.range.upperBound))
            lastEnd = after.range.upperBound
        }

        controller.document.selections = SelectionSet(expanded, primaryIndex: active.primaryIndex)
        controller.document.deleteBackward(timestampNanoseconds: now)
        return true
    }

    private func scalarBefore(_ offset: Int, in rope: Rope) -> (scalar: Unicode.Scalar, range: Range<Int>)? {
        let clamped = min(max(offset, 0), rope.byteCount)
        let point = rope.point(forByteOffset: clamped)
        guard point.utf8Column > 0 else {
            return nil
        }
        let lineText = rope.line(at: point.line)
        guard point.utf8Column <= lineText.utf8.count else {
            return nil
        }
        let endIdx = lineText.utf8.index(lineText.utf8.startIndex, offsetBy: point.utf8Column)
        guard let scalarEnd = endIdx.samePosition(in: lineText.unicodeScalars),
              scalarEnd > lineText.unicodeScalars.startIndex
        else {
            return nil
        }
        let scalarStart = lineText.unicodeScalars.index(before: scalarEnd)
        let scalar = lineText.unicodeScalars[scalarStart]
        let byteLen = scalar.utf8.count
        return (scalar, (clamped - byteLen)..<clamped)
    }

    private func scalarAfter(_ offset: Int, in rope: Rope) -> (scalar: Unicode.Scalar, range: Range<Int>)? {
        let clamped = min(max(offset, 0), rope.byteCount)
        let point = rope.point(forByteOffset: clamped)
        let lineText = rope.line(at: point.line)
        guard point.utf8Column < lineText.utf8.count else {
            return nil
        }
        let startIdx = lineText.utf8.index(lineText.utf8.startIndex, offsetBy: point.utf8Column)
        guard let scalarStart = startIdx.samePosition(in: lineText.unicodeScalars),
              scalarStart < lineText.unicodeScalars.endIndex
        else {
            return nil
        }
        let scalar = lineText.unicodeScalars[scalarStart]
        let byteLen = scalar.utf8.count
        return (scalar, clamped..<(clamped + byteLen))
    }
}
