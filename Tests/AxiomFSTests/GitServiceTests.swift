import AxiomFS
import Foundation
import XCTest

final class GitServiceTests: XCTestCase {
    func testParseUnifiedZeroDiffPureInsertions() {
        let diff = """
        diff --git a/file.swift b/file.swift
        --- a/file.swift
        +++ b/file.swift
        @@ -0,0 +1,3 @@
        +line 1
        +line 2
        +line 3
        """

        let result = GitDiffParser.parseUnifiedZeroDiff(diff)
        XCTAssertEqual(
            result,
            [
                0: .added,
                1: .added,
                2: .added,
            ]
        )
    }

    func testParseUnifiedZeroDiffPureDeletions() {
        let diff = """
        @@ -1,2 +0,0 @@
        -removed top 1
        -removed top 2
        @@ -6,3 +4,0 @@
        -removed mid 1
        -removed mid 2
        -removed mid 3
        """

        let result = GitDiffParser.parseUnifiedZeroDiff(diff)
        XCTAssertEqual(
            result,
            [
                0: .deletedAbove,
                3: .deletedBelow,
            ]
        )
    }

    func testParseUnifiedZeroDiffModificationsAndMixedBlocks() {
        let diff = """
        @@ -2 +2 @@
        -old line 2
        +new line 2
        @@ -5,2 +5,4 @@
        -old 5
        -old 6
        +mod 5
        +mod 6
        +add 7
        +add 8
        @@ -12,3 +14,1 @@
        -old 12
        -old 13
        -old 14
        +mod 14
        """

        let result = GitDiffParser.parseUnifiedZeroDiff(diff)
        XCTAssertEqual(
            result,
            [
                1: .modified,
                4: .modified,
                5: .modified,
                6: .added,
                7: .added,
                13: .modified,
            ]
        )
    }

    func testParsePorcelainStatusEntriesRenamesAndDirectoryAggregation() {
        let repoRoot = URL(fileURLWithPath: "/tmp/axiom-repo")
        let output = [
            "## main...origin/main [ahead 1]",
            " M Sources/App.swift",
            "A  Sources/New.swift",
            "?? Untracked.txt",
            "UU Sources/Conflict.swift",
            "R  Sources/Renamed.swift",
            "Sources/OldName.swift",
            "D  Sources/Deleted.swift",
            "C  Sources/Copied.swift",
            "Sources/Source.swift",
            "",
        ].joined(separator: "\0")

        let status = GitDiffParser.parsePorcelainStatus(
            output,
            workspaceRoot: repoRoot,
            repositoryRoot: repoRoot
        )

        XCTAssertEqual(status.branchName, "main")
        XCTAssertEqual(status.fileStatuses["Sources/App.swift"], .modified)
        XCTAssertEqual(status.fileStatuses["Sources/New.swift"], .added)
        XCTAssertEqual(status.fileStatuses["Untracked.txt"], .untracked)
        XCTAssertEqual(status.fileStatuses["Sources/Conflict.swift"], .conflicted)
        XCTAssertEqual(status.fileStatuses["Sources/Renamed.swift"], .renamed)
        XCTAssertNil(status.fileStatuses["Sources/OldName.swift"])
        XCTAssertEqual(status.fileStatuses["Sources/Deleted.swift"], .deleted)
        XCTAssertEqual(status.fileStatuses["Sources/Copied.swift"], .copied)
        XCTAssertNil(status.fileStatuses["Sources/Source.swift"])

        XCTAssertEqual(status.status(forRelativePath: "Sources/App.swift", isDirectory: false), .modified)
        XCTAssertEqual(status.status(forRelativePath: "Sources", isDirectory: true), .modified)
        XCTAssertNil(status.status(forRelativePath: "Tests", isDirectory: true))
        XCTAssertEqual(GitFileStatus.untracked.badgeText, "?")
        XCTAssertEqual(GitFileStatus.conflicted.badgeText, "U")
    }

    func testParsePorcelainStatusSubdirectoryWorkspaceScoping() {
        let repoRoot = URL(fileURLWithPath: "/tmp/axiom-repo")
        let workspaceRoot = repoRoot.appending(path: "Sources/AxiomFS")
        let output = [
            "## No commits yet on feature/git",
            " M README.md",
            " M Sources/AxiomFS/Git/GitService.swift",
            "?? Sources/AxiomFS/Notes.txt",
            " M Sources/AxiomRender/Theme.swift",
            "",
        ].joined(separator: "\0")

        let status = GitDiffParser.parsePorcelainStatus(
            output,
            workspaceRoot: workspaceRoot,
            repositoryRoot: repoRoot
        )

        XCTAssertEqual(status.branchName, "feature/git")
        XCTAssertEqual(
            status.fileStatuses,
            [
                "Git/GitService.swift": .modified,
                "Notes.txt": .untracked,
            ]
        )
        XCTAssertEqual(status.status(forRelativePath: "Git", isDirectory: true), .modified)
    }

    func testGitServiceIntegrationAgainstTemporaryRepository() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "axiom-git-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try runGit(["init", "-b", "main"], in: tempDir)
        try runGit(["config", "user.name", "Axiom Test"], in: tempDir)
        try runGit(["config", "user.email", "test@axiom.local"], in: tempDir)

        let trackedFile = tempDir.appending(path: "sample.txt")
        let initialContent = "line 1\nline 2\nline 3\nline 4\nline 5\n"
        try initialContent.write(to: trackedFile, atomically: true, encoding: .utf8)

        let freshDiff = GitService.lineDiff(for: trackedFile, workspaceURL: tempDir)
        XCTAssertEqual(
            freshDiff,
            [0: .added, 1: .added, 2: .added, 3: .added, 4: .added]
        )

        try runGit(["add", "sample.txt"], in: tempDir)
        try runGit(["commit", "-m", "initial"], in: tempDir)

        let resolvedRoot = GitService.repositoryRoot(for: tempDir)
        XCTAssertEqual(
            resolvedRoot?.standardizedFileURL.resolvingSymlinksInPath().path,
            tempDir.standardizedFileURL.resolvingSymlinksInPath().path
        )

        XCTAssertTrue(GitService.lineDiff(for: trackedFile, workspaceURL: tempDir).isEmpty)

        // Delete line 1, modify line 3, add two lines after line 5.
        let modifiedContent = "line 2\nline 3 edited\nline 4\nline 5\nline 6\nline 7\n"
        try modifiedContent.write(to: trackedFile, atomically: true, encoding: .utf8)

        let lineDiff = GitService.lineDiff(for: trackedFile, workspaceURL: tempDir)
        XCTAssertEqual(lineDiff[0], .deletedAbove)
        XCTAssertEqual(lineDiff[1], .modified)
        XCTAssertEqual(lineDiff[4], .added)
        XCTAssertEqual(lineDiff[5], .added)

        let untrackedFile = tempDir.appending(path: "untracked.txt")
        try "alpha\nbeta\n".write(to: untrackedFile, atomically: true, encoding: .utf8)

        let untrackedDiff = GitService.lineDiff(for: untrackedFile, workspaceURL: tempDir)
        XCTAssertEqual(untrackedDiff, [0: .added, 1: .added])

        let repoStatus = try XCTUnwrap(GitService.status(in: tempDir))
        XCTAssertEqual(repoStatus.branchName, "main")
        XCTAssertEqual(repoStatus.fileStatuses["sample.txt"], .modified)
        XCTAssertEqual(repoStatus.fileStatuses["untracked.txt"], .untracked)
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
}
