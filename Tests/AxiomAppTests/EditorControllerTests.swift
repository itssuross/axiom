import AxiomApp
import AxiomCore
import AxiomRender
import Foundation
import XCTest

@MainActor
final class EditorControllerTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appending(path: "axiom-app-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempDirectory = base
    }

    override func tearDownWithError() throws {
        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        try super.tearDownWithError()
    }

    func testInitialUntitledState() {
        let controller = EditorController(config: .default)
        XCTAssertNil(controller.fileURL)
        XCTAssertEqual(controller.displayTitle, "Untitled")
        XCTAssertFalse(controller.document.isDirty)
        XCTAssertEqual(controller.document.rope.toString(), "")
        XCTAssertEqual(controller.theme, .axiomDark)
    }

    func testOpenFileLoadsContentAndClearsDirty() throws {
        let fileURL = tempDirectory.appending(path: "hello.swift")
        let expected = "let greeting = \"Hello, Axiom!\"\nprint(greeting)\n"
        try Data(expected.utf8).write(to: fileURL, options: .atomic)

        let controller = EditorController(config: .default)
        var stateChanges = 0
        controller.onStateChanged = { stateChanges += 1 }

        try controller.open(url: fileURL)

        XCTAssertEqual(controller.fileURL, fileURL)
        XCTAssertEqual(controller.displayTitle, "hello.swift")
        XCTAssertEqual(controller.document.rope.toString(), expected)
        XCTAssertFalse(controller.document.isDirty)
        XCTAssertEqual(stateChanges, 1)
    }

    func testSaveWithoutFileURLThrows() {
        let controller = EditorController(config: .default)
        controller.document.insertText("unsaved")

        XCTAssertThrowsError(try controller.save()) { error in
            XCTAssertEqual(error as? EditorControllerError, .noFileURL)
        }
        XCTAssertTrue(controller.document.isDirty)
    }

    func testSaveAsAndAtomicSaveTransitionsDirtyStateAcrossEditSaveUndo() throws {
        let fileURL = tempDirectory.appending(path: "notes.txt")
        let controller = EditorController(config: .default)

        controller.document.insertText("line 1", timestampNanoseconds: 1_000)
        XCTAssertTrue(controller.document.isDirty)

        try controller.saveAs(url: fileURL)
        XCTAssertEqual(controller.fileURL, fileURL)
        XCTAssertEqual(controller.displayTitle, "notes.txt")
        XCTAssertFalse(controller.document.isDirty)
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "line 1")

        controller.document.insertNewline(timestampNanoseconds: 2_000)
        controller.document.insertText("line 2", timestampNanoseconds: 3_000)
        XCTAssertTrue(controller.document.isDirty)

        XCTAssertTrue(controller.document.undo())
        XCTAssertTrue(controller.document.undo())
        XCTAssertFalse(controller.document.isDirty)

        XCTAssertTrue(controller.document.redo())
        XCTAssertTrue(controller.document.redo())
        XCTAssertTrue(controller.document.isDirty)

        try controller.save()
        XCTAssertFalse(controller.document.isDirty)
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "line 1\nline 2")
    }

    func testNewUntitledResetsDocumentAndClearsFileURL() throws {
        let fileURL = tempDirectory.appending(path: "sample.md")
        try Data("# Heading\n".utf8).write(to: fileURL, options: .atomic)

        let controller = EditorController(config: .default)
        try controller.open(url: fileURL)
        controller.document.insertText("extra")
        XCTAssertTrue(controller.document.isDirty)

        controller.newUntitled()

        XCTAssertNil(controller.fileURL)
        XCTAssertEqual(controller.displayTitle, "Untitled")
        XCTAssertEqual(controller.document.rope.toString(), "")
        XCTAssertFalse(controller.document.isDirty)
    }

    func testLoadDefaultConfigReadsValidTOMLAndFallsBackOnMissingOrInvalid() throws {
        let missingURL = tempDirectory.appending(path: "does-not-exist.toml")
        XCTAssertEqual(EditorController.loadDefaultConfig(from: missingURL), .default)

        let validURL = tempDirectory.appending(path: "config.toml")
        let validTOML = """
        [appearance]
        font_family = "Menlo"
        font_size = 15.0
        theme = "axiom-light"

        [editor]
        tab_width = 2
        insert_spaces = false
        auto_indent = false
        """
        try Data(validTOML.utf8).write(to: validURL, options: .atomic)

        let loaded = EditorController.loadDefaultConfig(from: validURL)
        XCTAssertEqual(loaded.fontFamily, "Menlo")
        XCTAssertEqual(loaded.fontSize, 15.0)
        XCTAssertEqual(loaded.theme, "axiom-light")
        XCTAssertEqual(loaded.tabWidth, 2)
        XCTAssertFalse(loaded.insertSpaces)
        XCTAssertFalse(loaded.autoIndent)

        let controller = EditorController(config: loaded)
        XCTAssertEqual(controller.theme, .axiomLight)
        XCTAssertEqual(controller.document.tabWidth, 2)
        XCTAssertFalse(controller.document.insertSpaces)
        XCTAssertFalse(controller.document.autoIndent)

        let invalidURL = tempDirectory.appending(path: "broken.toml")
        try Data("not = [valid toml".utf8).write(to: invalidURL, options: .atomic)
        XCTAssertEqual(EditorController.loadDefaultConfig(from: invalidURL), .default)
    }

    func testToggleThemeSwitchesDarkAndLight() {
        let controller = EditorController(config: .default)
        XCTAssertEqual(controller.theme, .axiomDark)

        controller.toggleTheme()
        XCTAssertEqual(controller.theme, .axiomLight)
        XCTAssertEqual(controller.config.theme, "axiom-light")

        controller.toggleTheme()
        XCTAssertEqual(controller.theme, .axiomDark)
        XCTAssertEqual(controller.config.theme, "axiom-dark")
    }
}
