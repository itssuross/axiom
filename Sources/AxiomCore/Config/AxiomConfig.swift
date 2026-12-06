import Foundation

public enum WorkspaceSessionMode: String, Sendable, Equatable, Codable {
    case auto
    case always
    case never
}

public enum WordWrapMode: String, Sendable, Equatable, Codable, CaseIterable {
    case off
    case viewport
    case column
}

public enum RenderWhitespaceMode: String, Sendable, Equatable, Codable, CaseIterable {
    case none
    case selection
    case trailing
    case all
}

public struct AxiomConfig: Sendable, Equatable {
    public var fontFamily: String
    public var fontSize: Double
    public var fontLigatures: Bool
    public var syntaxFontStyles: Bool
    public var lineHeightMultiplier: Double
    public var tabWidth: Int
    public var insertSpaces: Bool
    public var autoIndent: Bool
    public var autoCloseBrackets: Bool
    public var showLineNumbers: Bool
    public var showInlayHints: Bool
    public var semanticHighlighting: Bool
    public var showInlineDiagnostics: Bool
    public var highlightCurrentLine: Bool
    public var wordWrap: WordWrapMode
    public var wordWrapColumn: Int
    public var showIndentGuides: Bool
    public var renderWhitespace: RenderWhitespaceMode
    public var rulerColumn: Int?
    public var formatOnSave: Bool
    public var trimTrailingWhitespace: Bool
    public var insertFinalNewline: Bool
    public var theme: String
    public var lightTheme: String
    public var darkTheme: String
    public var lspServers: [String: [String]]
    public var terminalShell: String?
    public var terminalFontSize: Double?
    public var terminalFontFamily: String?
    public var terminalShellArgs: [String]
    public var terminalEnv: [String: String]
    public var restoreSession: WorkspaceSessionMode
    public var buildCommand: String?
    public var testCommand: String?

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
        formatOnSave: Bool = false,
        trimTrailingWhitespace: Bool = false,
        insertFinalNewline: Bool = false,
        theme: String = "axiom-dark",
        lspServers: [String: [String]] = [:],
        terminalShell: String? = nil,
        terminalFontSize: Double? = nil,
        terminalFontFamily: String? = nil,
        terminalShellArgs: [String] = [],
        terminalEnv: [String: String] = [:],
        restoreSession: WorkspaceSessionMode = .auto,
        buildCommand: String? = nil,
        testCommand: String? = nil,
        fontLigatures: Bool = false,
        syntaxFontStyles: Bool = true,
        lightTheme: String = "axiom-light",
        darkTheme: String = "axiom-dark",
        showInlayHints: Bool = true,
        semanticHighlighting: Bool = true,
        showInlineDiagnostics: Bool = true,
        wordWrap: WordWrapMode = .off,
        wordWrapColumn: Int = 80,
        showIndentGuides: Bool = true,
        renderWhitespace: RenderWhitespaceMode = .selection,
        rulerColumn: Int? = nil
    ) {
        self.fontFamily = fontFamily
        self.fontSize = Self.clamp(fontSize, to: 8.0...72.0)
        self.fontLigatures = fontLigatures
        self.syntaxFontStyles = syntaxFontStyles
        self.lineHeightMultiplier = Self.clamp(lineHeightMultiplier, to: 1.0...3.0)
        self.tabWidth = Self.clamp(tabWidth, to: 1...16)
        self.insertSpaces = insertSpaces
        self.autoIndent = autoIndent
        self.autoCloseBrackets = autoCloseBrackets
        self.showLineNumbers = showLineNumbers
        self.showInlayHints = showInlayHints
        self.semanticHighlighting = semanticHighlighting
        self.showInlineDiagnostics = showInlineDiagnostics
        self.highlightCurrentLine = highlightCurrentLine
        self.wordWrap = wordWrap
        self.wordWrapColumn = Self.clamp(wordWrapColumn, to: 1...500)
        self.showIndentGuides = showIndentGuides
        self.renderWhitespace = renderWhitespace
        self.rulerColumn = rulerColumn.map { Self.clamp($0, to: 1...500) }
        self.formatOnSave = formatOnSave
        self.trimTrailingWhitespace = trimTrailingWhitespace
        self.insertFinalNewline = insertFinalNewline
        self.theme = theme
        self.lightTheme = lightTheme
        self.darkTheme = darkTheme
        self.lspServers = lspServers
        self.terminalShell = terminalShell
        self.terminalFontSize = terminalFontSize.map { Self.clamp($0, to: 8.0...48.0) }
        self.terminalFontFamily = terminalFontFamily
        self.terminalShellArgs = terminalShellArgs
        self.terminalEnv = terminalEnv
        self.restoreSession = restoreSession
        self.buildCommand = buildCommand
        self.testCommand = testCommand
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
            if let value = appearance["font_ligatures"]?.boolValue {
                config.fontLigatures = value
            }
            if let value = appearance["syntax_font_styles"]?.boolValue {
                config.syntaxFontStyles = value
            }
            if let value = numericDouble(appearance["line_height_multiplier"]) {
                config.lineHeightMultiplier = clamp(value, to: 1.0...3.0)
            }
            let lightTheme = appearance["light_theme"]?.stringValue
            let darkTheme = appearance["dark_theme"]?.stringValue
            if let lightTheme { config.lightTheme = lightTheme }
            if let darkTheme { config.darkTheme = darkTheme }
            if let explicitTheme = appearance["theme"]?.stringValue {
                config.theme = explicitTheme
            } else if lightTheme != nil || darkTheme != nil {
                config.theme = "auto"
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
            if let value = editor["show_inlay_hints"]?.boolValue {
                config.showInlayHints = value
            }
            if let value = editor["semantic_highlighting"]?.boolValue {
                config.semanticHighlighting = value
            }
            if let value = editor["show_inline_diagnostics"]?.boolValue {
                config.showInlineDiagnostics = value
            }
            if let value = editor["highlight_current_line"]?.boolValue {
                config.highlightCurrentLine = value
            }
            if let rawWrap = editor["word_wrap"] {
                if let boolValue = rawWrap.boolValue {
                    config.wordWrap = boolValue ? .viewport : .off
                } else if let stringValue = rawWrap.stringValue,
                          let mode = WordWrapMode(rawValue: stringValue.lowercased())
                {
                    config.wordWrap = mode
                }
            } else if let softWrap = editor["soft_wrap"]?.boolValue {
                config.wordWrap = softWrap ? .viewport : .off
            }
            if let value = editor["word_wrap_column"]?.intValue {
                config.wordWrapColumn = clamp(Int(value), to: 1...500)
            }
            if let value = editor["show_indent_guides"]?.boolValue {
                config.showIndentGuides = value
            }
            if let rawWhitespace = editor["render_whitespace"]?.stringValue,
               let mode = RenderWhitespaceMode(rawValue: rawWhitespace.lowercased())
            {
                config.renderWhitespace = mode
            }
            if let rawRuler = editor["ruler_column"] {
                if let intValue = rawRuler.intValue {
                    config.rulerColumn = intValue > 0 ? clamp(Int(intValue), to: 1...500) : nil
                } else if rawRuler.boolValue == false {
                    config.rulerColumn = nil
                }
            }
            if let value = editor["format_on_save"]?.boolValue {
                config.formatOnSave = value
            }
            if let value = editor["trim_trailing_whitespace"]?.boolValue {
                config.trimTrailingWhitespace = value
            }
            if let value = editor["insert_final_newline"]?.boolValue {
                config.insertFinalNewline = value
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
            config.terminalFontFamily = terminal["font_family"]?.stringValue
            if let array = terminal["shell_args"]?.arrayValue {
                let args = array.compactMap(\.stringValue)
                if args.count == array.count {
                    config.terminalShellArgs = args
                }
            }
            if let env = terminal["env"]?.tableValue {
                config.terminalEnv = env.compactMapValues(\.stringValue)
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

        if let tasks = root["tasks"]?.tableValue {
            if let value = tasks["build_command"]?.stringValue, !value.isEmpty {
                config.buildCommand = value
            }
            if let value = tasks["test_command"]?.stringValue, !value.isEmpty {
                config.testCommand = value
            }
        }

        return config
    }

    public func serializedTOML() -> String {
        var sections: [String] = []

        let appearanceLines = [
            "[appearance]",
            "font_family = \(Self.escapeTOMLString(fontFamily))",
            "font_size = \(fontSize)",
            "font_ligatures = \(fontLigatures)",
            "syntax_font_styles = \(syntaxFontStyles)",
            "line_height_multiplier = \(lineHeightMultiplier)",
            "theme = \(Self.escapeTOMLString(theme))",
            "light_theme = \(Self.escapeTOMLString(lightTheme))",
            "dark_theme = \(Self.escapeTOMLString(darkTheme))",
        ]
        sections.append(appearanceLines.joined(separator: "\n"))

        var editorLines = [
            "[editor]",
            "tab_width = \(tabWidth)",
            "insert_spaces = \(insertSpaces ? "true" : "false")",
            "auto_indent = \(autoIndent ? "true" : "false")",
            "auto_close_brackets = \(autoCloseBrackets ? "true" : "false")",
            "show_line_numbers = \(showLineNumbers ? "true" : "false")",
            "show_inlay_hints = \(showInlayHints)",
            "semantic_highlighting = \(semanticHighlighting)",
            "show_inline_diagnostics = \(showInlineDiagnostics ? "true" : "false")",
            "highlight_current_line = \(highlightCurrentLine ? "true" : "false")",
            "word_wrap = \(Self.escapeTOMLString(wordWrap.rawValue))",
            "word_wrap_column = \(wordWrapColumn)",
            "show_indent_guides = \(showIndentGuides ? "true" : "false")",
            "render_whitespace = \(Self.escapeTOMLString(renderWhitespace.rawValue))",
            "format_on_save = \(formatOnSave ? "true" : "false")",
            "trim_trailing_whitespace = \(trimTrailingWhitespace)",
            "insert_final_newline = \(insertFinalNewline)",
        ]
        if let rulerColumn {
            editorLines.append("ruler_column = \(rulerColumn)")
        }
        sections.append(editorLines.joined(separator: "\n"))

        var terminalLines: [String] = []
        if let terminalShell, !terminalShell.isEmpty {
            terminalLines.append("shell = \(Self.escapeTOMLString(terminalShell))")
        }
        if let terminalFontSize {
            terminalLines.append("font_size = \(terminalFontSize)")
        }
        if let terminalFontFamily {
            terminalLines.append("font_family = \(Self.escapeTOMLString(terminalFontFamily))")
        }
        if !terminalShellArgs.isEmpty {
            let args = terminalShellArgs.map(Self.escapeTOMLString).joined(separator: ", ")
            terminalLines.append("shell_args = [\(args)]")
        }
        if !terminalLines.isEmpty {
            sections.append((["[terminal]"] + terminalLines).joined(separator: "\n"))
        }
        if !terminalEnv.isEmpty {
            let envLines = terminalEnv.sorted { $0.key < $1.key }.map { key, value in
                "\(Self.formatTOMLKey(key)) = \(Self.escapeTOMLString(value))"
            }
            sections.append((["[terminal.env]"] + envLines).joined(separator: "\n"))
        }

        var lspLines: [String] = []
        for language in lspServers.keys.sorted() {
            guard let command = lspServers[language],
                  let first = command.first,
                  !first.isEmpty
            else {
                continue
            }
            let key = Self.formatTOMLKey(language)
            let serializedCommand = command
                .map { Self.escapeTOMLString($0) }
                .joined(separator: ", ")
            lspLines.append("\(key) = [\(serializedCommand)]")
        }
        if !lspLines.isEmpty {
            sections.append((["[lsp]"] + lspLines).joined(separator: "\n"))
        }

        let workspaceLines = [
            "[workspace]",
            "restore_session = \(Self.escapeTOMLString(restoreSession.rawValue))",
        ]
        sections.append(workspaceLines.joined(separator: "\n"))

        var taskLines: [String] = []
        if let buildCommand, !buildCommand.isEmpty {
            taskLines.append("build_command = \(Self.escapeTOMLString(buildCommand))")
        }
        if let testCommand, !testCommand.isEmpty {
            taskLines.append("test_command = \(Self.escapeTOMLString(testCommand))")
        }
        if !taskLines.isEmpty {
            sections.append((["[tasks]"] + taskLines).joined(separator: "\n"))
        }

        return sections.joined(separator: "\n\n") + "\n"
    }

    private static func formatTOMLKey(_ key: String) -> String {
        let isBare = !key.isEmpty && key.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x2D
                || v == 0x5F
        }
        return isBare ? key : escapeTOMLString(key)
    }

    // TOML basic strings require escaping backslashes, quotes, and ASCII control characters.
    private static func escapeTOMLString(_ value: String) -> String {
        var escaped = "\""
        escaped.reserveCapacity(value.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped.append("\\\\")
            case "\"": escaped.append("\\\"")
            case "\u{08}": escaped.append("\\b")
            case "\t": escaped.append("\\t")
            case "\n": escaped.append("\\n")
            case "\u{0C}": escaped.append("\\f")
            case "\r": escaped.append("\\r")
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    let hex = String(scalar.value, radix: 16, uppercase: true)
                    let padding = String(repeating: "0", count: max(0, 4 - hex.count))
                    escaped.append("\\u\(padding)\(hex)")
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        escaped.append("\"")
        return escaped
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
