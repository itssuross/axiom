import AppKit
import AxiomCore
import AxiomRender
import CoreGraphics
import ImageIO
import XCTest
@testable import AxiomApp

@MainActor
final class TahoeChromeModernizationTests: XCTestCase {
    func testTerminalAndProblemsHeadersUseTahoeGlassAndSFSymbols() throws {
        let terminalPanel = TerminalPanelViewController(theme: .axiomDark, config: .default)
        let root = terminalPanel.view
        root.layoutSubtreeIfNeeded()

        let glassHeaders = descendants(of: root).compactMap { $0 as? NSGlassEffectView }
        XCTAssertGreaterThanOrEqual(glassHeaders.count, 2)
        XCTAssertTrue(glassHeaders.allSatisfy { !terminalPanel.terminalView.isDescendant(of: $0) })

        let buttons = descendants(of: root).compactMap { $0 as? NSButton }
        for expectedLabel in [
            "New Terminal",
            "Close Terminal",
            "Clear Terminal Scrollback",
            "Hide Terminal Panel",
        ] {
            let button = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == expectedLabel })
            XCTAssertNotNil(button.image, "Missing SF Symbol image for \(expectedLabel)")
            XCTAssertTrue(button.title.isEmpty, "Expected icon-only button for \(expectedLabel)")
            XCTAssertEqual(button.imagePosition, .imageOnly)
        }

        let problemsRoot = terminalPanel.problemsPanelController.view
        let problemsGlass = descendants(of: problemsRoot).compactMap { $0 as? NSGlassEffectView }
        XCTAssertEqual(problemsGlass.count, 1)
    }

    func testFindReplaceBarUsesSFSymbolsAndNativeRecessedToggles() throws {
        let findBar = FindReplaceBarView(frame: NSRect(x: 0, y: 0, width: 520, height: 64))
        findBar.update(matchIndex: 0, totalMatches: 3, isInvalidRegex: false, theme: .axiomDark)

        let searchFields = descendants(of: findBar).compactMap { $0 as? NSSearchField }
        XCTAssertEqual(searchFields.count, 1)

        let buttons = descendants(of: findBar).compactMap { $0 as? NSButton }
        for iconLabel in ["Toggle Replace", "Previous Match", "Next Match", "Close Find Bar"] {
            let button = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == iconLabel })
            XCTAssertNotNil(button.image, "Missing SF Symbol image for \(iconLabel)")
            XCTAssertTrue(button.title.isEmpty)
            XCTAssertEqual(button.imagePosition, .imageOnly)
        }

        for toggleLabel in ["Match Case", "Match Whole Word", "Use Regular Expression"] {
            let toggle = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == toggleLabel })
            XCTAssertEqual(toggle.bezelStyle, .recessed)
            XCTAssertNotNil(toggle.image, "Missing SF Symbol image for \(toggleLabel)")
            toggle.state = .on
            findBar.update(matchIndex: 0, totalMatches: 3, isInvalidRegex: false, theme: .axiomDark)
            XCTAssertNil(toggle.layer?.backgroundColor)
        }

        findBar.focusSearchField(prefill: "needle", expandReplace: true)
        XCTAssertTrue(findBar.isReplaceExpanded)
        let toggleReplace = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "Toggle Replace" })
        XCTAssertNotNil(toggleReplace.image)
    }

    func testQuickOpenAndGoToLineUseUnifiedNativeSearchFieldChrome() throws {
        _ = NSApplication.shared

        let quickOpen = QuickOpenPanelController()
        quickOpen.present(relativeTo: nil, projectIndex: nil, theme: .axiomLight)
        defer { quickOpen.close() }
        let quickOpenContent = try XCTUnwrap(quickOpen.window?.contentView)
        let quickOpenSearchFields = descendants(of: quickOpenContent).compactMap { $0 as? NSSearchField }
        XCTAssertEqual(quickOpenSearchFields.count, 1)
        XCTAssertTrue(quickOpenSearchFields[0] === quickOpen.searchField)
        XCTAssertEqual(quickOpen.searchField.focusRingType, .none)

        let goToLine = GoToLinePanelController()
        goToLine.applyTheme(.axiomLight)
        goToLine.present(in: Rope("line1\nline2"), relativeTo: nil)
        defer { goToLine.dismiss() }
        let goToLineContent = try XCTUnwrap(goToLine.panel.contentView)
        let goToLineSearchFields = descendants(of: goToLineContent).compactMap { $0 as? NSSearchField }
        XCTAssertEqual(goToLineSearchFields.count, 1)
        XCTAssertTrue(goToLineSearchFields[0] === goToLine.locationField)
        XCTAssertEqual(goToLine.locationField.focusRingType, .none)
        XCTAssertEqual(goToLine.locationField.textColor, .controlTextColor)
    }

    func testBundleScriptCompilesFullBleedTahoeAppIconAssetCatalog() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let script = try String(contentsOf: repoRoot.appending(path: "scripts/bundle.sh"), encoding: .utf8)

        XCTAssertTrue(script.contains("AppIcon.appiconset"))
        XCTAssertTrue(script.contains("xcrun actool"))
        XCTAssertTrue(script.contains("--app-icon AppIcon"))
        XCTAssertTrue(script.contains("<key>CFBundleIconName</key>"))
        XCTAssertTrue(script.contains("<key>CFBundleIconFile</key>"))
        XCTAssertTrue(script.contains("CGRect(x: 0, y: 0, width: 1024, height: 1024)"))
        XCTAssertFalse(script.contains("CGRect(x: 100, y: 100, width: 824, height: 824)"))

        let iconURL = repoRoot.appending(path: "assets/AppIcon.png")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(iconURL as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let pixels = try XCTUnwrap(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: colorSpace, bitmapInfo: bitmapInfo
        ))
        pixels.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(pixels.data?.assumingMemoryBound(to: UInt8.self))

        let minSpan = max(1, min(image.width, image.height) / 64)
        var rowCounts = [Int](repeating: 0, count: image.height)
        var colCounts = [Int](repeating: 0, count: image.width)
        for y in 0..<image.height {
            let rowOffset = y * pixels.bytesPerRow
            for x in 0..<image.width where data[rowOffset + x * 4 + 3] >= 200 {
                rowCounts[y] += 1
                colCounts[x] += 1
            }
        }
        let rawLeft = try XCTUnwrap(colCounts.firstIndex(where: { $0 >= minSpan }))
        let rawRight = try XCTUnwrap(colCounts.lastIndex(where: { $0 >= minSpan }))
        let rawTop = try XCTUnwrap(rowCounts.firstIndex(where: { $0 >= minSpan }))
        let rawBottom = try XCTUnwrap(rowCounts.lastIndex(where: { $0 >= minSpan }))
        let rawWidth = rawRight - rawLeft + 1
        let rawHeight = rawBottom - rawTop + 1

        XCTAssertGreaterThan(rawLeft, 150)
        XCTAssertLessThan(rawRight, image.width - 150)
        XCTAssertLessThanOrEqual(abs(rawWidth - rawHeight), 4)
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
