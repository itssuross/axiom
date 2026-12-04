import AxiomCore
import AxiomRender
import Foundation

public enum EditorControllerError: Error, Sendable, Equatable {
    case noFileURL
}

@MainActor
public final class EditorController {
    public var document: TextDocument
    public private(set) var fileURL: URL?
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
    }

    public static func loadDefaultConfig(from url: URL = AxiomConfig.defaultConfigURL) -> AxiomConfig {
        guard FileManager.default.fileExists(atPath: url.path),
            let source = try? String(contentsOf: url, encoding: .utf8),
            let parsed = try? AxiomConfig.load(fromTOML: source)
        else {
            return .default
        }
        return parsed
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
        fileURL = url
        do {
            try save()
        } catch {
            fileURL = previousURL
            throw error
        }
    }

    public func newUntitled() {
        document = TextDocument(
            tabWidth: config.tabWidth,
            insertSpaces: config.insertSpaces,
            autoIndent: config.autoIndent
        )
        fileURL = nil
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
