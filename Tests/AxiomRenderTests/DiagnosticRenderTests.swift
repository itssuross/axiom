import AxiomCore
import AxiomLSP
import AxiomRender
import CoreGraphics
import Metal
import XCTest
import simd

final class DiagnosticRenderTests: XCTestCase {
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
}
