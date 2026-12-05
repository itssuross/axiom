import Foundation

public enum WorkspaceSessionMode: String, Sendable, Equatable, Codable {
    case auto
    case always
    case never
}

public struct AxiomConfig: Sendable, Equatable {
    public var fontFamily: String
    public var fontSize: Double
    public var lineHeightMultiplier: Double
    public var tabWidth: Int
    public var insertSpaces: Bool
    public var autoIndent: Bool
    public var autoCloseBrackets: Bool
    public var showLineNumbers: Bool
    public var highlightCurrentLine: Bool
    public var theme: String
    public var lspServers: [String: [String]]
    public var terminalShell: String?
    public var terminalFontSize: Double?
    public var restoreSession: WorkspaceSessionMode

    public static let `default` = AxiomConfig()

    public static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/axiom/config.toml")
    }

    public init(
        fontFamily: String = "SF Mono",
        fontSize: Double = 13.0,
        lineHeightMultiplier: Double = 1.35,
        tabWidth: Int = 4,
        insertSpaces: Bool = true,
        autoIndent: Bool = true,
        autoCloseBrackets: Bool = true,
        showLineNumbers: Bool = true,
        highlightCurrentLine: Bool = true,
        theme: String = "axiom-dark",
        lspServers: [String: [String]] = [:],
        terminalShell: String? = nil,
        terminalFontSize: Double? = nil,
        restoreSession: WorkspaceSessionMode = .auto
    ) {
        self.fontFamily = fontFamily
        self.fontSize = Self.clamp(fontSize, to: 8.0...72.0)
        self.lineHeightMultiplier = Self.clamp(lineHeightMultiplier, to: 1.0...3.0)
        self.tabWidth = Self.clamp(tabWidth, to: 1...16)
        self.insertSpaces = insertSpaces
        self.autoIndent = autoIndent
        self.autoCloseBrackets = autoCloseBrackets
        self.showLineNumbers = showLineNumbers
        self.highlightCurrentLine = highlightCurrentLine
        self.theme = theme
        self.lspServers = lspServers
        self.terminalShell = terminalShell
        self.terminalFontSize = terminalFontSize.map { Self.clamp($0, to: 8.0...48.0) }
        self.restoreSession = restoreSession
    }

    public static func load(fromTOML source: String) throws -> AxiomConfig {
        let root = try TOMLParser.parse(source)
        var config = AxiomConfig.default

        if let appearance = root["appearance"]?.tableValue {
            if let value = appearance["font_family"]?.stringValue {
                config.fontFamily = value
            }
            if let value = numericDouble(appearance["font_size"]) {
                config.fontSize = clamp(value, to: 8.0...72.0)
            }
            if let value = numericDouble(appearance["line_height_multiplier"]) {
                config.lineHeightMultiplier = clamp(value, to: 1.0...3.0)
            }
            if let value = appearance["theme"]?.stringValue {
                config.theme = value
            }
        }

        if let editor = root["editor"]?.tableValue {
            if let value = editor["tab_width"]?.intValue {
                config.tabWidth = clamp(Int(value), to: 1...16)
            }
            if let value = editor["insert_spaces"]?.boolValue {
                config.insertSpaces = value
            }
            if let value = editor["auto_indent"]?.boolValue {
                config.autoIndent = value
            }
            if let value = editor["auto_close_brackets"]?.boolValue {
                config.autoCloseBrackets = value
            }
            if let value = editor["show_line_numbers"]?.boolValue {
                config.showLineNumbers = value
            }
            if let value = editor["highlight_current_line"]?.boolValue {
                config.highlightCurrentLine = value
            }
        }

        if let lsp = root["lsp"]?.tableValue {
            var servers: [String: [String]] = [:]
            for (rawKey, rawValue) in lsp {
                let key = rawKey.lowercased()
                if let single = rawValue.stringValue {
                    if !single.isEmpty {
                        servers[key] = [single]
                    }
                } else if let array = rawValue.arrayValue {
                    let command = array.compactMap(\.stringValue)
                    if command.count == array.count, let first = command.first, !first.isEmpty {
                        servers[key] = command
                    }
                }
            }
            config.lspServers = servers
        }

        if let terminal = root["terminal"]?.tableValue {
            if let value = terminal["shell"]?.stringValue, !value.isEmpty {
                config.terminalShell = value
            }
            if let value = numericDouble(terminal["font_size"]) {
                config.terminalFontSize = clamp(value, to: 8.0...48.0)
            }
        }

        if let workspace = root["workspace"]?.tableValue,
           let rawMode = workspace["restore_session"]
        {
            if let boolValue = rawMode.boolValue {
                config.restoreSession = boolValue ? .always : .never
            } else if let stringValue = rawMode.stringValue,
                      let mode = WorkspaceSessionMode(rawValue: stringValue.lowercased())
            {
                config.restoreSession = mode
            }
        }

        return config
    }

    private static func numericDouble(_ value: TOMLValue?) -> Double? {
        guard let value else { return nil }
        if let double = value.doubleValue {
            return double
        }
        if let int = value.intValue {
            return Double(int)
        }
        return nil
    }

    private static func clamp<T: Comparable>(_ value: T, to range: ClosedRange<T>) -> T {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
