import AxiomCore
import AxiomLSP
@testable import AxiomRender
import AxiomSyntax
import AxiomTerminal
import CoreGraphics
import Foundation
import Metal
import XCTest

@MainActor
final class MetalFrameBenchmarkTests: XCTestCase {
    private static let frameBudget120HzMilliseconds = 8.33

    private struct BenchmarkStats: Encodable {
        let name: String
        let viewport: String
        let frames: Int
        let cpuP50Ms: Double
        let cpuP95Ms: Double
        let cpuP99Ms: Double
        let gpuP50Ms: Double
        let gpuP95Ms: Double
        let gpuP99Ms: Double
        let drawCalls: Int
        let uploadedBytes: Int
    }

    func testMetal120HzFrameLatencyAndScrollThroughputBenchmarks() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let context = try MetalRenderContext(device: device)
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let theme = EditorTheme.axiomDark

        var reports: [BenchmarkStats] = []

        // 1. Editor 120Hz continuous scroll over 100,000-line Swift/Unicode file at 1200x780 @ 2x and 2560x1440 @ 2x.
        let largeDocument = makeSyntheticSwiftDocument(lineCount: 100_000)
        var dirtyScroll1200BuildMs: Double = 0
        var fullViewport1200BuildMs: Double = 0

        for (label, size) in [("1200x780@2x", CGSize(width: 1200, height: 780)), ("2560x1440@2x", CGSize(width: 2560, height: 1440))] {
            let renderer = MetalEditorRenderer(context: context, metrics: metrics)
            let target = try makeRenderTarget(device: device, viewportSize: size, scale: 2.0)
            var viewport = EditorViewport(viewportSize: size, metrics: metrics, showLineNumbers: true)
            var highlighter = SyntaxHighlighter()

            // Warm initial frame and syntax cache around scroll window.
            viewport.scrollOffset.y = metrics.lineHeightPoints * 500
            let warmVisible = viewport.visibleLineRange(lineCount: largeDocument.rope.lineCount)
            let warmTokens = highlighter.tokens(forVisibleLines: warmVisible, in: largeDocument.rope, language: .swift)
            _ = renderer.renderOffscreen(
                document: largeDocument,
                viewport: viewport,
                theme: theme,
                syntaxTokens: warmTokens,
                reusing: target
            )

            var cpuSamples: [Double] = []
            var gpuSamples: [Double] = []
            var fullSamples: [Double] = []
            let frameCount = 40
            for step in 1...frameCount {
                viewport.scrollOffset.y = metrics.lineHeightPoints * (500.0 + CGFloat(step) * 0.75)
                let visible = viewport.visibleLineRange(lineCount: largeDocument.rope.lineCount)
                let tokens = highlighter.tokens(forVisibleLines: visible, in: largeDocument.rope, language: .swift)
                let rendered = renderer.renderOffscreen(
                    document: largeDocument,
                    viewport: viewport,
                    theme: theme,
                    syntaxTokens: tokens,
                    reusing: target
                )
                XCTAssertNotNil(rendered)
                cpuSamples.append(renderer.lastCPUEncodeDurationSeconds * 1_000.0)
                gpuSamples.append(renderer.lastGPUDurationSeconds * 1_000.0)

                if label == "1200x780@2x" {
                    let fullStart = ContinuousClock.now
                    _ = FrameInstanceBuilder.build(
                        document: largeDocument,
                        viewport: viewport,
                        theme: theme,
                        atlas: renderer.atlas,
                        syntaxTokens: tokens
                    )
                    fullSamples.append(seconds(from: fullStart.duration(to: .now)) * 1_000.0)
                }
            }

            let stats = makeStats(
                name: "editor_continuous_scroll_100k",
                viewport: label,
                cpuMs: cpuSamples,
                gpuMs: gpuSamples,
                drawCalls: renderer.lastDrawCallCount,
                uploadedBytes: renderer.lastUploadedByteCount
            )
            reports.append(stats)
            XCTAssertLessThan(stats.cpuP95Ms, Self.frameBudget120HzMilliseconds)
            XCTAssertLessThan(stats.gpuP95Ms, Self.frameBudget120HzMilliseconds)
            XCTAssertLessThanOrEqual(stats.drawCalls, 2)

            if label == "1200x780@2x" {
                dirtyScroll1200BuildMs = stats.cpuP50Ms
                fullViewport1200BuildMs = percentile(fullSamples, 0.50)
                XCTAssertLessThan(dirtyScroll1200BuildMs, fullViewport1200BuildMs)
            }
        }

        // 2. Single-line rapid typing (incremental edit + RopeLineWidthMeasurer + syntax highlight + Metal encode).
        do {
            let size = CGSize(width: 1200, height: 780)
            let renderer = MetalEditorRenderer(context: context, metrics: metrics)
            let target = try makeRenderTarget(device: device, viewportSize: size, scale: 2.0)
            var doc = makeSyntheticSwiftDocument(lineCount: 10_000)
            let editLine = 200
            let editLineStart = doc.rope.lineByteRange(at: editLine).lowerBound
            doc.selections = .caret(at: editLineStart + 4)

            var viewport = EditorViewport(viewportSize: size, metrics: metrics, showLineNumbers: true)
            viewport.scrollOffset.y = metrics.lineHeightPoints * CGFloat(editLine - 5)
            let measureViewport = viewport
            let tabWidth = doc.tabWidth
            let measurer = RopeLineWidthMeasurer { measureViewport.visualColumn(in: $0, tabWidth: tabWidth) }
            _ = measurer.maximum(in: doc.rope)
            var highlighter = SyntaxHighlighter()
            let initialVisible = viewport.visibleLineRange(lineCount: doc.rope.lineCount)
            let initialTokens = highlighter.tokens(forVisibleLines: initialVisible, in: doc.rope, language: .swift)
            _ = renderer.renderOffscreen(
                document: doc,
                viewport: viewport,
                theme: theme,
                syntaxTokens: initialTokens,
                reusing: target
            )

            var cpuSamples: [Double] = []
            var gpuSamples: [Double] = []
            for step in 0..<30 {
                let start = ContinuousClock.now
                doc.insertText("x", timestampNanoseconds: UInt64(step + 1))
                _ = measurer.maximum(in: doc.rope)
                let visible = viewport.visibleLineRange(lineCount: doc.rope.lineCount)
                let tokens = highlighter.tokens(forVisibleLines: visible, in: doc.rope, language: .swift)
                let rendered = renderer.renderOffscreen(
                    document: doc,
                    viewport: viewport,
                    theme: theme,
                    syntaxTokens: tokens,
                    reusing: target
                )
                let totalCpuMs = seconds(from: start.duration(to: .now)) * 1_000.0
                    - renderer.lastGPUDurationSeconds * 1_000.0
                XCTAssertNotNil(rendered)
                cpuSamples.append(max(renderer.lastCPUEncodeDurationSeconds * 1_000.0, totalCpuMs))
                gpuSamples.append(renderer.lastGPUDurationSeconds * 1_000.0)
                XCTAssertEqual(renderer.lastRebuiltLineCount, 1)
                XCTAssertGreaterThan(renderer.lastReusedLineCount, visible.count - 2)
            }

            let stats = makeStats(
                name: "editor_rapid_single_line_typing",
                viewport: "1200x780@2x",
                cpuMs: cpuSamples,
                gpuMs: gpuSamples,
                drawCalls: renderer.lastDrawCallCount,
                uploadedBytes: renderer.lastUploadedByteCount
            )
            reports.append(stats)
            XCTAssertLessThan(stats.cpuP95Ms, Self.frameBudget120HzMilliseconds)
            XCTAssertLessThan(stats.gpuP95Ms, Self.frameBudget120HzMilliseconds)
        }

        // 3. Idle cursor blink fast path at 2560x1440 @ 2x.
        do {
            let size = CGSize(width: 2560, height: 1440)
            let renderer = MetalEditorRenderer(context: context, metrics: metrics)
            let target = try makeRenderTarget(device: device, viewportSize: size, scale: 2.0)
            var doc = makeSyntheticSwiftDocument(lineCount: 200)
            doc.selections = .caret(at: doc.rope.lineByteRange(at: 10).lowerBound + 4)
            let viewport = EditorViewport(viewportSize: size, metrics: metrics, showLineNumbers: true)

            _ = renderer.renderOffscreen(
                document: doc,
                viewport: viewport,
                theme: theme,
                cursorVisible: true,
                reusing: target
            )
            XCTAssertTrue(renderer.canRenderCursorBlinkOnly)

            var cpuSamples: [Double] = []
            var gpuSamples: [Double] = []
            for step in 0..<40 {
                let visible = step.isMultiple(of: 2)
                let rendered = renderer.renderOffscreenCursorBlinkOnly(
                    cursorVisible: visible,
                    viewport: viewport,
                    theme: theme,
                    reusing: target
                )
                XCTAssertNotNil(rendered)
                XCTAssertTrue(renderer.lastFrameWasCursorBlinkFastPath)
                XCTAssertLessThanOrEqual(renderer.lastUploadedByteCount, MemoryLayout<QuadInstance>.stride)
                cpuSamples.append(renderer.lastCPUEncodeDurationSeconds * 1_000.0)
                gpuSamples.append(renderer.lastGPUDurationSeconds * 1_000.0)
            }

            let stats = makeStats(
                name: "editor_idle_cursor_blink",
                viewport: "2560x1440@2x",
                cpuMs: cpuSamples,
                gpuMs: gpuSamples,
                drawCalls: renderer.lastDrawCallCount,
                uploadedBytes: renderer.lastUploadedByteCount
            )
            reports.append(stats)
            XCTAssertLessThan(stats.cpuP50Ms, 1.0)
            XCTAssertLessThan(stats.gpuP95Ms, Self.frameBudget120HzMilliseconds)
        }

        // 4. Dense Unicode, ligatures, and inline diagnostics (cold vs warm atlas).
        do {
            let size = CGSize(width: 1200, height: 780)
            let coldAtlas = GlyphAtlas(device: device, metrics: metrics, prewarmASCII: false)
            let renderer = MetalEditorRenderer(context: context, atlas: coldAtlas)
            let target = try makeRenderTarget(device: device, viewportSize: size, scale: 2.0)
            let unicodeLines = (0..<60).map { idx in
                "let symbol_\(idx) = \"漢字語界天地 🚀✨ -> !== <= >= // line \(idx)\""
            }
            let doc = TextDocument(text: unicodeLines.joined(separator: "\n"))
            let diagnostics = (0..<30).map { idx in
                LSPDiagnostic(
                    range: LSPRange(
                        start: LSPPosition(line: idx * 2, character: 4),
                        end: LSPPosition(line: idx * 2, character: 14)
                    ),
                    severity: idx.isMultiple(of: 2) ? .error : .warning,
                    message: "Diagnostic message \(idx) for benchmark validation"
                )
            }
            let diagnosticIndex = LSPDiagnosticIndex(diagnostics)
            let viewport = EditorViewport(viewportSize: size, metrics: metrics, showLineNumbers: true)
            var highlighter = SyntaxHighlighter()
            let visible = viewport.visibleLineRange(lineCount: doc.rope.lineCount)
            let tokens = highlighter.tokens(forVisibleLines: visible, in: doc.rope, language: .swift)

            _ = renderer.renderOffscreen(
                document: doc,
                viewport: viewport,
                theme: theme,
                syntaxTokens: tokens,
                diagnosticIndex: diagnosticIndex,
                fontLigatures: true,
                showInlineDiagnostics: true,
                reusing: target
            )
            let coldCpuMs = renderer.lastCPUEncodeDurationSeconds * 1_000.0
            let coldGpuMs = renderer.lastGPUDurationSeconds * 1_000.0

            var warmCpuSamples: [Double] = []
            var warmGpuSamples: [Double] = []
            for _ in 0..<25 {
                _ = renderer.renderOffscreen(
                    document: doc,
                    viewport: viewport,
                    theme: theme,
                    syntaxTokens: tokens,
                    diagnosticIndex: diagnosticIndex,
                    fontLigatures: true,
                    showInlineDiagnostics: true,
                    reusing: target
                )
                warmCpuSamples.append(renderer.lastCPUEncodeDurationSeconds * 1_000.0)
                warmGpuSamples.append(renderer.lastGPUDurationSeconds * 1_000.0)
            }

            reports.append(makeStats(
                name: "editor_unicode_ligature_diag_cold",
                viewport: "1200x780@2x",
                cpuMs: [coldCpuMs],
                gpuMs: [coldGpuMs],
                drawCalls: renderer.lastDrawCallCount,
                uploadedBytes: renderer.lastUploadedByteCount
            ))
            let warmStats = makeStats(
                name: "editor_unicode_ligature_diag_warm",
                viewport: "1200x780@2x",
                cpuMs: warmCpuSamples,
                gpuMs: warmGpuSamples,
                drawCalls: renderer.lastDrawCallCount,
                uploadedBytes: renderer.lastUploadedByteCount
            )
            reports.append(warmStats)
            XCTAssertLessThan(warmStats.cpuP50Ms, coldCpuMs)
            XCTAssertLessThan(warmStats.cpuP95Ms, Self.frameBudget120HzMilliseconds)
            XCTAssertLessThan(warmStats.gpuP95Ms, Self.frameBudget120HzMilliseconds)
        }

        // 5. Terminal output burst at 1200x780 @ 2x.
        do {
            let size = CGSize(width: 1200, height: 780)
            let renderer = MetalTerminalRenderer(context: context, metrics: metrics)
            let target = try makeRenderTarget(device: device, viewportSize: size, scale: 2.0)
            let dims = renderer.gridDimensions(for: size)
            var grid = TerminalGrid(columns: dims.columns, rows: dims.rows)
            var parser = ANSIVTParser()

            for row in 0..<dims.rows {
                parser.feed(Data("\u{1B}[32m[ok]\u{1B}[0m task \(row): compiled module swift target\r\n".utf8), into: &grid)
            }
            let warmSnapshot = TerminalSnapshot(
                columns: grid.columns,
                rows: grid.rows,
                cells: grid.visibleRows(),
                cursor: grid.cursor,
                scrollbackCount: grid.scrollbackCount,
                title: "benchmark",
                bracketedPasteEnabled: false
            )
            _ = renderer.renderOffscreen(
                snapshot: warmSnapshot,
                theme: theme,
                viewportSize: size,
                backingScaleFactor: 2.0,
                reusing: target
            )

            var cpuSamples: [Double] = []
            var gpuSamples: [Double] = []
            for burst in 0..<30 {
                let line = "\u{1B}[36m[\(burst)]\u{1B}[0m building target AxiomRender (frame \(burst)) ok\r\n"
                parser.feed(Data(line.utf8), into: &grid)
                let snapshot = TerminalSnapshot(
                    columns: grid.columns,
                    rows: grid.rows,
                    cells: grid.visibleRows(),
                    cursor: grid.cursor,
                    scrollbackCount: grid.scrollbackCount,
                    title: "benchmark",
                    bracketedPasteEnabled: false
                )
                let rendered = renderer.renderOffscreen(
                    snapshot: snapshot,
                    theme: theme,
                    viewportSize: size,
                    backingScaleFactor: 2.0,
                    reusing: target
                )
                XCTAssertNotNil(rendered)
                cpuSamples.append(renderer.lastCPUEncodeDurationSeconds * 1_000.0)
                gpuSamples.append(renderer.lastGPUDurationSeconds * 1_000.0)
                XCTAssertEqual(renderer.lastDrawCallCount, 1)
                XCTAssertEqual(renderer.lastPipelineSwitchCount, 0)
            }

            let stats = makeStats(
                name: "terminal_output_burst",
                viewport: "1200x780@2x",
                cpuMs: cpuSamples,
                gpuMs: gpuSamples,
                drawCalls: renderer.lastDrawCallCount,
                uploadedBytes: renderer.lastUploadedByteCount
            )
            reports.append(stats)
            XCTAssertLessThan(stats.cpuP95Ms, Self.frameBudget120HzMilliseconds)
            XCTAssertLessThan(stats.gpuP95Ms, Self.frameBudget120HzMilliseconds)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let jsonData = try encoder.encode(reports)
        let jsonString = try XCTUnwrap(String(data: jsonData, encoding: .utf8))

        print("\n=== AXIOM METAL BENCHMARK REPORT (120Hz budget: 8.33ms) ===")
        print(String(format: "Scroll dirty-line vs full-viewport CPU p50 (1200x780@2x): %.3fms vs %.3fms (%.2fx)",
                     dirtyScroll1200BuildMs, fullViewport1200BuildMs,
                     fullViewport1200BuildMs / max(0.001, dirtyScroll1200BuildMs)))
        for report in reports {
            print(String(
                format: "| %-34s | %-12s | CPU p50=%.3fms p95=%.3fms p99=%.3fms | GPU p50=%.3fms p95=%.3fms p99=%.3fms | draws=%d | bytes=%d |",
                (report.name as NSString).utf8String!,
                (report.viewport as NSString).utf8String!,
                report.cpuP50Ms, report.cpuP95Ms, report.cpuP99Ms,
                report.gpuP50Ms, report.gpuP95Ms, report.gpuP99Ms,
                report.drawCalls, report.uploadedBytes
            ))
        }
        print("BENCHMARK_JSON: \(jsonString)\n")
    }

    private func makeSyntheticSwiftDocument(lineCount: Int) -> TextDocument {
        var buffer = String()
        buffer.reserveCapacity(lineCount * 52)
        for index in 0..<lineCount {
            if index.isMultiple(of: 20) {
                buffer.append("func computeRow_\(index)(_ value: Int) -> Int { // 漢字\n")
            } else if index.isMultiple(of: 20) == false && (index % 20 == 19) {
                buffer.append("}\n")
            } else {
                buffer.append("    let result_\(index) = value * \(index % 97) + 42\n")
            }
        }
        return TextDocument(text: buffer)
    }

    private func makeRenderTarget(device: MTLDevice, viewportSize: CGSize, scale: CGFloat) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: max(1, Int(round(viewportSize.width * scale))),
            height: max(1, Int(round(viewportSize.height * scale))),
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        return try XCTUnwrap(device.makeTexture(descriptor: descriptor))
    }

    private func makeStats(
        name: String,
        viewport: String,
        cpuMs: [Double],
        gpuMs: [Double],
        drawCalls: Int,
        uploadedBytes: Int
    ) -> BenchmarkStats {
        BenchmarkStats(
            name: name,
            viewport: viewport,
            frames: cpuMs.count,
            cpuP50Ms: percentile(cpuMs, 0.50),
            cpuP95Ms: percentile(cpuMs, 0.95),
            cpuP99Ms: percentile(cpuMs, 0.99),
            gpuP50Ms: percentile(gpuMs, 0.50),
            gpuP95Ms: percentile(gpuMs, 0.95),
            gpuP99Ms: percentile(gpuMs, 0.99),
            drawCalls: drawCalls,
            uploadedBytes: uploadedBytes
        )
    }

    private func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let rawIndex = Int(ceil(p * Double(sorted.count))) - 1
        let clamped = max(0, min(sorted.count - 1, rawIndex))
        return sorted[clamped]
    }

    private func seconds(from duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}
