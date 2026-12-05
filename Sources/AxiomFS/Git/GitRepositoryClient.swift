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

    public init(relativePath: String, kind: GitChangeKind, isStaged: Bool) {
        self.relativePath = relativePath
        self.kind = kind
        self.isStaged = isStaged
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
            "-c", "core.quotepath=false",
            "status", "--porcelain=v1", "-b",
        ])
        return Self.parseStatusOutput(output)
    }

    public func stage(relativePaths: [String]) async throws {
        guard !relativePaths.isEmpty else { return }
        _ = try await runGitOrThrow(["add", "--"] + relativePaths)
    }

    public func stageAll() async throws {
        _ = try await runGitOrThrow(["add", "-A"])
    }

    public func unstage(relativePaths: [String]) async throws {
        guard !relativePaths.isEmpty else { return }
        // Unborn repositories have no HEAD commit yet, so `git reset HEAD` fails and we must remove from the index.
        if try await hasHeadCommit() {
            _ = try await runGitOrThrow(["reset", "HEAD", "--"] + relativePaths)
        } else {
            _ = try await runGitOrThrow(["rm", "--cached", "--"] + relativePaths)
        }
    }

    public func discardChanges(relativePath: String, isUntracked: Bool) async throws {
        if isUntracked {
            let resolvedRoot = repositoryRoot.standardizedFileURL.resolvingSymlinksInPath()
            let targetURL = resolvedRoot.appending(path: relativePath).standardizedFileURL
            let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
            guard targetURL.path.hasPrefix(rootPrefix) else {
                throw GitRepositoryError.commandFailed(
                    "Refusing to remove path outside repository root: \(relativePath)"
                )
            }
            do {
                try FileManager.default.removeItem(at: targetURL)
            } catch {
                throw GitRepositoryError.commandFailed(error.localizedDescription)
            }
            return
        }

        _ = try await runGitOrThrow(["checkout", "--", relativePath])
    }

    public func diff(relativePath: String, staged: Bool) async throws -> String {
        var arguments = ["diff", "--no-color", "--no-ext-diff"]
        if staged {
            arguments.append("--cached")
        }
        arguments.append("--")
        arguments.append(relativePath)
        return try await runGitOrThrow(arguments)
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

    private func runGitOrThrow(_ arguments: [String]) async throws -> String {
        let result = try await executeGit(arguments)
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

    private func executeGit(_ arguments: [String]) async throws -> CommandResult {
        let repoPath = repositoryRoot.path
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = Self.gitExecutableURL
                process.arguments = ["-C", repoPath] + arguments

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

        for rawLine in output.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            if rawLine.hasPrefix("## ") {
                branchName = parseBranchName(rawLine.dropFirst(3))
                continue
            }

            let utf8 = rawLine.utf8
            guard utf8.count >= 4 else { continue }

            let xIndex = utf8.startIndex
            let yIndex = utf8.index(after: xIndex)
            let spaceIndex = utf8.index(after: yIndex)
            let pathStartIndex = utf8.index(after: spaceIndex)

            let x = utf8[xIndex]
            let y = utf8[yIndex]
            guard utf8[spaceIndex] == UInt8(ascii: " ") else { continue }

            let rawPath = String(rawLine[pathStartIndex...])
            let path = normalizePorcelainPath(rawPath, isRenameOrCopy: isRenameOrCopyCode(x) || isRenameOrCopyCode(y))

            if x == UInt8(ascii: "!") && y == UInt8(ascii: "!") {
                continue
            }

            if x == UInt8(ascii: "?") && y == UInt8(ascii: "?") {
                untracked.append(GitFileChange(relativePath: path, kind: .untracked, isStaged: false))
                continue
            }

            if isConflict(x: x, y: y) {
                unstaged.append(GitFileChange(relativePath: path, kind: .conflicted, isStaged: false))
                continue
            }

            if let stagedKind = changeKind(for: x) {
                staged.append(GitFileChange(relativePath: path, kind: stagedKind, isStaged: true))
            }

            if let unstagedKind = changeKind(for: y) {
                unstaged.append(GitFileChange(relativePath: path, kind: unstagedKind, isStaged: false))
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

    private static func normalizePorcelainPath(_ rawPath: String, isRenameOrCopy: Bool) -> String {
        var candidate = rawPath
        if isRenameOrCopy, let arrowRange = candidate.range(of: " -> ") {
            candidate = String(candidate[arrowRange.upperBound...])
        }
        if candidate.hasPrefix("\"") && candidate.hasSuffix("\"") && candidate.count >= 2 {
            candidate = String(candidate.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        return candidate
    }
}
