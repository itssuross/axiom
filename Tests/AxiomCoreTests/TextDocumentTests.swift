import XCTest
@testable import AxiomCore

final class TextDocumentTests: XCTestCase {
    func testGraphemeMovementSelectionAndDeletion() {
        let family = "👨‍👩‍👧"
        let accent = "e\u{301}"
        let familyEnd = family.utf8.count
        let accentEnd = familyEnd + accent.utf8.count
        let text = family + accent + "\r\nZ"
        var document = TextDocument(text: text)
        document.moveRight()
        XCTAssertEqual(document.selections.primary.head, familyEnd)
        document.moveLeft()
        XCTAssertEqual(document.selections.primary.head, 0)
        document.moveRight(extendingSelection: true)
        document.moveRight(extendingSelection: true)
        XCTAssertEqual(document.selections.primary.range, 0..<accentEnd)
        document.moveLeft(extendingSelection: true)
        XCTAssertEqual(document.selections.primary.range, 0..<familyEnd)
        document.moveRight()
        document.deleteBackward()
        XCTAssertEqual(document.rope.toString(), accent + "\r\nZ")
        document.deleteForward()
        XCTAssertEqual(document.rope.toString(), "\r\nZ")
        document.moveRight()
        XCTAssertEqual(document.selections.primary.head, 2)
        document.deleteBackward()
        XCTAssertEqual(document.rope.toString(), "Z")
    }

    func testExtendSelectionFromInsideJoinedClusterSelectsTheWholeCluster() {
        let text = "👨‍👩‍👧"
        var document = TextDocument(text: text)
        document.selections = .caret(at: 4)
        document.moveRight(extendingSelection: true)
        XCTAssertEqual(document.selections.primary, Selection(anchor: 0, head: text.utf8.count))
        document.selections = .caret(at: 4)
        document.moveLeft(extendingSelection: true)
        XCTAssertEqual(document.selections.primary, Selection(anchor: text.utf8.count, head: 0))
    }

    func testDeleteFromInsideJoinedClusterRemovesWholeCluster() {
        for backward in [true, false] {
            var document = TextDocument(text: "👨‍👩‍👧!")
            document.selections = SelectionSet([.caret(at: 4)])
            if backward {
                document.deleteBackward()
            } else {
                document.deleteForward()
            }
            XCTAssertEqual(document.rope.toString(), "!")
        }
    }

    func testSelectionProperties() {
        let forward = Selection(anchor: 2, head: 7)
        XCTAssertEqual(forward.start, 2)
        XCTAssertEqual(forward.end, 7)
        XCTAssertEqual(forward.range, 2..<7)
        XCTAssertFalse(forward.isCaret)
        XCTAssertFalse(forward.isReversed)

        let reversed = Selection(anchor: 9, head: 4)
        XCTAssertEqual(reversed.start, 4)
        XCTAssertEqual(reversed.end, 9)
        XCTAssertEqual(reversed.range, 4..<9)
        XCTAssertFalse(reversed.isCaret)
        XCTAssertTrue(reversed.isReversed)

        let caret = Selection.caret(at: 5)
        XCTAssertEqual(caret.start, 5)
        XCTAssertEqual(caret.end, 5)
        XCTAssertTrue(caret.isCaret)
        XCTAssertFalse(caret.isReversed)
    }

    func testSelectionSetEmptyFallbackAndSorting() {
        let empty = SelectionSet([])
        XCTAssertEqual(empty.selections, [.caret(at: 0)])
        XCTAssertEqual(empty.primaryIndex, 0)
        XCTAssertEqual(empty.primary, .caret(at: 0))

        let unsorted = SelectionSet(
            [
                .caret(at: 12),
                Selection(anchor: 2, head: 5),
                .caret(at: 8),
            ],
            primaryIndex: 0
        )
        XCTAssertEqual(
            unsorted.selections,
            [
                Selection(anchor: 2, head: 5),
                .caret(at: 8),
                .caret(at: 12),
            ]
        )
        XCTAssertEqual(unsorted.primaryIndex, 2)
        XCTAssertEqual(unsorted.primary, .caret(at: 12))
    }

    func testSelectionSetMergesOverlappingAndTouchingCarets() {
        let overlapping = SelectionSet(
            [
                Selection(anchor: 1, head: 5),
                Selection(anchor: 7, head: 4),
                Selection(anchor: 10, head: 12),
            ],
            primaryIndex: 1
        )
        XCTAssertEqual(
            overlapping.selections,
            [
                Selection(anchor: 7, head: 1),
                Selection(anchor: 10, head: 12),
            ]
        )
        XCTAssertEqual(overlapping.primaryIndex, 0)
        XCTAssertEqual(overlapping.primary, Selection(anchor: 7, head: 1))

        let touchingCarets = SelectionSet(
            [
                .caret(at: 5),
                .caret(at: 5),
                Selection(anchor: 5, head: 9),
                .caret(at: 9),
            ],
            primaryIndex: 3
        )
        XCTAssertEqual(touchingCarets.selections, [Selection(anchor: 5, head: 9)])
        XCTAssertEqual(touchingCarets.primaryIndex, 0)
    }

    func testSelectionSetKeepsAdjacentNonEmptyRangesDisjoint() {
        let adjacent = SelectionSet(
            [
                Selection(anchor: 0, head: 3),
                Selection(anchor: 3, head: 6),
            ],
            primaryIndex: 0
        )
        XCTAssertEqual(
            adjacent.selections,
            [
                Selection(anchor: 0, head: 3),
                Selection(anchor: 3, head: 6),
            ]
        )
        XCTAssertEqual(adjacent.primaryIndex, 0)
    }

    func testSelectionSetAddingAndClamping() {
        let base = SelectionSet([.caret(at: 2), .caret(at: 10)], primaryIndex: 0)
        let added = base.adding(.caret(at: 6))
        XCTAssertEqual(added.selections, [.caret(at: 2), .caret(at: 6), .caret(at: 10)])
        XCTAssertEqual(added.primaryIndex, 1)
        XCTAssertEqual(added.primary, .caret(at: 6))

        let mergedAdd = added.adding(Selection(anchor: 4, head: 8))
        XCTAssertEqual(
            mergedAdd.selections,
            [.caret(at: 2), Selection(anchor: 4, head: 8), .caret(at: 10)]
        )
        XCTAssertEqual(mergedAdd.primaryIndex, 1)

        let clamped = mergedAdd.clamped(to: 5)
        XCTAssertEqual(clamped.selections, [.caret(at: 2), Selection(anchor: 4, head: 5)])
        XCTAssertEqual(clamped.primaryIndex, 1)
    }

    func testMultiCursorInsertWithUTF8EmojisAndCJK() {
        var doc = TextDocument(text: "🦀a漢b🚀")
        // Byte offsets: "🦀" = 0..<4, "a" = 4..<5, "漢" = 5..<8, "b" = 8..<9, "🚀" = 9..<13
        doc.selections = SelectionSet([
            .caret(at: 0),
            .caret(at: 5),
            .caret(at: 9),
            .caret(at: 13),
        ])

        doc.insertText("字")
        XCTAssertEqual(doc.rope.toString(), "字🦀a字漢b字🚀字")
        XCTAssertEqual(
            doc.selections.selections,
            [
                .caret(at: 3),
                .caret(at: 11),
                .caret(at: 18),
                .caret(at: 25),
            ]
        )
    }

    func testMultiCursorDeleteBackwardAndForwardWithMultibyteUTF8() {
        var doc = TextDocument(text: "🦀a漢b🚀c")
        // Offsets: 🦀(0..4), a(4..5), 漢(5..8), b(8..9), 🚀(9..13), c(13..14)
        doc.selections = SelectionSet([
            .caret(at: 4),
            .caret(at: 8),
            .caret(at: 13),
        ])

        doc.deleteBackward()
        XCTAssertEqual(doc.rope.toString(), "abc")
        XCTAssertEqual(
            doc.selections.selections,
            [.caret(at: 0), .caret(at: 1), .caret(at: 2)]
        )

        var forwardDoc = TextDocument(text: "🦀x漢y🚀z")
        forwardDoc.selections = SelectionSet([
            .caret(at: 0),
            .caret(at: 5),
            .caret(at: 9),
        ])
        forwardDoc.deleteForward()
        XCTAssertEqual(forwardDoc.rope.toString(), "xyz")
        XCTAssertEqual(
            forwardDoc.selections.selections,
            [.caret(at: 0), .caret(at: 1), .caret(at: 2)]
        )
    }

    func testMultiCursorNewlineWithAutoIndentAndTabInsertion() {
        var doc = TextDocument(text: "  one\n\ttwo\n    three", tabWidth: 2, insertSpaces: true, autoIndent: true)
        // Line 0: "  one" (0..<5), '\n' at 5
        // Line 1: "\ttwo" (6..<10), '\n' at 10
        // Line 2: "    three" (11..<20)
        doc.selections = SelectionSet([
            .caret(at: 5),
            .caret(at: 10),
            .caret(at: 20),
        ])

        doc.insertNewline()
        XCTAssertEqual(doc.rope.toString(), "  one\n  \n\ttwo\n\t\n    three\n    ")

        doc.insertTab()
        XCTAssertEqual(doc.rope.toString(), "  one\n    \n\ttwo\n\t  \n    three\n      ")

        doc.insertSpaces = false
        doc.autoIndent = false
        doc.insertNewline()
        doc.insertTab()
        XCTAssertEqual(doc.rope.toString(), "  one\n    \n\t\n\ttwo\n\t  \n\t\n    three\n      \n\t")
    }

    func testScalarAccurateHorizontalMovementAndSelectionExtension() {
        var doc = TextDocument(text: "a🦀漢b")
        // Offsets: 0, 1, 5, 8, 9
        doc.moveRight()
        XCTAssertEqual(doc.selections.primary, .caret(at: 1))

        doc.moveRight(extendingSelection: true)
        XCTAssertEqual(doc.selections.primary, Selection(anchor: 1, head: 5))

        doc.moveRight(extendingSelection: true)
        XCTAssertEqual(doc.selections.primary, Selection(anchor: 1, head: 8))

        // Non-extending moveLeft collapses to selection start.
        doc.moveLeft()
        XCTAssertEqual(doc.selections.primary, .caret(at: 1))

        // Extend backward (reversed selection).
        doc.moveLeft(extendingSelection: true)
        XCTAssertEqual(doc.selections.primary, Selection(anchor: 1, head: 0))
        XCTAssertTrue(doc.selections.primary.isReversed)

        // Non-extending moveRight collapses to selection end.
        doc.moveRight()
        XCTAssertEqual(doc.selections.primary, .caret(at: 1))
    }

    func testVerticalMovementAcrossShortLongAndMultibyteLines() {
        var doc = TextDocument(text: "abcdef\nxy\n🦀🦀\n123456")
        // Line 0: 0..<6 ("abcdef"), '\n' at 6
        // Line 1: 7..<9 ("xy"), '\n' at 9
        // Line 2: 10..<18 ("🦀🦀"), '\n' at 18
        // Line 3: 19..<25 ("123456")
        doc.selections = .caret(at: 5) // line 0, col 5

        doc.moveDown()
        XCTAssertEqual(doc.selections.primary, .caret(at: 9)) // clamped to end of "xy" (col 2)

        doc.moveDown()
        // Line 2 has "🦀🦀" (8 bytes); col 2 lies inside first 4-byte emoji and snaps to boundary 10.
        XCTAssertEqual(doc.selections.primary, .caret(at: 10))

        doc.selections = .caret(at: 23) // line 3, col 4 ("5")
        doc.moveUp()
        XCTAssertEqual(doc.selections.primary, .caret(at: 14)) // line 2, col 4 (between the two emojis)

        doc.moveToLineStart()
        XCTAssertEqual(doc.selections.primary, .caret(at: 10))

        doc.moveToLineEnd(extendingSelection: true)
        XCTAssertEqual(doc.selections.primary, Selection(anchor: 10, head: 18))

        doc.moveToDocumentStart()
        XCTAssertEqual(doc.selections.primary, .caret(at: 0))
        doc.moveUp()
        XCTAssertEqual(doc.selections.primary, .caret(at: 0))

        doc.moveToDocumentEnd()
        XCTAssertEqual(doc.selections.primary, .caret(at: 25))
        doc.moveDown()
        XCTAssertEqual(doc.selections.primary, .caret(at: 25))

        doc.selectAll()
        XCTAssertEqual(doc.selections.primary, Selection(anchor: 0, head: 25))
    }

    func testUndoRedoCoalescingAndDirtyState() {
        var doc = TextDocument(text: "")
        XCTAssertFalse(doc.isDirty)
        XCTAssertFalse(doc.undoHistory.canUndo)

        // Typing within 500ms coalesces into a single undo entry.
        doc.insertText("h", timestampNanoseconds: 100_000_000)
        doc.insertText("i", timestampNanoseconds: 300_000_000)
        doc.insertText("!", timestampNanoseconds: 500_000_000)
        XCTAssertEqual(doc.rope.toString(), "hi!")
        XCTAssertTrue(doc.isDirty)

        // Typing after >500ms starts a new undo entry.
        doc.insertText(" ", timestampNanoseconds: 1_100_000_000)
        doc.insertText("a", timestampNanoseconds: 1_200_000_000)
        XCTAssertEqual(doc.rope.toString(), "hi! a")

        // Newline breaks coalescing and creates its own undo entry.
        doc.insertNewline(timestampNanoseconds: 1_300_000_000)
        XCTAssertEqual(doc.rope.toString(), "hi! a\n")

        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.rope.toString(), "hi! a")
        XCTAssertTrue(doc.isDirty)

        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.rope.toString(), "hi!")
        XCTAssertTrue(doc.isDirty)

        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.rope.toString(), "")
        XCTAssertFalse(doc.isDirty)
        XCTAssertFalse(doc.undo())

        // Redo restores state and updates isDirty.
        XCTAssertTrue(doc.redo())
        XCTAssertEqual(doc.rope.toString(), "hi!")
        XCTAssertTrue(doc.isDirty)

        doc.markSaved()
        XCTAssertFalse(doc.isDirty)

        // New edit clears redo stack.
        XCTAssertTrue(doc.undoHistory.canRedo)
        doc.insertText("?", timestampNanoseconds: 1_400_000_000)
        XCTAssertFalse(doc.undoHistory.canRedo)
        XCTAssertTrue(doc.isDirty)
        XCTAssertEqual(doc.rope.toString(), "hi!?")

        // Undoing back to saved state clears isDirty.
        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.rope.toString(), "hi!")
        XCTAssertFalse(doc.isDirty)
    }

    func testUndoHistoryMaxEntriesBound() {
        var history = UndoHistory(maxEntries: 2)
        history.recordBeforeEdit(rope: Rope("0"), selections: .caret(at: 0), kind: .none)
        history.recordBeforeEdit(rope: Rope("1"), selections: .caret(at: 1), kind: .none)
        history.recordBeforeEdit(rope: Rope("2"), selections: .caret(at: 1), kind: .none)

        let firstUndo = history.undo(currentRope: Rope("3"), currentSelections: .caret(at: 1))
        XCTAssertEqual(firstUndo?.rope.toString(), "2")

        let secondUndo = history.undo(currentRope: Rope("2"), currentSelections: .caret(at: 1))
        XCTAssertEqual(secondUndo?.rope.toString(), "1")

        XCTAssertNil(history.undo(currentRope: Rope("1"), currentSelections: .caret(at: 1)))
    }
    func testOverlappingWordDeletionsRestoreBothCaretsOnUndo() {
        let original = SelectionSet([.caret(at: 1), .caret(at: 3)])

        var backward = TextDocument(text: "abcde!")
        backward.selections = original
        backward.deleteWordBackward()
        XCTAssertEqual(backward.rope.toString(), "de!")
        XCTAssertEqual(backward.selections, .caret(at: 0))
        XCTAssertTrue(backward.undo())
        XCTAssertEqual(backward.rope.toString(), "abcde!")
        XCTAssertEqual(backward.selections, original)

        var forward = TextDocument(text: "abcde!")
        forward.selections = original
        forward.deleteWordForward()
        XCTAssertEqual(forward.rope.toString(), "a!")
        XCTAssertEqual(forward.selections, .caret(at: 1))
        XCTAssertTrue(forward.undo())
        XCTAssertEqual(forward.rope.toString(), "abcde!")
        XCTAssertEqual(forward.selections, original)
    }

    func testLineEndAndReturnPreserveExistingTerminators() {
        for newline in ["\r\n", "\n"] {
            var document = TextDocument(text: "a\(newline)b")
            document.moveToLineEnd()
            document.insertText("X")
            document.moveToDocumentEnd()
            document.insertNewline()
            XCTAssertEqual(Array(document.rope.toString().utf8), Array("aX\(newline)b\(newline)".utf8))
        }
    }

    func testMovingSelectionBreaksTypingUndoCoalescing() {
        let movedSelections: [SelectionSet] = [
            .caret(at: 4),
            SelectionSet([Selection(anchor: 3, head: 4)]),
        ]
        for selection in movedSelections {
            var document = TextDocument(text: "abc")
            document.insertText("X", timestampNanoseconds: 1)
            document.selections = selection
            document.insertText("Y", timestampNanoseconds: 2)
            XCTAssertTrue(document.undo())
            XCTAssertEqual(document.rope.toString(), "Xabc")
            XCTAssertEqual(document.selections, selection)
            XCTAssertTrue(document.undo())
            XCTAssertEqual(document.rope.toString(), "abc")
        }
    }

    func testSingleRegexReplacementUsesTheSameCapturesAsReplaceAll() throws {
        let pattern = #"([a-z]+)([0-9]+)(z)?"#
        let replacement = "$2-$1-$0-$3"
        let options = BufferSearchOptions(isRegex: true)
        var single = TextDocument(text: "abc123")
        var all = single
        let match = try XCTUnwrap(BufferSearcher.findAll(pattern: pattern, in: single.rope, options: options).first)
        try single.replaceMatch(match, with: replacement, isRegex: true)
        XCTAssertEqual(try all.replaceAllMatches(pattern: pattern, with: replacement, options: options), 1)
        XCTAssertEqual(single.rope.toString(), "123-abc-abc123-")
        XCTAssertEqual(single.rope.toString(), all.rope.toString())
    }

}
