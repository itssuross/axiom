import AxiomCore
@testable import AxiomRender
import AxiomTerminal
import CoreGraphics
import Metal
import XCTest

@MainActor
final class GlyphAtlasArrayAndLRUTests: XCTestCase {
    func testTextureArrayEliminatesMultiPageDrawCallFragmentation() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(
            device: device,
            metrics: metrics,
            initialDimension: 64,
            maxDimension: 64,
            maxPages: 6
        )
        let renderer = try MetalEditorRenderer(device: device, atlas: atlas)
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 640, height: 180),
            metrics: metrics,
            showLineNumbers: true
        )
        let document = TextDocument(
            text: "ABCDEFGHIJKLMN\nOPQRSTUVWXYZ012345\n漢字語界天地🚀✨"
        )

        let rendered = renderer.renderOffscreen(
            document: document,
            viewport: viewport,
            theme: .axiomDark,
            cursorVisible: false
        )
        XCTAssertNotNil(rendered)
        XCTAssertEqual(atlas.texture.textureType, .type2DArray)
        XCTAssertGreaterThan(atlas.pageCount, 1)
        XCTAssertLessThanOrEqual(atlas.pageCount, 6)
        XCTAssertEqual(renderer.lastDrawCallCount, 1)
        XCTAssertEqual(renderer.lastPipelineSwitchCount, 0)
        XCTAssertGreaterThan(atlas.gpuBlitCopyCount, 0)
        XCTAssertGreaterThan(atlas.gpuBlitUploadCount, 0)
        XCTAssertEqual(atlas.pendingOperationCount, 0)
    }

    func testLRUEvictionPreservesRecentlyUsedHotSliceWhenPageCapReached() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(
            device: device,
            metrics: metrics,
            initialDimension: 64,
            maxDimension: 64,
            maxPages: 3
        )

        atlas.beginFrame()
        let hotEntry = atlas.rasterizedGlyph(for: GlyphKey(text: "A"))
        let hotPage = hotEntry.page

        atlas.beginFrame()
        for scalar in "BCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" {
            _ = atlas.rasterizedGlyph(for: GlyphKey(text: String(scalar)))
            if atlas.pageCount == 2 {
                break
            }
        }
        XCTAssertEqual(atlas.pageCount, 2)

        atlas.beginFrame()
        for scalar in "abcdefghijklmnopqrstuvwxyz!@#$%^&*()" {
            _ = atlas.rasterizedGlyph(for: GlyphKey(text: String(scalar)))
            if atlas.pageCount == 3 {
                break
            }
        }
        XCTAssertEqual(atlas.pageCount, 3)

        atlas.beginFrame()
        let refreshedHot = atlas.rasterizedGlyph(for: GlyphKey(text: "A"))
        XCTAssertEqual(refreshedHot.page, hotPage)

        let evictionsBefore = atlas.evictionCount
        for scalar in "漢字語界天地日月火水木金土風林火山" {
            _ = atlas.rasterizedGlyph(for: GlyphKey(text: String(scalar)))
            if atlas.evictionCount > evictionsBefore {
                break
            }
        }

        XCTAssertGreaterThan(atlas.evictionCount, evictionsBefore)
        XCTAssertEqual(atlas.pageCount, 3)
        let afterEvictionHot = atlas.rasterizedGlyph(for: GlyphKey(text: "A"))
        XCTAssertEqual(afterEvictionHot.page, hotPage)
        XCTAssertEqual(afterEvictionHot.entry, hotEntry.entry)
    }

    func testPrewarmASCIICachesRegularBoldAndItalicPrintableGlyphs() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics, prewarmASCII: true)

        let prewarmedCount = atlas.cachedGlyphCount
        XCTAssertGreaterThanOrEqual(prewarmedCount, 95 * 3)

        for style in [(false, false), (true, false), (false, true)] {
            for scalarValue in 0x20...0x7E {
                let scalar = try XCTUnwrap(Unicode.Scalar(scalarValue))
                _ = atlas.glyph(for: GlyphKey(text: String(scalar), isBold: style.0, isItalic: style.1))
            }
        }
        XCTAssertEqual(atlas.cachedGlyphCount, prewarmedCount)
    }

    func testMultiStepAtlasGrowthInSingleAllocationScalesCachedAndInFlightUVsAccurately() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 72.0, backingScaleFactor: 2.0)

        let editorAtlas = GlyphAtlas(
            device: device,
            metrics: metrics,
            initialDimension: 64,
            maxDimension: 512,
            maxPages: 2
        )
        let editorCache = EditorFrameCache()
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 900, height: 400),
            metrics: metrics,
            showLineNumbers: false
        )
        let document = TextDocument(text: ".\n🚀")

        let cachedFrame = editorCache.build(
            document: document,
            viewport: viewport,
            theme: .axiomDark,
            atlas: editorAtlas,
            cursorVisible: false
        )
        XCTAssertGreaterThanOrEqual(editorAtlas.texture.width, 256)
        XCTAssertGreaterThanOrEqual(editorAtlas.growthGeneration, 2)
        XCTAssertEqual(editorAtlas.lastGrowthUVScale.x, 64.0 / Float(editorAtlas.texture.width), accuracy: 0.0001)
        XCTAssertEqual(editorAtlas.lastGrowthUVScale.y, 64.0 / Float(editorAtlas.texture.height), accuracy: 0.0001)

        let dotEntry = editorAtlas.glyph(for: GlyphKey(text: "."))
        let firstGlyph = try XCTUnwrap(cachedFrame.glyphs.first)
        XCTAssertEqual(firstGlyph.uvMin.x, dotEntry.uvMin.x, accuracy: 0.0001)
        XCTAssertEqual(firstGlyph.uvMin.y, dotEntry.uvMin.y, accuracy: 0.0001)
        XCTAssertEqual(firstGlyph.uvMax.x, dotEntry.uvMax.x, accuracy: 0.0001)
        XCTAssertEqual(firstGlyph.uvMax.y, dotEntry.uvMax.y, accuracy: 0.0001)

        let builderAtlas = GlyphAtlas(
            device: device,
            metrics: metrics,
            initialDimension: 64,
            maxDimension: 512,
            maxPages: 2
        )
        let builtFrame = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: .axiomDark,
            atlas: builderAtlas,
            cursorVisible: false
        )
        let builderDot = builderAtlas.glyph(for: GlyphKey(text: "."))
        let builderFirst = try XCTUnwrap(builtFrame.glyphs.first)
        XCTAssertEqual(builderFirst.uvMin.x, builderDot.uvMin.x, accuracy: 0.0001)
        XCTAssertEqual(builderFirst.uvMax.x, builderDot.uvMax.x, accuracy: 0.0001)

        let terminalAtlas = GlyphAtlas(
            device: device,
            metrics: metrics,
            initialDimension: 64,
            maxDimension: 512,
            maxPages: 2
        )
        let terminalCache = TerminalFrameCache()
        var grid = TerminalGrid(columns: 10, rows: 3)
        var parser = ANSIVTParser()
        parser.feed(Data(".\r\n🚀".utf8), into: &grid)
        let snapshot = TerminalSnapshot(
            columns: grid.columns,
            rows: grid.rows,
            cells: grid.visibleRows(),
            cursor: grid.cursor,
            scrollbackCount: 0,
            title: nil,
            bracketedPasteEnabled: false
        )
        let terminalFrame = terminalCache.build(
            snapshot: snapshot,
            glyphAtlas: terminalAtlas,
            metrics: metrics,
            theme: .axiomDark,
            viewportSize: CGSize(width: 900, height: 400),
            showCursor: false
        )
        XCTAssertGreaterThanOrEqual(terminalAtlas.texture.width, 256)
        let terminalDot = terminalAtlas.glyph(for: GlyphKey(text: "."))
        let terminalFirst = try XCTUnwrap(terminalFrame.glyphs.first)
        XCTAssertEqual(terminalFirst.uvMin.x, terminalDot.uvMin.x, accuracy: 0.0001)
        XCTAssertEqual(terminalFirst.uvMax.x, terminalDot.uvMax.x, accuracy: 0.0001)
    }

    func testEvictedAtlasSliceClearsStalePaddingTexelsAndPurgesMidFrameStaleQuads() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)

        // 1. Verify deferred GPU clear zeros stale pixels in an evicted slice before new uploads.
        let clearAtlas = GlyphAtlas(
            device: device,
            metrics: metrics,
            initialDimension: 64,
            maxDimension: 64,
            maxPages: 2
        )
        let queue = try XCTUnwrap(device.makeCommandQueue())
        clearAtlas.beginFrame()
        clearAtlas.beginDeferredUploads()
        let firstPageGlyph = clearAtlas.rasterizedGlyph(for: GlyphKey(text: "W"))
        XCTAssertEqual(firstPageGlyph.page, 0)
        for scalar in "ABCDEFGHIJKLMNOPQRSTUVXYZ0123456789abcdefghij" {
            _ = clearAtlas.rasterizedGlyph(for: GlyphKey(text: String(scalar)))
            if clearAtlas.pageCount == 2 { break }
        }
        clearAtlas.endDeferredUploads()
        if let cb1 = queue.makeCommandBuffer() {
            clearAtlas.encodePendingOperations(to: cb1)
            cb1.commit()
            cb1.waitUntilCompleted()
        }

        clearAtlas.beginFrame()
        clearAtlas.beginDeferredUploads()
        let evictionsBefore = clearAtlas.evictionCount
        var postEvictionGlyph: (entry: GlyphEntry, page: Int)?
        for scalar in "漢字語界天地日月火水木金土風林火山光音色形空海" {
            let result = clearAtlas.rasterizedGlyph(for: GlyphKey(text: String(scalar)))
            if clearAtlas.evictionCount > evictionsBefore {
                postEvictionGlyph = result
                break
            }
        }
        clearAtlas.endDeferredUploads()
        let evictedResult = try XCTUnwrap(postEvictionGlyph)
        XCTAssertEqual(evictedResult.page, 0)

        let cb2 = try XCTUnwrap(queue.makeCommandBuffer())
        clearAtlas.encodePendingOperations(to: cb2)
        cb2.commit()
        cb2.waitUntilCompleted()

        let width = clearAtlas.texture.width
        let height = clearAtlas.texture.height
        let bytesPerRow = width * 4
        var sliceBytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        sliceBytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            clearAtlas.texture.getBytes(
                base,
                bytesPerRow: bytesPerRow,
                bytesPerImage: bytesPerRow * height,
                from: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                slice: 0
            )
        }
        // Bottom-right region of slice 0 held old glyphs prior to eviction and must now be zeroed.
        let sampleX = width - 4
        let sampleY = height - 4
        let offset = sampleY * bytesPerRow + sampleX * 4
        XCTAssertEqual(sliceBytes[offset], 0)
        XCTAssertEqual(sliceBytes[offset + 1], 0)
        XCTAssertEqual(sliceBytes[offset + 2], 0)
        XCTAssertEqual(sliceBytes[offset + 3], 0)

        // 2. Verify EditorFrameCache and MetalEditorRenderer drop pre-eviction quads on the evicted slice.
        let editorAtlas = GlyphAtlas(
            device: device,
            metrics: metrics,
            initialDimension: 64,
            maxDimension: 64,
            maxPages: 2
        )
        let editorCache = EditorFrameCache()
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 640, height: 220),
            metrics: metrics,
            showLineNumbers: false
        )
        let burstDoc = TextDocument(
            text: "ABCDE\n漢字語界天地日月\n火水木金土風林火\n山光音色形空海星"
        )
        let editorFrame = editorCache.build(
            document: burstDoc,
            viewport: viewport,
            theme: .axiomDark,
            atlas: editorAtlas,
            cursorVisible: false
        )
        XCTAssertGreaterThan(editorAtlas.evictionCount, 0)
        // Line 0 ("ABCDE") occupied slice 0 before eviction; its stale quads must not remain at line 0's y.
        let line0MaxY = Float(viewport.topPadding + metrics.lineHeightPoints)
        let staleLine0Quads = editorFrame.glyphs.filter { $0.origin.y < line0MaxY }
        XCTAssertTrue(staleLine0Quads.isEmpty)

        let editorRenderer = try MetalEditorRenderer(device: device, atlas: editorAtlas)
        XCTAssertNotNil(
            editorRenderer.renderOffscreen(
                document: burstDoc,
                viewport: viewport,
                theme: .axiomDark,
                cursorVisible: false
            )
        )

        // 3. Verify TerminalFrameCache and MetalTerminalRenderer drop pre-eviction quads on the evicted slice.
        let terminalAtlas = GlyphAtlas(
            device: device,
            metrics: metrics,
            initialDimension: 64,
            maxDimension: 64,
            maxPages: 2
        )
        let terminalCache = TerminalFrameCache()
        var grid = TerminalGrid(columns: 30, rows: 5)
        var parser = ANSIVTParser()
        parser.feed(Data("ABCDE\r\n漢字語界天地日月\r\n火水木金土風林火\r\n山光音色形空海星".utf8), into: &grid)
        let snapshot = TerminalSnapshot(
            columns: grid.columns,
            rows: grid.rows,
            cells: grid.visibleRows(),
            cursor: grid.cursor,
            scrollbackCount: 0,
            title: nil,
            bracketedPasteEnabled: false
        )
        let terminalFrame = terminalCache.build(
            snapshot: snapshot,
            glyphAtlas: terminalAtlas,
            metrics: metrics,
            theme: .axiomDark,
            viewportSize: CGSize(width: 640, height: 220),
            showCursor: false
        )
        XCTAssertGreaterThan(terminalAtlas.evictionCount, 0)
        let row0MaxY = Float(8.0 + metrics.lineHeightPoints)
        let staleRow0Quads = terminalFrame.glyphs.filter { $0.origin.y < row0MaxY }
        XCTAssertTrue(staleRow0Quads.isEmpty)

        let terminalRenderer = try MetalTerminalRenderer(device: device, glyphAtlas: terminalAtlas)
        XCTAssertNotNil(
            terminalRenderer.renderOffscreen(
                snapshot: snapshot,
                theme: .axiomDark,
                viewportSize: CGSize(width: 640, height: 220),
                showCursor: false
            )
        )
    }
}
