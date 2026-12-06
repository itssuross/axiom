import AppKit
import AxiomApp
import XCTest

@MainActor
final class TabBarInteractionTests: XCTestCase {
    func testActiveTabRevealWheelScrollingAndDragReorder() throws {
        let workspace = WorkspaceController(config: .default)
        for _ in 1..<8 { workspace.newUntitledTab() }
        workspace.selectTab(at: 0)
        let pane = EditorPaneViewController(paneID: workspace.activePaneID, workspace: workspace)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = pane
        defer { window.close() }

        let bar = pane.tabBarView
        let glass = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSGlassEffectView }.first)
        let content = try XCTUnwrap(glass.contentView)
        let scroll = try XCTUnwrap(content.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)
        let stack = try XCTUnwrap(document.subviews.compactMap { $0 as? NSStackView }.first)
        pane.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(scroll.documentVisibleRect.intersects(stack.arrangedSubviews[7].frame))

        workspace.selectPreviousTab()
        pane.syncFromWorkspace()
        pane.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(workspace.activeTabIndex, 7)
        XCTAssertTrue(scroll.documentVisibleRect.intersects(stack.arrangedSubviews[7].frame))
        let right = scroll.documentVisibleRect.minX
        XCTAssertGreaterThan(right, 0)
        scroll.scrollWheel(with: try wheel(vertical: 10, horizontal: 0))
        let scrolled = scroll.documentVisibleRect.minX
        XCTAssertLessThan(scrolled, right)
        pane.syncFromWorkspace()
        pane.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroll.documentVisibleRect.minX, scrolled, accuracy: 0.01)
        scroll.scrollWheel(with: try wheel(vertical: 0, horizontal: 100))
        XCTAssertEqual(scroll.documentVisibleRect.minX, 0)

        let active = workspace.activeEditor
        let originalFirst = workspace.tabs[0]
        let first = stack.arrangedSubviews[0]
        let third = stack.arrangedSubviews[2]
        let start = first.convert(NSPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil)
        let end = third.convert(NSPoint(x: third.bounds.midX + 4, y: third.bounds.midY), to: nil)
        first.mouseDown(with: try mouse(.leftMouseDown, at: start, window: window))
        first.mouseDragged(with: try mouse(.leftMouseDragged, at: end, window: window))
        first.mouseUp(with: try mouse(.leftMouseUp, at: end, window: window))
        XCTAssertTrue(workspace.tabs[2] === originalFirst)
        XCTAssertTrue(workspace.activeEditor === active)

        workspace.moveTab(from: 7, to: 0, inPane: workspace.activePaneID)
        XCTAssertEqual(workspace.activeTabIndex, 0)
        XCTAssertTrue(workspace.activeEditor === active)
    }

    private func wheel(vertical: Int32, horizontal: Int32) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
            wheel1: vertical, wheel2: horizontal, wheel3: 0
        ))
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }
}
