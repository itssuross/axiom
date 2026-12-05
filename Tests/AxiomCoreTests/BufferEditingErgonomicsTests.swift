import XCTest
@testable import AxiomCore

final class BufferEditingErgonomicsTests: XCTestCase {
    func testBufferSearcherLiteralCaseAndWholeWord() throws {
        let rope = Rope("foo Foo foobar _foo bar_foo\nFOO")

        XCTAssertEqual(try BufferSearcher.findAll(pattern: "", in: rope), [])

        let insensitive = try BufferSearcher.findAll(
            pattern: "foo",
            in: rope,
            options: BufferSearchOptions(isCaseSensitive: false)
        )
        XCTAssertEqual(insensitive.count, 6)
        XCTAssertEqual(insensitive[0].byteRange, 0..<3)
        XCTAssertEqual(
            insensitive[0].textRange,
            TextRange(start: TextPoint(line: 0, utf8Column: 0), end: TextPoint(line: 0, utf8Column: 3))
        )
        XCTAssertEqual(
            insensitive[5].textRange,
            TextRange(start: TextPoint(line: 1, utf8Column: 0), end: TextPoint(line: 1, utf8Column: 3))
        )

        let sensitive = try BufferSearcher.findAll(
            pattern: "foo",
            in: rope,
            options: BufferSearchOptions(isCaseSensitive: true)
        )
        XCTAssertEqual(sensitive.map(\.byteRange), [0..<3, 8..<11, 16..<19, 24..<27])

        let wholeWord = try BufferSearcher.findAll(
            pattern: "foo",
            in: rope,
            options: BufferSearchOptions(isCaseSensitive: false, isWholeWord: true)
        )
        XCTAssertEqual(wholeWord.map(\.byteRange), [0..<3, 4..<7, 28..<31])
    }

    func testBufferSearcherRegexMultibyteAndError() throws {
        let rope = Rope("🦀 count=42\n漢 count=7")
        let matches = try BufferSearcher.findAll(
            pattern: #"count=(\d+)"#,
            in: rope,
            options: BufferSearchOptions(isCaseSensitive: true, isRegex: true)
        )
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(rope.slice(byteRange: matches[0].byteRange), "count=42")
        XCTAssertEqual(matches[0].byteRange, 5..<13)
        XCTAssertEqual(
            matches[0].textRange,
            TextRange(start: TextPoint(line: 0, utf8Column: 5), end: TextPoint(line: 0, utf8Column: 13))
        )
        XCTAssertEqual(rope.slice(byteRange: matches[1].byteRange), "count=7")
        XCTAssertEqual(
            matches[1].textRange,
            TextRange(start: TextPoint(line: 1, utf8Column: 4), end: TextPoint(line: 1, utf8Column: 11))
        )

        XCTAssertThrowsError(
            try BufferSearcher.findAll(
                pattern: "[unclosed",
                in: rope,
                options: BufferSearchOptions(isRegex: true)
            )
        ) { error in
            guard case BufferSearchError.invalidRegex = error else {
                XCTFail("Expected invalidRegex error, got \(error)")
                return
            }
        }
    }

    func testBufferSearcherNextAndPreviousWrapAround() throws {
        let rope = Rope("alpha beta alpha gamma alpha")

        let first = try BufferSearcher.nextMatch(pattern: "alpha", in: rope, from: 0)
        XCTAssertEqual(first?.index, 0)
        XCTAssertEqual(first?.totalCount, 3)
        XCTAssertEqual(first?.match.byteRange, 0..<5)

        let second = try BufferSearcher.nextMatch(pattern: "alpha", in: rope, from: 5)
        XCTAssertEqual(second?.index, 1)
        XCTAssertEqual(second?.match.byteRange, 11..<16)

        let wrappedNext = try BufferSearcher.nextMatch(pattern: "alpha", in: rope, from: 25, wrapAround: true)
        XCTAssertEqual(wrappedNext?.index, 0)
        XCTAssertEqual(wrappedNext?.match.byteRange, 0..<5)

        let noWrapNext = try BufferSearcher.nextMatch(pattern: "alpha", in: rope, from: 25, wrapAround: false)
        XCTAssertNil(noWrapNext)

        let prev = try BufferSearcher.previousMatch(pattern: "alpha", in: rope, before: 23)
        XCTAssertEqual(prev?.index, 1)
        XCTAssertEqual(prev?.match.byteRange, 11..<16)

        let wrappedPrev = try BufferSearcher.previousMatch(pattern: "alpha", in: rope, before: 0, wrapAround: true)
        XCTAssertEqual(wrappedPrev?.index, 2)
        XCTAssertEqual(wrappedPrev?.match.byteRange, 23..<28)

        let noWrapPrev = try BufferSearcher.previousMatch(pattern: "alpha", in: rope, before: 0, wrapAround: false)
        XCTAssertNil(noWrapPrev)
    }

    func testReplaceMatchAndReplaceAllWithUndoRedo() throws {
        var doc = TextDocument(text: "foo12 bar34 foo56")
        let first = try XCTUnwrap(BufferSearcher.nextMatch(pattern: "foo", in: doc.rope, from: 0)?.match)
        try doc.replaceMatch(first, with: "baz")
        XCTAssertEqual(doc.rope.toString(), "baz12 bar34 foo56")

        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.rope.toString(), "foo12 bar34 foo56")

        let replacedCount = try doc.replaceAllMatches(
            pattern: #"([a-z]+)(\d+)"#,
            with: "$2:$1",
            options: BufferSearchOptions(isCaseSensitive: true, isRegex: true)
        )
        XCTAssertEqual(replacedCount, 3)
        XCTAssertEqual(doc.rope.toString(), "12:foo 34:bar 56:foo")

        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.rope.toString(), "foo12 bar34 foo56")

        XCTAssertTrue(doc.redo())
        XCTAssertEqual(doc.rope.toString(), "12:foo 34:bar 56:foo")
    }

    func testBracketMatcherNestedAndBeforeOrAtCaret() {
        let rope = Rope("func f(a: [Int]) { return (a[0]) }")

        // Caret right after outer '(' at index 6 -> caret at 7
        let outerParen = BracketMatcher.findMatchingBrackets(in: rope, caretByteOffset: 7)
        XCTAssertEqual(outerParen?.openByteOffset, 6)
        XCTAssertEqual(outerParen?.closeByteOffset, 15)

        // Caret right before '[' at index 10
        let arrayBracket = BracketMatcher.findMatchingBrackets(in: rope, caretByteOffset: 10)
        XCTAssertEqual(arrayBracket?.openByteOffset, 10)
        XCTAssertEqual(arrayBracket?.closeByteOffset, 14)

        // Caret right after closing '}' at end of buffer
        let outerBrace = BracketMatcher.findMatchingBrackets(in: rope, caretByteOffset: rope.byteCount)
        XCTAssertEqual(outerBrace?.openByteOffset, 17)
        XCTAssertEqual(outerBrace?.closeByteOffset, 33)

        XCTAssertEqual(BracketMatcher.closingPair(for: "("), ")")
        XCTAssertEqual(BracketMatcher.closingPair(for: "["), "]")
        XCTAssertEqual(BracketMatcher.closingPair(for: "{"), "}")
        XCTAssertEqual(BracketMatcher.closingPair(for: "\""), "\"")
        XCTAssertEqual(BracketMatcher.closingPair(for: "'"), "'")
        XCTAssertNil(BracketMatcher.closingPair(for: "a"))

        XCTAssertTrue(BracketMatcher.isClosingDelimiter(")"))
        XCTAssertTrue(BracketMatcher.isClosingDelimiter("]"))
        XCTAssertTrue(BracketMatcher.isClosingDelimiter("}"))
        XCTAssertTrue(BracketMatcher.isClosingDelimiter("\""))
        XCTAssertTrue(BracketMatcher.isClosingDelimiter("'"))
        XCTAssertFalse(BracketMatcher.isClosingDelimiter("("))
    }

    func testBracketMatcherIgnoresStringsAndLineComments() {
        let source = """
        let s = "unmatched ) \\" ( " // comment with ) and ]
        let c = ')'
        let ok = (1 + 2)
        """
        let rope = Rope(source)
        let openOffset = try! XCTUnwrap(BufferSearcher.nextMatch(pattern: "(1", in: rope, from: 0)?.match.byteRange.lowerBound)
        let closeOffset = rope.byteCount - 1

        let forward = BracketMatcher.findMatchingBrackets(in: rope, caretByteOffset: openOffset)
        XCTAssertEqual(forward?.openByteOffset, openOffset)
        XCTAssertEqual(forward?.closeByteOffset, closeOffset)

        let backward = BracketMatcher.findMatchingBrackets(in: rope, caretByteOffset: rope.byteCount)
        XCTAssertEqual(backward?.openByteOffset, openOffset)
        XCTAssertEqual(backward?.closeByteOffset, closeOffset)

        // Caret on a bracket inside a string literal should not match.
        let stringParenOffset = try! XCTUnwrap(BufferSearcher.nextMatch(pattern: "unmatched )", in: rope, from: 0)?.match.byteRange.upperBound)
        XCTAssertNil(BracketMatcher.findMatchingBrackets(in: rope, caretByteOffset: stringParenOffset))
    }

    func testSelectNextOccurrenceAndWrapAround() {
        var doc = TextDocument(text: "let val = 1\nprint(val)\nreturn val")
        // Caret inside second "val" on line 1 (offset 19)
        doc.selections = .caret(at: 19)

        // First Cmd+D selects word under caret ("val" at 18..<21)
        doc.selectNextOccurrence()
        XCTAssertEqual(doc.selections.selections, [Selection(anchor: 18, head: 21)])

        // Second Cmd+D adds third "val" at 30..<33
        doc.selectNextOccurrence()
        XCTAssertEqual(
            doc.selections.selections,
            [Selection(anchor: 18, head: 21), Selection(anchor: 30, head: 33)]
        )

        // Third Cmd+D wraps around to first "val" at 4..<7
        doc.selectNextOccurrence()
        XCTAssertEqual(
            doc.selections.selections,
            [
                Selection(anchor: 4, head: 7),
                Selection(anchor: 18, head: 21),
                Selection(anchor: 30, head: 33),
            ]
        )

        // Fourth Cmd+D is a no-op since all occurrences are already selected
        doc.selectNextOccurrence()
        XCTAssertEqual(doc.selections.selections.count, 3)

        doc.insertText("num")
        XCTAssertEqual(doc.rope.toString(), "let num = 1\nprint(num)\nreturn num")
    }

    func testSelectAllOccurrences() {
        var doc = TextDocument(text: "item + item + item")
        doc.selections = .caret(at: 1)

        doc.selectAllOccurrences()
        XCTAssertEqual(
            doc.selections.selections,
            [
                Selection(anchor: 0, head: 4),
                Selection(anchor: 7, head: 11),
                Selection(anchor: 14, head: 18),
            ]
        )
        doc.insertText("x")
        XCTAssertEqual(doc.rope.toString(), "x + x + x")
    }

    func testToggleLineCommentSingleAndMultiLineIndentation() {
        var doc = TextDocument(text: "    let a = 1\n        let b = 2\n\n    let c = 3")
        // Single-line comment & uncomment
        doc.selections = .caret(at: 6)
        doc.toggleLineComment(prefix: "//")
        XCTAssertEqual(doc.rope.toString(), "    // let a = 1\n        let b = 2\n\n    let c = 3")
        XCTAssertEqual(doc.selections.primary, .caret(at: 9))

        doc.toggleLineComment(prefix: "//")
        XCTAssertEqual(doc.rope.toString(), "    let a = 1\n        let b = 2\n\n    let c = 3")
        XCTAssertEqual(doc.selections.primary, .caret(at: 6))

        // Multi-line comment aligns at minimum common leading indentation (4 spaces), skipping blank line
        doc.selections = SelectionSet([Selection(anchor: 0, head: doc.rope.byteCount)])
        doc.toggleLineComment(prefix: "//")
        XCTAssertEqual(
            doc.rope.toString(),
            "    // let a = 1\n    //     let b = 2\n\n    // let c = 3"
        )

        // Multi-line uncomment restores original text
        doc.toggleLineComment(prefix: "//")
        XCTAssertEqual(doc.rope.toString(), "    let a = 1\n        let b = 2\n\n    let c = 3")

        // Uncommenting lines without trailing space after prefix
        var compact = TextDocument(text: "//one\n  //two")
        compact.selectAll()
        compact.toggleLineComment(prefix: "//")
        XCTAssertEqual(compact.rope.toString(), "one\n  two")
    }

    func testMoveSelectedLinesUpAndDown() {
        var doc = TextDocument(text: "line0\nline1\nline2\nline3")
        // Select lines 1 and 2 ("line1\nline2")
        doc.selections = SelectionSet([Selection(anchor: 6, head: 17)])

        doc.moveSelectedLinesUp()
        XCTAssertEqual(doc.rope.toString(), "line1\nline2\nline0\nline3")
        XCTAssertEqual(doc.rope.slice(byteRange: doc.selections.primary.range), "line1\nline2")

        // Moving up at line 0 is a no-op
        doc.moveSelectedLinesUp()
        XCTAssertEqual(doc.rope.toString(), "line1\nline2\nline0\nline3")

        doc.moveSelectedLinesDown()
        XCTAssertEqual(doc.rope.toString(), "line0\nline1\nline2\nline3")
        XCTAssertEqual(doc.rope.slice(byteRange: doc.selections.primary.range), "line1\nline2")

        doc.moveSelectedLinesDown()
        XCTAssertEqual(doc.rope.toString(), "line0\nline3\nline1\nline2")
        XCTAssertEqual(doc.rope.slice(byteRange: doc.selections.primary.range), "line1\nline2")

        // Moving down at last line is a no-op
        doc.moveSelectedLinesDown()
        XCTAssertEqual(doc.rope.toString(), "line0\nline3\nline1\nline2")

        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.rope.toString(), "line0\nline1\nline2\nline3")
    }

    func testDuplicateSelectedLinesDown() {
        var doc = TextDocument(text: "alpha\nbeta\ngamma")
        doc.selections = .caret(at: 2)

        doc.duplicateSelectedLinesDown()
        XCTAssertEqual(doc.rope.toString(), "alpha\nalpha\nbeta\ngamma")
        XCTAssertEqual(doc.selections.primary, .caret(at: 8))

        // Duplicate multi-line block at bottom without trailing newline
        doc.selections = SelectionSet([Selection(anchor: 12, head: 22)]) // "beta\ngamma"
        doc.duplicateSelectedLinesDown()
        XCTAssertEqual(doc.rope.toString(), "alpha\nalpha\nbeta\ngamma\nbeta\ngamma")
        XCTAssertEqual(doc.rope.slice(byteRange: doc.selections.primary.range), "beta\ngamma")

        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.rope.toString(), "alpha\nalpha\nbeta\ngamma")
    }
}
