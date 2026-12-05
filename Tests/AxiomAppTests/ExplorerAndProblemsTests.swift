import AppKit
import AxiomApp
import AxiomCore
import AxiomFS
import AxiomLSP
import AxiomRender
import Foundation
import XCTest

@MainActor
final class ExplorerAndProblemsTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("axiom-explorer-problems-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testWorkspaceHandleFileRenamedUpdatesOpenTabsAcrossSplitsAndPreservesEdits() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appendingPathComponent("Alpha.swift")
        let fileB = root.appendingPathComponent("Beta.swift")
        try "let a = 1\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "let b = 2\n".write(to: fileB, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController()
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: fileA)
        try workspace.openFile(url: fileB)

        _ = workspace.splitActivePane(orientation: .vertical)
        try workspace.openFile(url: fileA)
        workspace.activeEditor.document.insertText("// unsaved\n")

        let renamedURL = try WorkspaceFileOperations.renameItem(
            at: fileA,
            to: "Renamed.rs",
            workspaceRoot: root
        )
        workspace.handleFileRenamed(from: fileA, to: renamedURL)

        let matchingEditors = workspace.allEditors.filter {
            $0.fileURL?.standardizedFileURL == renamedURL.standardizedFileURL
        }
        XCTAssertEqual(matchingEditors.count, 2)
        XCTAssertTrue(matchingEditors.allSatisfy { $0.language == .rust })
        XCTAssertFalse(workspace.allEditors.contains { $0.fileURL?.standardizedFileURL == fileA.standardizedFileURL })
        XCTAssertTrue(workspace.activeEditor.document.isDirty)
        XCTAssertTrue(workspace.activeEditor.document.rope.toString().contains("// unsaved"))
    }

    func testWorkspaceHandleFileTrashedClosesMatchingTabsAcrossSplits() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appendingPathComponent("Keep.swift")
        let fileB = root.appendingPathComponent("DeleteMe.swift")
        try "let keep = true\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "let gone = true\n".write(to: fileB, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController()
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: fileA)
        try workspace.openFile(url: fileB)

        _ = workspace.splitActivePane(orientation: .vertical)
        try workspace.openFile(url: fileB)

        let trashedURL = try WorkspaceFileOperations.trashItem(at: fileB, workspaceRoot: root)
        defer {
            if let trashedURL {
                try? FileManager.default.removeItem(at: trashedURL)
            }
        }
        workspace.handleFileTrashed(at: fileB)

        XCTAssertFalse(workspace.allEditors.contains { $0.fileURL?.standardizedFileURL == fileB.standardizedFileURL })
        XCTAssertEqual(workspace.panes[0].tabs.count, 1)
        XCTAssertEqual(workspace.panes[0].tabs[0].fileURL?.standardizedFileURL, fileA.standardizedFileURL)
        XCTAssertEqual(workspace.panes[1].tabs.count, 1)
        XCTAssertNil(workspace.panes[1].tabs[0].fileURL)
    }

    func testProblemsPanelSeverityFilteringAndSelectionCallback() {
        let root = URL(fileURLWithPath: "/tmp/axiom-workspace").standardizedFileURL
        let fileA = root.appendingPathComponent("Sources/Alpha.swift")
        let fileB = root.appendingPathComponent("Sources/Beta.swift")

        let errorRange = LSPRange(
            start: LSPPosition(line: 9, character: 4),
            end: LSPPosition(line: 9, character: 10)
        )
        let warningRange = LSPRange(
            start: LSPPosition(line: 2, character: 1),
            end: LSPPosition(line: 2, character: 6)
        )
        let infoRange = LSPRange(
            start: LSPPosition(line: 0, character: 0),
            end: LSPPosition(line: 0, character: 3)
        )

        let diagnosticsByURL: [URL: [LSPDiagnostic]] = [
            fileB: [
                LSPDiagnostic(
                    range: warningRange,
                    severity: .warning,
                    code: .string("W101"),
                    source: "swiftc",
                    message: "Unused variable"
                ),
            ],
            fileA: [
                LSPDiagnostic(
                    range: infoRange,
                    severity: .information,
                    code: nil,
                    source: "sourcekit-lsp",
                    message: "Consider let"
                ),
                LSPDiagnostic(
                    range: errorRange,
                    severity: .error,
                    code: .int(42),
                    source: "swiftc",
                    message: "Cannot find symbol"
                ),
            ],
        ]

        let panel = ProblemsPanelViewController()
        _ = panel.view
        panel.updateDiagnostics(diagnosticsByURL, workspaceRoot: root)

        XCTAssertEqual(panel.totalProblemCount, 3)
        XCTAssertEqual(panel.errorCount, 1)
        XCTAssertEqual(panel.warningCount, 1)
        XCTAssertEqual(panel.filteredProblems.count, 3)
        XCTAssertEqual(panel.filteredProblems[0].severityBadge, "ERR")
        XCTAssertEqual(panel.filteredProblems[0].locationText, "Sources/Alpha.swift:10:5")
        XCTAssertEqual(panel.filteredProblems[0].codeAndSourceText, "swiftc(42)")

        panel.setFilter(.errors)
        XCTAssertEqual(panel.filteredProblems.count, 1)
        XCTAssertEqual(panel.filteredProblems[0].diagnostic.message, "Cannot find symbol")

        panel.setFilter(.warnings)
        XCTAssertEqual(panel.filteredProblems.count, 1)
        XCTAssertEqual(panel.filteredProblems[0].diagnostic.message, "Unused variable")
        XCTAssertEqual(panel.filteredProblems[0].severityBadge, "WARN")
        XCTAssertEqual(panel.filteredProblems[0].codeAndSourceText, "swiftc(W101)")

        var selectedURL: URL?
        var selectedRange: LSPRange?
        panel.onSelectProblem = { url, range in
            selectedURL = url
            selectedRange = range
        }
        panel.selectProblem(at: 0)
        XCTAssertEqual(selectedURL, fileB.standardizedFileURL)
        XCTAssertEqual(selectedRange, warningRange)
    }

    func testTerminalPanelModeSwitchingAndViewProblemsCommandRegistration() {
        let registry = CommandRegistry()
        let command = registry.command(withID: "view.problems")
        XCTAssertNotNil(command)
        XCTAssertEqual(command?.defaultBinding, KeystrokeBinding.parse("Cmd+Shift+M"))

        let panel = TerminalPanelViewController()
        _ = panel.view
        XCTAssertEqual(panel.activeMode, .terminal)

        panel.showProblems()
        XCTAssertEqual(panel.activeMode, .problems)
        XCTAssertTrue(panel.terminalView.isHidden)
        XCTAssertFalse(panel.problemsPanelController.view.isHidden)

        panel.showTerminal()
        XCTAssertEqual(panel.activeMode, .terminal)
        XCTAssertFalse(panel.terminalView.isHidden)
        XCTAssertTrue(panel.problemsPanelController.view.isHidden)
    }
}
