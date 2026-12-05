import Foundation

public enum LSPSymbolKind: Int, Sendable, Equatable, Hashable, Codable {
    case file = 1
    case module = 2
    case namespace = 3
    case package = 4
    case `class` = 5
    case method = 6
    case property = 7
    case field = 8
    case constructor = 9
    case `enum` = 10
    case interface = 11
    case function = 12
    case variable = 13
    case constant = 14
    case string = 15
    case number = 16
    case boolean = 17
    case array = 18
    case object = 19
    case key = 20
    case null = 21
    case enumMember = 22
    case `struct` = 23
    case event = 24
    case `operator` = 25
    case typeParameter = 26

    public var shortBadge: String {
        switch self {
        case .file:
            return "file"
        case .module:
            return "mod"
        case .namespace:
            return "ns"
        case .package:
            return "pkg"
        case .class:
            return "class"
        case .method:
            return "fn"
        case .property:
            return "prop"
        case .field:
            return "field"
        case .constructor:
            return "init"
        case .enum:
            return "enum"
        case .interface:
            return "proto"
        case .function:
            return "fn"
        case .variable:
            return "var"
        case .constant:
            return "const"
        case .string:
            return "str"
        case .number:
            return "num"
        case .boolean:
            return "bool"
        case .array:
            return "arr"
        case .object:
            return "obj"
        case .key:
            return "key"
        case .null:
            return "null"
        case .enumMember:
            return "case"
        case .struct:
            return "struct"
        case .event:
            return "evt"
        case .operator:
            return "op"
        case .typeParameter:
            return "type"
        }
    }
}

public struct LSPDocumentSymbol: Sendable, Equatable, Identifiable {
    public var id: String { "\(name):\(selectionRange.start.line):\(selectionRange.start.character)" }
    public let name: String
    public let detail: String?
    public let kind: LSPSymbolKind
    public let range: LSPRange
    public let selectionRange: LSPRange
    public let containerName: String?
    public let depth: Int

    public init(
        name: String,
        detail: String? = nil,
        kind: LSPSymbolKind,
        range: LSPRange,
        selectionRange: LSPRange,
        containerName: String? = nil,
        depth: Int = 0
    ) {
        self.name = name
        self.detail = detail
        self.kind = kind
        self.range = range
        self.selectionRange = selectionRange
        self.containerName = containerName
        self.depth = depth
    }
}

public struct LSPWorkspaceSymbol: Sendable, Equatable, Identifiable {
    public var id: String { "\(uri):\(name):\(range.start.line):\(range.start.character)" }
    public let name: String
    public let kind: LSPSymbolKind
    public let uri: String
    public let range: LSPRange
    public let containerName: String?

    public init(
        name: String,
        kind: LSPSymbolKind,
        uri: String,
        range: LSPRange,
        containerName: String? = nil
    ) {
        self.name = name
        self.kind = kind
        self.uri = uri
        self.range = range
        self.containerName = containerName
    }
}

public struct LSPTextEdit: Sendable, Equatable, Codable {
    public let range: LSPRange
    public let newText: String

    public init(range: LSPRange, newText: String) {
        self.range = range
        self.newText = newText
    }
}

public struct LSPTextDocumentEdit: Sendable, Equatable {
    public let uri: String
    public let version: Int?
    public let edits: [LSPTextEdit]

    public init(uri: String, version: Int? = nil, edits: [LSPTextEdit]) {
        self.uri = uri
        self.version = version
        self.edits = edits
    }
}

public struct LSPWorkspaceEdit: Sendable, Equatable {
    public let changesByURI: [String: [LSPTextEdit]]
    public let documentChanges: [LSPTextDocumentEdit]

    public init(
        changesByURI: [String: [LSPTextEdit]] = [:],
        documentChanges: [LSPTextDocumentEdit] = []
    ) {
        var merged = changesByURI
        for change in documentChanges {
            merged[change.uri, default: []].append(contentsOf: change.edits)
        }
        self.changesByURI = merged
        self.documentChanges = documentChanges
    }
}

public struct LSPCodeAction: Sendable, Equatable, Identifiable {
    public var id: String { "\(title):\(kind ?? "")" }
    public let title: String
    public let kind: String?
    public let isPreferred: Bool
    public let edit: LSPWorkspaceEdit?
    public let commandIdentifier: String?
    public let commandArgumentsJSON: [String]?

    public init(
        title: String,
        kind: String? = nil,
        isPreferred: Bool = false,
        edit: LSPWorkspaceEdit? = nil,
        commandIdentifier: String? = nil,
        commandArgumentsJSON: [String]? = nil
    ) {
        self.title = title
        self.kind = kind
        self.isPreferred = isPreferred
        self.edit = edit
        self.commandIdentifier = commandIdentifier
        self.commandArgumentsJSON = commandArgumentsJSON
    }
}

extension LSPLocation: Identifiable {
    public var id: String { "\(uri):\(range.start.line):\(range.start.character)" }
}

public struct LSPPrepareRenameResult: Sendable, Equatable {
    public let range: LSPRange
    public let placeholder: String?

    public init(range: LSPRange, placeholder: String? = nil) {
        self.range = range
        self.placeholder = placeholder
    }
}
