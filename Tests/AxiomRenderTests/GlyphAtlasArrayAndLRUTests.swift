import AxiomCore
@testable import AxiomRender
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
}
