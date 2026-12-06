import AxiomCore
import AxiomLSP
import AxiomRender
import CoreGraphics
import Metal
import XCTest
import simd

final class DiagnosticRenderTests: XCTestCase {
    func testDiagnosticIndexMatchesLinearIntersectionAndPreservesPublicationOrder() {
        let diagnostics = (0..<300).map { index in
            makeDiagnostic(from: index * 13 % 97, through: index * 13 % 97 + index % 31)
        } + [
            makeDiagnostic(from: -2, through: 3),
            makeDiagnostic(from: 1, through: .max),
            makeDiagnostic(from: 9, through: 2),
            makeDiagnostic(from: 20, through: 23),
            makeDiagnostic(from: 20, through: 23),
        ]
        let index = LSPDiagnosticIndex(diagnostics)

        for lower in 0..<140 {
            for width in [1, 7, 32] {
                let range = lower..<(lower + width)
                let expected = diagnostics.filter {
                    let start = max(0, $0.range.start.line)
                    let end = max(start, $0.range.end.line)
                    return start < range.upperBound && end >= range.lowerBound
                }
                XCTAssertEqual(index.intersecting(range), expected)
            }
            XCTAssertEqual(index.starting(on: lower), diagnostics.filter { $0.range.start.line == lower })
        }
        XCTAssertEqual(index.intersecting((Int.max - 1)..<Int.max), [diagnostics[301]])
        XCTAssertTrue(index.intersecting(5..<5).isEmpty)
    }

    @MainActor
    func testMeasureViewportWithOnlyVisibleDiagnostics() throws {
        try measureViewport(offscreenCount: 0)
    }

    @MainActor
    func testMeasureSameViewportWithOneHundredThousandOffscreenDiagnostics() throws {
        try measureViewport(offscreenCount: 100_000)
    }

    @MainActor
    private func measureViewport(offscreenCount: Int) throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13, backingScaleFactor: 2)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark
        let document = TextDocument(text: String(repeating: "let line = 1\n", count: 1_000))
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 720, height: metrics.lineHeightPoints * 6),
            scrollOffset: CGPoint(x: 0, y: metrics.lineHeightPoints * 200),
            metrics: metrics
        )
        let visible = viewport.visibleLineRange(lineCount: document.rope.lineCount)
        let spanning = makeDiagnostic(from: 0, through: visible.upperBound + 1)
        let onScreen = makeDiagnostic(from: visible.lowerBound + 1, through: visible.lowerBound + 1)
        let onScreenIndex = LSPDiagnosticIndex([spanning, onScreen])
        let offscreen = (0..<offscreenCount).map { number in
            let line = number.isMultiple(of: 2) ? number % 80 : 500 + number
            return makeDiagnostic(from: line, through: line + number % 5)
        }
        let index = LSPDiagnosticIndex(offscreen + [spanning, onScreen])

        let expected = FrameInstanceBuilder.build(
            document: document, viewport: viewport, theme: theme, atlas: atlas,
            cursorVisible: false, diagnosticIndex: onScreenIndex
        )
        XCTAssertEqual(expected.rects.filter { $0.flags.x == 1 }.count, visible.count + 1)
        XCTAssertEqual(FrameInstanceBuilder.build(
            document: document, viewport: viewport, theme: theme, atlas: atlas,
            cursorVisible: false, diagnosticIndex: index
        ), expected)

        measure(metrics: [XCTClockMetric()]) {
            for _ in 0..<20 {
                let frame = FrameInstanceBuilder.build(
                    document: document, viewport: viewport, theme: theme, atlas: atlas,
                    cursorVisible: false, diagnosticIndex: index
                )
                XCTAssertEqual(frame.rects.count, expected.rects.count)
            }
        }
    }

    private func makeDiagnostic(from start: Int, through end: Int) -> LSPDiagnostic {
        LSPDiagnostic(
            range: LSPRange(start: LSPPosition(line: start, character: 0), end: LSPPosition(line: end, character: 4)),
            severity: .warning,
            message: "Diagnostic from \(start) to \(end)"
        )
    }

    @MainActor
    func testDiagnosticWavyUnderlinesCoordinatesColorsAndUTF16Mapping() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        XCTAssertEqual(MemoryLayout<RectInstance>.stride, 48)

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark

        // Line 0: "let x = 1"
        // Line 1: "🚀foo" (emoji = 4 UTF-8 bytes, 2 UTF-16 units, 2 visual cells)
        // Line 2: "漢bar" (CJK = 3 UTF-8 bytes, 1 UTF-16 unit, 2 visual cells)
        let document = TextDocument(text: "let x = 1\n🚀foo\n漢bar")
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: 240),
            metrics: metrics,
            showLineNumbers: true
        )

        let diagnostics: [LSPDiagnostic] = [
            LSPDiagnostic(
                range: LSPRange(
                    start: LSPPosition(line: 0, character: 4),
                    end: LSPPosition(line: 0, character: 5)
                ),
                severity: .error,
                message: "Error on x"
            ),
            LSPDiagnostic(
                range: LSPRange(
                    start: LSPPosition(line: 1, character: 2),
                    end: LSPPosition(line: 1, character: 5)
                ),
                severity: .warning,
                message: "Warning on foo after emoji"
            ),
            LSPDiagnostic(
                range: LSPRange(
                    start: LSPPosition(line: 2, character: 1),
                    end: LSPPosition(line: 2, character: 1)
                ),
                severity: .hint,
                message: "Zero-width hint after CJK"
            ),
        ]

        let frame = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: false,
            diagnostics: diagnostics
        )

        let wavyRects = frame.rects.filter { $0.flags.x == 1 }
        XCTAssertEqual(wavyRects.count, 3)

        let textOriginX = viewport.textAreaOriginX(lineCount: document.rope.lineCount)
        let cellWidth = metrics.cellWidthPoints
        let lineHeight = metrics.lineHeightPoints

        let errorRect = wavyRects[0]
        XCTAssertEqual(errorRect.color, theme.diagnosticError.simd)
        XCTAssertEqual(errorRect.origin.x, Float(textOriginX + 4 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(errorRect.origin.y, Float(viewport.topPadding + lineHeight - 3.0), accuracy: 0.01)
        XCTAssertEqual(errorRect.size.x, Float(1 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(errorRect.size.y, 3.0, accuracy: 0.01)

        let emojiLineRect = wavyRects[1]
        XCTAssertEqual(emojiLineRect.color, theme.diagnosticWarning.simd)
        XCTAssertEqual(emojiLineRect.origin.x, Float(textOriginX + 2 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(emojiLineRect.origin.y, Float(viewport.topPadding + 2 * lineHeight - 3.0), accuracy: 0.01)
        XCTAssertEqual(emojiLineRect.size.x, Float(3 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(emojiLineRect.size.y, 3.0, accuracy: 0.01)

        let zeroWidthRect = wavyRects[2]
        XCTAssertEqual(zeroWidthRect.color, theme.diagnosticWarning.simd)
        XCTAssertEqual(zeroWidthRect.origin.x, Float(textOriginX + 2 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(zeroWidthRect.origin.y, Float(viewport.topPadding + 3 * lineHeight - 3.0), accuracy: 0.01)
        XCTAssertEqual(zeroWidthRect.size.x, Float(1 * cellWidth), accuracy: 0.01)
        XCTAssertEqual(zeroWidthRect.size.y, 3.0, accuracy: 0.01)

        let solidRects = frame.rects.filter { $0.flags.x == 0 }
        XCTAssertFalse(solidRects.isEmpty)
    }

    func testEditorThemeTOMLParsesDiagnosticColors() throws {
        let toml = """
        [theme]
        name = "custom-diag"
        is_dark = true

        [colors]
        diagnostic_error = "#FF1122"
        diagnostic_warning = "#FFAA00"
        """
        let theme = try EditorTheme.load(fromTOML: toml)
        XCTAssertEqual(theme.diagnosticError, RGBAColor(hex: "#FF1122"))
        XCTAssertEqual(theme.diagnosticWarning, RGBAColor(hex: "#FFAA00"))
    }

    @MainActor
    func testInlineDiagnosticsPickHighestSeverityApplyColorsTruncateAndRespectToggle() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark

        let document = TextDocument(text: "let a = 1\nlet b = 2\nlet c = 3\nlet d = 4")
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 720, height: 240),
            metrics: metrics,
            showLineNumbers: true
        )

        let diagnostics: [LSPDiagnostic] = [
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 0, character: 4), end: LSPPosition(line: 0, character: 5)),
                severity: .warning,
                message: "Lower severity warning"
            ),
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 0, character: 4), end: LSPPosition(line: 0, character: 5)),
                severity: .error,
                message: "Primary error\nmultiline"
            ),
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 1, character: 4), end: LSPPosition(line: 1, character: 5)),
                severity: .warning,
                message: "Unused variable b"
            ),
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 2, character: 4), end: LSPPosition(line: 2, character: 5)),
                severity: .information,
                message: "Informational note"
            ),
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 3, character: 4), end: LSPPosition(line: 3, character: 5)),
                severity: .hint,
                message: "Style hint"
            ),
        ]

        let summary = try XCTUnwrap(
            FrameInstanceBuilder.inlineDiagnosticSummary(for: Array(diagnostics[0...1]), maxColumns: 60)
        )
        XCTAssertEqual(summary.severity, .error)
        XCTAssertEqual(summary.additionalCount, 1)
        XCTAssertEqual(summary.text, "Primary error multiline (+1 more)")

        let truncated = try XCTUnwrap(
            FrameInstanceBuilder.inlineDiagnosticSummary(for: Array(diagnostics[0...1]), maxColumns: 22)
        )
        XCTAssertLessThanOrEqual(truncated.text.count, 22)
        XCTAssertTrue(truncated.text.contains("…"))
        XCTAssertTrue(truncated.text.hasSuffix(" (+1 more)"))

        let enabledFrame = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: false,
            diagnostics: diagnostics,
            showInlineDiagnostics: true
        )
        let disabledFrame = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: false,
            diagnostics: diagnostics,
            showInlineDiagnostics: false
        )

        XCTAssertGreaterThan(enabledFrame.glyphs.count, disabledFrame.glyphs.count)
        XCTAssertEqual(
            enabledFrame.rects.filter { $0.flags.x == 1 }.count,
            disabledFrame.rects.filter { $0.flags.x == 1 }.count
        )
        XCTAssertTrue(enabledFrame.glyphs.contains { $0.color == theme.diagnosticError.simd })
        XCTAssertTrue(enabledFrame.glyphs.contains { $0.color == theme.diagnosticWarning.simd })
        XCTAssertTrue(enabledFrame.glyphs.contains { $0.color == theme.cursor.simd })
        XCTAssertTrue(enabledFrame.glyphs.contains { $0.color == theme.lineNumber.simd })
        XCTAssertEqual(document.rope.toString(), "let a = 1\nlet b = 2\nlet c = 3\nlet d = 4")
    }

    @MainActor
    func testInlineDiagnosticsHandleWideGlyphsGutterClippingAndLongLineCompactBadges() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark
        let longLine = String(repeating: "x", count: 140)
        let document = TextDocument(text: "short\n\(longLine)\nwide")

        let wideMessage = "漢字🚀測試錯誤訊息"
        let diagnostics: [LSPDiagnostic] = [
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 0, character: 0), end: LSPPosition(line: 0, character: 5)),
                severity: .warning,
                message: "Short line warning"
            ),
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 1, character: 10), end: LSPPosition(line: 1, character: 15)),
                severity: .error,
                message: "Error on very long line"
            ),
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 1, character: 20), end: LSPPosition(line: 1, character: 25)),
                severity: .warning,
                message: "Secondary warning on long line"
            ),
            LSPDiagnostic(
                range: LSPRange(start: LSPPosition(line: 2, character: 0), end: LSPPosition(line: 2, character: 4)),
                severity: .error,
                message: wideMessage
            ),
        ]

        let viewport = EditorViewport(
            viewportSize: CGSize(width: 360, height: 200),
            metrics: metrics,
            showLineNumbers: true
        )
        let gutterWidth = viewport.gutterWidth(lineCount: 3)

        let wideLayout = try XCTUnwrap(FrameInstanceBuilder.inlineDiagnosticLayout(
            for: [diagnostics[3]],
            line: 2,
            lineColumns: 4,
            lineCount: 3,
            viewport: viewport
        ))
        XCTAssertFalse(wideLayout.summary.isCompactBadge)
        let measuredWideCols = wideLayout.summary.text.reduce(0) { $0 + max(1, viewport.visualColumn(in: String($1))) }
        XCTAssertEqual(wideLayout.summary.visualColumns, measuredWideCols)
        XCTAssertGreaterThan(wideLayout.summary.visualColumns, wideLayout.summary.text.count)
        XCTAssertLessThanOrEqual(wideLayout.pillRect.x + wideLayout.pillRect.width, wideLayout.clipMaxX + 0.01)

        let longLineLayout = try XCTUnwrap(FrameInstanceBuilder.inlineDiagnosticLayout(
            for: [diagnostics[1], diagnostics[2]],
            line: 1,
            lineColumns: longLine.count,
            lineCount: 3,
            viewport: viewport
        ))
        XCTAssertTrue(longLineLayout.summary.isCompactBadge)
        XCTAssertEqual(longLineLayout.summary.text, "E+1")
        XCTAssertGreaterThanOrEqual(longLineLayout.pillRect.x, gutterWidth)
        XCTAssertLessThanOrEqual(longLineLayout.pillRect.x + longLineLayout.pillRect.width, longLineLayout.clipMaxX + 0.01)

        var scrolledViewport = viewport
        scrolledViewport.scrollOffset = CGPoint(x: 120, y: 0)
        let scrolledLayout = try XCTUnwrap(FrameInstanceBuilder.inlineDiagnosticLayout(
            for: [diagnostics[0]],
            line: 0,
            lineColumns: 5,
            lineCount: 3,
            viewport: scrolledViewport
        ))
        XCTAssertGreaterThanOrEqual(scrolledLayout.pillRect.x, gutterWidth)

        let scrolledFrame = FrameInstanceBuilder.build(
            document: document,
            viewport: scrolledViewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: false,
            diagnostics: diagnostics,
            showInlineDiagnostics: true
        )
        let warningGlyphs = scrolledFrame.glyphs.filter { $0.color == theme.diagnosticWarning.simd }
        for glyph in warningGlyphs {
            XCTAssertGreaterThanOrEqual(CGFloat(glyph.origin.x), gutterWidth - 0.01)
            XCTAssertLessThanOrEqual(CGFloat(glyph.origin.x + glyph.size.x), scrolledLayout.clipMaxX + 0.5)
        }

        scrolledViewport.scrollOffset = CGPoint(x: 600, y: 0)
        XCTAssertNil(FrameInstanceBuilder.inlineDiagnosticLayout(
            for: [diagnostics[0]],
            line: 0,
            lineColumns: 5,
            lineCount: 3,
            viewport: scrolledViewport
        ))
    }
}
