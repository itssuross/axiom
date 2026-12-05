import AppKit
import AxiomApp
import AxiomCore
import AxiomFS
import Foundation
import XCTest

@MainActor
final class SourceControlAndTasksTests: XCTestCase {
    private func makeTemporaryGitRepository() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .appending(path: "axiom-sc-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        try runGit(["init", "-b", "main"], in: dir)
        try runGit(["config", "user.name", "Axiom Test"], in: dir)
        try runGit(["config", "user.email", "test@axiom.dev"], in: dir)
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

    func testSourceControlStatusStageUnstageCommitAndDiffPreview() async throws {
        let repoURL = try makeTemporaryGitRepository()
        defer { try? FileManager.default.removeItem(at: repoURL) }

        let trackedURL = repoURL.appending(path: "main.swift")
        try "let value = 1\n".write(to: trackedURL, atomically: true, encoding: .utf8)
        try runGit(["add", "main.swift"], in: repoURL)
        try runGit(["commit", "-m", "Initial commit"], in: repoURL)

        try "let value = 2\nlet next = 3\n".write(to: trackedURL, atomically: true, encoding: .utf8)
        let untrackedURL = repoURL.appending(path: "notes.txt")
        try "hello\n".write(to: untrackedURL, atomically: true, encoding: .utf8)

        var mutationCount = 0
        let controller = SourceControlViewController(repositoryRoot: repoURL)
        controller.onRepositoryMutated = {
            mutationCount += 1
        }
        _ = controller.view

        await controller.refreshStatusAsync()

        XCTAssertEqual(controller.currentStatus?.branchName, "main")
        XCTAssertEqual(controller.currentStatus?.staged.count, 0)
        XCTAssertEqual(controller.currentStatus?.unstaged.count, 1)
        XCTAssertEqual(controller.currentStatus?.untracked.count, 1)
        // 2 section headers ("Changes", "Untracked") + 2 file rows = 4 rows
        XCTAssertEqual(controller.numberOfRows(in: controller.tableView), 4)
        XCTAssertFalse(controller.isCommitButtonEnabled)

        let unstagedChange = try XCTUnwrap(controller.currentStatus?.unstaged.first)
        await controller.loadDiff(for: unstagedChange)
        XCTAssertTrue(controller.diffPreviewText.contains("-let value = 1"))
        XCTAssertTrue(controller.diffPreviewText.contains("+let value = 2"))

        await controller.stageFile(unstagedChange)
        XCTAssertEqual(mutationCount, 1)
        XCTAssertEqual(controller.currentStatus?.staged.count, 1)
        XCTAssertEqual(controller.currentStatus?.unstaged.count, 0)
        XCTAssertFalse(controller.isCommitButtonEnabled)

        let stagedChange = try XCTUnwrap(controller.currentStatus?.staged.first)
        await controller.loadDiff(for: stagedChange)
        XCTAssertTrue(controller.diffPreviewText.contains("+let next = 3"))

        await controller.unstageFile(stagedChange)
        XCTAssertEqual(mutationCount, 2)
        XCTAssertEqual(controller.currentStatus?.staged.count, 0)
        XCTAssertEqual(controller.currentStatus?.unstaged.count, 1)

        await controller.stageAllChanges()
        XCTAssertEqual(mutationCount, 3)
        XCTAssertEqual(controller.currentStatus?.staged.count, 2)
        XCTAssertEqual(controller.currentStatus?.unstaged.count, 0)
        XCTAssertEqual(controller.currentStatus?.untracked.count, 0)

        controller.commitMessage = "   \n  "
        XCTAssertFalse(controller.isCommitButtonEnabled)

        controller.commitMessage = "feat: update main and add notes"
        XCTAssertTrue(controller.isCommitButtonEnabled)

        let commitSHA = await controller.commitStagedChanges()
        XCTAssertNotNil(commitSHA)
        XCTAssertEqual(mutationCount, 4)
        XCTAssertEqual(controller.commitMessage, "")
        XCTAssertFalse(controller.isCommitButtonEnabled)
        XCTAssertEqual(controller.currentStatus?.staged.count, 0)
        XCTAssertEqual(controller.currentStatus?.unstaged.count, 0)
        XCTAssertEqual(controller.currentStatus?.untracked.count, 0)
    }

    func testEditorWindowControllerOpensFileLineLocationAndShowsSourceControl() throws {
        let workspaceRoot = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .appending(path: "axiom-window-links-\(UUID().uuidString)")
        let sourcesDir = workspaceRoot.appending(path: "Sources")
        try FileManager.default.createDirectory(at: sourcesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspaceRoot) }

        let targetFile = sourcesDir.appending(path: "Sample.swift")
        let content = [
            "import Foundation",
            "func greet() {",
            "    let message = \"hello\"",
            "    print(message)",
            "}",
        ].joined(separator: "\n") + "\n"
        try content.write(to: targetFile, atomically: true, encoding: .utf8)

        let windowController = EditorWindowController()
        defer { windowController.terminalPanelController.shutdownAllSessions() }
        windowController.openDirectory(at: workspaceRoot)

        windowController.showSourceControl()
        XCTAssertTrue(windowController.isSidebarVisible)
        XCTAssertEqual(windowController.sidebarContainerViewController.mode, .sourceControl)

        let relativeLocation = FileLineLocation(path: "Sources/Sample.swift", line: 3, column: 9)
        windowController.terminalPanelController.onOpenFileLocation?(relativeLocation)

        XCTAssertEqual(
            windowController.workspace.activeEditor.fileURL?.standardizedFileURL,
            targetFile.standardizedFileURL
        )
        let rope = windowController.workspace.activeEditor.document.rope
        let caretOffset = windowController.workspace.activeEditor.document.selections.primary.head
        let point = rope.point(forByteOffset: caretOffset)
        XCTAssertEqual(point.line, 2)
        XCTAssertEqual(point.utf8Column, 8)

        let absoluteLocation = FileLineLocation(path: targetFile.path, line: 4, column: 5)
        windowController.openFileLocation(absoluteLocation)
        let updatedOffset = windowController.workspace.activeEditor.document.selections.primary.head
        let updatedPoint = rope.point(forByteOffset: updatedOffset)
        XCTAssertEqual(updatedPoint.line, 3)
        XCTAssertEqual(updatedPoint.utf8Column, 4)
    }
}
