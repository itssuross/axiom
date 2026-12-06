import AxiomCore
import AxiomLSP
@testable import AxiomRender
import AxiomSyntax
import AxiomTerminal
import CoreGraphics
import Metal
import XCTest

@MainActor
final class IncrementalFrameCacheTests: XCTestCase {
    func testInlayHintsShiftGlyphsAndHitTestsWithoutChangingBufferOffsets() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let cache = EditorFrameCache()
        var viewport = EditorViewport(viewportSize: CGSize(width: 480, height: 160), metrics: metrics)
        let document = TextDocument(text: "f(x)\nplain")
        let hint = try JSONDecoder().decode(LSPInlayHint.self, from: Data(
            #"{"position":{"line":0,"character":2},"label":"name: ","kind":2}"#.utf8
        ))
        let base = cache.build(document: document, viewport: viewport, theme: .axiomDark, atlas: atlas)
        viewport.inlayHints = [0: [hint]]
        let rendered = cache.build(document: document, viewport: viewport, theme: .axiomDark, atlas: atlas)
        XCTAssertGreaterThan(rendered.glyphs.count, base.glyphs.count)
        XCTAssertEqual(cache.lastRebuiltLineCount, 1)
        let originalOffset = TextPoint(line: 0, utf8Column: 2)
        let column = viewport.visualColumn(at: originalOffset, in: document.rope)
        XCTAssertEqual(column, 8)
        for visualColumn in [3, 8] {
            let rect = viewport.screenRect(forLine: 0, columnRange: visualColumn..<(visualColumn + 1), lineCount: 2)
            XCTAssertEqual(viewport.textPoint(at: CGPoint(x: rect.x, y: rect.y), in: document.rope), originalOffset)
        }
        viewport.inlayHints = [:]
        let restored = cache.build(document: document, viewport: viewport, theme: .axiomDark, atlas: atlas)
        XCTAssertEqual(restored, base)
        XCTAssertEqual(cache.lastRebuiltLineCount, 1)
    }

    func testSemanticOverlayRebuildsOnlyChangedMergedLine() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let cache = EditorFrameCache()
        let viewport = EditorViewport(viewportSize: CGSize(width: 480, height: 160), metrics: metrics)
        let document = TextDocument(text: "someType\nmore")
        let lexical = [0: [SyntaxToken(byteRange: 0..<8, kind: .keyword)]]
        let semantic = [0: [SyntaxToken(byteRange: 4..<8, kind: .type)]]
        XCTAssertEqual(SyntaxToken.overlay(semantic[0]!, on: lexical[0]!), [
            SyntaxToken(byteRange: 0..<4, kind: .keyword),
            SyntaxToken(byteRange: 4..<8, kind: .type),
        ])
        let first = cache.build(document: document, viewport: viewport, theme: .axiomDark, atlas: atlas, syntaxTokens: lexical)
        let second = cache.build(
            document: document, viewport: viewport, theme: .axiomDark, atlas: atlas, syntaxTokens: lexical, semanticTokens: semantic
        )
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(cache.lastRebuiltLineCount, 1)
        XCTAssertEqual(cache.lastReusedLineCount, 1)
    }

    func testEditorFrameCacheReusesUnchangedLinesOnSingleLineEditAndVerticalScroll() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let cache = EditorFrameCache()
        let theme = EditorTheme.axiomDark

        var lines: [String] = []
        for idx in 0..<200 {
            lines.append("let lineValue_\(idx) = \(idx * 2) // sample swift code")
        }
        var document = TextDocument(text: lines.joined(separator: "\n"))
        var viewport = EditorViewport(
            viewportSize: CGSize(width: 640, height: metrics.lineHeightPoints * 14.0),
            metrics: metrics,
            showLineNumbers: true
        )

        var highlighter = SyntaxHighlighter()
        let visible0 = viewport.visibleLineRange(lineCount: document.rope.lineCount)
        let tokens0 = highlighter.tokens(forVisibleLines: visible0, in: document.rope, language: .swift)
        _ = cache.build(document: document, viewport: viewport, theme: theme, atlas: atlas, syntaxTokens: tokens0)
        XCTAssertEqual(cache.lastReusedLineCount, 0)
        XCTAssertEqual(cache.lastRebuiltLineCount, visible0.count)

        let line2Offset = document.rope.lineByteRange(at: 2).lowerBound
        document.selections = .caret(at: line2Offset)
        document.insertText("edited_", timestampNanoseconds: 1)
        let tokens1 = highlighter.tokens(forVisibleLines: visible0, in: document.rope, language: .swift)
        _ = cache.build(document: document, viewport: viewport, theme: theme, atlas: atlas, syntaxTokens: tokens1)
        XCTAssertEqual(cache.lastRebuiltLineCount, 1)
        XCTAssertEqual(cache.lastReusedLineCount, visible0.count - 1)

        viewport.scrollOffset.y = viewport.topPadding + metrics.lineHeightPoints * 2.0 + 2.0
        let visibleScrolled = viewport.visibleLineRange(lineCount: document.rope.lineCount)
        let tokensScrolled = highlighter.tokens(forVisibleLines: visibleScrolled, in: document.rope, language: .swift)
        _ = cache.build(
            document: document, viewport: viewport, theme: theme, atlas: atlas, syntaxTokens: tokensScrolled
        )
        XCTAssertLessThanOrEqual(cache.lastRebuiltLineCount, 3)
        XCTAssertGreaterThanOrEqual(cache.lastReusedLineCount, visibleScrolled.count - 3)

        viewport.scrollOffset.y += 2.0
        let visibleSubline = viewport.visibleLineRange(lineCount: document.rope.lineCount)
        XCTAssertEqual(visibleSubline, visibleScrolled)
        let tokensSubline = highlighter.tokens(forVisibleLines: visibleSubline, in: document.rope, language: .swift)
        let sublineFrame = cache.build(
            document: document, viewport: viewport, theme: theme, atlas: atlas, syntaxTokens: tokensSubline
        )
        XCTAssertEqual(cache.lastRebuiltLineCount, 0)
        XCTAssertEqual(cache.lastReusedLineCount, visibleSubline.count)
        XCTAssertEqual(sublineFrame.scrollOffsetY, Float(viewport.scrollOffset.y), accuracy: 0.001)
    }

    func testCursorBlinkFastPathMatchesFullOffscreenRenderAndSkipsTextUploads() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let renderer = try MetalEditorRenderer(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark

        var document = TextDocument(text: (0..<40).map { "let item\($0) = \"hello \($0)\"" }.joined(separator: "\n"))
        let visibleCaretOffset = document.rope.lineByteRange(at: 4).lowerBound + 4
        document.selections = .caret(at: visibleCaretOffset)
        var viewport = EditorViewport(
            viewportSize: CGSize(width: 480, height: 240),
            metrics: metrics,
            showLineNumbers: true
        )
        viewport.scrollOffset.y = metrics.lineHeightPoints * 3.0

        let initialOn = try XCTUnwrap(
            renderer.renderOffscreen(document: document, viewport: viewport, theme: theme, cursorVisible: true)
        )
        let fullUploadBytes = renderer.lastUploadedByteCount
        XCTAssertGreaterThan(fullUploadBytes, 1024)
        XCTAssertTrue(renderer.canRenderCursorBlinkOnly)

        let fastBlinkOff = try XCTUnwrap(
            renderer.renderOffscreenCursorBlinkOnly(cursorVisible: false, viewport: viewport, theme: theme)
        )
        XCTAssertTrue(renderer.lastFrameWasCursorBlinkFastPath)
        XCTAssertEqual(renderer.lastUploadedByteCount, 0)

        let fastBlinkOn = try XCTUnwrap(
            renderer.renderOffscreenCursorBlinkOnly(cursorVisible: true, viewport: viewport, theme: theme)
        )
        XCTAssertTrue(renderer.lastFrameWasCursorBlinkFastPath)
        XCTAssertEqual(renderer.lastUploadedByteCount, MemoryLayout<QuadInstance>.stride)

        let referenceRenderer = try MetalEditorRenderer(device: device, metrics: metrics)
        let fullOff = try XCTUnwrap(
            referenceRenderer.renderOffscreen(document: document, viewport: viewport, theme: theme, cursorVisible: false)
        )
        let fullOn = try XCTUnwrap(
            referenceRenderer.renderOffscreen(document: document, viewport: viewport, theme: theme, cursorVisible: true)
        )

        XCTAssertEqual(readPixels(fastBlinkOff), readPixels(fullOff))
        XCTAssertEqual(readPixels(fastBlinkOn), readPixels(fullOn))
        XCTAssertEqual(readPixels(initialOn), readPixels(fullOn))
    }

    func testCursorBlinkFastPathRejectsStaleThemeAndRecoversAfterFullRebuild() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let renderer = try MetalEditorRenderer(device: device, metrics: metrics)
        let document = TextDocument(text: "let value = 42\nprint(value)")
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 320, height: 160),
            metrics: metrics,
            showLineNumbers: true
        )

        let darkTexture = try XCTUnwrap(
            renderer.renderOffscreen(document: document, viewport: viewport, theme: .axiomDark, cursorVisible: true)
        )
        XCTAssertTrue(renderer.canRenderCursorBlinkOnly(for: .axiomDark))
        XCTAssertFalse(renderer.canRenderCursorBlinkOnly(for: .axiomLight))

        let mismatched = renderer.renderOffscreenCursorBlinkOnly(
            cursorVisible: false,
            viewport: viewport,
            theme: .axiomLight
        )
        XCTAssertNil(mismatched)
        XCTAssertFalse(renderer.lastFrameWasCursorBlinkFastPath)

        let lightTexture = try XCTUnwrap(
            renderer.renderOffscreen(document: document, viewport: viewport, theme: .axiomLight, cursorVisible: true)
        )
        XCTAssertNotEqual(readPixels(darkTexture), readPixels(lightTexture))
        XCTAssertTrue(renderer.canRenderCursorBlinkOnly(for: .axiomLight))
        XCTAssertFalse(renderer.canRenderCursorBlinkOnly(for: .axiomDark))

        let lightFastOff = try XCTUnwrap(
            renderer.renderOffscreenCursorBlinkOnly(cursorVisible: false, viewport: viewport, theme: .axiomLight)
        )
        XCTAssertTrue(renderer.lastFrameWasCursorBlinkFastPath)
        let referenceRenderer = try MetalEditorRenderer(device: device, metrics: metrics)
        let referenceLightOff = try XCTUnwrap(
            referenceRenderer.renderOffscreen(document: document, viewport: viewport, theme: .axiomLight, cursorVisible: false)
        )
        XCTAssertEqual(readPixels(lightFastOff), readPixels(referenceLightOff))
    }

    func testTerminalFrameCacheReusesUnchangedRowsAndMatchesFullBuild() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        var referenceAtlas = GlyphAtlas(device: device, metrics: metrics)
        let cachedAtlas = GlyphAtlas(device: device, metrics: metrics)
        let cache = TerminalFrameCache()
        let theme = EditorTheme.axiomDark
        let viewportSize = CGSize(width: 600, height: 240)

        var grid = TerminalGrid(columns: 40, rows: 10)
        var parser = ANSIVTParser()
        for row in 0..<8 {
            parser.feed(Data("Row \(row): status ok\r\n".utf8), into: &grid)
        }
        let snapshot1 = TerminalSnapshot(
            columns: grid.columns,
            rows: grid.rows,
            cells: grid.visibleRows(),
            cursor: grid.cursor,
            scrollbackCount: 0,
            title: nil,
            bracketedPasteEnabled: false
        )

        let built1 = cache.build(
            snapshot: snapshot1,
            glyphAtlas: cachedAtlas,
            metrics: metrics,
            theme: theme,
            viewportSize: viewportSize,
            showCursor: true
        )
        let ref1 = TerminalFrameBuilder.build(
            snapshot: snapshot1,
            glyphAtlas: &referenceAtlas,
            metrics: metrics,
            theme: theme,
            viewportSize: viewportSize,
            showCursor: true
        )
        XCTAssertEqual(built1.rects, ref1.rects)
        XCTAssertEqual(built1.glyphs.count, ref1.glyphs.count)
        XCTAssertEqual(cache.lastReusedRowCount, 0)
        XCTAssertEqual(cache.lastRebuiltRowCount, 10)

        parser.feed(Data("updated".utf8), into: &grid)
        let snapshot2 = TerminalSnapshot(
            columns: grid.columns,
            rows: grid.rows,
            cells: grid.visibleRows(),
            cursor: grid.cursor,
            scrollbackCount: 0,
            title: nil,
            bracketedPasteEnabled: false
        )

        let built2 = cache.build(
            snapshot: snapshot2,
            glyphAtlas: cachedAtlas,
            metrics: metrics,
            theme: theme,
            viewportSize: viewportSize,
            showCursor: true
        )
        XCTAssertEqual(cache.lastRebuiltRowCount, 1)
        XCTAssertEqual(cache.lastReusedRowCount, 9)
        XCTAssertGreaterThan(built2.glyphs.count, built1.glyphs.count)
    }

    func testTripleBufferedRingBufferHandlesSustainedBurstWithoutStalls() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let editor = try MetalEditorRenderer(device: device, metrics: metrics)
        let document = TextDocument(text: (0..<200).map { "line \($0) swift code" }.joined(separator: "\n"))
        var viewport = EditorViewport(viewportSize: CGSize(width: 480, height: 240), metrics: metrics)

        for step in 0..<18 {
            viewport.scrollOffset.y = CGFloat(step) * metrics.lineHeightPoints * 0.5
            let texture = editor.renderOffscreen(document: document, viewport: viewport, theme: .axiomDark)
            XCTAssertNotNil(texture)
            if step > 0 {
                XCTAssertGreaterThan(editor.lastReusedLineCount, 0)
            }
        }
    }

    private func readPixels(_ texture: MTLTexture) -> [UInt8] {
        let bytesPerRow = texture.width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * texture.height)
        bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.getBytes(
                base,
                bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height),
                mipmapLevel: 0
            )
        }
        return bytes
    }
}
