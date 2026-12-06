import Foundation

public struct LSPPosition: Sendable, Equatable, Hashable, Codable {
    public let line: Int
    public let character: Int

    public init(line: Int, character: Int) {
        self.line = line
        self.character = character
    }
}

public struct LSPRange: Sendable, Equatable, Hashable, Codable {
    public let start: LSPPosition
    public let end: LSPPosition

    public init(start: LSPPosition, end: LSPPosition) {
        self.start = start
        self.end = end
    }
}

public struct LSPLocation: Sendable, Equatable, Hashable, Codable {
    public let uri: String
    public let range: LSPRange

    public init(uri: String, range: LSPRange) {
        self.uri = uri
        self.range = range
    }
}

public enum LSPDiagnosticSeverity: Int, Sendable, Equatable, Hashable, Codable {
    case error = 1
    case warning = 2
    case information = 3
    case hint = 4
}

public struct LSPDiagnostic: Sendable, Equatable, Codable {
    public let range: LSPRange
    public let severity: LSPDiagnosticSeverity?
    public let code: JSONValue?
    public let source: String?
    public let message: String

    public init(
        range: LSPRange,
        severity: LSPDiagnosticSeverity? = nil,
        code: JSONValue? = nil,
        source: String? = nil,
        message: String
    ) {
        self.range = range
        self.severity = severity
        self.code = code
        self.source = source
        self.message = message
    }
}

public struct PublishDiagnosticsParams: Sendable, Equatable, Codable {
    public let uri: String
    public let version: Int?
    public let diagnostics: [LSPDiagnostic]

    public init(uri: String, version: Int? = nil, diagnostics: [LSPDiagnostic]) {
        self.uri = uri
        self.version = version
        self.diagnostics = diagnostics
    }
}

public enum LSPCompletionItemKind: Int, Sendable, Equatable, Hashable, Codable {
    case text = 1
    case method = 2
    case function = 3
    case constructor = 4
    case field = 5
    case variable = 6
    case `class` = 7
    case interface = 8
    case module = 9
    case property = 10
    case unit = 11
    case value = 12
    case `enum` = 13
    case keyword = 14
    case snippet = 15
    case color = 16
    case file = 17
    case reference = 18
    case folder = 19
    case enumMember = 20
    case constant = 21
    case `struct` = 22
    case event = 23
    case `operator` = 24
    case typeParameter = 25
}

public struct LSPCompletionItem: Sendable, Equatable, Codable {
    public let label: String
    public let kind: LSPCompletionItemKind?
    public let detail: String?
    public let insertText: String?
    public let filterText: String?
    public let sortText: String?

    public init(
        label: String,
        kind: LSPCompletionItemKind? = nil,
        detail: String? = nil,
        insertText: String? = nil,
        filterText: String? = nil,
        sortText: String? = nil
    ) {
        self.label = label
        self.kind = kind
        self.detail = detail
        self.insertText = insertText
        self.filterText = filterText
        self.sortText = sortText
    }
}

public struct LSPCompletionList: Sendable, Equatable, Codable {
    public let isIncomplete: Bool
    public let items: [LSPCompletionItem]

    public init(isIncomplete: Bool, items: [LSPCompletionItem]) {
        self.isIncomplete = isIncomplete
        self.items = items
    }
}

public struct LSPMarkupContent: Sendable, Equatable, Codable {
    public let kind: String
    public let value: String

    public init(kind: String, value: String) {
        self.kind = kind
        self.value = value
    }
}

public struct LSPHover: Sendable, Equatable, Codable {
    public let contents: LSPMarkupContent
    public let range: LSPRange?

    public init(contents: LSPMarkupContent, range: LSPRange? = nil) {
        self.contents = contents
        self.range = range
    }

    private enum CodingKeys: String, CodingKey {
        case contents
        case range
    }

    private struct MarkedStringObject: Decodable {
        let language: String
        let value: String
    }

    private enum MarkedStringElement: Decodable {
        case text(String)
        case code(MarkedStringObject)

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                self = .text(text)
            } else {
                self = .code(try container.decode(MarkedStringObject.self))
            }
        }

        var markdown: String {
            switch self {
            case .text(let value):
                return value
            case .code(let block):
                return "```\(block.language)\n\(block.value)\n```"
            }
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.range = try container.decodeIfPresent(LSPRange.self, forKey: .range)

        if let markup = try? container.decode(LSPMarkupContent.self, forKey: .contents) {
            self.contents = markup
        } else if let plain = try? container.decode(String.self, forKey: .contents) {
            self.contents = LSPMarkupContent(kind: "markdown", value: plain)
        } else if let code = try? container.decode(MarkedStringObject.self, forKey: .contents) {
            self.contents = LSPMarkupContent(
                kind: "markdown",
                value: "```\(code.language)\n\(code.value)\n```"
            )
        } else if let array = try? container.decode([MarkedStringElement].self, forKey: .contents) {
            let joined = array.map(\.markdown).filter { !$0.isEmpty }.joined(separator: "\n\n")
            self.contents = LSPMarkupContent(kind: "markdown", value: joined)
        } else {
            throw DecodingError.typeMismatch(
                LSPMarkupContent.self,
                DecodingError.Context(
                    codingPath: container.codingPath + [CodingKeys.contents],
                    debugDescription: "Unsupported LSP hover contents format"
                )
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(contents, forKey: .contents)
        try container.encodeIfPresent(range, forKey: .range)
    }
}

public enum LSPTextDocumentSyncKind: Int, Sendable, Equatable, Hashable, Codable {
    case none = 0
    case full = 1
    case incremental = 2
}

public struct LSPCompletionOptions: Sendable, Equatable, Codable {
    public let triggerCharacters: [String]?
    public let resolveProvider: Bool?

    public init(triggerCharacters: [String]? = nil, resolveProvider: Bool? = nil) {
        self.triggerCharacters = triggerCharacters
        self.resolveProvider = resolveProvider
    }
}

public struct LSPSignatureHelp: Sendable, Equatable, Codable {
    public let signatures: [LSPSignatureInformation]
    public let activeSignature: Int?
    public let activeParameter: Int?
}

public struct LSPSignatureInformation: Sendable, Equatable, Codable {
    public let label: String
    public let documentation: JSONValue?
    public let parameters: [LSPParameterInformation]?
    public let activeParameter: Int?
}

public struct LSPParameterInformation: Sendable, Equatable, Codable {
    public let label: Label
    public let documentation: JSONValue?

    public enum Label: Sendable, Equatable, Codable {
        case text(String)
        case offsets(Int, Int)

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) {
                self = .text(string)
                return
            }
            let offsets = try container.decode([Int].self)
            guard offsets.count == 2, offsets[0] >= 0, offsets[1] >= offsets[0] else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid parameter offsets")
            }
            self = .offsets(offsets[0], offsets[1])
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .text(let text): try container.encode(text)
            case .offsets(let start, let end): try container.encode([start, end])
            }
        }
    }
}

public enum LSPInlayHintKind: Int, Sendable, Equatable, Codable {
    case type = 1
    case parameter = 2
}

public struct LSPInlayHint: Sendable, Equatable, Decodable {
    public let position: LSPPosition
    public let label: String
    public let kind: LSPInlayHintKind?
    public let paddingLeft: Bool
    public let paddingRight: Bool

    private enum CodingKeys: String, CodingKey {
        case position, label, kind, paddingLeft, paddingRight
    }

    private struct LabelPart: Decodable {
        let value: String
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        position = try container.decode(LSPPosition.self, forKey: .position)
        if let text = try? container.decode(String.self, forKey: .label) {
            label = text
        } else {
            label = try container.decode([LabelPart].self, forKey: .label).map(\.value).joined()
        }
        kind = try? container.decode(LSPInlayHintKind.self, forKey: .kind)
        paddingLeft = try container.decodeIfPresent(Bool.self, forKey: .paddingLeft) ?? false
        paddingRight = try container.decodeIfPresent(Bool.self, forKey: .paddingRight) ?? false
    }
}

public struct LSPSignatureHelpOptions: Sendable, Equatable, Codable {
    public let triggerCharacters: [String]?
    public let retriggerCharacters: [String]?
}

public struct LSPSemanticTokensOptions: Sendable, Equatable, Codable {
    public struct Legend: Sendable, Equatable, Codable {
        public let tokenTypes: [String]
        public let tokenModifiers: [String]
    }

    public let legend: Legend
    public let full: JSONValue?
    public let range: JSONValue?

    var supportsFull: Bool { full?.boolValue == true || full?.objectValue != nil }
    var supportsDelta: Bool { full?["delta"]?.boolValue == true }
    var supportsRange: Bool { range?.boolValue == true || range?.objectValue != nil }

    static let tokenTypes = [
        "namespace", "type", "class", "enum", "interface", "struct", "typeParameter", "parameter", "variable",
        "property", "enumMember", "event", "function", "method", "macro", "keyword", "modifier", "comment",
        "string", "number", "regexp", "operator", "decorator",
    ]
    static let tokenModifiers = [
        "declaration", "definition", "readonly", "static", "deprecated", "abstract", "async", "modification",
        "documentation", "defaultLibrary",
    ]
}

public struct LSPServerCapabilities: Sendable, Equatable, Codable {
    public let textDocumentSync: LSPTextDocumentSyncKind?
    private let syncOptions: TextDocumentSyncOptions?

    private var usesLegacyDocumentSync: Bool {
        syncOptions == nil && (textDocumentSync == .full || textDocumentSync == .incremental)
    }

    var synchronizesOpenClose: Bool {
        syncOptions?.openClose ?? usesLegacyDocumentSync
    }

    var synchronizesSave: Bool {
        if usesLegacyDocumentSync { return true }
        return switch syncOptions?.save {
        case .bool(true), .object: true
        default: false
        }
    }

    var includesTextOnSave: Bool {
        syncOptions?.save?["includeText"] == .bool(true)
    }

    public let signatureHelpProvider: LSPSignatureHelpOptions?
    public let inlayHintProvider: Bool
    public let semanticTokensProvider: LSPSemanticTokensOptions?
    public let completionProvider: LSPCompletionOptions?
    public let hoverProvider: Bool
    public let definitionProvider: Bool

    public init(
        textDocumentSync: LSPTextDocumentSyncKind? = nil,
        completionProvider: LSPCompletionOptions? = nil,
        hoverProvider: Bool = false,
        definitionProvider: Bool = false,
        signatureHelpProvider: LSPSignatureHelpOptions? = nil,
        inlayHintProvider: Bool = false,
        semanticTokensProvider: LSPSemanticTokensOptions? = nil
    ) {
        self.textDocumentSync = textDocumentSync
        self.syncOptions = nil
        self.signatureHelpProvider = signatureHelpProvider
        self.inlayHintProvider = inlayHintProvider
        self.semanticTokensProvider = semanticTokensProvider
        self.completionProvider = completionProvider
        self.hoverProvider = hoverProvider
        self.definitionProvider = definitionProvider
    }

    private enum CodingKeys: String, CodingKey {
        case textDocumentSync
        case signatureHelpProvider, inlayHintProvider, semanticTokensProvider
        case completionProvider
        case hoverProvider
        case definitionProvider
    }

    private struct TextDocumentSyncOptions: Sendable, Equatable, Codable {
        let openClose: Bool?
        let change: LSPTextDocumentSyncKind?
        let save: JSONValue?
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        self.syncOptions = try? container.decode(TextDocumentSyncOptions.self, forKey: .textDocumentSync)
        self.textDocumentSync = syncOptions?.change
            ?? (try? container.decode(LSPTextDocumentSyncKind.self, forKey: .textDocumentSync))

        self.signatureHelpProvider = try container.decodeIfPresent(LSPSignatureHelpOptions.self, forKey: .signatureHelpProvider)
        self.inlayHintProvider = Self.decodeProviderFlag(in: container, forKey: .inlayHintProvider)
        self.semanticTokensProvider = try container.decodeIfPresent(LSPSemanticTokensOptions.self, forKey: .semanticTokensProvider)
        self.completionProvider = try container.decodeIfPresent(
            LSPCompletionOptions.self,
            forKey: .completionProvider
        )
        self.hoverProvider = Self.decodeProviderFlag(in: container, forKey: .hoverProvider)
        self.definitionProvider = Self.decodeProviderFlag(in: container, forKey: .definitionProvider)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let syncOptions {
            try container.encode(syncOptions, forKey: .textDocumentSync)
        } else {
            try container.encodeIfPresent(textDocumentSync, forKey: .textDocumentSync)
        }
        try container.encodeIfPresent(signatureHelpProvider, forKey: .signatureHelpProvider)
        try container.encode(inlayHintProvider, forKey: .inlayHintProvider)
        try container.encodeIfPresent(semanticTokensProvider, forKey: .semanticTokensProvider)
        try container.encodeIfPresent(completionProvider, forKey: .completionProvider)
        try container.encode(hoverProvider, forKey: .hoverProvider)
        try container.encode(definitionProvider, forKey: .definitionProvider)
    }

    private static func decodeProviderFlag(
        in container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> Bool {
        guard container.contains(key) else { return false }
        if let flag = try? container.decode(Bool.self, forKey: key) {
            return flag
        }
        if let value = try? container.decode(JSONValue.self, forKey: key), case .object = value {
            return true
        }
        return false
    }
}

public enum LSPURI: Sendable {
    public static func fromFileURL(_ url: URL) -> String {
        guard url.isFileURL else {
            return url.standardizedFileURL.absoluteString
        }
        return URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)
            .standardizedFileURL
            .absoluteString
    }

    public static func toFileURL(_ uri: String) -> URL? {
        guard let url = URL(string: uri), url.isFileURL else {
            return nil
        }
        return URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)
            .standardizedFileURL
    }

    public static func normalize(_ uri: String) -> String {
        guard let fileURL = toFileURL(uri) else {
            return uri
        }
        return fromFileURL(fileURL)
    }
}
