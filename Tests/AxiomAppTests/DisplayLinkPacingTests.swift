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

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}
