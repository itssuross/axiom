import Foundation

public enum WorkspaceTaskKind: String, Sendable, Equatable {
    case build
    case test
}

public struct ResolvedWorkspaceTask: Sendable, Equatable {
    public let kind: WorkspaceTaskKind
    public let command: String
    public let sourceDescription: String

    public init(kind: WorkspaceTaskKind, command: String, sourceDescription: String) {
        self.kind = kind
        self.command = command
        self.sourceDescription = sourceDescription
    }
}

public struct FileLineLocation: Sendable, Equatable {
    public let path: String
    public let line: Int
    public let column: Int?

    public init(path: String, line: Int, column: Int? = nil) {
        self.path = path
        self.line = line
        self.column = column
    }
}

public enum WorkspaceTaskResolver: Sendable {
    public static func resolveTask(
        _ kind: WorkspaceTaskKind,
        config: AxiomConfig,
        workspaceRoot: URL?
    ) -> ResolvedWorkspaceTask? {
        let configuredCommand: String?
        switch kind {
        case .build:
            configuredCommand = config.buildCommand
        case .test:
            configuredCommand = config.testCommand
        }

        if let configuredCommand {
            let trimmed = configuredCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return ResolvedWorkspaceTask(
                    kind: kind,
                    command: trimmed,
                    sourceDescription: "config.toml"
                )
            }
        }

        guard let workspaceRoot else { return nil }
        let fileManager = FileManager.default

        let candidates: [(marker: String, build: String, test: String)] = [
            ("Package.swift", "swift build", "swift test"),
            ("Cargo.toml", "cargo build", "cargo test"),
            ("Makefile", "make", "make test"),
            ("makefile", "make", "make test"),
            ("package.json", "npm run build", "npm test"),
        ]

        for candidate in candidates {
            let markerPath = workspaceRoot.appending(path: candidate.marker).path
            if fileManager.fileExists(atPath: markerPath) {
                let command = kind == .build ? candidate.build : candidate.test
                return ResolvedWorkspaceTask(
                    kind: kind,
                    command: command,
                    sourceDescription: candidate.marker
                )
            }
        }

        return nil
    }

    // Matches `path:line` or `path:line:column` in compiler/test output while skipping URLs and timestamps.
    public static func extractFileLineLocation(from lineText: String) -> FileLineLocation? {
        let pattern = #"(?:^|[\s(\[<"'`,;])(/(?!/)[^:\r\n(\[<>\"'`,;?*=]+|[^\s:(\[<>\"'`,;?*=]+):([1-9][0-9]*)(?::([1-9][0-9]*))?(?=$|[\s:)\]>\"'`,;])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }

        let nsText = lineText as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = regex.matches(in: lineText, options: [], range: fullRange)

        for match in matches {
            guard match.numberOfRanges >= 3 else { continue }
            let pathRange = match.range(at: 1)
            let lineRange = match.range(at: 2)
            guard pathRange.location != NSNotFound, lineRange.location != NSNotFound else {
                continue
            }

            let path = nsText.substring(with: pathRange)
            guard isLikelyFilePath(path),
                  let line = Int(nsText.substring(with: lineRange)),
                  line >= 1
            else {
                continue
            }

            var column: Int?
            if match.numberOfRanges >= 4 {
                let columnRange = match.range(at: 3)
                if columnRange.location != NSNotFound,
                   let parsedColumn = Int(nsText.substring(with: columnRange)),
                   parsedColumn >= 1
                {
                    column = parsedColumn
                }
            }

            return FileLineLocation(path: path, line: line, column: column)
        }

        return nil
    }

    private static func isLikelyFilePath(_ candidate: String) -> Bool {
        guard !candidate.isEmpty else { return false }
        if candidate.contains("://") || candidate.hasPrefix("//") {
            return false
        }
        if candidate.contains("/") {
            return !candidate.hasSuffix("/")
        }
        if let dotIndex = candidate.lastIndex(of: ".") {
            let hasStem = dotIndex > candidate.startIndex
            let hasExtension = candidate.index(after: dotIndex) < candidate.endIndex
            return hasStem && hasExtension
        }
        return false
    }
}
