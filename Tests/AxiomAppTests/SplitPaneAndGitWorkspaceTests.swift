import AppKit
@testable import AxiomApp
import AxiomCore
import AxiomFS
import AxiomRender
import Foundation
import XCTest

@MainActor
final class SplitPaneAndGitWorkspaceTests: XCTestCase {
    private func makeTempDirectory(prefix: String = "axiom-split-git-tests") throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func runGit(_ arguments: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " ")) failed")
    }

    func testWorkspaceMultiPaneTabIsolationFocusAndClosing() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appendingPathComponent("a.swift")
        let fileB = root.appendingPathComponent("b.swift")
        let fileC = root.appendingPathComponent("c.swift")
        try "let a = 1\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "let b = 2\n".write(to: fileB, atomically: true, encoding: .utf8)
        try "let c = 3\n".write(to: fileC, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        let firstPaneID = workspace.activePaneID
        XCTAssertEqual(workspace.panes.count, 1)

        try workspace.openFile(url: fileA)
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertEqual(workspace.activeEditor.fileURL, fileA.standardizedFileURL)

        let secondPaneID = workspace.splitActivePane()
        XCTAssertEqual(workspace.panes.count, 2)
        XCTAssertEqual(workspace.activePaneID, secondPaneID)
        XCTAssertNil(workspace.activeEditor.fileURL)

        try workspace.openFile(url: fileB)
        try workspace.openFile(url: fileC)
        XCTAssertEqual(workspace.tabs.count, 2)
        XCTAssertEqual(workspace.activeEditor.fileURL, fileC.standardizedFileURL)

        // Pane 1 retains its own isolated tab list.
        XCTAssertEqual(workspace.pane(for: firstPaneID)?.tabs.count, 1)
        XCTAssertEqual(workspace.pane(for: firstPaneID)?.activeEditor.fileURL, fileA.standardizedFileURL)

        workspace.focusPreviousPane()
        XCTAssertEqual(workspace.activePaneID, firstPaneID)
        XCTAssertEqual(workspace.activeEditor.fileURL, fileA.standardizedFileURL)

        workspace.focusNextPane()
        XCTAssertEqual(workspace.activePaneID, secondPaneID)
        XCTAssertEqual(workspace.activeEditor.fileURL, fileC.standardizedFileURL)

        workspace.toggleTheme()
        XCTAssertTrue(workspace.allEditors.allSatisfy { $0.theme == .axiomLight })

        workspace.closePane(id: secondPaneID)
        XCTAssertEqual(workspace.panes.count, 1)
        XCTAssertEqual(workspace.activePaneID, firstPaneID)
        XCTAssertEqual(workspace.activeEditor.fileURL, fileA.standardizedFileURL)

        // Closing the final remaining pane is a no-op.
        workspace.closePane(id: firstPaneID)
        XCTAssertEqual(workspace.panes.count, 1)
        XCTAssertEqual(workspace.activePaneID, firstPaneID)
    }

    func testReloadOpenFilesFromDiskSkipsDirtyBuffers() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let cleanFile = root.appendingPathComponent("clean.txt")
        let dirtyFile = root.appendingPathComponent("dirty.txt")
        try "before clean\n".write(to: cleanFile, atomically: true, encoding: .utf8)
        try "before dirty\n".write(to: dirtyFile, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openFile(url: cleanFile)
        _ = workspace.splitActivePane()
        try workspace.openFile(url: dirtyFile)
        workspace.activeEditor.document.insertText("unsaved ", timestampNanoseconds: 1_000)

        try "after clean\n".write(to: cleanFile, atomically: true, encoding: .utf8)
        try "after dirty\n".write(to: dirtyFile, atomically: true, encoding: .utf8)

        workspace.reloadOpenFilesFromDisk()

        XCTAssertEqual(workspace.panes[0].activeEditor.document.rope.toString(), "after clean\n")
        XCTAssertFalse(workspace.panes[0].activeEditor.document.isDirty)
        XCTAssertEqual(workspace.panes[1].activeEditor.document.rope.toString(), "unsaved before dirty\n")
        XCTAssertTrue(workspace.panes[1].activeEditor.document.isDirty)
    }

    func testSplitContainerRecursiveSplitsAndParentCollapse() {
        let workspace = WorkspaceController(config: .default)
        let pane1 = workspace.activePaneID
        let container = SplitContainerViewController(workspace: workspace)
        _ = container.view

        let pane1VC = container.paneViewController(for: pane1)
        XCTAssertNotNil(pane1VC)
        XCTAssertEqual(container.orderedPaneIDs(), [pane1])
        XCTAssertFalse(container.removeLeaf(paneID: pane1))

        let pane2 = workspace.splitActivePane()
        container.splitLeaf(paneID: pane1, newPaneID: pane2, orientation: .vertical)

        let pane2VC = container.paneViewController(for: pane2)
        XCTAssertNotNil(pane2VC)
        XCTAssertTrue(container.paneViewController(for: pane1) === pane1VC)
        XCTAssertEqual(container.orderedPaneIDs(), [pane1, pane2])

        let pane3 = workspace.splitActivePane()
        container.splitLeaf(paneID: pane2, newPaneID: pane3, orientation: .horizontal)

        let pane3VC = container.paneViewController(for: pane3)
        XCTAssertNotNil(pane3VC)
        XCTAssertTrue(container.paneViewController(for: pane1) === pane1VC)
        XCTAssertTrue(container.paneViewController(for: pane2) === pane2VC)
        XCTAssertEqual(container.orderedPaneIDs(), [pane1, pane2, pane3])

        // Removing pane2 collapses the inner horizontal split back into pane3.
        XCTAssertTrue(container.removeLeaf(paneID: pane2))
        workspace.closePane(id: pane2)
        XCTAssertNil(container.paneViewController(for: pane2))
        XCTAssertTrue(container.paneViewController(for: pane1) === pane1VC)
        XCTAssertTrue(container.paneViewController(for: pane3) === pane3VC)
        XCTAssertEqual(container.orderedPaneIDs(), [pane1, pane3])

        guard case .split(_, .vertical, .leaf(pane1), .leaf(pane3)) = container.rootNode else {
            XCTFail("Expected outer vertical split collapsed to (pane1, pane3), got \(container.rootNode)")
            return
        }

        // Removing pane1 collapses the root back to a single leaf pane3.
        XCTAssertTrue(container.removeLeaf(paneID: pane1))
        workspace.closePane(id: pane1)
        XCTAssertEqual(container.rootNode, .leaf(paneID: pane3))
        XCTAssertEqual(container.orderedPaneIDs(), [pane3])
        XCTAssertTrue(container.paneViewController(for: pane3) === pane3VC)
    }

    func testRevertingHunkWritesOnlySelectedChangeAndCreatesUndoStep() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try runGit(["init", "-b", "main"], in: root)
        try runGit(["config", "user.name", "Axiom Test"], in: root)
        try runGit(["config", "user.email", "test@axiom.local"], in: root)
        let file = root.appending(path: "notes.txt")
        let baseline = (1...12).map { "line \($0)\n" }.joined()
        let siblingOnly = baseline.replacingOccurrences(of: "line 12", with: "keep this")
        let working = siblingOnly.replacingOccurrences(of: "line 1\n", with: "revert this\n")
        try baseline.write(to: file, atomically: true, encoding: .utf8)
        try runGit(["add", file.lastPathComponent], in: root)
        try runGit(["commit", "-m", "Write baseline"], in: root)
        try working.write(to: file, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        try workspace.openDirectory(url: root)
        try workspace.openFile(url: file)
        for _ in 0..<200 where workspace.gitHunks(for: file).isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }

        let editor = workspace.activeEditor
        let hunk = try XCTUnwrap(workspace.gitHunks(for: file).first)
        try workspace.revertGitHunk(hunk, in: editor)
        XCTAssertEqual(editor.document.rope.toString(), siblingOnly)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), siblingOnly)
        XCTAssertFalse(editor.document.isDirty)
        for _ in 0..<200 where workspace.gitHunks(for: file).count != 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(workspace.gitHunks(for: file).count, 1)
        XCTAssertTrue(editor.document.undo())
        XCTAssertEqual(editor.document.rope.toString(), working)
        XCTAssertTrue(editor.document.isDirty)
        workspace.shutdownLSP()
    }

    func testWorkspaceAsyncGitStatusAndLineDiffDetection() throws {
        let root = try makeTempDirectory(prefix: "axiom-git-workspace")
        defer { try? FileManager.default.removeItem(at: root) }

        try runGit(["init", "-b", "main"], in: root)
        try runGit(["config", "user.name", "Axiom Test"], in: root)
        try runGit(["config", "user.email", "test@axiom.local"], in: root)

        let trackedURL = root.appendingPathComponent("main.swift")
        try "let a = 1\nlet b = 2\nlet c = 3\n".write(to: trackedURL, atomically: true, encoding: .utf8)
        try runGit(["add", "main.swift"], in: root)
        try runGit(["commit", "-m", "initial"], in: root)

        try "let a = 1\nlet b = 20\nlet c = 3\nlet d = 4\n".write(to: trackedURL, atomically: true, encoding: .utf8)
        let untrackedURL = root.appendingPathComponent("notes.txt")
        try "todo\n".write(to: untrackedURL, atomically: true, encoding: .utf8)

        let workspace = WorkspaceController(config: .default)
        let expectation = expectation(description: "Background git refresh publishes branch, file badges, and line diffs")
        var fulfilled = false
        workspace.onWorkspaceChanged = { [weak workspace] in
            guard !fulfilled, let workspace else { return }
            let lineStatuses = workspace.gitLineStatuses(for: trackedURL)
            if workspace.gitStatus?.branchName == "main",
               workspace.gitStatus?.status(forRelativePath: "main.swift", isDirectory: false) == .modified,
               workspace.gitStatus?.status(forRelativePath: "notes.txt", isDirectory: false) == .untracked,
               lineStatuses[1] == .modified,
               lineStatuses[3] == .added
            {
                fulfilled = true
                expectation.fulfill()
            }
        }

        try workspace.openDirectory(url: root)
        try workspace.openFile(url: trackedURL)

        wait(for: [expectation], timeout: 5.0)

        let statusBar = StatusBarView()
        statusBar.update(
            controller: workspace.activeEditor,
            branchName: workspace.gitStatus?.branchName
        )
        XCTAssertFalse(statusBar.gitBranchLabel.isHidden)
        XCTAssertEqual(statusBar.gitBranchLabel.stringValue, "git: main")

        statusBar.update(controller: workspace.activeEditor, branchName: nil)
        XCTAssertTrue(statusBar.gitBranchLabel.isHidden)
        XCTAssertEqual(statusBar.gitBranchLabel.stringValue, "")
    }
}
