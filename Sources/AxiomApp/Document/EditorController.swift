import AxiomCore
import AxiomRender
import AxiomSyntax
import Foundation

public enum EditorControllerError: Error, Sendable, Equatable {
    case noFileURL
}

@MainActor
public final class EditorController {
    public var document: TextDocument
    public private(set) var fileURL: URL?
    public private(set) var language: SyntaxLanguage
    public var config: AxiomConfig
    public var theme: EditorTheme
    public var onStateChanged: (() -> Void)?

    public init(config: AxiomConfig = EditorController.loadDefaultConfig()) {
        self.config = config
        self.document = TextDocument(
            tabWidth: config.tabWidth,
            insertSpaces: config.insertSpaces,
            autoIndent: config.autoIndent
        )
        self.theme = EditorTheme.named(config.theme)
        self.fileURL = nil
        self.language = .plainText
    }

    public static func loadConfigIfValid(from url: URL = AxiomConfig.defaultConfigURL) -> AxiomConfig? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .default
        }
        guard let source = try? String(contentsOf: url, encoding: .utf8),
            let parsed = try? AxiomConfig.load(fromTOML: source)
        else {
            return nil
        }
        return parsed
    }

    public static func loadDefaultConfig(from url: URL = AxiomConfig.defaultConfigURL) -> AxiomConfig {
        loadConfigIfValid(from: url) ?? .default
    }

    public var displayTitle: String {
        fileURL?.lastPathComponent ?? "Untitled"
    }

    public func open(url: URL) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        document = TextDocument(
            text: text,
            tabWidth: config.tabWidth,
            insertSpaces: config.insertSpaces,
            autoIndent: config.autoIndent
        )
        fileURL = url
        language = SyntaxLanguage.detect(fileName: url.lastPathComponent)
        notifyStateChanged()
    }

    public func save() throws {
        guard let url = fileURL else {
            throw EditorControllerError.noFileURL
        }
        let data = Data(document.rope.toString().utf8)
        try data.write(to: url, options: .atomic)
        document.markSaved()
        notifyStateChanged()
    }

    public func saveAs(url: URL) throws {
        let previousURL = fileURL
        let previousLanguage = language
        fileURL = url
        language = SyntaxLanguage.detect(fileName: url.lastPathComponent)
        do {
            try save()
        } catch {
            fileURL = previousURL
            language = previousLanguage
            throw error
        }
    }

    public func updateFileURL(_ url: URL) {
        fileURL = url.standardizedFileURL
        language = SyntaxLanguage.detect(fileName: url.lastPathComponent)
        notifyStateChanged()
    }

    public func newUntitled() {
        document = TextDocument(
            tabWidth: config.tabWidth,
            insertSpaces: config.insertSpaces,
            autoIndent: config.autoIndent
        )
        fileURL = nil
        language = .plainText
        notifyStateChanged()
    }

    public func toggleTheme() {
        theme = theme.isDark ? .axiomLight : .axiomDark
        config.theme = theme.name
        notifyStateChanged()
    }

    public func notifyStateChanged() {
        onStateChanged?()
    }
}
