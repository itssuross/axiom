import XCTest
@testable import AxiomCore

final class LineEditingOperationsTests: XCTestCase {
    func testMoveUpAndDownPreserveReversedSelectionAcrossLineEndings() {
        let selection = SelectionSet([Selection(anchor: 9, head: 4)])
        assertEdit(
            "α\r\nbee\r\ncat", selection,
            changesTo: "bee\r\nα\r\ncat", SelectionSet([Selection(anchor: 5, head: 0)])
        ) { $0.moveSelectedLinesUp() }
        assertEdit(
            "α\r\nbee\r\ncat", selection,
            changesTo: "α\r\ncat\r\nbee", SelectionSet([Selection(anchor: 12, head: 9)])
        ) { $0.moveSelectedLinesDown() }
    }

    func testMoveSeparateBlocksPreservesBothCaretColumns() {
        assertEdit(
            "a\nbb\nccc\ndddd\nend", SelectionSet([.caret(at: 3), .caret(at: 11)], primaryIndex: 0),
            changesTo: "a\nccc\nbb\nend\ndddd", SelectionSet([.caret(at: 7), .caret(at: 15)], primaryIndex: 0)
        ) { $0.moveSelectedLinesDown() }
    }

    func testMoveAtTopAndBottomDoesNotCreateUndoHistory() {
        var document = TextDocument(text: "top\nbottom")
        document.selections = .caret(at: 1)
        let atTop = document
        document.moveSelectedLinesUp()
        XCTAssertEqual(document, atTop)

        document.selections = .caret(at: document.rope.byteCount)
        let atBottom = document
        document.moveSelectedLinesDown()
        XCTAssertEqual(document, atBottom)
        XCTAssertFalse(document.undo())
    }

    func testDuplicateCaretsCopiesEachLineOnceAndKeepsColumns() {
        assertEdit(
            "abc\nxy\nlast", SelectionSet([.caret(at: 1), .caret(at: 2), .caret(at: 6)]),
            changesTo: "abc\nabc\nxy\nxy\nlast", SelectionSet([.caret(at: 5), .caret(at: 6), .caret(at: 13)])
        ) { $0.duplicateSelectionOrLine() }
        assertEdit("aa\nlast", .caret(at: 5), changesTo: "aa\nlast\nlast", .caret(at: 10)) {
            $0.duplicateSelectionOrLine()
        }
    }

    func testDuplicateSelectionInlinePreservesReversedUTF8Range() {
        assertEdit(
            "a🦀b", SelectionSet([Selection(anchor: 5, head: 1)]),
            changesTo: "a🦀🦀b", SelectionSet([Selection(anchor: 9, head: 5)])
        ) { $0.duplicateSelectionOrLine() }
    }

    func testDeleteLinesHonorsExclusiveSelectionEndAndRemovesFinalSeparator() {
        assertEdit(
            "aa\nbb\ncc\n", SelectionSet([Selection(anchor: 6, head: 1)]),
            changesTo: "cc\n", .caret(at: 0)
        ) { $0.deleteSelectedLines() }
        assertEdit("one\r\ntwo", .caret(at: 7), changesTo: "one", .caret(at: 3)) { $0.deleteSelectedLines() }
        assertEdit("one\n", .caret(at: 4), changesTo: "one", .caret(at: 3)) { $0.deleteSelectedLines() }
        assertEdit("only", .caret(at: 2), changesTo: "", .caret(at: 0)) { $0.deleteSelectedLines() }
    }

    func testJoinLinesReplacesSeparatorAndIndentWithOneSpace() {
        assertEdit("a🦀\n \tb\nc", .caret(at: 1), changesTo: "a🦀 b\nc", .caret(at: 1)) { $0.joinLines() }
        assertEdit("ab\r\n    cd", .caret(at: 2), changesTo: "ab cd", .caret(at: 2)) { $0.joinLines() }

        var document = TextDocument(text: "only")
        document.joinLines()
        XCTAssertEqual(document.rope.toString(), "only")
        XCTAssertFalse(document.undo())
    }

    func testIndentAndOutdentEachUndoInOneStepAndPreserveSelectionDirection() {
        let original = SelectionSet([Selection(anchor: 5, head: 0)])
        let indented = SelectionSet([Selection(anchor: 9, head: 2)])
        assertEdit("a\n b\nc", original, changesTo: "  a\n   b\nc", indented) {
            $0.indentSelectedLines(tabWidth: 2, insertSpaces: true)
        }
        assertEdit("  a\n   b\nc", indented, changesTo: "a\n b\nc", original) {
            $0.outdentSelectedLines(tabWidth: 2)
        }
    }

    func testIndentWithTabAndOutdentMixedWhitespace() {
        assertEdit("xyz", .caret(at: 1), changesTo: "\txyz", .caret(at: 2)) {
            $0.indentSelectedLines(tabWidth: 4, insertSpaces: false)
        }
        assertEdit(" \tx\n  y", SelectionSet([.caret(at: 1), .caret(at: 6)]),
                   changesTo: "x\ny", SelectionSet([.caret(at: 0), .caret(at: 2)])) {
            $0.outdentSelectedLines(tabWidth: 4)
        }
    }

    private func assertEdit(
        _ text: String,
        _ selections: SelectionSet,
        changesTo expectedText: String,
        _ expectedSelections: SelectionSet,
        file: StaticString = #filePath,
        line: UInt = #line,
        edit: (inout TextDocument) -> Void
    ) {
        var document = TextDocument(text: text)
        document.selections = selections

        edit(&document)
        XCTAssertEqual(document.rope.toString(), expectedText, file: file, line: line)
        XCTAssertEqual(document.selections, expectedSelections, file: file, line: line)
        XCTAssertTrue(document.isDirty, file: file, line: line)
        XCTAssertTrue(document.undo(), file: file, line: line)
        XCTAssertEqual(document.rope.toString(), text, file: file, line: line)
        XCTAssertEqual(document.selections, selections, file: file, line: line)
        XCTAssertFalse(document.isDirty, file: file, line: line)
        XCTAssertFalse(document.undo(), file: file, line: line)
        XCTAssertTrue(document.redo(), file: file, line: line)
        XCTAssertEqual(document.rope.toString(), expectedText, file: file, line: line)
        XCTAssertEqual(document.selections, expectedSelections, file: file, line: line)
        XCTAssertFalse(document.redo(), file: file, line: line)
    }
}
