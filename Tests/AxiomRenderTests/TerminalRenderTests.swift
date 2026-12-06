import AxiomRender
import AxiomTerminal
import CoreGraphics
import Metal
import XCTest
import simd

final class TerminalRenderTests: XCTestCase {
    func testResolveTerminalColorPaletteCubeGrayscaleRGBAndTOMLOverrides() throws {
        let dark = EditorTheme.axiomDark
        let light = EditorTheme.axiomLight

        XCTAssertEqual(dark.terminalPalette.count, 16)
        XCTAssertEqual(light.terminalPalette.count, 16)
        XCTAssertNotEqual(dark.terminalBackground, light.terminalBackground)
        XCTAssertNotEqual(dark.terminalForeground, light.terminalForeground)
        XCTAssertNotEqual(dark.terminalPalette, light.terminalPalette)

        XCTAssertEqual(dark.resolveTerminalColor(.defaultForeground, isForeground: true), dark.terminalForeground)
        XCTAssertEqual(dark.resolveTerminalColor(.defaultBackground, isForeground: false), dark.terminalBackground)

        for idx in UInt8(0)..<UInt8(16) {
            XCTAssertEqual(
                dark.resolveTerminalColor(.ansi(idx), isForeground: true),
                dark.terminalPalette[Int(idx)]
            )
            XCTAssertEqual(
                dark.resolveTerminalColor(.indexed(idx), isForeground: true),
                dark.terminalPalette[Int(idx)]
            )
        }
        XCTAssertEqual(dark.resolveTerminalColor(.ansi(0x13), isForeground: true), dark.terminalPalette[3])

        let cubeMin = dark.resolveTerminalColor(.indexed(16), isForeground: true)
        XCTAssertEqual(cubeMin.r, 0.0, accuracy: 0.0001)
        XCTAssertEqual(cubeMin.g, 0.0, accuracy: 0.0001)
        XCTAssertEqual(cubeMin.b, 0.0, accuracy: 0.0001)

        let cubeRed = dark.resolveTerminalColor(.indexed(196), isForeground: true)
        XCTAssertEqual(cubeRed.r, 1.0, accuracy: 0.0001)
        XCTAssertEqual(cubeRed.g, 0.0, accuracy: 0.0001)
        XCTAssertEqual(cubeRed.b, 0.0, accuracy: 0.0001)

        let cubeMax = dark.resolveTerminalColor(.indexed(231), isForeground: true)
        XCTAssertEqual(cubeMax.r, 1.0, accuracy: 0.0001)
        XCTAssertEqual(cubeMax.g, 1.0, accuracy: 0.0001)
        XCTAssertEqual(cubeMax.b, 1.0, accuracy: 0.0001)

        let grayStart = dark.resolveTerminalColor(.indexed(232), isForeground: true)
        XCTAssertEqual(grayStart.r, 8.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(grayStart.g, 8.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(grayStart.b, 8.0 / 255.0, accuracy: 0.0001)

        let grayEnd = dark.resolveTerminalColor(.indexed(255), isForeground: true)
        XCTAssertEqual(grayEnd.r, 238.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(grayEnd.g, 238.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(grayEnd.b, 238.0 / 255.0, accuracy: 0.0001)

        let rgb = dark.resolveTerminalColor(.rgb(18, 52, 86), isForeground: true)
        XCTAssertEqual(rgb.r, 18.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(rgb.g, 52.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(rgb.b, 86.0 / 255.0, accuracy: 0.0001)
        XCTAssertEqual(rgb.a, 1.0, accuracy: 0.0001)

        let toml = """
        [theme]
        name = "custom-term"
        is_dark = true

        [terminal]
        background = "#0A0B0C"
        foreground = "#F1F2F3"
        ansi_0 = "#111111"
        ansi_1 = "#EE2233"
        ansi_15 = "#FAFAFA"
        """
        let loaded = try EditorTheme.load(fromTOML: toml)
        XCTAssertEqual(loaded.terminalBackground, RGBAColor(hex: "#0A0B0C")!)
        XCTAssertEqual(loaded.terminalForeground, RGBAColor(hex: "#F1F2F3")!)
        XCTAssertEqual(loaded.terminalPalette[0], RGBAColor(hex: "#111111")!)
        XCTAssertEqual(loaded.terminalPalette[1], RGBAColor(hex: "#EE2233")!)
        XCTAssertEqual(loaded.terminalPalette[15], RGBAColor(hex: "#FAFAFA")!)
        XCTAssertEqual(loaded.terminalPalette[2], dark.terminalPalette[2])
    }

    @MainActor
    func testTerminalFrameBuilderCoalescingAttributesWideCellsAndCursor() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        var atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark
        let padding: CGFloat = 8.0
        let viewportSize = CGSize(width: 600, height: 240)

        var grid = TerminalGrid(columns: 20, rows: 5)
        var parser = ANSIVTParser()

        // Row 0: 5 red-bg spaces, 2 default spaces, 3 green-bg spaces -> 2 coalesced background rects.
        parser.feed(Data("\u{1B}[41m     \u{1B}[49m  \u{1B}[42m   \u{1B}[0m\r\n".utf8), into: &grid)
        // Row 1: inverse + dim cell 'I' and underlined cell 'U'.
        parser.feed(Data("\u{1B}[7;2mI\u{1B}[0m\u{1B}[4mU\u{1B}[0m\r\n".utf8), into: &grid)
        // Row 2: wide CJK followed by narrow ASCII.
        parser.feed(Data("漢A".utf8), into: &grid)

        let snapshot = TerminalSnapshot(
            columns: grid.columns,
            rows: grid.rows,
            cells: grid.visibleRows(),
            cursor: grid.cursor,
            scrollbackCount: 4,
            title: nil,
            bracketedPasteEnabled: false
        )

        let liveFrame = TerminalFrameBuilder.build(
            snapshot: snapshot,
            scrollbackOffset: 0,
            glyphAtlas: &atlas,
            metrics: metrics,
            theme: theme,
            viewportSize: viewportSize,
            padding: padding,
            showCursor: true
        )

        let redBG = theme.resolveTerminalColor(.ansi(1), isForeground: false).simd
        let greenBG = theme.resolveTerminalColor(.ansi(2), isForeground: false).simd
        let redRects = liveFrame.rects.filter { $0.color == redBG }
        let greenRects = liveFrame.rects.filter { $0.color == greenBG }
        XCTAssertEqual(redRects.count, 1)
        XCTAssertEqual(greenRects.count, 1)
        XCTAssertEqual(redRects[0].origin.x, Float(padding), accuracy: 0.01)
        XCTAssertEqual(redRects[0].size.x, Float(5.0 * metrics.cellWidthPoints), accuracy: 0.01)
        XCTAssertEqual(greenRects[0].origin.x, Float(padding + 7.0 * metrics.cellWidthPoints), accuracy: 0.01)
        XCTAssertEqual(greenRects[0].size.x, Float(3.0 * metrics.cellWidthPoints), accuracy: 0.01)

        // Inverse cell swaps default fg/bg, emitting a background rect colored with terminalForeground.
        let inverseBGRects = liveFrame.rects.filter {
            $0.color == theme.terminalForeground.simd && $0.size.y > 2.0
        }
        XCTAssertEqual(inverseBGRects.count, 1)

        // Dim scales foreground alpha by 0.65 (on the swapped background color for the inverse+dim cell 'I').
        let expectedInverseDimFG = SIMD4<Float>(
            theme.terminalBackground.r,
            theme.terminalBackground.g,
            theme.terminalBackground.b,
            theme.terminalBackground.a * 0.65
        )
        let inverseDimGlyphs = liveFrame.glyphs.filter { $0.color == expectedInverseDimFG }
        XCTAssertEqual(inverseDimGlyphs.count, 1)

        // Underline emits a 1.0 pt rect for 'U'.
        let underlineRects = liveFrame.rects.filter { abs($0.size.y - 1.0) < 0.001 }
        XCTAssertEqual(underlineRects.count, 1)
        XCTAssertEqual(underlineRects[0].origin.x, Float(padding + metrics.cellWidthPoints), accuracy: 0.01)
        XCTAssertEqual(underlineRects[0].size.x, Float(metrics.cellWidthPoints), accuracy: 0.01)

        // Wide CJK + ASCII: 4 total non-space glyphs ('I', 'U', '漢', 'A'); continuation cell skipped.
        XCTAssertEqual(liveFrame.glyphs.count, 4)
        let glyphCJK = liveFrame.glyphs[2]
        let glyphA = liveFrame.glyphs[3]
        let entryCJK = atlas.glyph(for: GlyphKey(text: "漢"))
        let entryA = atlas.glyph(for: GlyphKey(text: "A"))
        let cellCJKOriginX = Double(glyphCJK.origin.x) - Double(entryCJK.bearingX) / Double(metrics.backingScaleFactor)
        let cellAOriginX = Double(glyphA.origin.x) - Double(entryA.bearingX) / Double(metrics.backingScaleFactor)
        XCTAssertEqual(
            cellAOriginX - cellCJKOriginX,
            Double(2.0 * metrics.cellWidthPoints),
            accuracy: 1.0
        )

        // Live cursor is visible at (row: 2, col: 3) with 2.0 pt width.
        let liveCursors = liveFrame.rects.filter { $0.color == theme.cursor.simd }
        XCTAssertEqual(liveCursors.count, 1)
        XCTAssertEqual(liveCursors[0].size.x, 2.0, accuracy: 0.001)
        XCTAssertEqual(liveCursors[0].size.y, Float(metrics.lineHeightPoints), accuracy: 0.001)
        XCTAssertEqual(
            liveCursors[0].origin.x,
            Float(padding + 3.0 * metrics.cellWidthPoints),
            accuracy: 0.6
        )
        XCTAssertEqual(
            liveCursors[0].origin.y,
            Float(padding + 2.0 * metrics.lineHeightPoints),
            accuracy: 0.01
        )

        // Scrolled-back view hides the live cursor.
        let scrolledFrame = TerminalFrameBuilder.build(
            snapshot: snapshot,
            scrollbackOffset: 2,
            glyphAtlas: &atlas,
            metrics: metrics,
            theme: theme,
            viewportSize: viewportSize,
            padding: padding,
            showCursor: true
        )
        XCTAssertTrue(scrolledFrame.rects.filter { $0.color == theme.cursor.simd }.isEmpty)

        // Explicit showCursor: false also hides the cursor.
        let hiddenCursorFrame = TerminalFrameBuilder.build(
            snapshot: snapshot,
            scrollbackOffset: 0,
            glyphAtlas: &atlas,
            metrics: metrics,
            theme: theme,
            viewportSize: viewportSize,
            padding: padding,
            showCursor: false
        )
        XCTAssertTrue(hiddenCursorFrame.rects.filter { $0.color == theme.cursor.simd }.isEmpty)
    }

    @MainActor
    func testMetalTerminalRendererOffscreenAndGridDimensions() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 14.0, backingScaleFactor: 2.0)
        let renderer = try MetalTerminalRenderer(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark

        let tinyGrid = renderer.gridDimensions(for: CGSize(width: 4, height: 4), padding: 8.0)
        XCTAssertEqual(tinyGrid.columns, 2)
        XCTAssertEqual(tinyGrid.rows, 1)

        let viewportSize = CGSize(width: 320, height: 180)
        let dims = renderer.gridDimensions(for: viewportSize, padding: 8.0)
        XCTAssertGreaterThan(dims.columns, 10)
        XCTAssertGreaterThan(dims.rows, 3)

        var grid = TerminalGrid(columns: dims.columns, rows: dims.rows)
        var parser = ANSIVTParser()
        parser.feed(Data("\u{1B}[32;44mAXIOM TERMINAL\u{1B}[0m\r\nMMMMMM".utf8), into: &grid)

        let snapshot = TerminalSnapshot(
            columns: grid.columns,
            rows: grid.rows,
            cells: grid.visibleRows(),
            cursor: grid.cursor,
            scrollbackCount: 0,
            title: "axiom",
            bracketedPasteEnabled: false
        )

        guard let texture = renderer.renderOffscreen(
            snapshot: snapshot,
            scrollbackOffset: 0,
            theme: theme,
            viewportSize: viewportSize,
            backingScaleFactor: 2.0,
            showCursor: true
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

        let bgPixel = bgraPixel(x: texture.width - 6, y: texture.height - 6)
        XCTAssertTrue(
            colorsClose(bgPixel, expectedBGRA(theme.terminalBackground)),
            "Expected terminal background \(expectedBGRA(theme.terminalBackground)), got \(bgPixel)"
        )

        let scale = renderer.metrics.backingScaleFactor
        let cursorX = Int(round((8.0 + CGFloat(snapshot.cursor.column) * renderer.metrics.cellWidthPoints) * scale)) + 1
        let cursorY = Int(round((8.0 + (CGFloat(snapshot.cursor.row) + 0.5) * renderer.metrics.lineHeightPoints) * scale))
        let cursorPixel = bgraPixel(x: cursorX, y: cursorY)
        XCTAssertTrue(
            colorsClose(cursorPixel, expectedBGRA(theme.cursor)),
            "Expected cursor pixel \(expectedBGRA(theme.cursor)), got \(cursorPixel)"
        )

        var uniqueColors: Set<UInt32> = []
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let packed = UInt32(pixels[i])
                | (UInt32(pixels[i + 1]) << 8)
                | (UInt32(pixels[i + 2]) << 16)
                | (UInt32(pixels[i + 3]) << 24)
            uniqueColors.insert(packed)
        }
        XCTAssertGreaterThan(uniqueColors.count, 5)

        renderer.updateFont(name: "Menlo", size: 16.0, backingScaleFactor: 2.0)
        XCTAssertEqual(renderer.metrics.pointSize, 16.0, accuracy: 0.001)
    }

    @MainActor
    func testTerminalFrameCacheHighlightsSearchMatchesAndActiveMatch() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let cache = TerminalFrameCache()
        let theme = EditorTheme.axiomDark
        let viewportSize = CGSize(width: 600, height: 240)

        var grid = TerminalGrid(columns: 40, rows: 6)
        var parser = ANSIVTParser()
        parser.feed(Data("alpha target beta\r\nplain row\r\ngamma target delta".utf8), into: &grid)

        let matches = grid.search("target")
        XCTAssertEqual(matches.count, 2)

        let snapshot = TerminalSnapshot(
            columns: grid.columns,
            rows: grid.rows,
            cells: grid.visibleRows(),
            cursor: grid.cursor,
            scrollbackCount: grid.scrollbackCount,
            title: nil,
            bracketedPasteEnabled: false,
            viewportScrollOffset: 0,
            isAlternateScreen: false,
            liveRow: grid.liveRow
        )

        let first = cache.build(
            snapshot: snapshot,
            glyphAtlas: atlas,
            metrics: metrics,
            theme: theme,
            viewportSize: viewportSize,
            showCursor: false,
            searchMatches: matches,
            activeSearchMatch: matches[0]
        )
        let activeRects1 = first.rects.filter { $0.color == theme.activeSearchMatchHighlight.simd }
        let inactiveRects1 = first.rects.filter { $0.color == theme.searchMatchHighlight.simd }
        XCTAssertEqual(activeRects1.count, 1)
        XCTAssertEqual(inactiveRects1.count, 1)
        XCTAssertEqual(activeRects1[0].size.x, Float(6.0 * metrics.cellWidthPoints), accuracy: 0.01)

        // Switching the active match rebuilds only the 2 rows whose highlight state changed.
        let second = cache.build(
            snapshot: snapshot,
            glyphAtlas: atlas,
            metrics: metrics,
            theme: theme,
            viewportSize: viewportSize,
            showCursor: false,
            searchMatches: matches,
            activeSearchMatch: matches[1]
        )
        XCTAssertEqual(cache.lastRebuiltRowCount, 2)
        XCTAssertEqual(cache.lastReusedRowCount, 4)
        XCTAssertNotEqual(first.rects, second.rects)

        let renderer = try MetalTerminalRenderer(device: device, glyphAtlas: atlas)
        XCTAssertNotNil(
            renderer.renderOffscreen(
                snapshot: snapshot,
                theme: theme,
                viewportSize: viewportSize,
                showCursor: false,
                searchMatches: matches,
                activeSearchMatch: matches[1]
            )
        )
        XCTAssertEqual(renderer.lastDrawCallCount, 1)
        XCTAssertEqual(renderer.lastPipelineSwitchCount, 0)
    }
}
