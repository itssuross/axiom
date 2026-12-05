import AxiomCore
import AxiomFS
import AxiomRender
import CoreGraphics
import Metal
import XCTest
import simd

final class GitGutterRenderTests: XCTestCase {
    @MainActor
    func testGutterDiffIndicatorsCoordinatesAndColors() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark
        let document = TextDocument(text: "line 0\nline 1\nline 2\nline 3\nline 4")
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: 240),
            metrics: metrics,
            showLineNumbers: true
        )

        let gitLineStatuses: [Int: GitLineStatus] = [
            0: .deletedAbove,
            1: .added,
            2: .modified,
            3: .deletedBelow,
        ]

        let frame = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: false,
            gitLineStatuses: gitLineStatuses
        )

        let gutterWidth = viewport.gutterWidth(lineCount: document.rope.lineCount)
        let lineHeight = metrics.lineHeightPoints
        let expectedX = Float(max(0, gutterWidth - 4.0))

        let diffRects = frame.rects.filter { abs($0.origin.x - expectedX) < 0.01 && abs($0.size.x - 3.0) < 0.01 }
        XCTAssertEqual(diffRects.count, 4)

        let deletedAboveRect = diffRects[0]
        XCTAssertEqual(deletedAboveRect.color, theme.gitDeleted.simd)
        XCTAssertEqual(deletedAboveRect.origin.x, expectedX, accuracy: 0.01)
        XCTAssertEqual(deletedAboveRect.origin.y, Float(viewport.topPadding), accuracy: 0.01)
        XCTAssertEqual(deletedAboveRect.size.x, 3.0, accuracy: 0.01)
        XCTAssertEqual(deletedAboveRect.size.y, 4.0, accuracy: 0.01)

        let addedRect = diffRects[1]
        XCTAssertEqual(addedRect.color, theme.gitAdded.simd)
        XCTAssertEqual(addedRect.origin.x, expectedX, accuracy: 0.01)
        XCTAssertEqual(addedRect.origin.y, Float(viewport.topPadding + lineHeight), accuracy: 0.01)
        XCTAssertEqual(addedRect.size.x, 3.0, accuracy: 0.01)
        XCTAssertEqual(addedRect.size.y, Float(lineHeight), accuracy: 0.01)

        let modifiedRect = diffRects[2]
        XCTAssertEqual(modifiedRect.color, theme.gitModified.simd)
        XCTAssertEqual(modifiedRect.origin.x, expectedX, accuracy: 0.01)
        XCTAssertEqual(modifiedRect.origin.y, Float(viewport.topPadding + 2 * lineHeight), accuracy: 0.01)
        XCTAssertEqual(modifiedRect.size.x, 3.0, accuracy: 0.01)
        XCTAssertEqual(modifiedRect.size.y, Float(lineHeight), accuracy: 0.01)

        let deletedBelowRect = diffRects[3]
        XCTAssertEqual(deletedBelowRect.color, theme.gitDeleted.simd)
        XCTAssertEqual(deletedBelowRect.origin.x, expectedX, accuracy: 0.01)
        XCTAssertEqual(deletedBelowRect.origin.y, Float(viewport.topPadding + 4 * lineHeight - 4.0), accuracy: 0.01)
        XCTAssertEqual(deletedBelowRect.size.x, 3.0, accuracy: 0.01)
        XCTAssertEqual(deletedBelowRect.size.y, 4.0, accuracy: 0.01)
    }

    @MainActor
    func testGutterDiffIndicatorsOmittedWhenLineNumbersHidden() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal device available")
        }

        let metrics = FontMetrics(fontFamily: "SF Mono", pointSize: 13.0, backingScaleFactor: 2.0)
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        let theme = EditorTheme.axiomDark
        let document = TextDocument(text: "line 0\nline 1\nline 2")
        let viewport = EditorViewport(
            viewportSize: CGSize(width: 600, height: 240),
            metrics: metrics,
            showLineNumbers: false
        )

        let frame = FrameInstanceBuilder.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: false,
            gitLineStatuses: [0: .added, 1: .modified, 2: .deletedBelow]
        )

        let gitColors: Set<SIMD4<Float>> = [
            theme.gitAdded.simd,
            theme.gitModified.simd,
            theme.gitDeleted.simd,
        ]
        let matchingRects = frame.rects.filter { gitColors.contains($0.color) }
        XCTAssertTrue(matchingRects.isEmpty)
    }

    func testEditorThemeTOMLParsesGitColors() throws {
        let toml = """
        [theme]
        name = "custom-git"
        is_dark = false

        [colors]
        git_added = "#11AA22"
        git_modified = "#2266EE"
        git_deleted = "#DD2233"
        """
        let theme = try EditorTheme.load(fromTOML: toml)
        XCTAssertEqual(theme.gitAdded, RGBAColor(hex: "#11AA22"))
        XCTAssertEqual(theme.gitModified, RGBAColor(hex: "#2266EE"))
        XCTAssertEqual(theme.gitDeleted, RGBAColor(hex: "#DD2233"))
    }
}
