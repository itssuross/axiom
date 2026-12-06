import AxiomCore
@testable import AxiomRender
import CoreGraphics
import CoreText
import Metal
import XCTest

final class GlyphAtlasAndViewportTests: XCTestCase {
    func testFontMetricsPixelSnappingAcrossScales() {
        let metrics1x = FontMetrics(
            fontFamily: "SF Mono",
            pointSize: 13.0,
            lineHeightMultiplier: 1.35,
            backingScaleFactor: 1.0
        )
        let metrics2x = FontMetrics(
            fontFamily: "SF Mono",
            pointSize: 13.0,
            lineHeightMultiplier: 1.35,
            backingScaleFactor: 2.0
        )

        XCTAssertGreaterThan(metrics1x.cellWidthPixels, 0)
        XCTAssertGreaterThan(metrics1x.lineHeightPixels, 0)
        XCTAssertEqual(
            metrics1x.cellWidthPoints * metrics1x.backingScaleFactor,
            CGFloat(metrics1x.cellWidthPixels),
            accuracy: 0.0001
        )
        XCTAssertEqual(
            metrics1x.lineHeightPoints * metrics1x.backingScaleFactor,
            CGFloat(metrics1x.lineHeightPixels),
            accuracy: 0.0001
        )

        XCTAssertEqual(
            metrics2x.cellWidthPoints * metrics2x.backingScaleFactor,
            CGFloat(metrics2x.cellWidthPixels),
            accuracy: 0.0001
        )
        XCTAssertEqual(
            metrics2x.lineHeightPoints * metrics2x.backingScaleFactor,
            CGFloat(metrics2x.lineHeightPixels),
            accuracy: 0.0001
        )
        XCTAssertGreaterThan(metrics2x.cellWidthPixels, metrics1x.cellWidthPixels)
        XCTAssertGreaterThan(metrics2x.lineHeightPixels, metrics1x.lineHeightPixels)
    }

    func testFontMetricsUnknownFontFallsBackCleanly() {
        let fallback = FontMetrics(
            fontFamily: "NonExistentAxiomTestFont_XYZ_999",
            pointSize: 14.0,
            lineHeightMultiplier: 1.25,
            backingScaleFactor: 2.0
        )
        let fromConfig = FontMetrics(
            config: AxiomConfig(fontFamily: "Menlo", fontSize: 14.0, lineHeightMultiplier: 1.25),
            backingScaleFactor: 2.0
        )

        XCTAssertGreaterThan(fallback.cellWidthPoints, 0)
        XCTAssertGreaterThan(fallback.lineHeightPoints, fallback.ascentPoints + fallback.descentPoints)
        XCTAssertEqual(fromConfig.pointSize, 14.0)
        XCTAssertEqual(fromConfig.backingScaleFactor, 2.0)
    }

    func testDefaultSFMonoResolvesSystemMonospacedAndPartialBoldItalicPreservesBold() {
        let sfMono = FontMetrics()
        let regularName = CTFontCopyPostScriptName(sfMono.makeCTFont()) as String
        XCTAssertTrue(
            regularName.contains("AppleSystemUIFontMonospaced") || regularName.contains("SFMono"),
            "Expected SF Mono resolution, got \(regularName)"
        )
        XCTAssertNotEqual(regularName, "Menlo-Regular")

        let sfMonoBoldItalic = sfMono.makeCTFont(isBold: true, isItalic: true)
        let sfTraits = CTFontGetSymbolicTraits(sfMonoBoldItalic)
        XCTAssertTrue(sfTraits.contains(.boldTrait))
        XCTAssertTrue(sfTraits.contains(.italicTrait))

        let ptMono = FontMetrics(fontFamily: "PT Mono")
        let ptBoldItalic = ptMono.makeCTFont(isBold: true, isItalic: true)
        let ptName = CTFontCopyPostScriptName(ptBoldItalic) as String
        XCTAssertEqual(ptName, "PTMono-Bold")
        XCTAssertTrue(CTFontGetSymbolicTraits(ptBoldItalic).contains(.boldTrait))
    }

    @MainActor
    func testGlyphAtlasRasterizationCachingFallbackAndReset() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)

        let asciiKey = GlyphKey(text: "A")
        let first = atlas.glyph(for: asciiKey)
        let second = atlas.glyph(for: asciiKey)

        XCTAssertEqual(first, second)
        XCTAssertEqual(atlas.cachedGlyphCount, 1)
        XCTAssertEqual(first.advanceCells, 1)
        XCTAssertGreaterThan(first.pixelWidth, 0)
        XCTAssertGreaterThan(first.pixelHeight, 0)
        assertValidUVs(first)

        let cjk = atlas.glyph(for: GlyphKey(text: "漢"))
        XCTAssertEqual(cjk.advanceCells, 2)
        XCTAssertGreaterThan(cjk.pixelWidth, 0)
        XCTAssertGreaterThan(cjk.pixelHeight, 0)
        assertValidUVs(cjk)

        let emoji = atlas.glyph(for: GlyphKey(text: "🚀"))
        XCTAssertEqual(emoji.advanceCells, 2)
        XCTAssertGreaterThan(emoji.pixelWidth, 0)
        XCTAssertGreaterThan(emoji.pixelHeight, 0)
        assertValidUVs(emoji)

        XCTAssertEqual(atlas.cachedGlyphCount, 3)

        let updatedMetrics = FontMetrics(fontFamily: "SF Mono", pointSize: 18.0, backingScaleFactor: 2.0)
        atlas.reset(metrics: updatedMetrics)
        XCTAssertEqual(atlas.cachedGlyphCount, 0)
        XCTAssertEqual(atlas.metrics, updatedMetrics)

        let resized = atlas.glyph(for: asciiKey)
        XCTAssertEqual(atlas.cachedGlyphCount, 1)
        XCTAssertGreaterThan(resized.pixelHeight, first.pixelHeight)
        assertValidUVs(resized)
    }

    func testEditorViewportGutterWidthScaling() {
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let withNumbers = EditorViewport(
            viewportSize: CGSize(width: 800, height: 600),
            metrics: metrics,
            showLineNumbers: true
        )
        let withoutNumbers = EditorViewport(
            viewportSize: CGSize(width: 800, height: 600),
            metrics: metrics,
            showLineNumbers: false
        )

        XCTAssertEqual(withoutNumbers.gutterWidth(lineCount: 10_000), 0)

        let gutter9 = withNumbers.gutterWidth(lineCount: 9)
        let gutter999 = withNumbers.gutterWidth(lineCount: 999)
        let gutter1000 = withNumbers.gutterWidth(lineCount: 1_000)
        let gutter10000 = withNumbers.gutterWidth(lineCount: 10_000)

        XCTAssertEqual(gutter9, gutter999, accuracy: 0.0001)
        XCTAssertGreaterThan(gutter1000, gutter999)
        XCTAssertGreaterThan(gutter10000, gutter1000)
        XCTAssertEqual(gutter10000 - gutter1000, metrics.cellWidthPoints, accuracy: 0.0001)
    }

    func testEditorViewportVisibleLineRangeAndEnsureVisible() {
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let lineHeight = metrics.lineHeightPoints
        var viewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: lineHeight * 10),
            metrics: metrics
        )
        let lineCount = 100
        let rope = Rope(String(repeating: "x\n", count: lineCount - 1) + "x")

        XCTAssertEqual(viewport.visibleLineRange(lineCount: lineCount), 0..<11)

        viewport.scrollOffset = CGPoint(x: 0, y: viewport.topPadding + lineHeight * 20)
        XCTAssertEqual(viewport.visibleLineRange(lineCount: lineCount), 19..<31)

        viewport.scrollOffset = CGPoint(x: 0, y: viewport.maxScrollY(lineCount: lineCount))
        XCTAssertEqual(viewport.visibleLineRange(lineCount: lineCount), 89..<100)

        viewport.scrollOffset = .zero
        viewport.ensureVisible(point: TextPoint(line: 25, utf8Column: 0), in: rope)
        XCTAssertEqual(viewport.scrollOffset.y, viewport.topPadding + lineHeight * 16, accuracy: 0.0001)

        viewport.ensureVisible(point: TextPoint(line: 5, utf8Column: 0), in: rope)
        XCTAssertEqual(viewport.scrollOffset.y, viewport.topPadding + lineHeight * 5, accuracy: 0.0001)
    }

    func testEditorViewportBottomPaddingReservesScrollAndRevealClearance() {
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let lineHeight = metrics.lineHeightPoints
        let bottomPadding: CGFloat = 18.0
        var viewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: lineHeight * 10),
            metrics: metrics,
            bottomPadding: bottomPadding
        )
        let lineCount = 40
        let rope = Rope(String(repeating: "line\n", count: lineCount - 1) + "last")

        let expectedMaxY = viewport.topPadding + CGFloat(lineCount) * lineHeight + bottomPadding - viewport.viewportSize.height
        XCTAssertEqual(viewport.maxScrollY(lineCount: lineCount), expectedMaxY, accuracy: 0.0001)

        viewport.ensureVisible(point: TextPoint(line: lineCount - 1, utf8Column: 0), in: rope)
        let lastLineRect = viewport.screenRect(forLine: lineCount - 1, columnRange: 0..<4, lineCount: lineCount)
        XCTAssertLessThanOrEqual(lastLineRect.y + lastLineRect.height, viewport.viewportSize.height - bottomPadding + 0.001)

        var tiny = EditorViewport(
            viewportSize: CGSize(width: 600, height: lineHeight),
            metrics: metrics,
            bottomPadding: 24.0
        )
        tiny.ensureVisible(point: TextPoint(line: 10, utf8Column: 0), in: rope)
        let tinyRect = tiny.screenRect(forLine: 10, columnRange: 0..<4, lineCount: lineCount)
        XCTAssertGreaterThanOrEqual(tinyRect.y, -0.001)
    }

    func testEditorViewportTopPaddingOffsetsAndHitTesting() {
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let rope = Rope("first\nsecond\nthird")
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: 300),
            metrics: metrics
        )

        XCTAssertEqual(viewport.topPadding, 6.0, accuracy: 0.0001)

        let line0Rect = viewport.screenRect(forLine: 0, columnRange: 0..<1, lineCount: rope.lineCount)
        let line1Rect = viewport.screenRect(forLine: 1, columnRange: 0..<1, lineCount: rope.lineCount)
        XCTAssertEqual(line0Rect.y, viewport.topPadding, accuracy: 0.0001)
        XCTAssertEqual(line1Rect.y, viewport.topPadding + metrics.lineHeightPoints, accuracy: 0.0001)

        let hitTopPadding = viewport.textPoint(
            at: CGPoint(x: line0Rect.x, y: 2.0),
            in: rope
        )
        XCTAssertEqual(hitTopPadding, TextPoint(line: 0, utf8Column: 0))

        let hitLine1 = viewport.textPoint(
            at: CGPoint(x: line1Rect.x, y: line1Rect.y + 1.0),
            in: rope
        )
        XCTAssertEqual(hitLine1, TextPoint(line: 1, utf8Column: 0))
    }

    func testEditorViewportHorizontalScrollClamping() {
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 400, height: 300),
            metrics: metrics
        )

        XCTAssertEqual(viewport.maxScrollX(maxLineColumns: 10), 0.0, accuracy: 0.0001)

        let expectedMax = max(
            0,
            viewport.textAreaOriginX + CGFloat(120 + 4) * metrics.cellWidthPoints - viewport.viewportSize.width
        )
        XCTAssertGreaterThan(expectedMax, 0)
        XCTAssertEqual(viewport.maxScrollX(maxLineColumns: 120), expectedMax, accuracy: 0.0001)

        let clampedShort = viewport.clampedScrollOffset(
            CGPoint(x: 500, y: 0),
            lineCount: 20,
            maxLineColumns: 10
        )
        XCTAssertEqual(clampedShort.x, 0.0, accuracy: 0.0001)

        let clampedLong = viewport.clampedScrollOffset(
            CGPoint(x: 99_999, y: 0),
            lineCount: 20,
            maxLineColumns: 120
        )
        XCTAssertEqual(clampedLong.x, expectedMax, accuracy: 0.0001)

        let clampedNegative = viewport.clampedScrollOffset(
            CGPoint(x: -40, y: -20),
            lineCount: 20,
            maxLineColumns: 120
        )
        XCTAssertEqual(clampedNegative.x, 0.0, accuracy: 0.0001)
        XCTAssertEqual(clampedNegative.y, 0.0, accuracy: 0.0001)
    }

    func testEditorViewportHitTestingUTF8RoundTrip() {
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let rope = Rope("hello world\naé🚀b\nlast line")
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 800, height: 400),
            metrics: metrics
        )

        let rectLine0Col6 = viewport.screenRect(
            forLine: 0,
            columnRange: 6..<7,
            lineCount: rope.lineCount
        )
        let hitLine0 = viewport.textPoint(
            at: CGPoint(x: rectLine0Col6.x, y: rectLine0Col6.y + rectLine0Col6.height * 0.5),
            in: rope
        )
        XCTAssertEqual(hitLine0, TextPoint(line: 0, utf8Column: 6))

        let rectLine1Col2 = viewport.screenRect(
            forLine: 1,
            columnRange: 2..<3,
            lineCount: rope.lineCount
        )
        let hitEmojiStart = viewport.textPoint(
            at: CGPoint(x: rectLine1Col2.x, y: rectLine1Col2.y + rectLine1Col2.height * 0.5),
            in: rope
        )
        // "a" (1 byte) + "é" (2 bytes) = UTF-8 column 3 at scalar index 2 ("🚀").
        XCTAssertEqual(hitEmojiStart, TextPoint(line: 1, utf8Column: 3))
        XCTAssertEqual(rope.point(forByteOffset: rope.byteOffset(for: hitEmojiStart)), hitEmojiStart)

        let rectLine1Col4 = viewport.screenRect(
            forLine: 1,
            columnRange: 4..<5,
            lineCount: rope.lineCount
        )
        let hitAfterEmoji = viewport.textPoint(
            at: CGPoint(x: rectLine1Col4.x, y: rectLine1Col4.y + rectLine1Col4.height * 0.5),
            in: rope
        )
        // "a" (1) + "é" (2) + "🚀" (4) = UTF-8 column 7 at scalar index 3 ("b").
        XCTAssertEqual(hitAfterEmoji, TextPoint(line: 1, utf8Column: 7))
        XCTAssertEqual(rope.point(forByteOffset: rope.byteOffset(for: hitAfterEmoji)), hitAfterEmoji)

        let gutterClick = viewport.textPoint(
            at: CGPoint(x: 2, y: metrics.lineHeightPoints * 2.5),
            in: rope
        )
        XCTAssertEqual(gutterClick, TextPoint(line: 2, utf8Column: 0))

        let pastEndClick = viewport.textPoint(
            at: CGPoint(x: 5000, y: 5000),
            in: rope
        )
        XCTAssertEqual(pastEndClick, TextPoint(line: 2, utf8Column: "last line".utf8.count))
    }

    func testTabsAndWideTextShareHitTestingAndScrollColumns() {
        let metrics = FontMetrics()
        let rope = Rope("a\tb\n漢🚀B")
        let cell = metrics.cellWidthPoints
        var viewport = EditorViewport(
            viewportSize: CGSize(width: 4 * cell, height: 200),
            metrics: metrics,
            showLineNumbers: false
        )
        for (line, offset) in [(0, 2), (1, 7)] {
            viewport.scrollOffset = .zero
            let expected = TextPoint(line: line, utf8Column: offset)
            viewport.ensureVisible(point: expected, in: rope)
            XCTAssertEqual(viewport.scrollOffset.x, 2 * cell)
            let rect = viewport.screenRect(forLine: line, columnRange: 4..<5, lineCount: rope.lineCount)
            XCTAssertEqual(viewport.textPoint(at: CGPoint(x: rect.x + cell / 2, y: rect.y), in: rope), expected)
        }
    }

    @MainActor
    func testSoftWordWrapGeometryHitTestingVisualNavigationAndMetalFrameCache() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let rope = Rope("hello world swift\n漢字語界天地\nshort")
        var viewport = EditorViewport(
            viewportSize: CGSize(width: 400, height: 220),
            metrics: metrics,
            showLineNumbers: true,
            wordWrap: .column,
            wordWrapColumn: 8
        )

        let line0Segments = viewport.wrappedSegments(forLine: 0, in: rope)
        XCTAssertEqual(line0Segments.count, 3)
        XCTAssertEqual(line0Segments[0].startUTF8Offset, 0)
        XCTAssertEqual(line0Segments[0].endUTF8Offset, 6)
        XCTAssertEqual(line0Segments[1].startUTF8Offset, 6)
        XCTAssertEqual(line0Segments[1].endUTF8Offset, 12)
        XCTAssertEqual(line0Segments[2].startUTF8Offset, 12)
        XCTAssertEqual(line0Segments[2].endUTF8Offset, 17)

        let cjkSegments = viewport.wrappedSegments(forLine: 1, in: rope)
        XCTAssertEqual(cjkSegments.count, 2)
        XCTAssertEqual(viewport.totalVisualRows(in: rope), 6)
        XCTAssertEqual(viewport.visualRowStart(forLine: 2, in: rope), 5)

        // Hit-test continuation row 1 ("world ") at column 2 ('r', utf8 offset 8).
        let targetPoint = TextPoint(line: 0, utf8Column: 8)
        let targetRect = viewport.screenRect(for: targetPoint, in: rope)
        let hit = viewport.textPoint(
            at: CGPoint(x: targetRect.x + metrics.cellWidthPoints * 0.25, y: targetRect.y + 2),
            in: rope
        )
        XCTAssertEqual(hit, targetPoint)

        // Vertical navigation steps through continuation rows inside logical line 0.
        let down1 = viewport.moveVertically(from: TextPoint(line: 0, utf8Column: 2), direction: 1, in: rope)
        XCTAssertEqual(down1.point, TextPoint(line: 0, utf8Column: 8))
        let down2 = viewport.moveVertically(from: down1.point, direction: 1, preferredVisualColumn: down1.visualColumn, in: rope)
        XCTAssertEqual(down2.point, TextPoint(line: 0, utf8Column: 14))
        let up1 = viewport.moveVertically(from: down2.point, direction: -1, preferredVisualColumn: down2.visualColumn, in: rope)
        XCTAssertEqual(up1.point, TextPoint(line: 0, utf8Column: 8))

        // Render wrapped document through EditorFrameCache and MetalEditorRenderer.
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let cache = EditorFrameCache()
        var document = TextDocument(text: rope.toString())
        document.selections = SelectionSet([Selection(anchor: 2, head: 14)], primaryIndex: 0)
        let wrappedFrame = cache.build(
            document: document,
            viewport: viewport,
            theme: .axiomDark,
            atlas: atlas,
            cursorVisible: true
        )

        // Gutter draws line numbers only for the 3 logical lines ("1", "2", "3"), not continuation rows.
        let gutterGlyphCount = wrappedFrame.glyphs.count - wrappedFrame.textGlyphCount
        XCTAssertEqual(gutterGlyphCount, 3)

        // Selection spanning 3 wrapped rows produces 3 distinct selection highlight rects.
        let selectionRects = wrappedFrame.rects.filter { $0.color == EditorTheme.axiomDark.selection.simd }
        XCTAssertEqual(selectionRects.count, 3)

        // Toggling wrap mode invalidates cached lines cleanly.
        viewport.wordWrap = .viewport
        XCTAssertEqual(viewport.maxScrollX(maxLineColumns: 200, lineCount: rope.lineCount), 0)
        _ = cache.build(document: document, viewport: viewport, theme: .axiomDark, atlas: atlas)
        XCTAssertEqual(cache.lastRebuiltLineCount, 3)

        let renderer = try MetalEditorRenderer(device: device, atlas: atlas)
        XCTAssertNotNil(renderer.renderOffscreen(document: document, viewport: viewport, theme: .axiomDark))
    }

    private func assertValidUVs(
        _ entry: GlyphEntry,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertGreaterThanOrEqual(entry.uvMin.x, 0.0, file: file, line: line)
        XCTAssertGreaterThanOrEqual(entry.uvMin.y, 0.0, file: file, line: line)
        XCTAssertLessThanOrEqual(entry.uvMax.x, 1.0, file: file, line: line)
        XCTAssertLessThanOrEqual(entry.uvMax.y, 1.0, file: file, line: line)
        XCTAssertLessThan(entry.uvMin.x, entry.uvMax.x, file: file, line: line)
        XCTAssertLessThan(entry.uvMin.y, entry.uvMax.y, file: file, line: line)
    }
}
