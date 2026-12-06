import AppKit
import AxiomApp
import XCTest

@MainActor
final class EditorScrollbarTests: XCTestCase {
    func testEditorScrollbarsTrackViewportAndHandleScrubAndTrackClick() throws {
        let controller = EditorController(config: .default)
        let longLine = String(repeating: "x", count: 240)
        controller.document.insertText(String(repeating: "line\n", count: 1_999) + longLine)
        let editor = EditorView(controller: controller, frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        let window = NSWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = editor
        defer { window.close() }
        editor.layoutSubtreeIfNeeded()

        let scrollers = editor.subviews.compactMap { $0 as? NSScroller }
        let vertical = try XCTUnwrap(scrollers.first { $0.bounds.height > $0.bounds.width })
        let horizontal = try XCTUnwrap(scrollers.first { $0.bounds.width > $0.bounds.height })
        XCTAssertFalse(vertical.isHidden)
        XCTAssertFalse(horizontal.isHidden)
        XCTAssertEqual(vertical.doubleValue, 0)
        XCTAssertEqual(horizontal.doubleValue, 0)
        let maxY = editor.viewport.maxScrollY(lineCount: 2_000)
        let maxX = editor.viewport.maxScrollX(maxLineColumns: 240, lineCount: 2_000)
        XCTAssertEqual(vertical.knobProportion, editor.bounds.height / (editor.bounds.height + maxY), accuracy: 0.001)
        XCTAssertGreaterThan(horizontal.knobProportion, 0)
        XCTAssertLessThan(horizontal.knobProportion, 1)

        vertical.doubleValue = 0.65
        XCTAssertTrue(vertical.sendAction(vertical.action, to: vertical.target))
        XCTAssertEqual(editor.viewport.scrollOffset.y, maxY * 0.65, accuracy: 0.01)
        horizontal.doubleValue = 0.4
        XCTAssertTrue(horizontal.sendAction(horizontal.action, to: horizontal.target))
        XCTAssertEqual(editor.viewport.scrollOffset.x, maxX * 0.4, accuracy: 0.01)

        let track = horizontal.rect(for: .knobSlot)
        XCTAssertGreaterThan(track.width, 0)
        let click = horizontal.convert(NSPoint(x: track.maxX - 1, y: track.midY), to: nil)
        horizontal.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: click, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )))
        XCTAssertEqual(editor.viewport.scrollOffset.x, maxX, accuracy: 0.01)

        controller.document = .init(text: "short")
        editor.reloadFromController()
        editor.layout()
        XCTAssertTrue(vertical.isHidden)
        XCTAssertTrue(horizontal.isHidden)
        XCTAssertEqual(editor.viewport.scrollOffset, .zero)
    }
}
