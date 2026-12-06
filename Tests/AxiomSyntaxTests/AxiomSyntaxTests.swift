import AxiomCore
import AxiomSyntax
import XCTest

final class AxiomSyntaxTests: XCTestCase {
    private func slice(_ line: String, _ token: SyntaxToken) -> String {
        let bytes = Array(line.utf8)
        return String(decoding: bytes[token.byteRange], as: UTF8.self)
    }

    private func tokenPairs(_ line: String, language: SyntaxLanguage, state: LineLexerState = .initial) -> [(String, SyntaxTokenKind)] {
        let (tokens, _) = SyntaxHighlighter.scanLine(line, language: language, state: state)
        return tokens.map { (slice(line, $0), $0.kind) }
    }

    func testDeepViewportReusesShiftedSuffixAfterMultilineCommentConverges() {
        var rope = Rope((0..<100_000).map { "let item = \($0)\n" }.joined())
        let viewport = 99_960..<100_000
        let comment = "/* inserted\nstill in comment\n*/\n"
        var highlighter = SyntaxHighlighter()
        let original = highlighter.tokens(forVisibleLines: viewport, in: rope, language: .swift)

        rope.insert(comment, atByteOffset: 0)
        let shiftedViewport = (viewport.lowerBound + 3)..<(viewport.upperBound + 3)
        let inserted = highlighter.tokens(forVisibleLines: shiftedViewport, in: rope, language: .swift)
        XCTAssertLessThan(highlighter.lastReadLineCount, 300)
        XCTAssertLessThan(highlighter.lastLexedLineCount, 300)
        var cold = SyntaxHighlighter()
        XCTAssertEqual(inserted, cold.tokens(forVisibleLines: shiftedViewport, in: rope, language: .swift))

        rope.delete(byteRange: 0..<comment.utf8.count)
        XCTAssertEqual(highlighter.tokens(forVisibleLines: viewport, in: rope, language: .swift), original)
        XCTAssertLessThan(highlighter.lastReadLineCount, 300)
        XCTAssertLessThan(highlighter.lastLexedLineCount, 300)
    }

    func testShallowViewportEditsRetainWarmDeepSuffix() {
        var rope = Rope((0..<100_000).map { "let item = \($0)\n" }.joined())
        let viewport = 99_960..<100_000
        var highlighter = SyntaxHighlighter()
        let original = highlighter.tokens(forVisibleLines: viewport, in: rope, language: .swift)

        rope.insert("/* added\n*/\n", atByteOffset: 0)
        _ = highlighter.tokens(forVisibleLines: 0..<2, in: rope, language: .swift)
        XCTAssertEqual(highlighter.lastReadLineCount, 2)
        rope.insert("// edited again\n", atByteOffset: 0)
        _ = highlighter.tokens(forVisibleLines: 0..<2, in: rope, language: .swift)

        let shifted = (viewport.lowerBound + 3)..<(viewport.upperBound + 3)
        let actual = highlighter.tokens(forVisibleLines: shifted, in: rope, language: .swift)
        XCTAssertEqual(actual, Dictionary(uniqueKeysWithValues: original.map { ($0.key + 3, $0.value) }))
        XCTAssertLessThan(highlighter.lastReadLineCount, 300)
        XCTAssertLessThan(highlighter.lastLexedLineCount, 300)
    }

    func testDeepViewportSkipsCachedLineReadsAndRevalidatesAfterEdit() {
        var rope = Rope(String(repeating: "let value = 1\n", count: 100_000))
        let viewport = 99_960..<100_000
        var highlighter = SyntaxHighlighter()
        let original = highlighter.tokens(forVisibleLines: viewport, in: rope, language: .swift)
        XCTAssertEqual(highlighter.lastReadLineCount, 100_000)
        XCTAssertEqual(highlighter.tokens(forVisibleLines: viewport, in: rope, language: .swift), original)
        XCTAssertEqual(highlighter.lastReadLineCount, 0)

        rope.insert("/*", atByteOffset: 0)
        let edited = highlighter.tokens(forVisibleLines: viewport, in: rope, language: .swift)
        var fresh = SyntaxHighlighter()
        XCTAssertEqual(edited, fresh.tokens(forVisibleLines: viewport, in: rope, language: .swift))
        XCTAssertNotEqual(edited, original)
        XCTAssertEqual(highlighter.lastReadLineCount, 100_000)
        XCTAssertEqual(highlighter.lastLexedLineCount, 100_000)
    }

    func testEditsNearEOFRereadOnlyTheChangedSuffix() {
        var rope = Rope(String(repeating: "let value = 1\n", count: 99_999) + "let value = 1")
        let viewport = 99_980..<100_000
        var highlighter = SyntaxHighlighter()
        _ = highlighter.tokens(forVisibleLines: viewport, in: rope, language: .swift)

        for replacement in ["2", "300"] {
            let lastDigit = rope.byteCount - 1
            rope.replace(byteRange: lastDigit..<rope.byteCount, with: replacement)
            let edited = highlighter.tokens(forVisibleLines: viewport, in: rope, language: .swift)
            XCTAssertLessThan(highlighter.lastReadLineCount, 300)
            XCTAssertEqual(highlighter.lastLexedLineCount, 1)
            var fresh = SyntaxHighlighter()
            XCTAssertEqual(edited, fresh.tokens(forVisibleLines: viewport, in: rope, language: .swift))
        }
    }

    func testCAndCppLineCommentSplicingUpdatesCachedTokens() {
        for language in [SyntaxLanguage.c, .cpp] {
            for newline in ["\n", "\r\n"] {
                let comment = "// comment"
                var rope = Rope([comment, "int hidden;\\", "int alsoHidden;", "int visible;"].joined(separator: newline))
                let lines = 0..<4
                var highlighter = SyntaxHighlighter()
                let original = highlighter.tokens(forVisibleLines: lines, in: rope, language: language)
                let end = comment.utf8.count
                rope.insert("\\", atByteOffset: end)
                let continued = highlighter.tokens(forVisibleLines: lines, in: rope, language: language)
                XCTAssertEqual(continued[1]?.map(\.kind), [.comment])
                XCTAssertEqual(continued[2]?.map(\.kind), [.comment])
                XCTAssertEqual(continued[3], original[3])
                rope.delete(byteRange: end..<(end + 1))
                XCTAssertEqual(highlighter.tokens(forVisibleLines: lines, in: rope, language: language), original)
            }
        }
    }

    func testLanguageDetection() {
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "main.swift"), .swift)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "Sources/Editor.SWIFT"), .swift)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "lib.rs"), .rust)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "kernel.c"), .c)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "types.h"), .c)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "engine.cpp"), .cpp)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "engine.cc"), .cpp)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "engine.cxx"), .cpp)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "engine.hpp"), .cpp)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "engine.hh"), .cpp)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "boot.S"), .arm64Assembly)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "vectors.asm"), .arm64Assembly)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "config.toml"), .toml)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "package.json"), .json)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "README.md"), .markdown)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "NOTES.MARKDOWN"), .markdown)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "Makefile"), .plainText)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: ".gitignore"), .plainText)
        XCTAssertEqual(SyntaxLanguage.detect(fileName: "notes.txt"), .plainText)
    }

    func testSwiftTokenization() {
        let line = #"@MainActor func render(_ count: Int) -> String { let n = 0xFF_00; return "ok\"!" } // done"#
        let pairs = tokenPairs(line, language: .swift)

        XCTAssertTrue(pairs.contains { $0.0 == "@MainActor" && $0.1 == .attribute })
        XCTAssertTrue(pairs.contains { $0.0 == "func" && $0.1 == .keyword })
        XCTAssertTrue(pairs.contains { $0.0 == "render" && $0.1 == .function })
        XCTAssertTrue(pairs.contains { $0.0 == "Int" && $0.1 == .type })
        XCTAssertTrue(pairs.contains { $0.0 == "String" && $0.1 == .type })
        XCTAssertTrue(pairs.contains { $0.0 == "let" && $0.1 == .keyword })
        XCTAssertTrue(pairs.contains { $0.0 == "0xFF_00" && $0.1 == .number })
        XCTAssertTrue(pairs.contains { $0.0 == #""ok\"!""# && $0.1 == .string })
        XCTAssertTrue(pairs.contains { $0.0 == "// done" && $0.1 == .comment })

        let avail = "if #available(macOS 26, *) {}"
        let availPairs = tokenPairs(avail, language: .swift)
        XCTAssertTrue(availPairs.contains { $0.0 == "#available" && $0.1 == .attribute })
    }

    func testRustTokenization() {
        let attrLine = "#[derive(Debug, Clone)]"
        let attrPairs = tokenPairs(attrLine, language: .rust)
        XCTAssertEqual(attrPairs.first?.0, "#[derive(Debug, Clone)]")
        XCTAssertEqual(attrPairs.first?.1, .attribute)

        let codeLine = ##"fn greet<'a>(name: &'static str) -> usize { let ch = 'x'; println!(r#"hi "there""#); 42u64 }"##
        let pairs = tokenPairs(codeLine, language: .rust)
        XCTAssertTrue(pairs.contains { $0.0 == "fn" && $0.1 == .keyword })
        XCTAssertTrue(pairs.contains { $0.0 == "'a" && $0.1 == .attribute })
        XCTAssertTrue(pairs.contains { $0.0 == "'static" && $0.1 == .attribute })
        XCTAssertTrue(pairs.contains { $0.0 == "str" && $0.1 == .type })
        XCTAssertTrue(pairs.contains { $0.0 == "usize" && $0.1 == .type })
        XCTAssertTrue(pairs.contains { $0.0 == "'x'" && $0.1 == .string })
        XCTAssertTrue(pairs.contains { $0.0 == "println!" && $0.1 == .attribute })
        XCTAssertTrue(pairs.contains { $0.0 == ##"r#"hi "there""#"## && $0.1 == .string })
        XCTAssertTrue(pairs.contains { $0.0 == "42u64" && $0.1 == .number })
    }

    func testCAndCppTokenization() {
        let includeLine = "#include <stdint.h>"
        let includePairs = tokenPairs(includeLine, language: .c)
        XCTAssertTrue(includePairs.contains { $0.0 == "#include" && $0.1 == .preprocessor })
        XCTAssertTrue(includePairs.contains { $0.0 == "<stdint.h>" && $0.1 == .string })

        let cppLine = "constexpr uint64_t mask = 0b1010_0101ULL; const char* p = nullptr;"
        let cppPairs = tokenPairs(cppLine, language: .cpp)
        XCTAssertTrue(cppPairs.contains { $0.0 == "constexpr" && $0.1 == .keyword })
        XCTAssertTrue(cppPairs.contains { $0.0 == "uint64_t" && $0.1 == .type })
        XCTAssertTrue(cppPairs.contains { $0.0 == "0b1010_0101ULL" && $0.1 == .number })
        XCTAssertTrue(cppPairs.contains { $0.0 == "nullptr" && $0.1 == .keyword })
    }

    func testARM64AssemblyTokenization() {
        let dirPairs = tokenPairs(".global _start ; entry point", language: .arm64Assembly)
        XCTAssertTrue(dirPairs.contains { $0.0 == ".global" && $0.1 == .preprocessor })
        XCTAssertTrue(dirPairs.contains { $0.0 == "; entry point" && $0.1 == .comment })

        let labelAndInst = "_start: mov x0, #0x10 // init"
        let pairs = tokenPairs(labelAndInst, language: .arm64Assembly)
        XCTAssertTrue(pairs.contains { $0.0 == "_start:" && $0.1 == .label })
        XCTAssertTrue(pairs.contains { $0.0 == "mov" && $0.1 == .instruction })
        XCTAssertTrue(pairs.contains { $0.0 == "x0" && $0.1 == .register })
        XCTAssertTrue(pairs.contains { $0.0 == "#0x10" && $0.1 == .number })
        XCTAssertTrue(pairs.contains { $0.0 == "// init" && $0.1 == .comment })

        let sysLine = "mrs x1, elr_el1"
        let sysPairs = tokenPairs(sysLine, language: .arm64Assembly)
        XCTAssertTrue(sysPairs.contains { $0.0 == "mrs" && $0.1 == .instruction })
        XCTAssertTrue(sysPairs.contains { $0.0 == "x1" && $0.1 == .register })
        XCTAssertTrue(sysPairs.contains { $0.0 == "elr_el1" && $0.1 == .register })

        let branchLine = "b.eq .Ldone"
        let branchPairs = tokenPairs(branchLine, language: .arm64Assembly)
        XCTAssertTrue(branchPairs.contains { $0.0 == "b.eq" && $0.1 == .instruction })

        let negImmLine = "sub sp, sp, #-16"
        let negPairs = tokenPairs(negImmLine, language: .arm64Assembly)
        XCTAssertTrue(negPairs.contains { $0.0 == "sub" && $0.1 == .instruction })
        XCTAssertTrue(negPairs.contains { $0.0 == "sp" && $0.1 == .register })
        XCTAssertTrue(negPairs.contains { $0.0 == "#-16" && $0.1 == .number })
    }

    func testTOMLTokenization() {
        let headerPairs = tokenPairs("[editor]", language: .toml)
        XCTAssertEqual(headerPairs.first?.0, "[editor]")
        XCTAssertEqual(headerPairs.first?.1, .type)

        let kvPairs = tokenPairs(#"font_size = 14.5 # pt"#, language: .toml)
        XCTAssertTrue(kvPairs.contains { $0.0 == "font_size" && $0.1 == .attribute })
        XCTAssertTrue(kvPairs.contains { $0.0 == "=" && $0.1 == .operator })
        XCTAssertTrue(kvPairs.contains { $0.0 == "14.5" && $0.1 == .number })
        XCTAssertTrue(kvPairs.contains { $0.0 == "# pt" && $0.1 == .comment })

        let boolPairs = tokenPairs("insert_spaces = true", language: .toml)
        XCTAssertTrue(boolPairs.contains { $0.0 == "true" && $0.1 == .keyword })
    }

    func testJSONTokenization() {
        let line = #"{"name": "axiom", "version": 2, "beta": false, "extra": null}"#
        let pairs = tokenPairs(line, language: .json)

        XCTAssertTrue(pairs.contains { $0.0 == #""name""# && $0.1 == .attribute })
        XCTAssertTrue(pairs.contains { $0.0 == #""axiom""# && $0.1 == .string })
        XCTAssertTrue(pairs.contains { $0.0 == #""version""# && $0.1 == .attribute })
        XCTAssertTrue(pairs.contains { $0.0 == "2" && $0.1 == .number })
        XCTAssertTrue(pairs.contains { $0.0 == "false" && $0.1 == .keyword })
        XCTAssertTrue(pairs.contains { $0.0 == "null" && $0.1 == .keyword })
    }

    func testMarkdownTokenization() {
        let headingPairs = tokenPairs("## Architecture", language: .markdown)
        XCTAssertEqual(headingPairs.first?.0, "## Architecture")
        XCTAssertEqual(headingPairs.first?.1, .keyword)

        let inlineLine = "Use `Span<UInt8>` with **zero-copy** [docs](https://example.com)"
        let inlinePairs = tokenPairs(inlineLine, language: .markdown)
        XCTAssertTrue(inlinePairs.contains { $0.0 == "`Span<UInt8>`" && $0.1 == .string })
        XCTAssertTrue(inlinePairs.contains { $0.0 == "**zero-copy**" && $0.1 == .attribute })
        XCTAssertTrue(inlinePairs.contains { $0.0 == "[docs]" && $0.1 == .function })
        XCTAssertTrue(inlinePairs.contains { $0.0 == "(https://example.com)" && $0.1 == .string })
    }

    func testMultilineBlockCommentAndStringPropagation() {
        // Nested Swift block comments across lines
        let (t0, s1) = SyntaxHighlighter.scanLine("/* outer /* inner", language: .swift, state: .initial)
        XCTAssertEqual(s1.blockCommentDepth, 2)
        XCTAssertEqual(t0.first?.kind, .comment)

        let (t1, s2) = SyntaxHighlighter.scanLine("still inner */ still outer", language: .swift, state: s1)
        XCTAssertEqual(s2.blockCommentDepth, 1)
        XCTAssertEqual(t1.first?.kind, .comment)

        let (t2, s3) = SyntaxHighlighter.scanLine("end */ let x = 1", language: .swift, state: s2)
        XCTAssertEqual(s3.blockCommentDepth, 0)
        XCTAssertEqual(t2.first?.kind, .comment)
        XCTAssertTrue(t2.contains { $0.kind == .keyword })

        // Swift triple-quoted multiline string across lines
        let (ms0, msState1) = SyntaxHighlighter.scanLine(#"let text = """"#, language: .swift, state: .initial)
        XCTAssertTrue(msState1.inMultilineString)
        XCTAssertTrue(ms0.contains { $0.kind == .string })

        let (ms1, msState2) = SyntaxHighlighter.scanLine("let notAKeyword = 42", language: .swift, state: msState1)
        XCTAssertTrue(msState2.inMultilineString)
        XCTAssertEqual(ms1.count, 1)
        XCTAssertEqual(ms1[0].kind, .string)

        let (ms2, msState3) = SyntaxHighlighter.scanLine(#"""" + "tail""#, language: .swift, state: msState2)
        XCTAssertFalse(msState3.inMultilineString)
        XCTAssertTrue(ms2.contains { $0.kind == .operator })
    }

    func testIncrementalHighlighterCacheConvergence() {
        var lines = (0..<100).map { "let value\($0): Int = \($0)" }
        var rope = Rope(lines.joined(separator: "\n"))
        var highlighter = SyntaxHighlighter()

        let initial = highlighter.tokens(forVisibleLines: 0..<100, in: rope, language: .swift)
        XCTAssertEqual(initial.count, 100)
        XCTAssertEqual(highlighter.lastLexedLineCount, 100)

        // Second query without edits lexes 0 lines.
        _ = highlighter.tokens(forVisibleLines: 0..<100, in: rope, language: .swift)
        XCTAssertEqual(highlighter.lastLexedLineCount, 0)

        // Editing a single line without changing multiline state only re-lexes 1 line.
        let line50Range = rope.lineByteRange(at: 50)
        let replaceEnd = line50Range.upperBound - 1
        rope.replace(byteRange: line50Range.lowerBound..<replaceEnd, with: "let value50: Int = 999")
        let afterSingleEdit = highlighter.tokens(forVisibleLines: 0..<100, in: rope, language: .swift)
        XCTAssertEqual(highlighter.lastLexedLineCount, 1)
        XCTAssertTrue(afterSingleEdit[50]?.contains { $0.kind == .number } == true)

        // Opening a block comment on line 10 and closing it on line 12 only re-lexes lines 10..12.
        lines[10] = "/* start comment"
        lines[12] = "end comment */"
        let commentRope = Rope(lines.joined(separator: "\n"))
        // Seed cache first
        _ = highlighter.tokens(forVisibleLines: 0..<100, in: Rope((0..<100).map { "let value\($0): Int = \($0)" }.joined(separator: "\n")), language: .swift)
        let afterBlockEdit = highlighter.tokens(forVisibleLines: 0..<100, in: commentRope, language: .swift)
        XCTAssertEqual(highlighter.lastLexedLineCount, 3)
        XCTAssertEqual(afterBlockEdit[11]?.first?.kind, .comment)
        XCTAssertEqual(afterBlockEdit[13]?.first?.kind, .keyword)
    }

    func testCacheInvalidatesOnCanonicalEquivalentUTF8SpellingChange() {
        let composed = "\"\u{00E9}\""
        let decomposed = "\"e\u{0301}\""
        XCTAssertEqual(composed, decomposed)
        XCTAssertEqual(composed.utf8.count, 4)
        XCTAssertEqual(decomposed.utf8.count, 5)

        var forwardHighlighter = SyntaxHighlighter()
        let composedCached = forwardHighlighter.tokens(forVisibleLines: 0..<1, in: Rope(composed), language: .json)
        let decomposedCached = forwardHighlighter.tokens(forVisibleLines: 0..<1, in: Rope(decomposed), language: .json)
        XCTAssertEqual(forwardHighlighter.lastLexedLineCount, 1)

        var freshDecomposed = SyntaxHighlighter()
        let decomposedFresh = freshDecomposed.tokens(forVisibleLines: 0..<1, in: Rope(decomposed), language: .json)
        XCTAssertEqual(composedCached[0], [SyntaxToken(byteRange: 0..<4, kind: .string)])
        XCTAssertEqual(decomposedCached[0], decomposedFresh[0])
        XCTAssertEqual(decomposedCached[0], [SyntaxToken(byteRange: 0..<5, kind: .string)])

        var reverseHighlighter = SyntaxHighlighter()
        _ = reverseHighlighter.tokens(forVisibleLines: 0..<1, in: Rope(decomposed), language: .json)
        let composedAfterDecomposed = reverseHighlighter.tokens(forVisibleLines: 0..<1, in: Rope(composed), language: .json)
        XCTAssertEqual(reverseHighlighter.lastLexedLineCount, 1)

        var freshComposed = SyntaxHighlighter()
        let composedFresh = freshComposed.tokens(forVisibleLines: 0..<1, in: Rope(composed), language: .json)
        XCTAssertEqual(composedAfterDecomposed[0], composedFresh[0])
        XCTAssertEqual(composedAfterDecomposed[0], [SyntaxToken(byteRange: 0..<4, kind: .string)])

        let orderA = "\"e\u{0323}\u{0301}\""
        let orderB = "\"e\u{0301}\u{0323}\""
        XCTAssertEqual(orderA, orderB)
        XCTAssertEqual(orderA.utf8.count, orderB.utf8.count)
        var sameLengthHighlighter = SyntaxHighlighter()
        _ = sameLengthHighlighter.tokens(forVisibleLines: 0..<1, in: Rope(orderA), language: .json)
        _ = sameLengthHighlighter.tokens(forVisibleLines: 0..<1, in: Rope(orderB), language: .json)
        XCTAssertEqual(sameLengthHighlighter.lastLexedLineCount, 1)
    }

    func testMarkdownFenceStaysOpenWhenDelimiterHasTrailingText() {
        let (t0, s1) = SyntaxHighlighter.scanLine("```", language: .markdown, state: .initial)
        XCTAssertTrue(s1.inMultilineString)
        XCTAssertEqual(t0.map(\.kind), [.preprocessor])

        let (t1, s2) = SyntaxHighlighter.scanLine("```swift", language: .markdown, state: s1)
        XCTAssertTrue(s2.inMultilineString)
        XCTAssertEqual(t1.map(\.kind), [.string])

        let (t2, s3) = SyntaxHighlighter.scanLine("# literal", language: .markdown, state: s2)
        XCTAssertTrue(s3.inMultilineString)
        XCTAssertEqual(t2.map(\.kind), [.string])

        let (t3, s4) = SyntaxHighlighter.scanLine("```", language: .markdown, state: s3)
        XCTAssertFalse(s4.inMultilineString)
        XCTAssertEqual(t3.map(\.kind), [.preprocessor])

        let (t4, _) = SyntaxHighlighter.scanLine("# heading", language: .markdown, state: s4)
        XCTAssertEqual(t4.map(\.kind), [.keyword])
    }

    func testSwiftRawSingleAndMultilineStringsMatchHashDelimiter() {
        let singleLine = ##"let s = #"a " // text"#"##
        let singlePairs = tokenPairs(singleLine, language: .swift)
        XCTAssertFalse(singlePairs.contains { $0.1 == .comment })
        XCTAssertTrue(singlePairs.contains { $0.0 == ##"#"a " // text"#"## && $0.1 == .string })

        let doubleHash = ###"let s = ##"a "# // text"##"###
        let doubleHashPairs = tokenPairs(doubleHash, language: .swift)
        XCTAssertFalse(doubleHashPairs.contains { $0.1 == .comment })
        XCTAssertTrue(doubleHashPairs.contains { $0.0 == ###"##"a "# // text"##"### && $0.1 == .string })

        let escapedHash = ##"let s = #"a \#" // text"#"##
        let escapedPairs = tokenPairs(escapedHash, language: .swift)
        XCTAssertFalse(escapedPairs.contains { $0.1 == .comment })
        XCTAssertTrue(escapedPairs.contains { $0.0 == ##"#"a \#" // text"#"## && $0.1 == .string })

        let (m0, ms1) = SyntaxHighlighter.scanLine(###"let s = ##""""###, language: .swift, state: .initial)
        XCTAssertTrue(ms1.inMultilineString)
        XCTAssertEqual(ms1.rawHashCount, 2)
        XCTAssertTrue(m0.contains { $0.kind == .string })

        let (m1, ms2) = SyntaxHighlighter.scanLine(##"still raw """# // not comment"##, language: .swift, state: ms1)
        XCTAssertTrue(ms2.inMultilineString)
        XCTAssertEqual(m1.map(\.kind), [.string])

        let (m2, ms3) = SyntaxHighlighter.scanLine(###"done """## + "tail""###, language: .swift, state: ms2)
        XCTAssertFalse(ms3.inMultilineString)
        XCTAssertEqual(ms3.rawHashCount, 0)
        XCTAssertEqual(slice(###"done """## + "tail""###, m2[0]), ###"done """##"###)
        XCTAssertEqual(m2[0].kind, .string)
        XCTAssertTrue(m2.contains { $0.kind == .operator })
    }

    func testCppRawStringCarriesDelimiterAcrossLines() {
        let line1 = #"auto s = R"tag(first"#
        let line2 = #"// second)other" still)tag"; // real comment"#

        let (t1, s1) = SyntaxHighlighter.scanLine(line1, language: .cpp, state: .initial)
        XCTAssertTrue(s1.inMultilineString)
        XCTAssertEqual(s1.rawDelimiter, "tag")
        XCTAssertTrue(t1.contains { slice(line1, $0) == #"R"tag(first"# && $0.kind == .string })

        let (t2, s2) = SyntaxHighlighter.scanLine(line2, language: .cpp, state: s1)
        XCTAssertFalse(s2.inMultilineString)
        XCTAssertEqual(s2.rawDelimiter, "")
        XCTAssertEqual(slice(line2, t2[0]), #"// second)other" still)tag""#)
        XCTAssertEqual(t2[0].kind, .string)
        XCTAssertTrue(t2.contains { slice(line2, $0) == "// real comment" && $0.kind == .comment })

        let singleLine = #"auto u = u8R"(a " // b)"; // end"#
        let singlePairs = tokenPairs(singleLine, language: .cpp)
        XCTAssertTrue(singlePairs.contains { $0.0 == #"u8R"(a " // b)""# && $0.1 == .string })
        XCTAssertTrue(singlePairs.contains { $0.0 == "// end" && $0.1 == .comment })
    }

    func testRustOrdinaryStringCarriesAcrossLines() {
        let line1 = #"let s = "first"#
        let line2 = #"still \"quoted\" // not comment"#
        let line3 = #"// second"; // real comment"#

        let (t1, s1) = SyntaxHighlighter.scanLine(line1, language: .rust, state: .initial)
        XCTAssertTrue(s1.inMultilineString)
        XCTAssertTrue(t1.contains { slice(line1, $0) == #""first"# && $0.kind == .string })

        let (t2, s2) = SyntaxHighlighter.scanLine(line2, language: .rust, state: s1)
        XCTAssertTrue(s2.inMultilineString)
        XCTAssertEqual(t2.map(\.kind), [.string])

        let (t3, s3) = SyntaxHighlighter.scanLine(line3, language: .rust, state: s2)
        XCTAssertFalse(s3.inMultilineString)
        XCTAssertEqual(slice(line3, t3[0]), #"// second""#)
        XCTAssertEqual(t3[0].kind, .string)
        XCTAssertTrue(t3.contains { slice(line3, $0) == "// real comment" && $0.kind == .comment })
    }
}
