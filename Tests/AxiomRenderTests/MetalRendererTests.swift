import AxiomCore
import AxiomRender
import CoreGraphics
import Metal
import XCTest
import simd

final class MetalRendererTests: XCTestCase {
    func testEditorThemeHexParsingAndNamedLookup() {
        let rgb = RGBAColor(hex: "#3366CC")
        XCTAssertNotNil(rgb)
        if let rgb {
            XCTAssertEqual(rgb.r, 0x33 / 255.0, accuracy: 0.0001)
            XCTAssertEqual(rgb.g, 0x66 / 255.0, accuracy: 0.0001)
            XCTAssertEqual(rgb.b, 0xCC / 255.0, accuracy: 0.0001)
            XCTAssertEqual(rgb.a, 1.0, accuracy: 0.0001)
            XCTAssertEqual(rgb.simd, SIMD4<Float>(rgb.r, rgb.g, rgb.b, 1.0))
            XCTAssertEqual(rgb.clearColor.red, Double(rgb.r), accuracy: 0.0001)
            XCTAssertEqual(rgb.clearColor.alpha, 1.0, accuracy: 0.0001)
        }

        let rgbaNoHash = RGBAColor(hex: "ff800040")
        XCTAssertNotNil(rgbaNoHash)
        if let rgbaNoHash {
            XCTAssertEqual(rgbaNoHash.r, 1.0, accuracy: 0.0001)
            XCTAssertEqual(rgbaNoHash.g, 0x80 / 255.0, accuracy: 0.0001)
            XCTAssertEqual(rgbaNoHash.b, 0.0, accuracy: 0.0001)
            XCTAssertEqual(rgbaNoHash.a, 0x40 / 255.0, accuracy: 0.0001)
        }

        XCTAssertNil(RGBAColor(hex: ""))
        XCTAssertNil(RGBAColor(hex: "#123"))
        XCTAssertNil(RGBAColor(hex: "#1234567"))
        XCTAssertNil(RGBAColor(hex: "#123456789"))
        XCTAssertNil(RGBAColor(hex: "#GGGGGG"))
        XCTAssertNil(RGBAColor(hex: "##112233"))

        XCTAssertEqual(EditorTheme.named("axiom-dark"), .axiomDark)
        XCTAssertEqual(EditorTheme.named("axiom-light"), .axiomLight)
        XCTAssertEqual(EditorTheme.named("  AXIOM-LIGHT "), .axiomLight)
        XCTAssertEqual(EditorTheme.named("light"), .axiomLight)
        XCTAssertEqual(EditorTheme.named("unknown-theme"), .axiomDark)
        XCTAssertTrue(EditorTheme.axiomDark.isDark)
        XCTAssertFalse(EditorTheme.axiomLight.isDark)
    }

    @MainActor
    func testFrameInstanceBuilderLayoutTabsWideGlyphsGutterAndCursorToggle() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        XCTAssertEqual(MemoryLayout<RectInstance>.stride, 48)
        XCTAssertEqual(MemoryLayout<GlyphInstance>.stride, 64)

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark

        var document = TextDocument(text: "a\tb\n漢A\n🚀B", tabWidth: 4)
        document.selections = SelectionSet([Selection(anchor: 0, head: 3)], primaryIndex: 0)

        let viewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: 240),
            metrics: metrics,
            showLineNumbers: true
        )

        let visibleFrame = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: true
        )
        let hiddenCursorFrame = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: false
        )

        let visibleCarets = visibleFrame.rects.filter { $0.color == theme.cursor.simd }
        let hiddenCarets = hiddenCursorFrame.rects.filter { $0.color == theme.cursor.simd }
        XCTAssertEqual(visibleCarets.count, 1)
        XCTAssertEqual(hiddenCarets.count, 0)
        XCTAssertEqual(visibleCarets[0].size.x, 2.0, accuracy: 0.001)
        XCTAssertEqual(visibleCarets[0].size.y, Float(metrics.lineHeightPoints), accuracy: 0.001)

        let selectionRects = visibleFrame.rects.filter { $0.color == theme.selection.simd }
        XCTAssertEqual(selectionRects.count, 1)
        XCTAssertEqual(
            selectionRects[0].size.x,
            Float(5.0 * metrics.cellWidthPoints),
            accuracy: 0.01
        )

        let gutterRects = visibleFrame.rects.filter { $0.color == theme.gutterBackground.simd }
        let separatorRects = visibleFrame.rects.filter { $0.color == theme.gutterSeparator.simd }
        XCTAssertEqual(gutterRects.count, 1)
        XCTAssertEqual(separatorRects.count, 1)
        XCTAssertEqual(
            separatorRects[0].size.x,
            Float(1.0 / metrics.backingScaleFactor),
            accuracy: 0.001
        )

        let activeLineNumberGlyphs = visibleFrame.glyphs.filter {
            $0.color == theme.activeLineNumber.simd
        }
        let inactiveLineNumberGlyphs = visibleFrame.glyphs.filter {
            $0.color == theme.lineNumber.simd
        }
        XCTAssertEqual(activeLineNumberGlyphs.count, 1)
        XCTAssertEqual(inactiveLineNumberGlyphs.count, 2)

        let textGlyphs = visibleFrame.glyphs.filter { $0.color == theme.foreground.simd }
        XCTAssertEqual(textGlyphs.count, 6)

        let glyphA = textGlyphs[0]
        let glyphB = textGlyphs[1]
        let entryA = atlas.glyph(for: GlyphKey(text: "a"))
        let entryB = atlas.glyph(for: GlyphKey(text: "b"))
        let cellAOriginX = Double(glyphA.origin.x) - Double(entryA.bearingX) / Double(metrics.backingScaleFactor)
        let cellBOriginX = Double(glyphB.origin.x) - Double(entryB.bearingX) / Double(metrics.backingScaleFactor)
        XCTAssertEqual(
            cellBOriginX - cellAOriginX,
            Double(4.0 * metrics.cellWidthPoints),
            accuracy: 1.0
        )

        let glyphCJK = textGlyphs[2]
        let glyphCapA = textGlyphs[3]
        let entryCJK = atlas.glyph(for: GlyphKey(text: "漢"))
        let entryCapA = atlas.glyph(for: GlyphKey(text: "A"))
        let cellCJKOriginX = Double(glyphCJK.origin.x) - Double(entryCJK.bearingX) / Double(metrics.backingScaleFactor)
        let cellCapAOriginX = Double(glyphCapA.origin.x) - Double(entryCapA.bearingX) / Double(metrics.backingScaleFactor)
        XCTAssertEqual(
            cellCapAOriginX - cellCJKOriginX,
            Double(2.0 * metrics.cellWidthPoints),
            accuracy: 1.0
        )

        let glyphEmoji = textGlyphs[4]
        let glyphCapB = textGlyphs[5]
        XCTAssertEqual(glyphEmoji.isColorGlyph, 1)
        XCTAssertEqual(glyphCapB.isColorGlyph, 0)
        let entryEmoji = atlas.glyph(for: GlyphKey(text: "🚀"))
        let entryCapB = atlas.glyph(for: GlyphKey(text: "B"))
        let cellEmojiOriginX = Double(glyphEmoji.origin.x) - Double(entryEmoji.bearingX) / Double(metrics.backingScaleFactor)
        let cellCapBOriginX = Double(glyphCapB.origin.x) - Double(entryCapB.bearingX) / Double(metrics.backingScaleFactor)
        XCTAssertEqual(
            cellCapBOriginX - cellEmojiOriginX,
            Double(2.0 * metrics.cellWidthPoints),
            accuracy: 1.0
        )

        let noGutterViewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: 240),
            metrics: metrics,
            showLineNumbers: false
        )
        let noGutterFrame = FrameInstanceBuilder.build(
            document: document,
            viewport: noGutterViewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: true
        )
        XCTAssertTrue(noGutterFrame.rects.filter { $0.color == theme.gutterBackground.simd }.isEmpty)
        XCTAssertTrue(noGutterFrame.glyphs.filter { $0.color == theme.lineNumber.simd }.isEmpty)
    }

    @MainActor
    func testMetalEditorRendererOffscreenProducesDistinctRegions() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 14.0, backingScaleFactor: 2.0)
        let renderer = try MetalEditorRenderer(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark

        var document = TextDocument(text: "MMMMMM\nsecond line\nthird line")
        document.selections = .caret(at: 0)

        let viewport = EditorViewport(
            viewportSize: CGSize(width: 320, height: 180),
            metrics: metrics,
            showLineNumbers: true
        )

        guard let texture = renderer.renderOffscreen(
            document: document,
            viewport: viewport,
            theme: theme,
            cursorVisible: true
        ) else {
            XCTFail("renderOffscreen returned nil")
            return
        }

        XCTAssertEqual(texture.pixelFormat, .bgra8Unorm)
        XCTAssertEqual(texture.width, 640)
        XCTAssertEqual(texture.height, 360)

        let bytesPerRow = texture.width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * texture.height)
        pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            texture.getBytes(
                baseAddress,
                bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height),
                mipmapLevel: 0
            )
        }

        func bgraPixel(x: Int, y: Int) -> SIMD4<UInt8> {
            let offset = y * bytesPerRow + x * 4
            return SIMD4<UInt8>(
                pixels[offset],
                pixels[offset + 1],
                pixels[offset + 2],
                pixels[offset + 3]
            )
        }

        func expectedBGRA(_ color: RGBAColor) -> SIMD4<UInt8> {
            SIMD4<UInt8>(
                UInt8(round(color.b * 255.0)),
                UInt8(round(color.g * 255.0)),
                UInt8(round(color.r * 255.0)),
                UInt8(round(color.a * 255.0))
            )
        }

        func colorsClose(_ lhs: SIMD4<UInt8>, _ rhs: SIMD4<UInt8>, tolerance: Int = 2) -> Bool {
            abs(Int(lhs[0]) - Int(rhs[0])) <= tolerance
                && abs(Int(lhs[1]) - Int(rhs[1])) <= tolerance
                && abs(Int(lhs[2]) - Int(rhs[2])) <= tolerance
                && abs(Int(lhs[3]) - Int(rhs[3])) <= tolerance
        }

        let scale = Int(metrics.backingScaleFactor)
        let gutterPx = bgraPixel(x: 2, y: texture.height - 4)
        let backgroundPx = bgraPixel(x: texture.width - 10, y: texture.height - 10)

        let textOriginPx = Int(round(viewport.textAreaOriginX(lineCount: document.rope.lineCount) * metrics.backingScaleFactor))
        let cursorPx = bgraPixel(x: textOriginPx + 1, y: Int(metrics.lineHeightPixels / 2))

        XCTAssertTrue(
            colorsClose(gutterPx, expectedBGRA(theme.gutterBackground)),
            "Expected gutter pixel \(expectedBGRA(theme.gutterBackground)), got \(gutterPx)"
        )
        XCTAssertTrue(
            colorsClose(backgroundPx, expectedBGRA(theme.background)),
            "Expected background pixel \(expectedBGRA(theme.background)), got \(backgroundPx)"
        )
        XCTAssertTrue(
            colorsClose(cursorPx, expectedBGRA(theme.cursor)),
            "Expected cursor pixel \(expectedBGRA(theme.cursor)), got \(cursorPx)"
        )

        let glyphRegionStartX = textOriginPx + 2 * scale
        let glyphRegionEndX = min(texture.width, textOriginPx + metrics.cellWidthPixels * 6)
        let glyphRegionEndY = min(texture.height, metrics.lineHeightPixels)
        let highlightBGRA = expectedBGRA(theme.currentLineHighlight)
        let cursorBGRA = expectedBGRA(theme.cursor)

        var litGlyphPixels = 0
        for y in 0..<glyphRegionEndY {
            for x in glyphRegionStartX..<glyphRegionEndX {
                let px = bgraPixel(x: x, y: y)
                if !colorsClose(px, highlightBGRA, tolerance: 4)
                    && !colorsClose(px, cursorBGRA, tolerance: 4)
                {
                    litGlyphPixels += 1
                }
            }
        }
        XCTAssertGreaterThan(litGlyphPixels, 20)

        var uniqueColors: Set<UInt32> = []
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let packed = UInt32(pixels[i])
                | (UInt32(pixels[i + 1]) << 8)
                | (UInt32(pixels[i + 2]) << 16)
                | (UInt32(pixels[i + 3]) << 24)
            uniqueColors.insert(packed)
        }
        XCTAssertGreaterThan(uniqueColors.count, 5)
    }
}
