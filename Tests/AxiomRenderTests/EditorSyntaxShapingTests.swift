import AxiomCore
@testable import AxiomRender
import AxiomSyntax
import CoreGraphics
import Metal
import XCTest

@MainActor
final class EditorSyntaxShapingTests: XCTestCase {
    func testThemeStylesUseMatchingAtlasVariantsAndCanBeDisabled() throws {
        let theme = try EditorTheme.load(fromTOML: """
            [syntax]
            keyword = { color = "#FF0000", bold = true }
            comment = { italic = true }
            string = { bold = true, italic = true }
            number = "#0000FF"
            """)
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "Menlo")
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 480, height: 100), metrics: metrics, showLineNumbers: false
        )
        let document = TextDocument(text: "A B C")
        let tokens = [0: [
            SyntaxToken(byteRange: 0..<1, kind: .keyword),
            SyntaxToken(byteRange: 2..<3, kind: .comment),
            SyntaxToken(byteRange: 4..<5, kind: .string),
        ]]
        let styled = FrameInstanceBuilder.build(
            document: document, viewport: viewport, theme: theme, atlas: atlas, syntaxTokens: tokens
        )
        let keys = [
            GlyphKey(text: "A", isBold: true),
            GlyphKey(text: "B", isItalic: true),
            GlyphKey(text: "C", isBold: true, isItalic: true),
        ]
        XCTAssertEqual(styled.textGlyphCount, keys.count)
        XCTAssertEqual(Array(styled.glyphs.prefix(keys.count)).map(\.uvMin), keys.map { atlas.glyph(for: $0).uvMin })
        XCTAssertEqual(styled.glyphs.first?.color, RGBAColor(hex: "#FF0000")?.simd)
        XCTAssertEqual(theme.color(for: .number), RGBAColor(hex: "#0000FF"))
        let regular = FrameInstanceBuilder.build(
            document: document, viewport: viewport, theme: theme, atlas: atlas, syntaxTokens: tokens,
            syntaxFontStyles: false
        )
        XCTAssertNotEqual(regular.glyphs.map(\.uvMin), styled.glyphs.map(\.uvMin))
        XCTAssertEqual(regular.rects, styled.rects)
    }

    func testLigaturesKeepTheGridAndStopAtSyntaxStyleBoundaries() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "Menlo")
        let atlas = GlyphAtlas(device: device, metrics: metrics, initialDimension: 64)
        let theme = try EditorTheme.load(fromTOML: """
            [syntax]
            keyword = { bold = true }
            """)
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 480, height: 100), metrics: metrics, showLineNumbers: false
        )
        var document = TextDocument(text: "fi\tX")
        document.selections = SelectionSet([Selection(anchor: 0, head: 1)])
        let regular = FrameInstanceBuilder.build(document: document, viewport: viewport, theme: theme, atlas: atlas)
        let shaped = FrameInstanceBuilder.build(
            document: document, viewport: viewport, theme: theme, atlas: atlas, fontLigatures: true
        )
        XCTAssertEqual(regular.textGlyphCount, 3)
        XCTAssertEqual(shaped.textGlyphCount, 2)
        XCTAssertEqual(shaped.rects, regular.rects)
        XCTAssertEqual(shaped.glyphs.last?.origin, regular.glyphs.last?.origin)
        let split = FrameInstanceBuilder.build(
            document: document, viewport: viewport, theme: theme, atlas: atlas,
            syntaxTokens: [0: [SyntaxToken(byteRange: 1..<2, kind: .keyword)]], fontLigatures: true
        )
        XCTAssertEqual(split.textGlyphCount, 3)
        XCTAssertEqual(split.rects, regular.rects)
        let ligature = try XCTUnwrap(atlas.shapedGlyph(for: GlyphKey(text: "fi")))
        let originalTextureWidth = atlas.textures[ligature.page].width
        for scalar in (33...126).compactMap(Unicode.Scalar.init) {
            _ = atlas.glyph(for: GlyphKey(text: String(scalar)))
        }
        let cached = try XCTUnwrap(atlas.shapedGlyph(for: GlyphKey(text: "fi")))
        let grownTextureWidth = atlas.textures[cached.page].width
        XCTAssertGreaterThan(grownTextureWidth, originalTextureWidth)
        XCTAssertEqual(
            ligature.entry.uvMax * Float(originalTextureWidth),
            cached.entry.uvMax * Float(grownTextureWidth)
        )
    }

    func testLigatureWordsStayUnstretchedAlignedToCaretGridAndReuseClusterCache() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "Menlo", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 640, height: 120), metrics: metrics, showLineNumbers: false
        )
        let document = TextDocument(text: "file")
        let regular = FrameInstanceBuilder.build(
            document: document, viewport: viewport, theme: .axiomDark, atlas: atlas, fontLigatures: false
        )
        let shaped = FrameInstanceBuilder.build(
            document: document, viewport: viewport, theme: .axiomDark, atlas: atlas, fontLigatures: true
        )

        XCTAssertEqual(regular.textGlyphCount, 4)
        XCTAssertEqual(shaped.textGlyphCount, 3)

        let fiLigature = try XCTUnwrap(atlas.shapedGlyph(for: GlyphKey(text: "fi")))
        let expectedWidth = Float(CGFloat(fiLigature.entry.pixelWidth) / metrics.backingScaleFactor)
        XCTAssertEqual(shaped.glyphs[0].size.x, expectedWidth, accuracy: 0.001)
        XCTAssertEqual(shaped.glyphs[1].origin, regular.glyphs[2].origin)
        XCTAssertEqual(shaped.glyphs[1].size, regular.glyphs[2].size)
        XCTAssertEqual(shaped.glyphs[2].origin, regular.glyphs[3].origin)
        XCTAssertEqual(shaped.glyphs[2].size, regular.glyphs[3].size)

        let wordsDoc = TextDocument(text: "filter_flags definition")
        let wordsRegular = FrameInstanceBuilder.build(
            document: wordsDoc, viewport: viewport, theme: .axiomDark, atlas: atlas, fontLigatures: false
        )
        let countBeforeShaping = atlas.cachedGlyphCount
        let wordsShaped = FrameInstanceBuilder.build(
            document: wordsDoc, viewport: viewport, theme: .axiomDark, atlas: atlas, fontLigatures: true
        )
        XCTAssertEqual(atlas.cachedGlyphCount, countBeforeShaping + 1)
        XCTAssertEqual(wordsShaped.textGlyphCount, wordsRegular.textGlyphCount - 3)
        XCTAssertEqual(wordsShaped.glyphs.last?.origin, wordsRegular.glyphs.last?.origin)
    }
}
