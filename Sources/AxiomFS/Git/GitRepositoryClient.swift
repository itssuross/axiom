import Darwin
import Dispatch
import Foundation
import Synchronization

public enum GitChangeKind: String, Sendable, Equatable {
    case modified
    case added
    case deleted
    case renamed
    case untracked
    case conflicted
}

public struct GitFileChange: Sendable, Equatable, Identifiable {
    public var id: String { "\(isStaged ? "S" : "U"):\(relativePath)" }
    public let relativePath: String
    public let kind: GitChangeKind
    public let isStaged: Bool
    public let originalRelativePath: String?

    public init(relativePath: String, kind: GitChangeKind, isStaged: Bool, originalRelativePath: String? = nil) {
        self.relativePath = relativePath
        self.kind = kind
        self.isStaged = isStaged
        self.originalRelativePath = originalRelativePath
    }
}

public struct GitWorkspaceStatus: Sendable, Equatable {
    public let branchName: String
    public let staged: [GitFileChange]
    public let unstaged: [GitFileChange]
    public let untracked: [GitFileChange]

    public init(
        branchName: String,
        staged: [GitFileChange],
        unstaged: [GitFileChange],
        untracked: [GitFileChange]
    ) {
        self.branchName = branchName
        self.staged = staged
        self.unstaged = unstaged
        self.untracked = untracked
    }
}

public enum GitRepositoryError: Error, Sendable, Equatable {
    case notAGitRepository
    case emptyCommitMessage
    case commandFailed(String)
}

public struct GitRepositoryClient: Sendable {
    private static let gitExecutableURL = URL(fileURLWithPath: "/usr/bin/git")

    public let repositoryRoot: URL

    public init(repositoryRoot: URL) {
        self.repositoryRoot = repositoryRoot
    }

    public func status() async throws -> GitWorkspaceStatus {
        let output = try await runGitOrThrow([
            "status", "--porcelain=v1", "-b", "-z", "--untracked-files=all",
        ])
        return Self.parseStatusOutput(output)
    }

    public func stage(relativePaths: [String]) async throws {
        guard !relativePaths.isEmpty else { return }
        _ = try await runGitOrThrow(["--literal-pathspecs", "add", "--"] + relativePaths)
    }

    public func stageAll() async throws {
        _ = try await runGitOrThrow(["add", "-A"])
    }

    public func unstage(_ change: GitFileChange) async throws {
        var paths = [change.relativePath]
        if change.kind == .renamed, let original = change.originalRelativePath {
            paths.append(original)
        }
        try await unstage(relativePaths: paths)
    }

    public func unstage(relativePaths: [String]) async throws {
        guard !relativePaths.isEmpty else { return }
        // Unborn repositories have no HEAD commit yet, so `git reset HEAD` fails and we must remove from the index.
        if try await hasHeadCommit() {
            _ = try await runGitOrThrow(["--literal-pathspecs", "reset", "HEAD", "--"] + relativePaths)
        } else {
            _ = try await runGitOrThrow(["--literal-pathspecs", "rm", "--cached", "--"] + relativePaths)
        }
    }

    public func discardChanges(relativePath: String, isUntracked: Bool) async throws {
        if isUntracked {
            let resolvedRoot = repositoryRoot.standardizedFileURL.resolvingSymlinksInPath()
            let targetURL = resolvedRoot.appending(path: relativePath).standardizedFileURL
            let resolvedParent = targetURL.deletingLastPathComponent().resolvingSymlinksInPath()
            let resolvedTarget = resolvedParent.appendingPathComponent(targetURL.lastPathComponent)
            let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
            guard resolvedTarget.path.hasPrefix(rootPrefix) else {
                throw GitRepositoryError.commandFailed(
                    "Refusing to remove path outside repository root: \(relativePath)"
                )
            }
            guard unlink(resolvedTarget.path) == 0 else {
                let code = errno
                throw GitRepositoryError.commandFailed(
                    "Could not discard \(relativePath): \(String(cString: strerror(code)))"
                )
            }
            return
        }

        _ = try await runGitOrThrow(["--literal-pathspecs", "checkout", "--", relativePath])
    }

    public func diff(relativePath: String, staged: Bool) async throws -> String {
        var arguments = ["--literal-pathspecs", "diff", "--no-color", "--no-ext-diff"]
        if staged {
            arguments.append("--cached")
        }
        arguments.append("--")
        arguments.append(relativePath)
        return try await runGitOrThrow(arguments)
    }

    public func hunks(relativePath: String) async throws -> [GitDiffHunk] {
        let output = try await runGitOrThrow(GitService.hunkArguments(relativePath: relativePath))
        if !output.isEmpty { return GitDiffParser.parseHunks(output) }
        let untracked = try await runGitOrThrow([
            "--literal-pathspecs", "ls-files", "--others", "--exclude-standard", "-z", "--", relativePath,
        ])
        guard untracked.utf8.elementsEqual((relativePath + "\0").utf8) else { return [] }
        let result = try await executeGit(GitService.untrackedHunkArguments(relativePath: relativePath))
        guard result.exitCode == 1 else { return [] }
        return GitDiffParser.parseHunks(String(decoding: result.stdout, as: UTF8.self))
    }

    public func stageHunk(_ hunk: GitDiffHunk, relativePath: String) async throws {
        try await applyHunk(hunk, relativePath: relativePath, reverse: false)
    }

    public func revertHunk(_ hunk: GitDiffHunk, relativePath: String) async throws {
        try await applyHunk(hunk, relativePath: relativePath, reverse: true)
    }

    private func applyHunk(_ hunk: GitDiffHunk, relativePath: String, reverse: Bool) async throws {
        guard try await hunks(relativePath: relativePath).contains(hunk) else {
            throw GitRepositoryError.commandFailed("The hunk changed. Refresh its diff and try again.")
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: "axiom-hunk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let patchURL = directory.appending(path: "patch")
        try Data(hunk.patch(reverse: reverse).utf8).write(to: patchURL)
        let patch = try FileHandle(forReadingFrom: patchURL)
        defer { try? patch.close() }
        _ = try await runGitOrThrow(
            ["apply", reverse ? "--reverse" : "--cached", "--unidiff-zero", "--whitespace=nowarn", "-"],
            input: patch
        )
    }

    public func commit(message: String) async throws -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GitRepositoryError.emptyCommitMessage
        }
        _ = try await runGitOrThrow(["commit", "-m", trimmed])
        let sha = try await runGitOrThrow(["rev-parse", "--short", "HEAD"])
        return sha.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct CommandResult: Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
    }

    private func hasHeadCommit() async throws -> Bool {
        let result = try await executeGit(["rev-parse", "--verify", "--quiet", "HEAD"])
        if result.exitCode == 0 {
            return true
        }
        let stderrText = String(decoding: result.stderr, as: UTF8.self)
        if Self.isNotARepositoryError(stderrText) {
            throw GitRepositoryError.notAGitRepository
        }
        return false
    }

    private func runGitOrThrow(_ arguments: [String], input: FileHandle? = nil) async throws -> String {
        let result = try await executeGit(arguments, input: input)
        let stdoutText = String(decoding: result.stdout, as: UTF8.self)
        let stderrText = String(decoding: result.stderr, as: UTF8.self)

        guard result.exitCode == 0 else {
            if Self.isNotARepositoryError(stderrText) {
                throw GitRepositoryError.notAGitRepository
            }
            let message = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitRepositoryError.commandFailed(message.isEmpty ? fallback : message)
        }
        return stdoutText
    }

    private func executeGit(_ arguments: [String], input: FileHandle? = nil) async throws -> CommandResult {
        let repoPath = repositoryRoot.path
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = Self.gitExecutableURL
                process.arguments = ["-C", repoPath] + arguments
                process.standardInput = input

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(
                        throwing: GitRepositoryError.commandFailed(error.localizedDescription)
                    )
                    return
                }

                let stdoutBox = Mutex<Data>(Data())
                let stderrBox = Mutex<Data>(Data())
                let group = DispatchGroup()
                let queue = DispatchQueue.global(qos: .userInitiated)

                let stdoutHandle = stdoutPipe.fileHandleForReading
                let stderrHandle = stderrPipe.fileHandleForReading

                // Drain stdout and stderr concurrently so large diffs never block on a full pipe buffer.
                group.enter()
                queue.async {
                    let data = stdoutHandle.readDataToEndOfFile()
                    stdoutBox.withLock { $0 = data }
                    group.leave()
                }

                group.enter()
                queue.async {
                    let data = stderrHandle.readDataToEndOfFile()
                    stderrBox.withLock { $0 = data }
                    group.leave()
                }

                group.wait()
                process.waitUntilExit()

                let result = CommandResult(
                    exitCode: process.terminationStatus,
                    stdout: stdoutBox.withLock { $0 },
                    stderr: stderrBox.withLock { $0 }
                )
                continuation.resume(returning: result)
            }
        }
    }

    private static func isNotARepositoryError(_ stderr: String) -> Bool {
        stderr.localizedCaseInsensitiveContains("not a git repository")
    }

    private static func parseStatusOutput(_ output: String) -> GitWorkspaceStatus {
        var branchName = ""
        var staged: [GitFileChange] = []
        var unstaged: [GitFileChange] = []
        var untracked: [GitFileChange] = []

        var records = output.utf8.split(separator: 0).makeIterator()
        while let record = records.next() {
            let header = Array(record.prefix(3))
            guard header.count == 3, header[2] == UInt8(ascii: " ") else { continue }
            let path = String(decoding: record.dropFirst(3), as: UTF8.self)
            let x = header[0]
            let y = header[1]
            if x == UInt8(ascii: "#") && y == UInt8(ascii: "#") {
                branchName = parseBranchName(path[...])
                continue
            }

            let originalPath: String?
            if isRenameOrCopyCode(x) || isRenameOrCopyCode(y) {
                originalPath = records.next().map { String(decoding: $0, as: UTF8.self) }
            } else {
                originalPath = nil
            }
            guard !path.isEmpty else { continue }

            if x == UInt8(ascii: "!") && y == UInt8(ascii: "!") {
                continue
            }

            if x == UInt8(ascii: "?") && y == UInt8(ascii: "?") {
                guard !path.hasSuffix("/") else { continue }
                untracked.append(GitFileChange(relativePath: path, kind: .untracked, isStaged: false))
                continue
            }

            if isConflict(x: x, y: y) {
                unstaged.append(GitFileChange(relativePath: path, kind: .conflicted, isStaged: false))
                continue
            }

            if let stagedKind = changeKind(for: x) {
                staged.append(GitFileChange(
                    relativePath: path, kind: stagedKind, isStaged: true,
                    originalRelativePath: x == UInt8(ascii: "R") ? originalPath : nil
                ))
            }

            if let unstagedKind = changeKind(for: y) {
                unstaged.append(GitFileChange(
                    relativePath: path, kind: unstagedKind, isStaged: false,
                    originalRelativePath: y == UInt8(ascii: "R") ? originalPath : nil
                ))
            }
        }

        return GitWorkspaceStatus(
            branchName: branchName,
            staged: staged,
            unstaged: unstaged,
            untracked: untracked
        )
    }

    private static func parseBranchName(_ header: Substring) -> String {
        var text = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        if text.hasPrefix("No commits yet on ") {
            text = String(text.dropFirst("No commits yet on ".count))
        } else if text.hasPrefix("Initial commit on ") {
            text = String(text.dropFirst("Initial commit on ".count))
        }

        if let trackingRange = text.range(of: "...") {
            text = String(text[..<trackingRange.lowerBound])
        } else if let spaceIndex = text.firstIndex(of: " ") {
            text = String(text[..<spaceIndex])
        }

        return text
    }

    private static func isConflict(x: UInt8, y: UInt8) -> Bool {
        let u = UInt8(ascii: "U")
        let a = UInt8(ascii: "A")
        let d = UInt8(ascii: "D")
        return x == u || y == u || (x == a && y == a) || (x == d && y == d)
    }

    private static func isRenameOrCopyCode(_ code: UInt8) -> Bool {
        code == UInt8(ascii: "R") || code == UInt8(ascii: "C")
    }

    private static func changeKind(for code: UInt8) -> GitChangeKind? {
        switch code {
        case UInt8(ascii: "M"), UInt8(ascii: "T"):
            return .modified
        case UInt8(ascii: "A"), UInt8(ascii: "C"):
            return .added
        case UInt8(ascii: "D"):
            return .deleted
        case UInt8(ascii: "R"):
            return .renamed
        case UInt8(ascii: "U"):
            return .conflicted
        default:
            return nil
        }
    }
}
