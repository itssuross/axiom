import Foundation

public struct GitDiffParser: Sendable {
    public static func parseHunks(_ output: String) -> [GitDiffHunk] {
        let lines = output.utf8.split(separator: 10, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        var fileHeader: [String] = []
        var hunks: [GitDiffHunk] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            if line.hasPrefix("diff --git ") { fileHeader = [line] }
            if line.hasPrefix("--- ") || line.hasPrefix("+++ ") ||
                line.hasPrefix("new file mode ") || line.hasPrefix("deleted file mode ") {
                fileHeader.append(line)
            }
            guard let header = parseHunkHeader(line[...]), header.oldCount >= 0, header.newCount >= 0,
                  header.oldStart >= 0, header.newStart >= 0,
                  header.newCount <= Int.max - header.newStart,
                  header.oldCount <= Int.max - header.oldStart else { continue }

            var body: [String] = []
            var oldRemaining = header.oldCount
            var newRemaining = header.newCount
            while index < lines.count, let marker = lines[index].first {
                if marker == "\\" {
                    guard !body.isEmpty else { break }
                } else {
                    guard oldRemaining > 0 || newRemaining > 0 else { break }
                    switch marker {
                    case "-": oldRemaining -= 1
                    case "+": newRemaining -= 1
                    case " ": oldRemaining -= 1; newRemaining -= 1
                    default: break
                    }
                    guard marker == "-" || marker == "+" || marker == " " else { break }
                }
                body.append(lines[index])
                index += 1
            }
            guard oldRemaining == 0, newRemaining == 0,
                  fileHeader.contains(where: { $0.hasPrefix("--- ") }),
                  fileHeader.contains(where: { $0.hasPrefix("+++ ") }) else { continue }
            hunks.append(GitDiffHunk(
                oldStart: header.oldStart, oldCount: header.oldCount,
                newStart: header.newStart, newCount: header.newCount,
                header: line, lines: body, fileHeader: fileHeader
            ))
        }
        return hunks
    }

    public static func parseUnifiedZeroDiff(_ output: String) -> [Int: GitLineStatus] {
        var result: [Int: GitLineStatus] = [:]

        for rawLine in output.split(whereSeparator: \.isNewline) {
            guard rawLine.hasPrefix("@@ -") else { continue }
            guard let header = parseHunkHeader(rawLine) else { continue }

            let oldCount = header.oldCount
            let newStart = header.newStart
            let newCount = header.newCount

            // Unified-0 hunk headers use 1-based line numbers; convert to 0-based indices.
            if oldCount == 0 && newCount > 0 {
                let startLine = max(0, newStart - 1)
                for line in startLine..<(startLine + newCount) {
                    result[line] = .added
                }
            } else if oldCount > 0 && newCount == 0 {
                if newStart == 0 {
                    result[0] = .deletedAbove
                } else {
                    result[newStart - 1] = .deletedBelow
                }
            } else if oldCount > 0 && newCount > 0 {
                let startLine = max(0, newStart - 1)
                let modifiedCount = min(oldCount, newCount)
                for line in startLine..<(startLine + modifiedCount) {
                    result[line] = .modified
                }
                if newCount > oldCount {
                    for line in (startLine + oldCount)..<(startLine + newCount) {
                        result[line] = .added
                    }
                }
            }
        }

        return result
    }

    public static func parsePorcelainStatus(
        _ output: String,
        workspaceRoot: URL,
        repositoryRoot: URL
    ) -> GitRepositoryStatus {
        let records = output.split(separator: "\0", omittingEmptySubsequences: false)
        let subpathPrefix = workspaceSubpathPrefix(
            workspaceRoot: workspaceRoot,
            repositoryRoot: repositoryRoot
        )

        var branchName: String?
        var fileStatuses: [String: GitFileStatus] = [:]

        var index = 0
        while index < records.count {
            let record = records[index]
            index += 1

            guard !record.isEmpty else { continue }

            if record.hasPrefix("## ") {
                branchName = parseBranchHeader(record.dropFirst(3))
                continue
            }

            let utf8 = record.utf8
            guard utf8.count >= 4 else { continue }

            let xIndex = utf8.startIndex
            let yIndex = utf8.index(after: xIndex)
            let spaceIndex = utf8.index(after: yIndex)
            let pathStartIndex = utf8.index(after: spaceIndex)

            let x = utf8[xIndex]
            let y = utf8[yIndex]
            guard utf8[spaceIndex] == UInt8(ascii: " ") else { continue }

            // In `git status --porcelain=v1 -z`, rename/copy records are followed by
            // an extra NUL-terminated source path token that must be consumed.
            let isRenameOrCopy = x == UInt8(ascii: "R")
                || y == UInt8(ascii: "R")
                || x == UInt8(ascii: "C")
                || y == UInt8(ascii: "C")
            if isRenameOrCopy && index < records.count {
                index += 1
            }

            guard let status = classifyPorcelainStatus(x: x, y: y) else {
                continue
            }

            let repoRelativePath = String(record[pathStartIndex...])
            guard let workspaceRelativePath = mapToWorkspaceRelative(
                repoRelativePath: repoRelativePath,
                subpathPrefix: subpathPrefix
            ) else {
                continue
            }

            fileStatuses[workspaceRelativePath] = status
        }

        return GitRepositoryStatus(
            repositoryRoot: repositoryRoot,
            branchName: branchName,
            fileStatuses: fileStatuses
        )
    }

    private struct HunkHeader {
        let oldStart: Int
        let oldCount: Int
        let newStart: Int
        let newCount: Int
    }

    private static func parseHunkHeader(_ line: Substring) -> HunkHeader? {
        guard line.hasPrefix("@@ -") else { return nil }
        let afterPrefix = line.dropFirst(4)
        guard let closingRange = afterPrefix.range(of: " @@") else { return nil }

        let rangesPart = afterPrefix[..<closingRange.lowerBound]
        let parts = rangesPart.split(separator: " ")
        guard parts.count == 2, parts[1].hasPrefix("+") else { return nil }

        guard let oldRange = parseRangeToken(parts[0]),
            let newRange = parseRangeToken(parts[1].dropFirst())
        else {
            return nil
        }

        return HunkHeader(
            oldStart: oldRange.start,
            oldCount: oldRange.count,
            newStart: newRange.start,
            newCount: newRange.count
        )
    }

    private static func parseRangeToken(_ token: Substring) -> (start: Int, count: Int)? {
        if let comma = token.firstIndex(of: ",") {
            guard let start = Int(token[..<comma]),
                let count = Int(token[token.index(after: comma)...])
            else {
                return nil
            }
            return (start, count)
        }
        guard let start = Int(token) else { return nil }
        return (start, 1)
    }

    private static func parseBranchHeader(_ header: Substring) -> String? {
        var text = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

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

        return text.isEmpty ? nil : text
    }

    private static func classifyPorcelainStatus(x: UInt8, y: UInt8) -> GitFileStatus? {
        let u = UInt8(ascii: "U")
        let a = UInt8(ascii: "A")
        let d = UInt8(ascii: "D")
        let r = UInt8(ascii: "R")
        let c = UInt8(ascii: "C")
        let m = UInt8(ascii: "M")
        let t = UInt8(ascii: "T")
        let q = UInt8(ascii: "?")
        let bang = UInt8(ascii: "!")

        if x == bang && y == bang {
            return nil
        }
        if x == q && y == q {
            return .untracked
        }
        if x == u || y == u || (x == a && y == a) || (x == d && y == d) {
            return .conflicted
        }
        if x == r || y == r {
            return .renamed
        }
        if x == c || y == c {
            return .copied
        }
        if x == d || y == d {
            return .deleted
        }
        if x == a || y == a {
            return .added
        }
        if x == m || y == m || x == t || y == t {
            return .modified
        }
        return nil
    }

    private static func workspaceSubpathPrefix(
        workspaceRoot: URL,
        repositoryRoot: URL
    ) -> String? {
        let workspacePath = normalizedDirectoryPath(workspaceRoot)
        let repoPath = normalizedDirectoryPath(repositoryRoot)

        if workspacePath == repoPath {
            return ""
        }

        let repoPrefix = repoPath == "/" ? "/" : repoPath + "/"
        guard workspacePath.hasPrefix(repoPrefix) else {
            return nil
        }

        let relative = String(workspacePath.dropFirst(repoPrefix.count))
        return relative.isEmpty ? "" : relative + "/"
    }

    private static func mapToWorkspaceRelative(
        repoRelativePath: String,
        subpathPrefix: String?
    ) -> String? {
        guard let subpathPrefix else { return nil }
        if subpathPrefix.isEmpty {
            return repoRelativePath
        }
        guard repoRelativePath.hasPrefix(subpathPrefix) else {
            return nil
        }
        let stripped = String(repoRelativePath.dropFirst(subpathPrefix.count))
        return stripped.isEmpty ? nil : stripped
    }

    private static func normalizedDirectoryPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        if path.count > 1 && path.hasSuffix("/") {
            return String(path.dropLast())
        }
        return path
    }
}
