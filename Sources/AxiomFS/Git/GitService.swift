import Dispatch
import Foundation
import Synchronization

public struct GitService: Sendable {
    private static let gitExecutableURL = URL(fileURLWithPath: "/usr/bin/git")

    public static func repositoryRoot(for workspaceURL: URL) -> URL? {
        let result = runGit(
            arguments: ["-C", workspaceURL.path, "rev-parse", "--show-toplevel"]
        )
        guard result.exitCode == 0 else { return nil }
        let rawPath = String(decoding: result.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else { return nil }
        return URL(fileURLWithPath: rawPath).standardizedFileURL.resolvingSymlinksInPath()
    }

    public static func status(in workspaceURL: URL) -> GitRepositoryStatus? {
        guard let repoRoot = repositoryRoot(for: workspaceURL) else {
            return nil
        }
        let result = runGit(
            arguments: ["-C", repoRoot.path, "status", "--porcelain=v1", "-z", "-b"]
        )
        guard result.exitCode == 0 else { return nil }
        let output = String(decoding: result.stdout, as: UTF8.self)
        return GitDiffParser.parsePorcelainStatus(
            output,
            workspaceRoot: workspaceURL,
            repositoryRoot: repoRoot
        )
    }

    public static func lineDiff(
        for fileURL: URL,
        workspaceURL: URL
    ) -> [Int: GitLineStatus] {
        guard let repoRoot = repositoryRoot(for: workspaceURL),
            let repoRelativePath = relativePath(of: fileURL, inside: repoRoot)
        else {
            return [:]
        }

        let headDiff = runGit(
            arguments: [
                "-C", repoRoot.path,
                "diff", "-U0", "--no-color", "--no-ext-diff",
                "HEAD", "--", repoRelativePath,
            ]
        )

        if headDiff.exitCode == 0 {
            let output = String(decoding: headDiff.stdout, as: UTF8.self)
            if !output.isEmpty {
                return GitDiffParser.parseUnifiedZeroDiff(output)
            }
            if !isTrackedInIndex(repoRelativePath, repositoryRoot: repoRoot) {
                return allLinesAdded(for: fileURL)
            }
            return [:]
        }

        let fallbackDiff = runGit(
            arguments: [
                "-C", repoRoot.path,
                "diff", "-U0", "--no-color", "--no-ext-diff",
                "--", repoRelativePath,
            ]
        )
        if fallbackDiff.exitCode == 0 {
            let output = String(decoding: fallbackDiff.stdout, as: UTF8.self)
            if !output.isEmpty {
                return GitDiffParser.parseUnifiedZeroDiff(output)
            }
        }

        return allLinesAdded(for: fileURL)
    }

    public static func hunks(for fileURL: URL, repositoryRoot: URL, untracked: Bool) -> [GitDiffHunk] {
        guard let path = relativePath(of: fileURL, inside: repositoryRoot) else { return [] }
        let arguments = untracked
            ? untrackedHunkArguments(relativePath: path) : hunkArguments(relativePath: path)
        let result = runGit(arguments: ["-C", repositoryRoot.path] + arguments)
        guard result.exitCode == (untracked ? 1 : 0) else { return [] }
        return GitDiffParser.parseHunks(String(decoding: result.stdout, as: UTF8.self))
    }

    static func hunkArguments(relativePath: String) -> [String] {
        ["--literal-pathspecs", "diff", "-U0", "--no-color", "--no-ext-diff", "--no-textconv",
         "--no-renames", "--src-prefix=a/", "--dst-prefix=b/", "--", relativePath]
    }

    static func untrackedHunkArguments(relativePath: String) -> [String] {
        ["diff", "--no-index", "-U0", "--no-color", "--no-ext-diff",
         "--src-prefix=a/", "--dst-prefix=b/", "--", "/dev/null", relativePath]
    }

    private struct CommandResult: Sendable {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data
    }

    private static func runGit(arguments: [String]) -> CommandResult {
        let process = Process()
        process.executableURL = gitExecutableURL
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return CommandResult(exitCode: -1, stdout: Data(), stderr: Data())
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

        let stdout = stdoutBox.withLock { $0 }
        let stderr = stderrBox.withLock { $0 }
        return CommandResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }

    private static func isTrackedInIndex(
        _ repoRelativePath: String,
        repositoryRoot: URL
    ) -> Bool {
        let result = runGit(
            arguments: [
                "-C", repositoryRoot.path,
                "ls-files", "--error-unmatch", "--", repoRelativePath,
            ]
        )
        return result.exitCode == 0
    }

    private static func allLinesAdded(for fileURL: URL) -> [Int: GitLineStatus] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            return [:]
        }

        var newlineCount = 0
        for byte in data where byte == 0x0A {
            newlineCount += 1
        }
        let lineCount = data.last == 0x0A ? newlineCount : newlineCount + 1

        var result: [Int: GitLineStatus] = [:]
        result.reserveCapacity(lineCount)
        for line in 0..<lineCount {
            result[line] = .added
        }
        return result
    }

    public static func relativePath(of fileURL: URL, inside repositoryRoot: URL) -> String? {
        let filePath = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        var repoPath = repositoryRoot.standardizedFileURL.resolvingSymlinksInPath().path
        if repoPath.count > 1 && repoPath.hasSuffix("/") {
            repoPath.removeLast()
        }
        let prefix = repoPath == "/" ? "/" : repoPath + "/"
        guard filePath.hasPrefix(prefix) else { return nil }
        let relative = String(filePath.dropFirst(prefix.count))
        return relative.isEmpty ? nil : relative
    }
}
