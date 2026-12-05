import AxiomCore
import AxiomRender
import CoreGraphics
import Metal
import XCTest
import simd

final class SearchAndBracketRenderTests: XCTestCase {
    @MainActor
    func testCurrentLineHighlightCanBeDisabled() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics()
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let document = TextDocument(text: "first\nsecond")
        let theme = EditorTheme.axiomDark
        var viewport = EditorViewport(viewportSize: CGSize(width: 320, height: 200), metrics: metrics)

        let enabled = FrameInstanceBuilder.build(document: document, viewport: viewport, theme: theme, atlas: atlas)
        XCTAssertEqual(enabled.rects.filter { $0.color == theme.currentLineHighlight.simd }.count, 1)

        viewport.highlightCurrentLine = false
        let disabled = FrameInstanceBuilder.build(document: document, viewport: viewport, theme: theme, atlas: atlas)
        XCTAssertFalse(disabled.rects.contains { $0.color == theme.currentLineHighlight.simd })
    }

    @MainActor
    func testSearchMatchAndActiveMatchHighlightsCoordinatesAndClamping() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark

        let lines = (0..<20).map { "line \($0) foo bar foo" }
        let document = TextDocument(text: lines.joined(separator: "\n"))
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: metrics.lineHeightPoints * 4),
            metrics: metrics,
            showLineNumbers: true
        )

        let firstMatch = AxiomCore.TextRange(
            start: TextPoint(line: 0, utf8Column: 7),
            end: TextPoint(line: 0, utf8Column: 10)
        )
        let secondMatch = AxiomCore.TextRange(
            start: TextPoint(line: 1, utf8Column: 15),
            end: TextPoint(line: 1, utf8Column: 18)
        )
        let offscreenMatch = AxiomCore.TextRange(
            start: TextPoint(line: 18, utf8Column: 8),
            end: TextPoint(line: 18, utf8Column: 11)
        )

        let frame = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: false,
            searchMatchRanges: [firstMatch, secondMatch, offscreenMatch],
            activeSearchMatchRange: secondMatch
        )

        let inactiveRects = frame.rects.filter { $0.color == theme.searchMatchHighlight.simd }
        let activeRects = frame.rects.filter { $0.color == theme.activeSearchMatchHighlight.simd }

        XCTAssertEqual(inactiveRects.count, 1)
        XCTAssertEqual(activeRects.count, 1)

        let textOriginX = viewport.textAreaOriginX(lineCount: document.rope.lineCount)
        let cellWidth = metrics.cellWidthPoints
        let lineHeight = metrics.lineHeightPoints

        XCTAssertEqual(inactiveRects[0].origin.x, Float(textOriginX + 7 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(inactiveRects[0].origin.y, Float(viewport.topPadding), accuracy: 0.01)
        XCTAssertEqual(inactiveRects[0].size.x, Float(3 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(inactiveRects[0].size.y, Float(lineHeight), accuracy: 0.01)

        XCTAssertEqual(activeRects[0].origin.x, Float(textOriginX + 15 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(activeRects[0].origin.y, Float(viewport.topPadding + lineHeight), accuracy: 0.01)
        XCTAssertEqual(activeRects[0].size.x, Float(3 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(activeRects[0].size.y, Float(lineHeight), accuracy: 0.01)
    }

    @MainActor
    func testBracketMatchEmitsSingleCellHighlightRects() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomLight

        let document = TextDocument(text: "func demo() {\n    return (1 + 2)\n}")
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: 240),
            metrics: metrics,
            showLineNumbers: true
        )

        let bracketMatch = try XCTUnwrap(
            BracketMatcher.findMatchingBrackets(in: document.rope, caretByteOffset: 12)
        )

        let frame = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: false,
            bracketMatch: bracketMatch
        )

        let bracketRects = frame.rects.filter { $0.color == theme.bracketMatchHighlight.simd }
        XCTAssertEqual(bracketRects.count, 2)

        let textOriginX = viewport.textAreaOriginX(lineCount: document.rope.lineCount)
        let cellWidth = metrics.cellWidthPoints
        let lineHeight = metrics.lineHeightPoints

        XCTAssertEqual(bracketRects[0].origin.x, Float(textOriginX + 12 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(bracketRects[0].origin.y, Float(viewport.topPadding), accuracy: 0.01)
        XCTAssertEqual(bracketRects[0].size.x, Float(cellWidth), accuracy: 0.01)
        XCTAssertEqual(bracketRects[0].size.y, Float(lineHeight), accuracy: 0.01)

        XCTAssertEqual(bracketRects[1].origin.x, Float(textOriginX), accuracy: 0.01)
        XCTAssertEqual(bracketRects[1].origin.y, Float(viewport.topPadding + 2 * lineHeight), accuracy: 0.01)
        XCTAssertEqual(bracketRects[1].size.x, Float(cellWidth), accuracy: 0.01)
        XCTAssertEqual(bracketRects[1].size.y, Float(lineHeight), accuracy: 0.01)
    }

    @MainActor
    func testMultiLineSearchMatchEmitsPerLineSpans() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark

        let document = TextDocument(text: "alpha beta\ngamma delta\nepsilon")
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: 240),
            metrics: metrics,
            showLineNumbers: true
        )

        let multiLineMatch = AxiomCore.TextRange(
            start: TextPoint(line: 0, utf8Column: 6),
            end: TextPoint(line: 1, utf8Column: 5)
        )

        let frame = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: false,
            searchMatchRanges: [multiLineMatch],
            activeSearchMatchRange: multiLineMatch
        )

        let activeRects = frame.rects.filter { $0.color == theme.activeSearchMatchHighlight.simd }
        XCTAssertEqual(activeRects.count, 2)

        let textOriginX = viewport.textAreaOriginX(lineCount: document.rope.lineCount)
        let cellWidth = metrics.cellWidthPoints
        let lineHeight = metrics.lineHeightPoints

        XCTAssertEqual(activeRects[0].origin.x, Float(textOriginX + 6 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(activeRects[0].origin.y, Float(viewport.topPadding), accuracy: 0.01)
        XCTAssertEqual(activeRects[0].size.x, Float(5 * cellWidth), accuracy: 0.01)

        XCTAssertEqual(activeRects[1].origin.x, Float(textOriginX), accuracy: 0.01)
        XCTAssertEqual(activeRects[1].origin.y, Float(viewport.topPadding + lineHeight), accuracy: 0.01)
        XCTAssertEqual(activeRects[1].size.x, Float(5 * cellWidth), accuracy: 0.01)
    }

    func testEditorThemeTOMLParsesSearchAndBracketHighlightColors() throws {
        let toml = """
        [theme]
        name = "custom-highlights"
        is_dark = true

        [colors]
        search_match = "#11223380"
        active_search_match = "#445566CC"
        bracket_match = "#77889966"
        """

        let theme = try EditorTheme.load(fromTOML: toml)
        XCTAssertEqual(theme.searchMatchHighlight, RGBAColor(hex: "#11223380"))
        XCTAssertEqual(theme.activeSearchMatchHighlight, RGBAColor(hex: "#445566CC"))
        XCTAssertEqual(theme.bracketMatchHighlight, RGBAColor(hex: "#77889966"))
    }
}
