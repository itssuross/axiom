import AxiomFS
import Foundation
import XCTest

final class GitRepositoryClientTests: XCTestCase {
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
