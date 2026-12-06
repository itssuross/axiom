import AxiomCore
@testable import AxiomRender
import AxiomTerminal
import CoreGraphics
import Foundation
import Metal
import XCTest

@MainActor
final class RenderContextAndPipelineTests: XCTestCase {
    func testSharedRenderContextReusesDeviceQueuePipelineAndFontKeyedAtlases() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let contextA = try MetalRenderContext.shared(for: device)
        let contextB = try MetalRenderContext.shared(for: device)
        XCTAssertTrue(contextA === contextB)

        let metrics13 = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let metrics16 = FontMetrics(fontFamily: "SF Mono", pointSize: 16.0, backingScaleFactor: 2.0)

        let editor1 = MetalEditorRenderer(context: contextA, metrics: metrics13)
        let editor2 = MetalEditorRenderer(context: contextB, metrics: metrics13)
        let terminal = MetalTerminalRenderer(context: contextA, metrics: metrics13)

        XCTAssertTrue(editor1.context === editor2.context)
        XCTAssertTrue(editor1.context === terminal.context)
        XCTAssertTrue(editor1.atlas === editor2.atlas)
        XCTAssertTrue(editor1.atlas === terminal.glyphAtlas)

        editor2.updateMetrics(metrics16)
        XCTAssertFalse(editor1.atlas === editor2.atlas)
        XCTAssertEqual(editor1.atlas.metrics, metrics13)
        XCTAssertEqual(editor2.atlas.metrics, metrics16)
    }

    func testUnifiedQuadPipelineDrawsEditorAndTerminalInOneOrTwoDrawsWithZeroSwitches() throws {
        XCTAssertEqual(MemoryLayout<QuadInstance>.stride, 64)

        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let context = try MetalRenderContext(device: device)
        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let editor = MetalEditorRenderer(context: context, metrics: metrics)

        var document = TextDocument(text: "func hello() -> Int {\n    return 42\n}")
        document.selections = .caret(at: 0)
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 480, height: 200),
            metrics: metrics,
            showLineNumbers: true
        )

        let withCursor = editor.renderOffscreen(
            document: document,
            viewport: viewport,
            theme: .axiomDark,
            cursorVisible: true
        )
        XCTAssertNotNil(withCursor)
        XCTAssertEqual(editor.lastDrawCallCount, 2)
        XCTAssertEqual(editor.lastPipelineSwitchCount, 0)

        let withoutCursor = editor.renderOffscreen(
            document: document,
            viewport: viewport,
            theme: .axiomDark,
            cursorVisible: false
        )
        XCTAssertNotNil(withoutCursor)
        XCTAssertEqual(editor.lastDrawCallCount, 1)
        XCTAssertEqual(editor.lastPipelineSwitchCount, 0)

        let terminal = MetalTerminalRenderer(context: context, metrics: metrics)
        var grid = TerminalGrid(columns: 40, rows: 8)
        var parser = ANSIVTParser()
        parser.feed(Data("\u{1B}[32;44mAXIOM\u{1B}[0m ready".utf8), into: &grid)
        let snapshot = TerminalSnapshot(
            columns: grid.columns,
            rows: grid.rows,
            cells: grid.visibleRows(),
            cursor: grid.cursor,
            scrollbackCount: 0,
            title: nil,
            bracketedPasteEnabled: false
        )
        let terminalTexture = terminal.renderOffscreen(
            snapshot: snapshot,
            theme: .axiomDark,
            viewportSize: CGSize(width: 480, height: 200),
            backingScaleFactor: 2.0,
            showCursor: true
        )
        XCTAssertNotNil(terminalTexture)
        XCTAssertEqual(terminal.lastDrawCallCount, 1)
        XCTAssertEqual(terminal.lastPipelineSwitchCount, 0)
    }

    func testPrecompiledMetallibLoadsWithoutRuntimeCompilation() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let shaderURL = try XCTUnwrap(
            Bundle.module.url(forResource: "EditorShaders", withExtension: "metal")
        )
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("axiom-metallib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let airURL = tempDir.appendingPathComponent("EditorShaders.air")
        let metallibURL = tempDir.appendingPathComponent("AxiomShaders.metallib")

        let compile = Process()
        compile.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compile.arguments = [
            "-sdk", "macosx", "metal",
            "-mmacosx-version-min=26.0",
            "-c", shaderURL.path,
            "-o", airURL.path,
        ]
        try compile.run()
        compile.waitUntilExit()
        guard compile.terminationStatus == 0 else {
            throw XCTSkip("Metal compiler toolchain unavailable in this environment")
        }

        let link = Process()
        link.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        link.arguments = ["-sdk", "macosx", "metallib", airURL.path, "-o", metallibURL.path]
        try link.run()
        link.waitUntilExit()
        XCTAssertEqual(link.terminationStatus, 0)

        let context = try MetalRenderContext(device: device, metallibURL: metallibURL)
        XCTAssertEqual(context.shaderLibrarySource, .precompiledMetallib)

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let renderer = MetalEditorRenderer(context: context, metrics: metrics)
        let viewport = EditorViewport(viewportSize: CGSize(width: 320, height: 160), metrics: metrics)
        let rendered = renderer.renderOffscreen(
            document: TextDocument(text: "let precompiled = true"),
            viewport: viewport,
            theme: .axiomDark
        )
        XCTAssertNotNil(rendered)
    }
}
