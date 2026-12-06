import AppKit
import AxiomApp
import AxiomCore
import XCTest

@MainActor
final class EditorScrollbarTests: XCTestCase {
    func testEditorScrollbarsTrackViewportAndHandleScrubAndTrackClick() throws {
        let controller = EditorController(config: .default)
        let longLine = String(repeating: "x", count: 240)
        controller.document.insertText(String(repeating: "line\n", count: 1_999) + longLine)
        let editor = EditorView(controller: controller, frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        let window = NSWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        editor.layoutSubtreeIfNeeded()

        let scrollers = editor.subviews.compactMap { $0 as? NSScroller }
        let vertical = try XCTUnwrap(scrollers.first { $0.bounds.height > $0.bounds.width })
        let horizontal = try XCTUnwrap(scrollers.first { $0.bounds.width > $0.bounds.height })
        XCTAssertFalse(vertical.isHidden)
        XCTAssertFalse(horizontal.isHidden)
        XCTAssertTrue(vertical.isEnabled)
        XCTAssertTrue(horizontal.isEnabled)
        XCTAssertNotEqual(vertical.usableParts, .noScrollerParts)
        XCTAssertNotEqual(horizontal.usableParts, .noScrollerParts)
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

        controller.document.selections = .caret(at: 0)
        let verticalKnob = vertical.rect(for: .knob)
        let verticalTrack = vertical.rect(for: .knobSlot)
        let grabInEditor = vertical.convert(NSPoint(x: verticalKnob.midX, y: verticalKnob.midY), to: editor)
        XCTAssertTrue(editor.hitTest(grabInEditor) === vertical)
        let grab = vertical.convert(NSPoint(x: verticalKnob.midX, y: verticalKnob.midY), to: nil)
        let destination = vertical.convert(
            NSPoint(x: verticalKnob.midX, y: vertical.isFlipped ? verticalTrack.maxY : verticalTrack.minY), to: nil
        )
        window.sendEvent(try mouse(.leftMouseDown, at: grab, window: window))
        window.sendEvent(try mouse(.leftMouseDragged, at: destination, window: window))
        window.sendEvent(try mouse(.leftMouseUp, at: destination, window: window))
        XCTAssertEqual(editor.viewport.scrollOffset.y, maxY, accuracy: 0.01)
        XCTAssertEqual(controller.document.selections, .caret(at: 0))

        let track = horizontal.rect(for: .knobSlot)
        XCTAssertGreaterThan(track.width, 0)
        let clickInEditor = horizontal.convert(NSPoint(x: track.maxX - 1, y: track.midY), to: editor)
        XCTAssertTrue(editor.hitTest(clickInEditor) === horizontal)
        let click = horizontal.convert(NSPoint(x: track.maxX - 1, y: track.midY), to: nil)
        window.sendEvent(try mouse(.leftMouseDown, at: click, window: window))
        window.sendEvent(try mouse(.leftMouseUp, at: click, window: window))
        XCTAssertEqual(editor.viewport.scrollOffset.x, maxX, accuracy: 0.01)
        XCTAssertEqual(controller.document.selections, .caret(at: 0))

        controller.document = .init(text: "short")
        editor.reloadFromController()
        editor.layout()
        XCTAssertTrue(vertical.isHidden)
        XCTAssertTrue(horizontal.isHidden)
        XCTAssertEqual(editor.viewport.scrollOffset, .zero)
    }

    func testHorizontalScrollbarTracksWidthAfterEditingLongestTabbedLine() throws {
        let controller = EditorController(config: .default)
        let longest = String(repeating: "\t", count: 64) + "界🙂"
        let runnerUp = String(repeating: "x", count: 180)
        controller.document = .init(text: "\(longest)\n\(runnerUp)\nshort")
        let editor = EditorView(controller: controller, frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        editor.layout()

        let horizontal = try XCTUnwrap(editor.subviews.compactMap { $0 as? NSScroller }
            .first { $0.bounds.width > $0.bounds.height })
        let visibleWidth = editor.bounds.width - editor.viewport.textAreaOriginX(lineCount: 3)

        func assertWidth(_ columns: Int) {
            editor.layout()
            let limit = editor.viewport.maxScrollX(maxLineColumns: columns, lineCount: 3)
            XCTAssertFalse(horizontal.isHidden)
            XCTAssertEqual(horizontal.knobProportion, visibleWidth / (visibleWidth + limit), accuracy: 0.001)
        }

        controller.document.tabWidth = 4
        assertWidth(editor.viewport.visualColumn(in: longest, tabWidth: 4))
        controller.document.tabWidth = 8
        assertWidth(editor.viewport.visualColumn(in: longest, tabWidth: 8))

        editor.insertText("small", replacementRange: NSRange(location: 0, length: longest.utf16.count))
        assertWidth(runnerUp.count)

        XCTAssertTrue(controller.document.undo())
        assertWidth(editor.viewport.visualColumn(in: longest, tabWidth: 8))
    }

    func testEditorPaneAndViewportReserveBottomClearanceAboveStatusBarAndHorizontalScroller() throws {
        let workspace = WorkspaceController(config: .default)
        let pane = EditorPaneViewController(paneID: workspace.activePaneID, workspace: workspace)
        pane.view.frame = NSRect(x: 0, y: 0, width: 1200, height: 780)
        pane.view.layoutSubtreeIfNeeded()

        let editorFrameInPane = pane.editorView.convert(pane.editorView.bounds, to: pane.view)
        XCTAssertGreaterThanOrEqual(
            editorFrameInPane.minY,
            pane.statusBarView.frame.maxY + EditorPaneViewController.statusBarClearance - 0.5
        )

        let shortLines = (1...50).map { "line \($0)" }.joined(separator: "\n")
        pane.editorView.controller.document = .init(text: shortLines)
        pane.editorView.reloadFromController()
        pane.editorView.layout()
        XCTAssertEqual(pane.editorView.viewport.bottomPadding, pane.editorView.bottomContentInset, accuracy: 0.01)

        let wideLine = String(repeating: "w", count: 300)
        pane.editorView.controller.document = .init(text: shortLines + "\n" + wideLine)
        pane.editorView.reloadFromController()
        pane.editorView.layout()

        let scrollerWidth = NSScroller.scrollerWidth(for: .small, scrollerStyle: .overlay)
        XCTAssertGreaterThanOrEqual(
            pane.editorView.viewport.bottomPadding,
            pane.editorView.bottomContentInset + scrollerWidth - 0.5
        )

        let rope = pane.editorView.controller.document.rope
        pane.editorView.reveal(point: TextPoint(line: rope.lineCount - 1, utf8Column: 0), in: rope)
        let caretRect = pane.editorView.primaryCaretViewRect()
        XCTAssertGreaterThanOrEqual(caretRect.minY, pane.editorView.bottomContentInset + scrollerWidth - 1.0)
    }

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }
}
