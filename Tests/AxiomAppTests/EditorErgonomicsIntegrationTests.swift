import AppKit
import AxiomApp
import AxiomCore
import AxiomSyntax
import Foundation
import XCTest

@MainActor
final class EditorErgonomicsIntegrationTests: XCTestCase {
    private let notFoundRange = NSRange(location: NSNotFound, length: 0)

    private func makeEditorView(
        text: String = "",
        fileName: String? = nil,
        config: AxiomConfig = .default
    ) throws -> EditorView {
        let controller = EditorController(config: config)
        if let fileName {
            let dir = FileManager.default.temporaryDirectory
                .appending(path: "axiom-ergonomics-tests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: fileName)
            try Data(text.utf8).write(to: url, options: .atomic)
            try controller.open(url: url)
        } else if !text.isEmpty {
            controller.document.insertText(text)
            controller.document.selections = .caret(at: 0)
        }
        return EditorView(controller: controller, frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    }

    func testIMECandidateRectTracksCaretAfterTabAndWideText() throws {
        let prefix = "a\t漢🚀"
        let editor = try makeEditorView(text: prefix + "B")
        editor.reveal(point: TextPoint(line: 0, utf8Column: prefix.utf8.count), in: editor.controller.document.rope)
        var actual = NSRange()
        let range = NSRange(location: prefix.utf16.count, length: 0)
        XCTAssertEqual(editor.firstRect(forCharacterRange: range, actualRange: &actual), editor.primaryCaretScreenRect())
        XCTAssertEqual(actual, range)
    }

    func testSyntaxLanguageCommentPrefixAndSingleQuoteAutoClose() {
        XCTAssertEqual(SyntaxLanguage.swift.lineCommentPrefix, "//")
        XCTAssertEqual(SyntaxLanguage.rust.lineCommentPrefix, "//")
        XCTAssertEqual(SyntaxLanguage.c.lineCommentPrefix, "//")
        XCTAssertEqual(SyntaxLanguage.cpp.lineCommentPrefix, "//")
        XCTAssertEqual(SyntaxLanguage.arm64Assembly.lineCommentPrefix, "//")
        XCTAssertEqual(SyntaxLanguage.toml.lineCommentPrefix, "#")
        XCTAssertNil(SyntaxLanguage.json.lineCommentPrefix)
        XCTAssertNil(SyntaxLanguage.markdown.lineCommentPrefix)
        XCTAssertNil(SyntaxLanguage.plainText.lineCommentPrefix)

        XCTAssertFalse(SyntaxLanguage.rust.autoClosesSingleQuote)
        XCTAssertFalse(SyntaxLanguage.arm64Assembly.autoClosesSingleQuote)
        XCTAssertTrue(SyntaxLanguage.swift.autoClosesSingleQuote)
        XCTAssertTrue(SyntaxLanguage.c.autoClosesSingleQuote)
        XCTAssertTrue(SyntaxLanguage.cpp.autoClosesSingleQuote)
        XCTAssertTrue(SyntaxLanguage.toml.autoClosesSingleQuote)
        XCTAssertTrue(SyntaxLanguage.json.autoClosesSingleQuote)
        XCTAssertTrue(SyntaxLanguage.markdown.autoClosesSingleQuote)
        XCTAssertTrue(SyntaxLanguage.plainText.autoClosesSingleQuote)
    }

    func testAxiomConfigAutoCloseBracketsDefaultAndTOMLParsing() throws {
        XCTAssertTrue(AxiomConfig.default.autoCloseBrackets)

        let disabled = try AxiomConfig.load(fromTOML: """
        [editor]
        auto_close_brackets = false
        """)
        XCTAssertFalse(disabled.autoCloseBrackets)

        let enabled = try AxiomConfig.load(fromTOML: """
        [editor]
        auto_close_brackets = true
        """)
        XCTAssertTrue(enabled.autoCloseBrackets)
    }

    func testAutoCloseBracketsOvertypeSkipAndPairedBackspace() throws {
        let view = try makeEditorView(text: "", fileName: "main.swift")

        view.insertText("(", replacementRange: notFoundRange)
        XCTAssertEqual(view.controller.document.rope.toString(), "()")
        XCTAssertEqual(view.controller.document.selections.primary, .caret(at: 1))

        view.insertText("[", replacementRange: notFoundRange)
        XCTAssertEqual(view.controller.document.rope.toString(), "([])")
        XCTAssertEqual(view.controller.document.selections.primary, .caret(at: 2))

        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(view.controller.document.rope.toString(), "()")
        XCTAssertEqual(view.controller.document.selections.primary, .caret(at: 1))

        view.insertText("x", replacementRange: notFoundRange)
        XCTAssertEqual(view.controller.document.rope.toString(), "(x)")
        XCTAssertEqual(view.controller.document.selections.primary, .caret(at: 2))

        view.insertText(")", replacementRange: notFoundRange)
        XCTAssertEqual(view.controller.document.rope.toString(), "(x)")
        XCTAssertEqual(view.controller.document.selections.primary, .caret(at: 3))

        view.insertText("\"", replacementRange: notFoundRange)
        XCTAssertEqual(view.controller.document.rope.toString(), "(x)\"\"")
        XCTAssertEqual(view.controller.document.selections.primary, .caret(at: 4))

        view.insertText("\"", replacementRange: notFoundRange)
        XCTAssertEqual(view.controller.document.rope.toString(), "(x)\"\"")
        XCTAssertEqual(view.controller.document.selections.primary, .caret(at: 5))
    }

    func testSelectionWrappingWithOpeningDelimiterKeepsInnerTextSelected() throws {
        let view = try makeEditorView(text: "value", fileName: "wrap.swift")
        view.controller.document.selections = SelectionSet([Selection(anchor: 0, head: 5)], primaryIndex: 0)

        view.insertText("(", replacementRange: notFoundRange)
        XCTAssertEqual(view.controller.document.rope.toString(), "(value)")
        XCTAssertEqual(view.controller.document.selections.primary, Selection(anchor: 1, head: 6))

        view.insertText("\"", replacementRange: notFoundRange)
        XCTAssertEqual(view.controller.document.rope.toString(), "(\"value\")")
        XCTAssertEqual(view.controller.document.selections.primary, Selection(anchor: 2, head: 7))
    }

    func testRustSingleQuoteDoesNotAutoCloseLifetimes() throws {
        let rustView = try makeEditorView(text: "fn foo<", fileName: "lib.rs")
        rustView.controller.document.selections = .caret(at: 7)

        rustView.insertText("'", replacementRange: notFoundRange)
        rustView.insertText("a", replacementRange: notFoundRange)
        XCTAssertEqual(rustView.controller.document.rope.toString(), "fn foo<'a")
        XCTAssertEqual(rustView.controller.document.selections.primary, .caret(at: 9))

        let swiftView = try makeEditorView(text: "", fileName: "main.swift")
        swiftView.insertText("'", replacementRange: notFoundRange)
        XCTAssertEqual(swiftView.controller.document.rope.toString(), "''")
        XCTAssertEqual(swiftView.controller.document.selections.primary, .caret(at: 1))
    }

    func testAutoCloseDisabledInConfigInsertsRawOpeningBracket() throws {
        var config = AxiomConfig.default
        config.autoCloseBrackets = false
        let view = try makeEditorView(text: "", fileName: "main.swift", config: config)

        view.insertText("(", replacementRange: notFoundRange)
        XCTAssertEqual(view.controller.document.rope.toString(), "(")
        XCTAssertEqual(view.controller.document.selections.primary, .caret(at: 1))
    }

    func testSelectNextOccurrenceAndSelectAllOccurrences() throws {
        let view = try makeEditorView(text: "alpha beta alpha gamma alpha", fileName: "test.swift")
        view.controller.document.selections = .caret(at: 2)

        view.selectNextOccurrence()
        XCTAssertEqual(view.controller.document.selections.selections, [Selection(anchor: 0, head: 5)])

        view.selectNextOccurrence()
        XCTAssertEqual(
            view.controller.document.selections.selections,
            [Selection(anchor: 0, head: 5), Selection(anchor: 11, head: 16)]
        )

        view.selectAllOccurrences()
        XCTAssertEqual(view.controller.document.selections.selections.count, 3)

        view.insertText("delta", replacementRange: notFoundRange)
        XCTAssertEqual(view.controller.document.rope.toString(), "delta beta delta gamma delta")
    }

    func testToggleLineCommentUsesLanguagePrefixAndFiresEditCallback() throws {
        let swiftView = try makeEditorView(text: "let a = 1\nlet b = 2", fileName: "sample.swift")
        var editCount = 0
        swiftView.onTextEdited = { editCount += 1 }
        swiftView.controller.document.selections = SelectionSet([Selection(anchor: 0, head: 19)], primaryIndex: 0)

        swiftView.toggleLineComment()
        XCTAssertEqual(swiftView.controller.document.rope.toString(), "// let a = 1\n// let b = 2")
        XCTAssertEqual(editCount, 1)

        swiftView.toggleLineComment()
        XCTAssertEqual(swiftView.controller.document.rope.toString(), "let a = 1\nlet b = 2")
        XCTAssertEqual(editCount, 2)

        let tomlView = try makeEditorView(text: "tab_width = 4", fileName: "config.toml")
        tomlView.toggleLineComment()
        XCTAssertEqual(tomlView.controller.document.rope.toString(), "# tab_width = 4")
    }

    func testMoveLinesAndDuplicateLinesDown() throws {
        let view = try makeEditorView(text: "first\nsecond\nthird", fileName: "lines.swift")
        view.controller.document.selections = .caret(at: 6)

        view.moveSelectedLinesUp()
        XCTAssertEqual(view.controller.document.rope.toString(), "second\nfirst\nthird")

        view.moveSelectedLinesDown()
        XCTAssertEqual(view.controller.document.rope.toString(), "first\nsecond\nthird")

        view.duplicateSelectedLinesDown()
        XCTAssertEqual(view.controller.document.rope.toString(), "first\nsecond\nsecond\nthird")
    }

    func testWordMovementAndWordDeletionCommands() throws {
        let view = try makeEditorView(text: "let count = value + 1", fileName: "words.swift")
        view.controller.document.selections = .caret(at: 0)

        view.doCommand(by: #selector(NSResponder.moveWordRight(_:)))
        XCTAssertEqual(view.controller.document.selections.primary, .caret(at: 3))

        view.doCommand(by: #selector(NSResponder.moveWordRightAndModifySelection(_:)))
        XCTAssertEqual(view.controller.document.selections.primary, Selection(anchor: 3, head: 9))

        view.doCommand(by: #selector(NSResponder.moveWordLeft(_:)))
        XCTAssertEqual(view.controller.document.selections.primary, .caret(at: 0))

        view.doCommand(by: #selector(NSResponder.deleteWordForward(_:)))
        XCTAssertEqual(view.controller.document.rope.toString(), " count = value + 1")

        view.controller.document.moveToLineEnd(extendingSelection: false)
        view.doCommand(by: #selector(NSResponder.deleteWordBackward(_:)))
        XCTAssertEqual(view.controller.document.rope.toString(), " count = value + ")
    }

    func testStatusBarDisplaysSelectionCountForMultiCursorOccurrences() throws {
        let view = try makeEditorView(text: "foo bar foo baz foo", fileName: "multi.swift")
        let statusBar = StatusBarView()
        view.controller.document.selections = .caret(at: 1)

        view.selectAllOccurrences()
        statusBar.update(controller: view.controller)

        XCTAssertEqual(view.controller.document.selections.selections.count, 3)
        XCTAssertTrue(statusBar.cursorLabel.stringValue.contains("3 selections"))
    }

    func testToggleWordWrapCommandAndVisualRowCursorNavigation() throws {
        let registry = CommandRegistry()
        let descriptor = try XCTUnwrap(registry.command(withID: "view.toggleWordWrap"))
        XCTAssertEqual(descriptor.defaultBinding, KeystrokeBinding.parse("Option+Z"))

        let view = try makeEditorView(
            text: "hello world swift\nsecond",
            config: AxiomConfig(wordWrap: .off, wordWrapColumn: 8)
        )
        XCTAssertFalse(view.viewport.isSoftWrapEnabled)

        view.toggleWordWrap()
        XCTAssertTrue(view.viewport.isSoftWrapEnabled)
        XCTAssertEqual(view.viewport.wordWrap, .viewport)

        let columnView = try makeEditorView(
            text: "hello world swift\nsecond",
            config: AxiomConfig(wordWrap: .column, wordWrapColumn: 8)
        )
        columnView.controller.document.selections = .caret(at: 2)
        columnView.doCommand(by: #selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(columnView.controller.document.selections.primary.head, 8)
        columnView.doCommand(by: #selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(columnView.controller.document.selections.primary.head, 2)

        view.toggleWordWrap()
        XCTAssertFalse(view.viewport.isSoftWrapEnabled)

        let tempDir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let configURL = tempDir.appending(path: "config.toml")
        let settings = SettingsWindowController(configFileURL: configURL, fallbackConfig: .default)
        settings.wordWrapPopUp.selectItem(at: 2)
        settings.wordWrapPopUp.sendAction(settings.wordWrapPopUp.action, to: settings.wordWrapPopUp.target)
        XCTAssertEqual(settings.currentConfig.wordWrap, .column)
        let saved = try AxiomConfig.load(fromTOML: try String(contentsOf: configURL, encoding: .utf8))
        XCTAssertEqual(saved.wordWrap, .column)
    }
}
