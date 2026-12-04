import AxiomCore
import AxiomSyntax
import Foundation

public struct LSPServerSpec: Sendable, Equatable {
    public let language: SyntaxLanguage
    public let executableURL: URL
    public let arguments: [String]

    public init(language: SyntaxLanguage, executableURL: URL, arguments: [String] = []) {
        self.language = language
        self.executableURL = executableURL
        self.arguments = arguments
    }
}

public struct LSPServerDiscovery: Sendable {
    public static func discover(
        for language: SyntaxLanguage,
        config: AxiomConfig = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> LSPServerSpec? {
        if let configured = configuredCommand(for: language, in: config) {
            guard let executable = configured.first,
                  let executableURL = resolveExecutable(executable, environment: environment)
            else {
                return nil
            }
            return LSPServerSpec(
                language: language,
                executableURL: executableURL,
                arguments: Array(configured.dropFirst())
            )
        }

        switch language {
        case .swift:
            if let url = findViaXcrun("sourcekit-lsp", environment: environment)
                ?? findInPATH("sourcekit-lsp", environment: environment)
            {
                return LSPServerSpec(language: language, executableURL: url)
            }
            return nil

        case .rust:
            if let url = findInPATH("rust-analyzer", environment: environment)
                ?? findCargoRustAnalyzer(environment: environment)
            {
                return LSPServerSpec(language: language, executableURL: url)
            }
            return nil

        case .c, .cpp:
            if let url = findViaXcrun("clangd", environment: environment)
                ?? findInPATH("clangd", environment: environment)
            {
                return LSPServerSpec(language: language, executableURL: url)
            }
            return nil

        case .arm64Assembly, .toml, .json, .markdown, .plainText:
            return nil
        }
    }

    private static func configuredCommand(
        for language: SyntaxLanguage,
        in config: AxiomConfig
    ) -> [String]? {
        let primaryKey = language.rawValue.lowercased()
        if let command = config.lspServers[primaryKey] {
            return command
        }
        if language == .cpp, let command = config.lspServers["c++"] {
            return command
        }
        return nil
    }

    private static func resolveExecutable(
        _ executable: String,
        environment: [String: String]
    ) -> URL? {
        guard !executable.isEmpty else { return nil }
        let expanded = expandTilde(executable, environment: environment)
        if expanded.contains("/") {
            guard isExecutableRegularFile(atPath: expanded) else { return nil }
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return findInPATH(expanded, environment: environment)
    }

    private static func findInPATH(
        _ name: String,
        environment: [String: String]
    ) -> URL? {
        guard let pathEnv = environment["PATH"], !pathEnv.isEmpty else {
            return nil
        }
        for directory in pathEnv.split(separator: ":", omittingEmptySubsequences: true) {
            let candidate = URL(fileURLWithPath: String(directory))
                .appendingPathComponent(name)
                .standardizedFileURL
            if isExecutableRegularFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private static func findCargoRustAnalyzer(environment: [String: String]) -> URL? {
        let home = homeDirectoryPath(environment: environment)
        let candidate = URL(fileURLWithPath: home)
            .appendingPathComponent(".cargo/bin/rust-analyzer")
            .standardizedFileURL
        guard isExecutableRegularFile(atPath: candidate.path) else {
            return nil
        }
        return candidate
    }

    private static func findViaXcrun(
        _ tool: String,
        environment: [String: String]
    ) -> URL? {
        let xcrunPath = "/usr/bin/xcrun"
        guard isExecutableRegularFile(atPath: xcrunPath) else {
            return nil
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: xcrunPath)
        process.arguments = ["--find", tool]
        process.environment = environment

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return nil
        }

        let outputData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0,
              let rawPath = String(data: outputData, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty,
              isExecutableRegularFile(atPath: rawPath)
        else {
            return nil
        }
        return URL(fileURLWithPath: rawPath).standardizedFileURL
    }

    private static func expandTilde(_ path: String, environment: [String: String]) -> String {
        if path == "~" {
            return homeDirectoryPath(environment: environment)
        }
        if path.hasPrefix("~/") {
            return homeDirectoryPath(environment: environment) + String(path.dropFirst())
        }
        return path
    }

    private static func homeDirectoryPath(environment: [String: String]) -> String {
        if let envHome = environment["HOME"], !envHome.isEmpty {
            return envHome
        }
        return FileManager.default.homeDirectoryForCurrentUser.path
    }

    private static func isExecutableRegularFile(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else {
            return false
        }
        return FileManager.default.isExecutableFile(atPath: path)
    }
}
