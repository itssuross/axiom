import AppKit
import AxiomFS
import AxiomRender
import XCTest
@testable import AxiomApp

@MainActor
final class ProjectReplacePreviewTests: XCTestCase {
    func testReplacePreviewPanelCountsWarningsSelectiveTogglesAndDiskApply() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "axiom-replace-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let oneURL = root.appending(path: "one.swift")
        let twoURL = root.appending(path: "two.swift")
        let staleURL = root.appending(path: "three.swift")
        try "let foo = 1\nlet foo2 = foo\n".write(to: oneURL, atomically: true, encoding: .utf8)
        try "let foo = 2\n".write(to: twoURL, atomically: true, encoding: .utf8)
        try "let foo = 3\n".write(to: staleURL, atomically: true, encoding: .utf8)

        let index = try DirectoryScanner.scan(rootURL: root)
        let query = ProjectSearchQuery(pattern: "foo", isCaseSensitive: true, isWholeWord: true, maxTotalMatches: 4)
        let report = try ProjectSearcher.search(query: query, in: index)
        XCTAssertEqual(report.totalMatchCount, 4)

        // Mutate three.swift after searching so preview marks it stale.
        try "let changed = 3\n".write(to: staleURL, atomically: true, encoding: .utf8)

        let sidebar = ProjectSearchSidebarViewController()
        sidebar.update(projectIndex: index, theme: .axiomDark)
        sidebar.setReportForTesting(report)
        sidebar.setReplacementTextForTesting("bar")

        var didReplace = false
        sidebar.onDidReplaceAll = {
            didReplace = true
        }

        await sidebar.presentReplacePreview()
        let previewController = try XCTUnwrap(sidebar.activeReplacePreviewController)
        defer { previewController.cancel() }

        // Stale file is excluded by default and surfaced in warnings.
        XCTAssertEqual(previewController.preview.staleFileCount, 1)
        XCTAssertEqual(previewController.selectedMatchCount, 3)
        XCTAssertEqual(previewController.selectedFileCount, 2)
        XCTAssertTrue(previewController.warningText.contains("1 file changed"))
        XCTAssertTrue(previewController.isApplyEnabled)

        // Edit the sidebar replace field after opening preview; preview must preserve "bar".
        sidebar.setReplacementTextForTesting("SHOULD_NOT_BE_USED")

        // Exclude entire two.swift file and exclude the second match in one.swift.
        previewController.setFileIncluded(false, relativePath: "two.swift")
        XCTAssertEqual(previewController.selectedFileCount, 1)
        XCTAssertEqual(previewController.selectedMatchCount, 2)
        XCTAssertTrue(previewController.summaryText.contains("Replacing 2 of 4 matches in 1 of 3 files"))

        let onePreview = try XCTUnwrap(previewController.preview.files.first { $0.relativePath == "one.swift" })
        previewController.setMatchIncluded(false, matchID: onePreview.matches[1].id)
        XCTAssertEqual(previewController.selectedMatchCount, 1)
        XCTAssertTrue(previewController.summaryText.contains("Replacing 1 of 4 matches in 1 of 3 files"))

        // Excluding the final match disables Apply; re-including re-enables it.
        previewController.setMatchIncluded(false, matchID: onePreview.matches[0].id)
        XCTAssertFalse(previewController.isApplyEnabled)
        previewController.setMatchIncluded(true, matchID: onePreview.matches[0].id)
        XCTAssertTrue(previewController.isApplyEnabled)

        previewController.confirmApply()

        let deadline = ContinuousClock.now + .seconds(4)
        while !didReplace && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(didReplace)

        // Only the first match in one.swift was replaced with the previewed "bar" string.
        XCTAssertEqual(try String(contentsOf: oneURL, encoding: .utf8), "let bar = 1\nlet foo2 = foo\n")
        XCTAssertEqual(try String(contentsOf: twoURL, encoding: .utf8), "let foo = 2\n")
        XCTAssertEqual(try String(contentsOf: staleURL, encoding: .utf8), "let changed = 3\n")
    }

    func testReplacePreviewWindowCloseReleasesControllerAndPreservesWhitespaceMultilineAndSameLineDiffs() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "axiom-replace-regressions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let indentURL = root.appending(path: "indent.swift")
        try "    let x = 1\n".write(to: indentURL, atomically: true, encoding: .utf8)

        let multiURL = root.appending(path: "multi.swift")
        try "foo\nbar\n".write(to: multiURL, atomically: true, encoding: .utf8)

        let sameLineURL = root.appending(path: "same.swift")
        try "let foo = foo\n".write(to: sameLineURL, atomically: true, encoding: .utf8)

        let index = try DirectoryScanner.scan(rootURL: root)

        let indentReport = try ProjectSearcher.search(
            query: ProjectSearchQuery(pattern: "^    ", isRegex: true),
            in: index
        )
        let indentPreview = ProjectSearcher.previewReplacements(in: indentReport, replacement: "  ")
        let indentPanel = ProjectReplacePreviewPanelController(
            preview: indentPreview,
            theme: .axiomDark,
            dirtyOpenFileURLs: [indentURL]
        )
        let indentMatchID = try XCTUnwrap(indentPreview.files.first?.matches.first?.id)
        let indentDiff = try XCTUnwrap(indentPanel.displayedDiffTextsForMatch(id: indentMatchID))
        XCTAssertEqual(indentDiff.before, "-     let x = 1")
        XCTAssertEqual(indentDiff.after, "+   let x = 1")
        XCTAssertNotEqual(indentDiff.before, indentDiff.after)
        XCTAssertTrue(indentPanel.warningText.contains("unsaved edits"))
        indentPanel.cancel()

        let multiReport = try ProjectSearcher.search(
            query: ProjectSearchQuery(pattern: "foo\\nbar", isRegex: true),
            in: index
        )
        let multiPreview = ProjectSearcher.previewReplacements(in: multiReport, replacement: "baz\nqux")
        let multiPanel = ProjectReplacePreviewPanelController(preview: multiPreview, theme: .axiomDark)
        let multiMatchID = try XCTUnwrap(multiPreview.files.first?.matches.first?.id)
        let multiDiff = try XCTUnwrap(multiPanel.displayedDiffTextsForMatch(id: multiMatchID))
        XCTAssertEqual(multiDiff.before, "- foo\n- bar")
        XCTAssertEqual(multiDiff.after, "+ baz\n+ qux")
        let multiHeight = try XCTUnwrap(multiPanel.rowHeightForMatch(id: multiMatchID))
        XCTAssertGreaterThan(multiHeight, 38)
        multiPanel.cancel()

        let sameLineReport = try ProjectSearcher.search(
            query: ProjectSearchQuery(pattern: "foo", isWholeWord: true),
            in: index
        )
        let sameLinePreview = ProjectSearcher.previewReplacements(in: sameLineReport, replacement: "bar")
        let sameFile = try XCTUnwrap(sameLinePreview.files.first { $0.relativePath == "same.swift" })
        XCTAssertEqual(sameFile.matches.count, 2)
        XCTAssertEqual(sameFile.matches[0].beforeLine, "let foo = foo")
        XCTAssertEqual(sameFile.matches[0].afterLine, "let bar = bar")
        XCTAssertEqual(sameFile.matches[1].afterLine, "let bar = bar")

        let sidebar = ProjectSearchSidebarViewController()
        sidebar.update(projectIndex: index, theme: .axiomDark)
        sidebar.setReportForTesting(sameLineReport)
        sidebar.setReplacementTextForTesting("bar")
        await sidebar.presentReplacePreview()
        weak let weakPreview = sidebar.activeReplacePreviewController
        XCTAssertNotNil(weakPreview)
        autoreleasepool {
            weakPreview?.window?.close()
        }
        XCTAssertNil(sidebar.activeReplacePreviewController)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertNil(weakPreview)

        let manyRoot = FileManager.default.temporaryDirectory.appending(path: "axiom-replace-many-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: manyRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: manyRoot) }
        for i in 0..<30 {
            try "let token = \(i)\n".write(
                to: manyRoot.appending(path: "file\(i).swift"),
                atomically: true,
                encoding: .utf8
            )
        }
        let manyIndex = try DirectoryScanner.scan(rootURL: manyRoot)
        let manyReport = try ProjectSearcher.search(query: ProjectSearchQuery(pattern: "token"), in: manyIndex)
        let manyPreview = ProjectSearcher.previewReplacements(in: manyReport, replacement: "value")
        let manyPanel = ProjectReplacePreviewPanelController(preview: manyPreview, theme: .axiomDark)
        XCTAssertEqual(manyPreview.files.count, 30)
        XCTAssertLessThanOrEqual(manyPanel.expandedFileCountForTesting, 20)
        XCTAssertGreaterThan(manyPanel.expandedFileCountForTesting, 0)
        manyPanel.cancel()
    }
}
