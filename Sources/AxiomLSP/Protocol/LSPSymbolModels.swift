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

    public static func enclosingChain(
        for position: LSPPosition,
        in symbols: [LSPDocumentSymbol]
    ) -> [LSPDocumentSymbol] {
        let containing = symbols.enumerated().filter { _, symbol in
            contains(position, in: symbol.range)
        }
        guard !containing.isEmpty else { return [] }

        let sorted = containing.sorted { lhs, rhs in
            if lhs.element.depth != rhs.element.depth {
                return lhs.element.depth < rhs.element.depth
            }
            if lhs.element.range.start != rhs.element.range.start {
                return isPosition(lhs.element.range.start, before: rhs.element.range.start)
            }
            if lhs.element.range.end != rhs.element.range.end {
                return isPosition(rhs.element.range.end, before: lhs.element.range.end)
            }
            return lhs.offset < rhs.offset
        }

        var chain: [LSPDocumentSymbol] = []
        for entry in sorted {
            let symbol = entry.element
            if let last = chain.last {
                if symbol.depth == last.depth {
                    if isRange(symbol.range, strictlyInside: last.range) {
                        chain.append(symbol)
                    } else if isRange(symbol.range, narrowerOrEqualTo: last.range) {
                        chain[chain.count - 1] = symbol
                    }
                } else {
                    chain.append(symbol)
                }
            } else {
                chain.append(symbol)
            }
        }
        return chain
    }

    public static func childSymbols(
        of parent: LSPDocumentSymbol?,
        in symbols: [LSPDocumentSymbol]
    ) -> [LSPDocumentSymbol] {
        guard !symbols.isEmpty else { return [] }

        if let parent {
            let hierarchicalChildren = symbols.filter { candidate in
                candidate != parent
                    && candidate.depth == parent.depth + 1
                    && isRange(candidate.range, insideOrEqualTo: parent.range)
            }
            if !hierarchicalChildren.isEmpty {
                return hierarchicalChildren
            }

            let namedChildren = symbols.filter { candidate in
                candidate != parent
                    && candidate.containerName == parent.name
                    && candidate.depth >= parent.depth
            }
            if !namedChildren.isEmpty {
                return namedChildren
            }

            let nested = symbols.filter { candidate in
                candidate != parent && isRange(candidate.range, strictlyInside: parent.range)
            }
            return filterTopLevelByRange(nested)
        }

        let minDepth = symbols.map(\.depth).min() ?? 0
        let shallow = symbols.filter { $0.depth == minDepth }
        let topLevel = filterTopLevelByRange(shallow)
        return topLevel.isEmpty ? shallow : topLevel
    }

    private static func filterTopLevelByRange(_ candidates: [LSPDocumentSymbol]) -> [LSPDocumentSymbol] {
        guard candidates.count > 1 else { return candidates }
        let ordered = candidates.enumerated().sorted { lhs, rhs in
            if lhs.element.range.start != rhs.element.range.start {
                return isPosition(lhs.element.range.start, before: rhs.element.range.start)
            }
            if lhs.element.range.end != rhs.element.range.end {
                return isPosition(rhs.element.range.end, before: lhs.element.range.end)
            }
            return lhs.offset < rhs.offset
        }

        var kept = [Bool](repeating: false, count: candidates.count)
        var bestEnd: LSPPosition?
        var earliestStartForBestEnd: LSPPosition?

        for (index, symbol) in ordered {
            let range = symbol.range
            let isStrictlyContained: Bool
            if let currentBestEnd = bestEnd, let currentBestStart = earliestStartForBestEnd {
                if isPosition(range.end, before: currentBestEnd) {
                    isStrictlyContained = true
                } else if range.end == currentBestEnd {
                    isStrictlyContained = isPosition(currentBestStart, before: range.start)
                } else {
                    isStrictlyContained = false
                }
            } else {
                isStrictlyContained = false
            }

            if !isStrictlyContained {
                kept[index] = true
            }

            if let currentBestEnd = bestEnd {
                if isPosition(currentBestEnd, before: range.end) {
                    bestEnd = range.end
                    earliestStartForBestEnd = range.start
                }
            } else {
                bestEnd = range.end
                earliestStartForBestEnd = range.start
            }
        }

        var result: [LSPDocumentSymbol] = []
        result.reserveCapacity(candidates.count)
        for (index, symbol) in candidates.enumerated() where kept[index] {
            result.append(symbol)
        }
        return result
    }

    private static func contains(_ position: LSPPosition, in range: LSPRange) -> Bool {
        !isPosition(position, before: range.start) && !isPosition(range.end, before: position)
    }

    private static func isPosition(_ lhs: LSPPosition, before rhs: LSPPosition) -> Bool {
        if lhs.line != rhs.line {
            return lhs.line < rhs.line
        }
        return lhs.character < rhs.character
    }

    private static func isRange(_ inner: LSPRange, insideOrEqualTo outer: LSPRange) -> Bool {
        !isPosition(inner.start, before: outer.start) && !isPosition(outer.end, before: inner.end)
    }

    private static func isRange(_ inner: LSPRange, strictlyInside outer: LSPRange) -> Bool {
        isRange(inner, insideOrEqualTo: outer) && inner != outer
    }

    private static func isRange(_ lhs: LSPRange, narrowerOrEqualTo rhs: LSPRange) -> Bool {
        let lhsLines = lhs.end.line - lhs.start.line
        let rhsLines = rhs.end.line - rhs.start.line
        if lhsLines != rhsLines {
            return lhsLines < rhsLines
        }
        let lhsChars = lhs.end.character - lhs.start.character
        let rhsChars = rhs.end.character - rhs.start.character
        return lhsChars <= rhsChars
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
