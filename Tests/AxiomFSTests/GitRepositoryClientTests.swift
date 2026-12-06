import AxiomFS
import Foundation
import XCTest

final class GitRepositoryClientTests: XCTestCase {
    func testStageLaterHunkAndReverseEarlierHunkWithoutRestaging() async throws {
        let root = try makeTemporaryRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = GitRepositoryClient(repositoryRoot: root)
        try runGit(["config", "core.autocrlf", "false"], in: root)
        let path = "notes with spaces.txt"
        let url = root.appending(path: path)
        let baseline = (1...12).map { "line \($0)" }.joined(separator: "\r\n")
        let later = baseline.replacingOccurrences(of: "line 12", with: "last edit")
        let working = "first edit\r\n" + later
        try baseline.write(to: url, atomically: true, encoding: .utf8)
        try await client.stage(relativePaths: [path])
        _ = try await client.commit(message: "Write baseline")
        try working.write(to: url, atomically: true, encoding: .utf8)

        let hunks = try await client.hunks(relativePath: path)
        XCTAssertEqual(hunks.count, 2)
        let finalHunk = try XCTUnwrap(hunks.last)
        XCTAssertEqual(finalHunk.oldText, "line 12")
        XCTAssertEqual(finalHunk.newText, "last edit")
        try await client.stageHunk(finalHunk, relativePath: path)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), working)

        let remaining = try await client.hunks(relativePath: path)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.newText, "first edit\r\n")
        try await client.revertHunk(try XCTUnwrap(remaining.first), relativePath: path)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), later)
        let unstaged = try await client.hunks(relativePath: path)
        XCTAssertTrue(unstaged.isEmpty)
        let staged = try await client.diff(relativePath: path, staged: true)
        XCTAssertTrue(staged.contains("+last edit"))
        XCTAssertFalse(staged.contains("first edit"))
    }

    func testStageUntrackedHunk() async throws {
        let root = try makeTemporaryRepository()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = GitRepositoryClient(repositoryRoot: root)
        let path = "new file.txt"
        try "new text\n".write(to: root.appending(path: path), atomically: true, encoding: .utf8)
        let hunks = try await client.hunks(relativePath: path)
        let hunk = try XCTUnwrap(hunks.first)
        XCTAssertEqual(hunk.newText, "new text\n")
        XCTAssertEqual(hunk.oldText, "")
        try await client.stageHunk(hunk, relativePath: path)
        let status = try await client.status()
        XCTAssertEqual(status.staged.map(\.relativePath), [path])
        XCTAssertTrue(status.untracked.isEmpty)
    }

    func testUnbornRepositoryStageUnstageAndInitialCommit() async throws {
        let repoURL = try makeTemporaryRepository()
        defer { try? FileManager.default.removeItem(at: repoURL) }

        let client = GitRepositoryClient(repositoryRoot: repoURL)
        let fileURL = repoURL.appending(path: "hello.txt")
        try "hello axiom\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let initialStatus = try await client.status()
        XCTAssertEqual(initialStatus.branchName, "main")
        XCTAssertTrue(initialStatus.staged.isEmpty)
        XCTAssertTrue(initialStatus.unstaged.isEmpty)
        XCTAssertEqual(
            initialStatus.untracked,
            [GitFileChange(relativePath: "hello.txt", kind: .untracked, isStaged: false)]
        )

        try await client.stage(relativePaths: ["hello.txt"])
        let stagedStatus = try await client.status()
        XCTAssertEqual(
            stagedStatus.staged,
            [GitFileChange(relativePath: "hello.txt", kind: .added, isStaged: true)]
        )
        XCTAssertEqual(stagedStatus.staged.first?.id, "S:hello.txt")
        XCTAssertTrue(stagedStatus.untracked.isEmpty)

        try await client.unstage(relativePaths: ["hello.txt"])
        let unstagedStatus = try await client.status()
        XCTAssertTrue(unstagedStatus.staged.isEmpty)
        XCTAssertEqual(
            unstagedStatus.untracked,
            [GitFileChange(relativePath: "hello.txt", kind: .untracked, isStaged: false)]
        )

        try await client.stageAll()

        do {
            _ = try await client.commit(message: "   \n\t ")
            XCTFail("Expected emptyCommitMessage error")
        } catch let error as GitRepositoryError {
            XCTAssertEqual(error, .emptyCommitMessage)
        }

        let sha = try await client.commit(message: "Initial commit")
        XCTAssertFalse(sha.isEmpty)

        let cleanStatus = try await client.status()
        XCTAssertEqual(cleanStatus.branchName, "main")
        XCTAssertTrue(cleanStatus.staged.isEmpty)
        XCTAssertTrue(cleanStatus.unstaged.isEmpty)
        XCTAssertTrue(cleanStatus.untracked.isEmpty)
    }

    func testModifyStageUnstageDiffAndCommit() async throws {
        let repoURL = try makeTemporaryRepository()
        defer { try? FileManager.default.removeItem(at: repoURL) }

        let client = GitRepositoryClient(repositoryRoot: repoURL)
        let fileURL = repoURL.appending(path: "notes.txt")
        try "line 1\nline 2\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try await client.stage(relativePaths: ["notes.txt"])
        let firstSHA = try await client.commit(message: "Add notes")

        try "line 1\nline 2 edited\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let modifiedStatus = try await client.status()
        XCTAssertTrue(modifiedStatus.staged.isEmpty)
        XCTAssertEqual(
            modifiedStatus.unstaged,
            [GitFileChange(relativePath: "notes.txt", kind: .modified, isStaged: false)]
        )
        XCTAssertEqual(modifiedStatus.unstaged.first?.id, "U:notes.txt")

        let unstagedDiff = try await client.diff(relativePath: "notes.txt", staged: false)
        XCTAssertTrue(unstagedDiff.contains("-line 2"))
        XCTAssertTrue(unstagedDiff.contains("+line 2 edited"))
        let emptyStagedDiff = try await client.diff(relativePath: "notes.txt", staged: true)
        XCTAssertTrue(emptyStagedDiff.isEmpty)

        try await client.stage(relativePaths: ["notes.txt"])

        let stagedDiff = try await client.diff(relativePath: "notes.txt", staged: true)
        XCTAssertTrue(stagedDiff.contains("-line 2"))
        XCTAssertTrue(stagedDiff.contains("+line 2 edited"))
        let emptyUnstagedDiff = try await client.diff(relativePath: "notes.txt", staged: false)
        XCTAssertTrue(emptyUnstagedDiff.isEmpty)

        try "line 1\nline 2 edited\nline 3\n".write(to: fileURL, atomically: true, encoding: .utf8)
        let bothStatus = try await client.status()
        XCTAssertEqual(
            bothStatus.staged,
            [GitFileChange(relativePath: "notes.txt", kind: .modified, isStaged: true)]
        )
        XCTAssertEqual(
            bothStatus.unstaged,
            [GitFileChange(relativePath: "notes.txt", kind: .modified, isStaged: false)]
        )

        try await client.unstage(relativePaths: ["notes.txt"])
        let afterUnstageStatus = try await client.status()
        XCTAssertTrue(afterUnstageStatus.staged.isEmpty)
        XCTAssertEqual(
            afterUnstageStatus.unstaged,
            [GitFileChange(relativePath: "notes.txt", kind: .modified, isStaged: false)]
        )

        try await client.stage(relativePaths: ["notes.txt"])
        let secondSHA = try await client.commit(message: "Update notes")
        XCTAssertFalse(secondSHA.isEmpty)
        XCTAssertNotEqual(firstSHA, secondSHA)
    }

    func testDiscardChangesForTrackedAndUntrackedFiles() async throws {
        let repoURL = try makeTemporaryRepository()
        defer { try? FileManager.default.removeItem(at: repoURL) }

        let client = GitRepositoryClient(repositoryRoot: repoURL)
        let trackedURL = repoURL.appending(path: "tracked.txt")
        try "original\n".write(to: trackedURL, atomically: true, encoding: .utf8)
        try await client.stage(relativePaths: ["tracked.txt"])
        _ = try await client.commit(message: "Initial")

        try "modified\n".write(to: trackedURL, atomically: true, encoding: .utf8)
        let untrackedURL = repoURL.appending(path: "scratch.txt")
        try "temporary\n".write(to: untrackedURL, atomically: true, encoding: .utf8)

        try await client.discardChanges(relativePath: "tracked.txt", isUntracked: false)
        XCTAssertEqual(try String(contentsOf: trackedURL, encoding: .utf8), "original\n")

        try await client.discardChanges(relativePath: "scratch.txt", isUntracked: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: untrackedURL.path))

        let cleanStatus = try await client.status()
        XCTAssertTrue(cleanStatus.staged.isEmpty)
        XCTAssertTrue(cleanStatus.unstaged.isEmpty)
        XCTAssertTrue(cleanStatus.untracked.isEmpty)
    }

    func testNotAGitRepositoryError() async throws {
        let plainDir = FileManager.default.temporaryDirectory
            .appending(path: "axiom-non-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plainDir) }

        let client = GitRepositoryClient(repositoryRoot: plainDir)
        do {
            _ = try await client.status()
            XCTFail("Expected notAGitRepository error")
        } catch let error as GitRepositoryError {
            XCTAssertEqual(error, .notAGitRepository)
        }
    }


    func testStatusRoundTripsUnquotedPathsAndRenameRecords() async throws {
        let repo = try makeTemporaryRepository()
        defer { try? FileManager.default.removeItem(at: repo) }
        let client = GitRepositoryClient(repositoryRoot: repo)
        let original = "?? has\ttab \nü.txt"
        let destination = "destination -> \"表\".txt"
        try Data("original\n".utf8).write(to: repo.appending(path: original))

        let status = try await client.status()
        let returned = try XCTUnwrap(status.untracked.first?.relativePath)
        XCTAssertEqual(Array(returned.utf8), Array(original.utf8))
        try await client.stage(relativePaths: [returned])
        let staged = try await client.status()
        XCTAssertEqual(staged.staged.map(\.relativePath), [original])
        _ = try await client.commit(message: "Add rename fixture")

        try runGit(["mv", "--", original, destination], in: repo)
        try Data().write(to: repo.appending(path: "unrelated"))
        let renamed = try await client.status()
        let change = try XCTUnwrap(renamed.staged.first)
        XCTAssertEqual(renamed.staged, [GitFileChange(
            relativePath: destination, kind: .renamed, isStaged: true, originalRelativePath: original
        )])
        XCTAssertEqual(renamed.untracked.map(\.relativePath), ["unrelated"])

        try await client.unstage(change)
        let unstaged = try await client.status()
        XCTAssertTrue(unstaged.staged.isEmpty)
        XCTAssertTrue(unstaged.unstaged.contains { $0.relativePath == original && $0.kind == .deleted })
        XCTAssertTrue(unstaged.untracked.contains { $0.relativePath == destination })
    }

    func testSelectedGitOperationsTreatWildcardsAndLeadingDashesLiterally() async throws {
        let repo = try makeTemporaryRepository()
        defer { try? FileManager.default.removeItem(at: repo) }
        let client = GitRepositoryClient(repositoryRoot: repo)
        let selected = "-note*.txt"
        let neighbor = "-note1.txt"
        let selectedURL = repo.appending(path: selected)
        let neighborURL = repo.appending(path: neighbor)
        try Data("original selected\n".utf8).write(to: selectedURL)
        try Data("original neighbor\n".utf8).write(to: neighborURL)

        try await client.stage(relativePaths: [selected])
        let staged = try await client.status()
        XCTAssertEqual(staged.staged.map(\.relativePath), [selected])
        XCTAssertEqual(staged.untracked.map(\.relativePath), [neighbor])
        try await client.stage(relativePaths: [neighbor])
        try await client.unstage(relativePaths: [selected])
        let unborn = try await client.status()
        XCTAssertEqual(unborn.staged.map(\.relativePath), [neighbor])

        try await client.stageAll()
        _ = try await client.commit(message: "Add pathspec fixtures")
        try Data("changed selected\n".utf8).write(to: selectedURL)
        try Data("changed neighbor\n".utf8).write(to: neighborURL)

        let diff = try await client.diff(relativePath: selected, staged: false)
        XCTAssertTrue(diff.contains("+changed selected"))
        XCTAssertFalse(diff.contains("changed neighbor"))
        try await client.stageAll()
        let stagedDiff = try await client.diff(relativePath: selected, staged: true)
        XCTAssertTrue(stagedDiff.contains("+changed selected"))
        XCTAssertFalse(stagedDiff.contains("changed neighbor"))
        try await client.unstage(relativePaths: [selected])
        let unstaged = try await client.status()
        XCTAssertEqual(unstaged.staged.map(\.relativePath), [neighbor])
        XCTAssertEqual(unstaged.unstaged.map(\.relativePath), [selected])
        try await client.unstage(relativePaths: [neighbor])
        try await client.discardChanges(relativePath: selected, isUntracked: false)
        XCTAssertEqual(try String(contentsOf: selectedURL, encoding: .utf8), "original selected\n")
        XCTAssertEqual(try String(contentsOf: neighborURL, encoding: .utf8), "changed neighbor\n")
    }

    func testUntrackedDirectoryListsFilesAndDiscardKeepsSibling() async throws {
        let repo = try makeTemporaryRepository()
        defer { try? FileManager.default.removeItem(at: repo) }
        let client = GitRepositoryClient(repositoryRoot: repo)
        let folder = repo.appending(path: "notes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: "first"))
        try Data().write(to: folder.appending(path: "second"))

        let status = try await client.status()
        XCTAssertEqual(status.untracked.map(\.relativePath), ["notes/first", "notes/second"])
        do {
            try await client.discardChanges(relativePath: "notes/", isUntracked: true)
            XCTFail("Discard accepted a directory")
        } catch {
            XCTAssertTrue(error is GitRepositoryError)
        }
        try await client.discardChanges(relativePath: "notes/first", isUntracked: true)
        let remaining = try await client.status()
        XCTAssertEqual(remaining.untracked.map(\.relativePath), ["notes/second"])
    }

    private func makeTemporaryRepository() throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "axiom-git-client-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        try runGit(["init", "-b", "main"], in: tempDir)
        try runGit(["config", "user.name", "Axiom Test"], in: tempDir)
        try runGit(["config", "user.email", "test@axiom.local"], in: tempDir)
        return tempDir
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
