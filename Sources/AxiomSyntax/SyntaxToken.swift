public enum SyntaxLanguage: String, Sendable, Equatable, CaseIterable {
    case swift
    case rust
    case c
    case cpp
    case arm64Assembly
    case toml
    case json
    case markdown
    case plainText

    public static func detect(fileName: String) -> SyntaxLanguage {
        let baseName: Substring
        if let slashIndex = fileName.lastIndex(of: "/") {
            baseName = fileName[fileName.index(after: slashIndex)...]
        } else {
            baseName = fileName[...]
        }

        guard let dotIndex = baseName.lastIndex(of: "."), dotIndex != baseName.startIndex else {
            return .plainText
        }

        let ext = baseName[baseName.index(after: dotIndex)...].lowercased()
        switch ext {
        case "swift":
            return .swift
        case "rs":
            return .rust
        case "c", "h":
            return .c
        case "cpp", "cc", "cxx", "hpp", "hh":
            return .cpp
        case "s", "asm":
            return .arm64Assembly
        case "toml":
            return .toml
        case "json":
            return .json
        case "md", "markdown":
            return .markdown
        default:
            return .plainText
        }
    }

    public var lineCommentPrefix: String? {
        switch self {
        case .swift, .rust, .c, .cpp, .arm64Assembly:
            return "//"
        case .toml:
            return "#"
        case .json, .markdown, .plainText:
            return nil
        }
    }

    // Rust lifetimes ('a, 'static) and assembly syntax use unmatched single quotes.
    public var autoClosesSingleQuote: Bool {
        switch self {
        case .rust, .arm64Assembly:
            return false
        case .swift, .c, .cpp, .toml, .json, .markdown, .plainText:
            return true
        }
    }
}

public enum SyntaxTokenKind: Sendable, Equatable, Hashable {
    case plain
    case keyword
    case type
    case function
    case string
    case number
    case comment
    case preprocessor
    case `operator`
    case attribute
    case register
    case instruction
    case label
}

public struct SyntaxToken: Sendable, Equatable {
    public let byteRange: Range<Int>
    public let kind: SyntaxTokenKind

    public init(byteRange: Range<Int>, kind: SyntaxTokenKind) {
        self.byteRange = byteRange
        self.kind = kind
    }
}

public struct LineLexerState: Sendable, Equatable, Hashable {
    public var blockCommentDepth: Int
    public var continuesLineComment: Bool
    public var inMultilineString: Bool
    public var delimiterTag: UInt8
    public var rawHashCount: UInt8
    public var rawDelimiter: String

    public init(
        blockCommentDepth: Int = 0,
        inMultilineString: Bool = false,
        delimiterTag: UInt8 = 0,
        rawHashCount: UInt8 = 0,
        rawDelimiter: String = "",
        continuesLineComment: Bool = false
    ) {
        self.blockCommentDepth = blockCommentDepth
        self.continuesLineComment = continuesLineComment
        self.inMultilineString = inMultilineString
        self.delimiterTag = delimiterTag
        self.rawHashCount = rawHashCount
        self.rawDelimiter = rawDelimiter
    }

    public static let initial = LineLexerState()
}
