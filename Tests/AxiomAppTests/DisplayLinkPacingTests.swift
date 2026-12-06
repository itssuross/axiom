import AppKit
@testable import AxiomApp
import AxiomCore
import AxiomRender
import QuartzCore
import XCTest

@MainActor
final class DisplayLinkPacingTests: XCTestCase {
    func testEditorAndTerminalConfigure120HzDisplayLinkAndZeroIdleWakeups() async throws {
        let frame = NSRect(x: 0, y: 0, width: 320, height: 180)

        let editor = EditorView(controller: EditorController(config: .default), frame: frame)
        let editorWindow = NSWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        editorWindow.isReleasedWhenClosed = false
        editorWindow.contentView = editor
        defer { editorWindow.close() }

        let editorLayer = try XCTUnwrap(editor.layer as? CAMetalLayer)
        XCTAssertFalse(editorLayer.allowsNextDrawableTimeout)
        XCTAssertEqual(editor.displayLinkFrameRateRange, CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120))
        XCTAssertEqual(editor.displayLinkFrameLatency, 2)

        try await waitUntil { !editor.hasPendingRender && editor.isDisplayLinkPaused }
        let settledEditorTicks = editor.displayLinkTickCount
        let settledEditorFrames = editor.renderedFrameCount
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(editor.isDisplayLinkPaused)
        XCTAssertEqual(editor.displayLinkTickCount, settledEditorTicks)
        XCTAssertEqual(editor.renderedFrameCount, settledEditorFrames)

        let terminal = TerminalView(theme: .axiomDark, config: .default, frame: frame)
        let terminalWindow = NSWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        terminalWindow.isReleasedWhenClosed = false
        terminalWindow.contentView = terminal
        defer { terminalWindow.close() }

        let terminalLayer = try XCTUnwrap(terminal.layer as? CAMetalLayer)
        XCTAssertFalse(terminalLayer.allowsNextDrawableTimeout)
        XCTAssertEqual(terminal.displayLinkFrameRateRange, CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120))
        XCTAssertEqual(terminal.displayLinkFrameLatency, 2)

        try await waitUntil { !terminal.hasPendingRender && terminal.isDisplayLinkPaused }
        let settledTerminalTicks = terminal.displayLinkTickCount
        let settledTerminalFrames = terminal.renderedFrameCount
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(terminal.isDisplayLinkPaused)
        XCTAssertEqual(terminal.displayLinkTickCount, settledTerminalTicks)
        XCTAssertEqual(terminal.renderedFrameCount, settledTerminalFrames)
    }

    func testEditorCoalescesBurstRequestsAndSkipsHiddenOrDetachedFrames() async throws {
        let frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        let editor = EditorView(controller: EditorController(config: .default), frame: frame)
        let window = NSWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = editor
        defer { window.close() }

        try await waitUntil { !editor.hasPendingRender && editor.isDisplayLinkPaused }
        let beforeBurstFrames = editor.renderedFrameCount
        let beforeBurstTicks = editor.displayLinkTickCount

        for _ in 0..<25 {
            editor.requestRender()
        }
        try await waitUntil { !editor.hasPendingRender && editor.isDisplayLinkPaused }
        XCTAssertEqual(editor.renderedFrameCount, beforeBurstFrames + 1)
        XCTAssertEqual(editor.displayLinkTickCount, beforeBurstTicks + 1)

        editor.isHidden = true
        let hiddenFrames = editor.renderedFrameCount
        let hiddenTicks = editor.displayLinkTickCount
        editor.requestRender()
        editor.layout()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(editor.isDisplayLinkPaused)
        XCTAssertEqual(editor.renderedFrameCount, hiddenFrames)
        XCTAssertEqual(editor.displayLinkTickCount, hiddenTicks)
        XCTAssertTrue(editor.hasPendingRender)

        editor.isHidden = false
        try await waitUntil { editor.renderedFrameCount > hiddenFrames && editor.isDisplayLinkPaused }

        editor.removeFromSuperview()
        let detachedFrames = editor.renderedFrameCount
        editor.requestRender()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(editor.isDisplayLinkPaused)
        XCTAssertEqual(editor.renderedFrameCount, detachedFrames)
    }

    func testTerminalUpdatesMetalLayerDrawableSizeSynchronouslyOnResizeAndScaleChanges() async throws {
        let initialFrame = NSRect(x: 0, y: 0, width: 320, height: 180)
        let terminal = TerminalView(theme: .axiomDark, config: .default, frame: initialFrame)
        let window = NSWindow(
            contentRect: initialFrame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = terminal
        defer { window.close() }

        let layer = try XCTUnwrap(terminal.layer as? CAMetalLayer)
        let scale = max(1.0, window.backingScaleFactor)
        XCTAssertEqual(layer.contentsScale, scale)
        XCTAssertEqual(
            layer.drawableSize,
            CGSize(width: round(initialFrame.width * scale), height: round(initialFrame.height * scale))
        )

        try await waitUntil { !terminal.hasPendingRender && terminal.isDisplayLinkPaused }

        let resizedFrame = NSRect(x: 0, y: 0, width: 480, height: 260)
        window.setContentSize(resizedFrame.size)
        terminal.frame = resizedFrame
        terminal.layout()

        let expectedResized = CGSize(
            width: round(resizedFrame.width * scale),
            height: round(resizedFrame.height * scale)
        )
        XCTAssertEqual(layer.drawableSize, expectedResized)
        var presentedSize: CGSize?
        terminal.nextDrawableProvider = { drawable in
            presentedSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
            return drawable
        }
        try await waitUntil { !terminal.hasPendingRender && terminal.isDisplayLinkPaused }
        XCTAssertEqual(presentedSize, expectedResized)

        layer.contentsScale = 1.0
        layer.drawableSize = CGSize(width: 100, height: 100)
        terminal.viewDidChangeBackingProperties()
        XCTAssertEqual(layer.contentsScale, scale)
        XCTAssertEqual(layer.drawableSize, expectedResized)
        try await waitUntil { !terminal.hasPendingRender && terminal.isDisplayLinkPaused }
    }

    func testTerminalRequestsFollowUpFrameWhenExplicitDrawableSizeIsStale() async throws {
        let frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        let terminal = TerminalView(theme: .axiomDark, config: .default, frame: frame)
        let window = NSWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = terminal
        defer { window.close() }

        let layer = try XCTUnwrap(terminal.layer as? CAMetalLayer)
        let staleLayer = CAMetalLayer()
        staleLayer.device = layer.device
        staleLayer.pixelFormat = .bgra8Unorm
        staleLayer.drawableSize = CGSize(width: 64, height: 64)

        var injectedStale = false
        var observedTicks = 0
        terminal.nextDrawableProvider = { actual in
            observedTicks += 1
            if !injectedStale, let staleDrawable = staleLayer.nextDrawable() {
                injectedStale = true
                return staleDrawable
            }
            return actual
        }

        terminal.requestRender()
        try await waitUntil { !terminal.hasPendingRender && terminal.isDisplayLinkPaused }
        XCTAssertTrue(injectedStale)
        XCTAssertGreaterThanOrEqual(observedTicks, 2)
    }

    func testMiniaturizedAndHiddenWindowSuspendsCursorBlinkAndDisplayLinkAndRecoversOnRestore() async throws {
        let frame = NSRect(x: 0, y: 0, width: 320, height: 180)

        let editor = EditorView(controller: EditorController(config: .default), frame: frame)
        let editorWindow = NSWindow(
            contentRect: frame, styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false
        )
        editorWindow.isReleasedWhenClosed = false
        editorWindow.contentView = editor
        defer { editorWindow.close() }
        XCTAssertTrue(editorWindow.makeFirstResponder(editor))
        XCTAssertTrue(editor.isCursorBlinkActive)
        try await waitUntil { !editor.hasPendingRender && editor.isDisplayLinkPaused }

        let terminal = TerminalView(theme: .axiomDark, config: .default, frame: frame)
        let terminalWindow = NSWindow(
            contentRect: frame, styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false
        )
        terminalWindow.isReleasedWhenClosed = false
        terminalWindow.contentView = terminal
        defer { terminalWindow.close() }
        try await waitUntil { !terminal.hasPendingRender && terminal.isDisplayLinkPaused }

        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: editorWindow)
        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: terminalWindow)

        XCTAssertFalse(editor.canRender)
        XCTAssertFalse(terminal.canRender)
        XCTAssertFalse(editor.isCursorBlinkActive)
        XCTAssertTrue(editor.isDisplayLinkPaused)
        XCTAssertTrue(terminal.isDisplayLinkPaused)

        let editorFramesWhileMiniaturized = editor.renderedFrameCount
        let editorTicksWhileMiniaturized = editor.displayLinkTickCount
        let terminalFramesWhileMiniaturized = terminal.renderedFrameCount
        let terminalTicksWhileMiniaturized = terminal.displayLinkTickCount

        editor.requestRender()
        terminal.requestRender()
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertTrue(editor.hasPendingRender)
        XCTAssertTrue(terminal.hasPendingRender)
        XCTAssertTrue(editor.isDisplayLinkPaused)
        XCTAssertTrue(terminal.isDisplayLinkPaused)
        XCTAssertEqual(editor.renderedFrameCount, editorFramesWhileMiniaturized)
        XCTAssertEqual(editor.displayLinkTickCount, editorTicksWhileMiniaturized)
        XCTAssertEqual(terminal.renderedFrameCount, terminalFramesWhileMiniaturized)
        XCTAssertEqual(terminal.displayLinkTickCount, terminalTicksWhileMiniaturized)

        NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: editorWindow)
        NotificationCenter.default.post(name: NSWindow.didDeminiaturizeNotification, object: terminalWindow)

        XCTAssertTrue(editor.canRender)
        XCTAssertTrue(terminal.canRender)
        XCTAssertTrue(editor.isCursorBlinkActive)
        try await waitUntil {
            editor.renderedFrameCount > editorFramesWhileMiniaturized
                && !editor.hasPendingRender
                && editor.isDisplayLinkPaused
        }
        try await waitUntil {
            terminal.renderedFrameCount > terminalFramesWhileMiniaturized
                && !terminal.hasPendingRender
                && terminal.isDisplayLinkPaused
        }

        NotificationCenter.default.post(name: NSApplication.didHideNotification, object: nil)
        XCTAssertFalse(editor.canRender)
        XCTAssertFalse(terminal.canRender)
        XCTAssertFalse(editor.isCursorBlinkActive)
        let editorFramesHidden = editor.renderedFrameCount
        editor.requestRender()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(editor.renderedFrameCount, editorFramesHidden)

        NotificationCenter.default.post(name: NSApplication.didUnhideNotification, object: nil)
        XCTAssertTrue(editor.canRender)
        XCTAssertTrue(terminal.canRender)
        XCTAssertTrue(editor.isCursorBlinkActive)
        try await waitUntil {
            editor.renderedFrameCount > editorFramesHidden
                && !editor.hasPendingRender
                && editor.isDisplayLinkPaused
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}
