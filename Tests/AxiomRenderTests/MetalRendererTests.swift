import AxiomCore
import AxiomTerminal
@testable import AxiomRender
import CoreGraphics
import Metal
import QuartzCore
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
        XCTAssertEqual(visibleCarets[0].origin.y, Float(viewport.topPadding))
        XCTAssertEqual(visibleCarets[0].size.x, 2.0, accuracy: 0.001)
        XCTAssertEqual(visibleCarets[0].size.y, Float(metrics.lineHeightPoints), accuracy: 0.001)

        let selectionRects = visibleFrame.rects.filter { $0.color == theme.selection.simd }
        XCTAssertEqual(selectionRects.count, 1)
        XCTAssertEqual(selectionRects[0].origin.y, Float(viewport.topPadding))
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
    func testGraphemeClustersUseShapedAdvancesAndColorRuns() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics()
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let prefixes = ["e\u{0301}", "❤️", "👨‍👩‍👧‍👦", "🇺🇸", "1️⃣"]
        let document = TextDocument(text: prefixes.map { $0 + "X" }.joined(separator: "\n"))
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 500, height: 300), metrics: metrics, showLineNumbers: false
        )
        let frame = FrameInstanceBuilder.build(document: document, viewport: viewport, theme: .axiomDark, atlas: atlas)
        XCTAssertEqual(frame.glyphs.count, prefixes.count * 2)
        let xBearing = Float(atlas.glyph(for: GlyphKey(text: "X")).bearingX) / Float(metrics.backingScaleFactor)
        for index in prefixes.indices {
            let cluster = frame.glyphs[2 * index]
            let following = frame.glyphs[2 * index + 1]
            let columns = index == 0 ? 1 : 2
            let rect = viewport.screenRect(forLine: index, columnRange: columns..<(columns + 1), lineCount: prefixes.count)
            XCTAssertEqual(cluster.isColorGlyph, index == 0 ? 0 : 1, "Color for \(prefixes[index])")
            XCTAssertEqual(following.origin.x, Float(rect.x) + xBearing, accuracy: 0.01)
        }
    }

    @MainActor
    func testFrameGlyphsKeepTheirTexelsAcrossAtlasGrowthAndOverflow() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics()
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 800, height: 100), metrics: metrics, showLineNumbers: false
        )
        let key = GlyphKey(text: "A")
        let referenceAtlas = GlyphAtlas(device: device, metrics: metrics, initialDimension: 64)
        let reference = referenceAtlas.glyph(for: key)
        let expected = glyphPixels(in: referenceAtlas.texture, slice: 0, min: reference.uvMin, max: reference.uvMax)
        XCTAssertTrue(expected.contains { $0 != 0 })
        let document = TextDocument(text: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789漢字語界天地")
        for maximum in [64, 256] {
            let atlas = GlyphAtlas(
                device: device, metrics: metrics, initialDimension: 64, maxDimension: maximum, maxPages: 8
            )
            let frame = FrameInstanceBuilder.build(document: document, viewport: viewport, theme: .axiomDark, atlas: atlas)
            let first = try XCTUnwrap(frame.glyphs.first)
            XCTAssertEqual(frame.glyphs.count, document.rope.toString().count)
            XCTAssertEqual(first.uvMax, atlas.glyph(for: key).uvMax)
            let arrayTexture = try XCTUnwrap(frame.atlasTexture)
            XCTAssertEqual(arrayTexture.textureType, .type2DArray)
            if maximum == 64 {
                XCTAssertGreaterThan(arrayTexture.arrayLength, 1)
                _ = FrameInstanceBuilder.build(
                    document: TextDocument(text: "z"), viewport: viewport, theme: .axiomDark, atlas: atlas
                )
            } else {
                XCTAssertGreaterThan(arrayTexture.width, 64)
            }
            XCTAssertEqual(
                glyphPixels(in: arrayTexture, slice: Int(first.atlasPage), min: first.uvMin, max: first.uvMax),
                expected
            )
        }

        let oversized = GlyphAtlas(
            device: device, metrics: FontMetrics(pointSize: 150), initialDimension: 64, maxDimension: 64
        )
        XCTAssertEqual(oversized.glyph(for: key).pixelWidth, 0)
    }

    @MainActor
    func testMultiPageAtlasRetainsCacheWithinPageBudgetAndUsesGPUBlitUploads() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: 120),
            metrics: metrics,
            showLineNumbers: false
        )

        let multiPageAtlas = GlyphAtlas(
            device: device,
            metrics: metrics,
            initialDimension: 64,
            maxDimension: 64,
            maxPages: 4
        )
        let twoPageDoc = TextDocument(text: "ABCDEFGHIJKLMN")
        let firstFrame = FrameInstanceBuilder.build(
            document: twoPageDoc,
            viewport: viewport,
            theme: .axiomDark,
            atlas: multiPageAtlas
        )
        let firstTexture = try XCTUnwrap(firstFrame.atlasTexture)
        XCTAssertEqual(firstTexture.textureType, .type2DArray)
        XCTAssertGreaterThan(firstTexture.arrayLength, 1)
        XCTAssertLessThanOrEqual(firstTexture.arrayLength, 4)
        let cachedAfterFirst = multiPageAtlas.cachedGlyphCount
        let pagesAfterFirst = multiPageAtlas.pageCount

        _ = FrameInstanceBuilder.build(
            document: twoPageDoc,
            viewport: viewport,
            theme: .axiomDark,
            atlas: multiPageAtlas,
            cursorVisible: false
        )
        XCTAssertEqual(multiPageAtlas.pageCount, pagesAfterFirst)
        XCTAssertEqual(multiPageAtlas.cachedGlyphCount, cachedAfterFirst)

        let overflowDoc = TextDocument(
            text: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefghijklmnopqrstuvwxyz漢字語界天地"
        )
        let overflowFrame = FrameInstanceBuilder.build(
            document: overflowDoc,
            viewport: viewport,
            theme: .axiomDark,
            atlas: multiPageAtlas
        )
        let overflowTexture = try XCTUnwrap(overflowFrame.atlasTexture)
        XCTAssertEqual(overflowTexture.arrayLength, 4)
        XCTAssertGreaterThan(multiPageAtlas.evictionCount, 0)

        let growingAtlas = GlyphAtlas(
            device: device,
            metrics: metrics,
            initialDimension: 64,
            maxDimension: 256,
            maxPages: 4
        )
        let renderer = try MetalEditorRenderer(device: device, atlas: growingAtlas)
        let rendered = renderer.renderOffscreen(
            document: TextDocument(text: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"),
            viewport: viewport,
            theme: .axiomDark
        )
        XCTAssertNotNil(rendered)
        XCTAssertGreaterThan(growingAtlas.gpuBlitCopyCount, 0)
        XCTAssertGreaterThan(growingAtlas.gpuBlitUploadCount, 0)
        XCTAssertEqual(growingAtlas.pendingOperationCount, 0)
    }

    private func glyphPixels(in texture: MTLTexture, slice: Int, min: SIMD2<Float>, max: SIMD2<Float>) -> [UInt8] {
        let dimension = Float(texture.width)
        let x = Int((min.x * dimension).rounded())
        let y = Int((min.y * dimension).rounded())
        let width = Int((max.x * dimension).rounded()) - x
        let height = Int((max.y * dimension).rounded()) - y
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        bytes.withUnsafeMutableBytes { buffer in
            guard let address = buffer.baseAddress else { return }
            texture.getBytes(
                address,
                bytesPerRow: bytesPerRow,
                bytesPerImage: bytesPerRow * height,
                from: MTLRegionMake2D(x, y, width, height),
                mipmapLevel: 0,
                slice: slice
            )
        }
        return bytes
    }

    @MainActor
    func testEditorAndTerminalRenderAcrossLiveDrawableResizes() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(backingScaleFactor: 1)
        let editor = try MetalEditorRenderer(device: device, metrics: metrics)
        let terminal = try MetalTerminalRenderer(device: device, metrics: metrics)
        let editorLayer = CAMetalLayer()
        editorLayer.device = device
        editorLayer.pixelFormat = .bgra8Unorm
        let terminalLayer = CAMetalLayer()
        terminalLayer.device = device
        let document = TextDocument(text: String(repeating: "Text with 🚀 and 漢字\n", count: 25))
        var grid = TerminalGrid(columns: 20, rows: 12)
        for scalar in "Terminal status: OK".unicodeScalars {
            grid.putScalar(scalar)
        }
        let snapshot = TerminalSnapshot(
            columns: grid.columns, rows: grid.rows, cells: grid.visibleRows(),
            cursor: grid.cursor, scrollbackCount: 0, title: nil, bracketedPasteEnabled: false
        )

        for frame in 0..<8 {
            let size = CGSize(width: 300 + frame * 13, height: 200 + frame * 9)
            editorLayer.drawableSize = size
            let drawable = try XCTUnwrap(editorLayer.nextDrawable())
            let viewport = EditorViewport(viewportSize: size, metrics: metrics)
            editor.render(document: document, viewport: viewport, theme: .axiomDark, to: drawable)
            terminal.render(
                snapshot: snapshot, theme: .axiomDark, viewportSize: size, backingScaleFactor: 1, in: terminalLayer
            )
            XCTAssertEqual(terminalLayer.drawableSize, size)
        }
        let viewport = EditorViewport(viewportSize: CGSize(width: 450, height: 350), metrics: metrics)
        XCTAssertNotNil(editor.renderOffscreen(document: document, viewport: viewport, theme: .axiomDark))
        XCTAssertNotNil(terminal.renderOffscreen(
            snapshot: snapshot, theme: .axiomDark, viewportSize: viewport.viewportSize, backingScaleFactor: 1
        ))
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
        let paddingPixels = Int(viewport.topPadding * metrics.backingScaleFactor)
        let cursorPx = bgraPixel(x: textOriginPx + 1, y: paddingPixels + metrics.lineHeightPixels / 2)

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
        let glyphRegionEndY = min(texture.height, paddingPixels + metrics.lineHeightPixels)
        let highlightBGRA = expectedBGRA(theme.currentLineHighlight)
        let cursorBGRA = expectedBGRA(theme.cursor)

        var litGlyphPixels = 0
        for y in paddingPixels..<glyphRegionEndY {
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

    @MainActor
    func testIndentGuidesWhitespaceIndicatorsAndColumnRulerPreserveSingleDrawBatch() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark
        let cache = EditorFrameCache()

        let source = """
        func outer() {
            if check {
                run()  
            }
        }
        """
        var document = TextDocument(text: source, tabWidth: 4)
        let line2Start = document.rope.lineByteRange(at: 2).lowerBound
        document.selections = .caret(at: line2Start + 8)
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 640, height: 240),
            metrics: metrics,
            showLineNumbers: true
        )

        let withGuides = cache.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            showIndentGuides: true,
            renderWhitespace: .trailing,
            rulerColumn: 20
        )

        let activeGuides = withGuides.rects.filter { $0.color == theme.activeIndentGuide.simd }
        let inactiveGuides = withGuides.rects.filter { $0.color == theme.indentGuide.simd }
        let rulerRects = withGuides.rects.filter { $0.color == theme.ruler.simd }
        let trailingWhitespaceRects = withGuides.rects.filter { $0.color == theme.whitespaceIndicator.simd }

        XCTAssertGreaterThanOrEqual(activeGuides.count, 1)
        XCTAssertGreaterThanOrEqual(inactiveGuides.count, 2)
        XCTAssertEqual(rulerRects.count, 1)
        XCTAssertEqual(rulerRects[0].size.x, Float(1.0 / metrics.backingScaleFactor), accuracy: 0.001)
        XCTAssertEqual(trailingWhitespaceRects.count, 2)

        // Selection whitespace mode renders only whitespace inside active non-caret selections.
        let line1Range = document.rope.lineByteRange(at: 1)
        document.selections = SelectionSet(
            [Selection(anchor: line1Range.lowerBound, head: line1Range.lowerBound + 4)],
            primaryIndex: 0
        )
        let selectionWhitespace = cache.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            showIndentGuides: false,
            renderWhitespace: .selection,
            rulerColumn: nil
        )
        // Changing guide settings must invalidate cached lines cleanly.
        XCTAssertEqual(cache.lastRebuiltLineCount, 5)
        XCTAssertTrue(selectionWhitespace.rects.filter { $0.color == theme.indentGuide.simd }.isEmpty)
        XCTAssertTrue(selectionWhitespace.rects.filter { $0.color == theme.ruler.simd }.isEmpty)
        XCTAssertEqual(
            selectionWhitespace.rects.filter { $0.color == theme.whitespaceIndicator.simd }.count,
            4
        )

        // All whitespace mode includes leading, interior, and trailing spaces.
        let allWhitespace = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            showIndentGuides: true,
            renderWhitespace: .all,
            rulerColumn: 20
        )
        let expectedSpaceCount = source.filter { $0 == " " }.count
        XCTAssertEqual(
            allWhitespace.rects.filter { $0.color == theme.whitespaceIndicator.simd }.count,
            expectedSpaceCount
        )

        // Offscreen Metal render must preserve unified single/dual draw batching with zero pipeline switches.
        let renderer = try MetalEditorRenderer(device: device, atlas: atlas)
        XCTAssertNotNil(
            renderer.renderOffscreen(
                document: document,
                viewport: viewport,
                theme: theme,
                cursorVisible: false,
                showIndentGuides: true,
                renderWhitespace: .all,
                rulerColumn: 20
            )
        )
        XCTAssertEqual(renderer.lastDrawCallCount, 1)
        XCTAssertEqual(renderer.lastPipelineSwitchCount, 0)

        XCTAssertNotNil(
            renderer.renderOffscreen(
                document: document,
                viewport: viewport,
                theme: theme,
                cursorVisible: true,
                showIndentGuides: true,
                renderWhitespace: .all,
                rulerColumn: 20
            )
        )
        XCTAssertEqual(renderer.lastDrawCallCount, 2)
        XCTAssertEqual(renderer.lastPipelineSwitchCount, 0)
    }
}
