import AxiomApp
import AxiomCore
import AxiomRender
import Foundation
import XCTest

@MainActor
final class StatusBarTests: XCTestCase {
    func testInitialUntitledStatusBarLabels() {
        let controller = EditorController(config: .default)
        let statusBar = StatusBarView()

        statusBar.update(controller: controller)

        XCTAssertEqual(statusBar.fileLabel.stringValue, "Untitled")
        XCTAssertEqual(statusBar.cursorLabel.stringValue, "Ln 1, Col 1")
        XCTAssertEqual(statusBar.indentationLabel.stringValue, "Spaces: 4")
        XCTAssertEqual(statusBar.encodingLabel.stringValue, "UTF-8")
        XCTAssertEqual(statusBar.themeLabel.stringValue, "Axiom Dark")
    }

    func testDirtyIndicatorAndCursorPositionUpdate() {
        let controller = EditorController(config: .default)
        let statusBar = StatusBarView()

        controller.document.insertText("hello\nworld", timestampNanoseconds: 1_000)
        statusBar.update(controller: controller)

        XCTAssertEqual(statusBar.fileLabel.stringValue, "Untitled • Modified")
        XCTAssertEqual(statusBar.cursorLabel.stringValue, "Ln 2, Col 6")
    }

    func testMultiCursorCountDisplay() {
        let controller = EditorController(config: .default)
        let statusBar = StatusBarView()

        controller.document.insertText("alpha\nbeta", timestampNanoseconds: 1_000)
        controller.document.selections = SelectionSet(
            [.caret(at: 0), .caret(at: 8)],
            primaryIndex: 1
        )
        statusBar.update(controller: controller)

        XCTAssertEqual(statusBar.cursorLabel.stringValue, "Ln 2, Col 3 (2 selections)")
    }

    func testTabsIndentationAndLightThemeDisplay() {
        var config = AxiomConfig.default
        config.tabWidth = 2
        config.insertSpaces = false
        config.theme = "axiom-light"

        let controller = EditorController(config: config)
        let statusBar = StatusBarView()

        statusBar.update(controller: controller)

        XCTAssertEqual(statusBar.indentationLabel.stringValue, "Tabs: 2")
        XCTAssertEqual(statusBar.themeLabel.stringValue, "Axiom Light")
    }

    func testFilePathAndCleanStateAfterOpen() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "axiom-statusbar-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sources = dir.appending(path: "Sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let fileURL = sources.appending(path: "main.swift")
        try Data("let x = 1\n".utf8).write(to: fileURL, options: .atomic)

        let controller = EditorController(config: .default)
        try controller.open(url: fileURL)

        let statusBar = StatusBarView()
        statusBar.update(controller: controller, workspaceRoot: dir)
        XCTAssertEqual(statusBar.fileLabel.stringValue, "Sources/main.swift")
        XCTAssertEqual(statusBar.fileLabel.toolTip, fileURL.path)
        statusBar.update(controller: controller, workspaceRoot: dir.appending(path: "Source"))
        XCTAssertEqual(statusBar.fileLabel.stringValue, "main.swift")
        statusBar.update(controller: controller)
        XCTAssertEqual(statusBar.fileLabel.stringValue, "main.swift")
        XCTAssertEqual(statusBar.cursorLabel.stringValue, "Ln 1, Col 1")
    }
}
