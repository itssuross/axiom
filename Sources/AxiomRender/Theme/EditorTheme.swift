import AxiomCore
import AxiomSyntax
import AxiomTerminal
import Foundation
import Metal
import simd

public struct RGBAColor: Sendable, Equatable {
    public let r: Float
    public let g: Float
    public let b: Float
    public let a: Float

    public init(r: Float, g: Float, b: Float, a: Float = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init?(hex: String) {
        let trimmed = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let utf8 = Array(trimmed.utf8)
        guard utf8.count == 6 || utf8.count == 8 else {
            return nil
        }

        guard let rByte = Self.parseHexByte(utf8[0], utf8[1]),
            let gByte = Self.parseHexByte(utf8[2], utf8[3]),
            let bByte = Self.parseHexByte(utf8[4], utf8[5])
        else {
            return nil
        }

        let aByte: UInt8
        if utf8.count == 8 {
            guard let parsed = Self.parseHexByte(utf8[6], utf8[7]) else {
                return nil
            }
            aByte = parsed
        } else {
            aByte = 255
        }

        self.r = Float(rByte) / 255.0
        self.g = Float(gByte) / 255.0
        self.b = Float(bByte) / 255.0
        self.a = Float(aByte) / 255.0
    }

    public var simd: SIMD4<Float> {
        SIMD4<Float>(r, g, b, a)
    }

    public var clearColor: MTLClearColor {
        MTLClearColor(red: Double(r), green: Double(g), blue: Double(b), alpha: Double(a))
    }

    private static func parseHexByte(_ high: UInt8, _ low: UInt8) -> UInt8? {
        guard let hi = hexNibble(high), let lo = hexNibble(low) else {
            return nil
        }
        return (hi << 4) | lo
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48
        case 65...70: return byte - 55
        case 97...102: return byte - 87
        default: return nil
        }
    }
}

public struct EditorTheme: Sendable, Equatable {
    public let name: String
    public let isDark: Bool
    public let background: RGBAColor
    public let foreground: RGBAColor
    public let gutterBackground: RGBAColor
    public let gutterSeparator: RGBAColor
    public let lineNumber: RGBAColor
    public let activeLineNumber: RGBAColor
    public let currentLineHighlight: RGBAColor
    public let selection: RGBAColor
    public let cursor: RGBAColor
    public let uiAccent: RGBAColor
    public let chromeTint: RGBAColor?
    public let searchMatchHighlight: RGBAColor
    public let activeSearchMatchHighlight: RGBAColor
    public let bracketMatchHighlight: RGBAColor
    public let diagnosticError: RGBAColor
    public let diagnosticWarning: RGBAColor
    public let gitAdded: RGBAColor
    public let gitModified: RGBAColor
    public let gitDeleted: RGBAColor
    public let indentGuide: RGBAColor
    public let activeIndentGuide: RGBAColor
    public let whitespaceIndicator: RGBAColor
    public let ruler: RGBAColor
    public struct SyntaxFontStyle: Sendable, Equatable {
        public var isBold: Bool
        public var isItalic: Bool

        public init(isBold: Bool = false, isItalic: Bool = false) {
            self.isBold = isBold
            self.isItalic = isItalic
        }
    }

    public let syntaxFontStyles: [SyntaxTokenKind: SyntaxFontStyle]
    public let syntaxColors: [SyntaxTokenKind: RGBAColor]
    public let terminalBackground: RGBAColor
    public let terminalForeground: RGBAColor
    public let terminalPalette: [RGBAColor]

    public static var defaultThemesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/axiom/themes")
    }

    public init(
        name: String,
        isDark: Bool,
        background: RGBAColor,
        foreground: RGBAColor,
        gutterBackground: RGBAColor,
        gutterSeparator: RGBAColor,
        lineNumber: RGBAColor,
        activeLineNumber: RGBAColor,
        currentLineHighlight: RGBAColor,
        selection: RGBAColor,
        cursor: RGBAColor,
        searchMatchHighlight: RGBAColor? = nil,
        activeSearchMatchHighlight: RGBAColor? = nil,
        bracketMatchHighlight: RGBAColor? = nil,
        diagnosticError: RGBAColor? = nil,
        diagnosticWarning: RGBAColor? = nil,
        gitAdded: RGBAColor? = nil,
        gitModified: RGBAColor? = nil,
        gitDeleted: RGBAColor? = nil,
        syntaxColors: [SyntaxTokenKind: RGBAColor]? = nil,
        terminalBackground: RGBAColor? = nil,
        terminalForeground: RGBAColor? = nil,
        terminalPalette: [RGBAColor]? = nil,
        syntaxFontStyles: [SyntaxTokenKind: SyntaxFontStyle] = [:],
        uiAccent: RGBAColor? = nil,
        chromeTint: RGBAColor? = nil,
        indentGuide: RGBAColor? = nil,
        activeIndentGuide: RGBAColor? = nil,
        whitespaceIndicator: RGBAColor? = nil,
        ruler: RGBAColor? = nil
    ) {
        self.name = name
        self.isDark = isDark
        self.background = RGBAColor(r: background.r, g: background.g, b: background.b)
        self.foreground = foreground
        self.gutterBackground = gutterBackground
        self.gutterSeparator = gutterSeparator
        self.lineNumber = lineNumber
        self.activeLineNumber = activeLineNumber
        self.currentLineHighlight = currentLineHighlight
        self.selection = selection
        self.cursor = cursor
        self.uiAccent = uiAccent ?? cursor
        self.chromeTint = chromeTint
        self.searchMatchHighlight = searchMatchHighlight
            ?? (isDark ? RGBAColor(hex: "#E3B34147")! : RGBAColor(hex: "#E3B34159")!)
        self.activeSearchMatchHighlight = activeSearchMatchHighlight
            ?? (isDark ? RGBAColor(hex: "#F0883E8C")! : RGBAColor(hex: "#F0883E8C")!)
        self.bracketMatchHighlight = bracketMatchHighlight
            ?? (isDark ? RGBAColor(hex: "#58A6FF4D")! : RGBAColor(hex: "#0969DA38")!)
        self.diagnosticError = diagnosticError
            ?? (isDark ? RGBAColor(hex: "#F85149")! : RGBAColor(hex: "#CF222E")!)
        self.diagnosticWarning = diagnosticWarning
            ?? (isDark ? RGBAColor(hex: "#E3B341")! : RGBAColor(hex: "#8A5B00")!)
        self.gitAdded = gitAdded
            ?? (isDark ? RGBAColor(hex: "#3FB950")! : RGBAColor(hex: "#1A7F37")!)
        self.gitModified = gitModified
            ?? (isDark ? RGBAColor(hex: "#58A6FF")! : RGBAColor(hex: "#0969DA")!)
        self.gitDeleted = gitDeleted
            ?? (isDark ? RGBAColor(hex: "#F85149")! : RGBAColor(hex: "#CF222E")!)
        self.indentGuide = indentGuide
            ?? RGBAColor(r: gutterSeparator.r, g: gutterSeparator.g, b: gutterSeparator.b, a: isDark ? 0.65 : 0.72)
        self.activeIndentGuide = activeIndentGuide
            ?? RGBAColor(r: activeLineNumber.r, g: activeLineNumber.g, b: activeLineNumber.b, a: isDark ? 0.55 : 0.50)
        self.whitespaceIndicator = whitespaceIndicator
            ?? RGBAColor(r: lineNumber.r, g: lineNumber.g, b: lineNumber.b, a: isDark ? 0.55 : 0.50)
        self.ruler = ruler
            ?? RGBAColor(r: gutterSeparator.r, g: gutterSeparator.g, b: gutterSeparator.b, a: isDark ? 0.75 : 0.80)
        if let syntaxColors {
            self.syntaxColors = syntaxColors
        } else {
            var defaults = isDark ? Self.defaultDarkSyntaxColors : Self.defaultLightSyntaxColors
            defaults[.plain] = foreground
            self.syntaxColors = defaults
        }
        self.syntaxFontStyles = syntaxFontStyles
        let terminalBase = terminalBackground ?? background
        self.terminalBackground = RGBAColor(r: terminalBase.r, g: terminalBase.g, b: terminalBase.b)
        self.terminalForeground = terminalForeground ?? foreground
        let defaultPalette = isDark ? Self.defaultDarkTerminalPalette : Self.defaultLightTerminalPalette
        if let terminalPalette {
            if terminalPalette.count == 16 {
                self.terminalPalette = terminalPalette
            } else {
                var normalized = defaultPalette
                for i in 0..<min(16, terminalPalette.count) {
                    normalized[i] = terminalPalette[i]
                }
                self.terminalPalette = normalized
            }
        } else {
            self.terminalPalette = defaultPalette
        }
    }

    public static let axiomDark = EditorTheme(
        name: "axiom-dark",
        isDark: true,
        background: RGBAColor(hex: "#14161B")!,
        foreground: RGBAColor(hex: "#E6EAF2")!,
        gutterBackground: RGBAColor(hex: "#101216")!,
        gutterSeparator: RGBAColor(hex: "#252934")!,
        lineNumber: RGBAColor(hex: "#7B8499")!,
        activeLineNumber: RGBAColor(hex: "#C7D0E0")!,
        currentLineHighlight: RGBAColor(hex: "#1C2029")!,
        selection: RGBAColor(hex: "#2B4C7E8C")!,
        cursor: RGBAColor(hex: "#58A6FF")!,
        searchMatchHighlight: RGBAColor(hex: "#E3B34147")!,
        activeSearchMatchHighlight: RGBAColor(hex: "#F0883E8C")!,
        bracketMatchHighlight: RGBAColor(hex: "#58A6FF4D")!,
        diagnosticError: RGBAColor(hex: "#F85149")!,
        diagnosticWarning: RGBAColor(hex: "#E3B341")!,
        gitAdded: RGBAColor(hex: "#3FB950")!,
        gitModified: RGBAColor(hex: "#58A6FF")!,
        gitDeleted: RGBAColor(hex: "#F85149")!,
        syntaxColors: defaultDarkSyntaxColors,
        terminalBackground: RGBAColor(hex: "#101216")!,
        terminalForeground: RGBAColor(hex: "#E6EAF2")!,
        terminalPalette: defaultDarkTerminalPalette
    )

    public static let axiomLight = EditorTheme(
        name: "axiom-light",
        isDark: false,
        background: RGBAColor(hex: "#FAFBFD")!,
        foreground: RGBAColor(hex: "#1D222B")!,
        gutterBackground: RGBAColor(hex: "#F2F4F8")!,
        gutterSeparator: RGBAColor(hex: "#DCE1EA")!,
        lineNumber: RGBAColor(hex: "#60697A")!,
        activeLineNumber: RGBAColor(hex: "#2B3240")!,
        currentLineHighlight: RGBAColor(hex: "#EDF1F8")!,
        selection: RGBAColor(hex: "#3B82F647")!,
        cursor: RGBAColor(hex: "#0969DA")!,
        searchMatchHighlight: RGBAColor(hex: "#E3B34159")!,
        activeSearchMatchHighlight: RGBAColor(hex: "#F0883E8C")!,
        bracketMatchHighlight: RGBAColor(hex: "#0969DA38")!,
        diagnosticError: RGBAColor(hex: "#CF222E")!,
        diagnosticWarning: RGBAColor(hex: "#8A5B00")!,
        gitAdded: RGBAColor(hex: "#1A7F37")!,
        gitModified: RGBAColor(hex: "#0969DA")!,
        gitDeleted: RGBAColor(hex: "#CF222E")!,
        syntaxColors: defaultLightSyntaxColors,
        terminalBackground: RGBAColor(hex: "#F5F7FA")!,
        terminalForeground: RGBAColor(hex: "#1D222B")!,
        terminalPalette: defaultLightTerminalPalette
    )

    public func color(for kind: SyntaxTokenKind) -> RGBAColor {
        syntaxColors[kind] ?? foreground
    }

    public func resolveTerminalColor(_ color: TerminalColor, isForeground: Bool) -> RGBAColor {
        switch color {
        case .defaultForeground:
            return terminalForeground
        case .defaultBackground:
            return terminalBackground
        case .ansi(let idx):
            return terminalPalette[Int(idx & 0x0F)]
        case .indexed(let idx):
            if idx < 16 {
                return terminalPalette[Int(idx)]
            }
            if idx < 232 {
                // Standard 6x6x6 xterm color cube: index = 16 + 36*r + 6*g + b.
                let offset = Int(idx) - 16
                let r = Self.xtermCubeLevels[offset / 36]
                let g = Self.xtermCubeLevels[(offset % 36) / 6]
                let b = Self.xtermCubeLevels[offset % 6]
                return RGBAColor(
                    r: Float(r) / 255.0,
                    g: Float(g) / 255.0,
                    b: Float(b) / 255.0
                )
            }
            let gray = Float(8 + 10 * Int(idx - 232)) / 255.0
            return RGBAColor(r: gray, g: gray, b: gray)
        case .rgb(let r, let g, let b):
            return RGBAColor(
                r: Float(r) / 255.0,
                g: Float(g) / 255.0,
                b: Float(b) / 255.0
            )
        }
    }

    public static func load(fromTOML source: String, defaultName: String? = nil) throws -> EditorTheme {
        let root = try TOMLParser.parse(source)
        let themeTable = root["theme"]?.tableValue
        let colorsTable = root["colors"]?.tableValue
        let syntaxTable = root["syntax"]?.tableValue
        let terminalTable = root["terminal"]?.tableValue

        let isDark = themeTable?["is_dark"]?.boolValue ?? true
        let base = isDark ? EditorTheme.axiomDark : EditorTheme.axiomLight
        let name = themeTable?["name"]?.stringValue ?? defaultName ?? base.name

        let background = parseColor(colorsTable?["background"]) ?? base.background
        let foreground = parseColor(colorsTable?["foreground"]) ?? base.foreground
        let gutterBackground = parseColor(colorsTable?["gutter_background"]) ?? base.gutterBackground
        let gutterSeparator = parseColor(colorsTable?["gutter_separator"]) ?? base.gutterSeparator
        let lineNumber = parseColor(colorsTable?["line_number"]) ?? base.lineNumber
        let activeLineNumber = parseColor(colorsTable?["active_line_number"]) ?? base.activeLineNumber
        let currentLineHighlight = parseColor(colorsTable?["current_line_highlight"]) ?? base.currentLineHighlight
        let selection = parseColor(colorsTable?["selection"]) ?? base.selection
        let cursor = parseColor(colorsTable?["cursor"]) ?? base.cursor
        let searchMatchHighlight = parseColor(colorsTable?["search_match"]) ?? base.searchMatchHighlight
        let activeSearchMatchHighlight = parseColor(colorsTable?["active_search_match"]) ?? base.activeSearchMatchHighlight
        let bracketMatchHighlight = parseColor(colorsTable?["bracket_match"]) ?? base.bracketMatchHighlight
        let diagnosticError = parseColor(colorsTable?["diagnostic_error"]) ?? base.diagnosticError
        let diagnosticWarning = parseColor(colorsTable?["diagnostic_warning"]) ?? base.diagnosticWarning
        let gitAdded = parseColor(colorsTable?["git_added"]) ?? base.gitAdded
        let gitModified = parseColor(colorsTable?["git_modified"]) ?? base.gitModified
        let gitDeleted = parseColor(colorsTable?["git_deleted"]) ?? base.gitDeleted
        let indentGuide = parseColor(colorsTable?["indent_guide"])
        let activeIndentGuide = parseColor(colorsTable?["active_indent_guide"])
        let whitespaceIndicator = parseColor(colorsTable?["whitespace_indicator"])
        let ruler = parseColor(colorsTable?["ruler"])

        var syntaxColors = base.syntaxColors
        syntaxColors[.plain] = foreground

        let syntaxKeys: [(String, SyntaxTokenKind)] = [
            ("plain", .plain),
            ("keyword", .keyword),
            ("type", .type),
            ("function", .function),
            ("string", .string),
            ("number", .number),
            ("comment", .comment),
            ("preprocessor", .preprocessor),
            ("operator", .operator),
            ("attribute", .attribute),
            ("register", .register),
            ("instruction", .instruction),
            ("label", .label),
        ]

        var syntaxFontStyles = base.syntaxFontStyles
        for (key, kind) in syntaxKeys {
            let value = syntaxTable?[key]
            let attributes = value?.tableValue
            if let override = parseColor(attributes?["color"] ?? value) {
                syntaxColors[kind] = override
            }
            if let attributes {
                let baseStyle = syntaxFontStyles[kind] ?? SyntaxFontStyle()
                syntaxFontStyles[kind] = SyntaxFontStyle(
                    isBold: attributes["bold"]?.boolValue ?? baseStyle.isBold,
                    isItalic: attributes["italic"]?.boolValue ?? baseStyle.isItalic
                )
            }
        }

        let terminalBackground = parseColor(terminalTable?["background"]) ?? base.terminalBackground
        let terminalForeground = parseColor(terminalTable?["foreground"]) ?? base.terminalForeground
        var terminalPalette = base.terminalPalette
        for index in 0..<16 {
            if let override = parseColor(terminalTable?["ansi_\(index)"]) {
                terminalPalette[index] = override
            }
        }

        return EditorTheme(
            name: name,
            isDark: isDark,
            background: background,
            foreground: foreground,
            gutterBackground: gutterBackground,
            gutterSeparator: gutterSeparator,
            lineNumber: lineNumber,
            activeLineNumber: activeLineNumber,
            currentLineHighlight: currentLineHighlight,
            selection: selection,
            cursor: cursor,
            searchMatchHighlight: searchMatchHighlight,
            activeSearchMatchHighlight: activeSearchMatchHighlight,
            bracketMatchHighlight: bracketMatchHighlight,
            diagnosticError: diagnosticError,
            diagnosticWarning: diagnosticWarning,
            gitAdded: gitAdded,
            gitModified: gitModified,
            gitDeleted: gitDeleted,
            syntaxColors: syntaxColors,
            terminalBackground: terminalBackground,
            terminalForeground: terminalForeground,
            terminalPalette: terminalPalette,
            syntaxFontStyles: syntaxFontStyles,
            uiAccent: parseColor(colorsTable?["ui_accent"]),
            chromeTint: parseColor(colorsTable?["chrome_tint"]),
            indentGuide: indentGuide,
            activeIndentGuide: activeIndentGuide,
            whitespaceIndicator: whitespaceIndicator,
            ruler: ruler
        )
    }

    public static func resolve(
        named name: String,
        themesDirectory: URL = defaultThemesDirectory,
        fallback: EditorTheme = .axiomDark
    ) -> EditorTheme {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "axiom-dark", "axiom_dark", "axiomdark", "dark":
            return .axiomDark
        case "axiom-light", "axiom_light", "axiomlight", "light":
            return .axiomLight
        default:
            break
        }

        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..", !trimmed.contains("/") else {
            return fallback
        }

        let fileName = trimmed.hasSuffix(".toml") ? trimmed : "\(trimmed).toml"
        let themeURL = themesDirectory.appending(path: fileName)
        guard FileManager.default.fileExists(atPath: themeURL.path),
            let source = try? String(contentsOf: themeURL, encoding: .utf8),
            let loaded = try? load(fromTOML: source, defaultName: themeURL.deletingPathExtension().lastPathComponent)
        else {
            return fallback
        }
        return loaded
    }

    public static func resolve(
        config: AxiomConfig,
        systemIsDark: Bool,
        themesDirectory: URL = defaultThemesDirectory
    ) -> EditorTheme {
        let explicitName = config.theme.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicitName.isEmpty && explicitName.lowercased() != "auto" {
            return resolve(named: explicitName, themesDirectory: themesDirectory)
        }
        return resolve(
            named: systemIsDark ? config.darkTheme : config.lightTheme,
            themesDirectory: themesDirectory,
            fallback: systemIsDark ? .axiomDark : .axiomLight
        )
    }

    public static func named(_ name: String) -> EditorTheme {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "axiom-light", "axiom_light", "axiomlight", "light":
            return .axiomLight
        default:
            return .axiomDark
        }
    }

    private static func parseColor(_ value: TOMLValue?) -> RGBAColor? {
        guard let hex = value?.stringValue else { return nil }
        return RGBAColor(hex: hex)
    }

    private static let defaultDarkSyntaxColors: [SyntaxTokenKind: RGBAColor] = [
        .plain: RGBAColor(hex: "#E6EAF2")!,
        .keyword: RGBAColor(hex: "#FF7B72")!,
        .type: RGBAColor(hex: "#79C0FF")!,
        .function: RGBAColor(hex: "#D2A8FF")!,
        .string: RGBAColor(hex: "#A5D6FF")!,
        .number: RGBAColor(hex: "#FFA657")!,
        .comment: RGBAColor(hex: "#8B949E")!,
        .preprocessor: RGBAColor(hex: "#F778BA")!,
        .operator: RGBAColor(hex: "#C9D1D9")!,
        .attribute: RGBAColor(hex: "#E3B341")!,
        .register: RGBAColor(hex: "#56D364")!,
        .instruction: RGBAColor(hex: "#FF7B72")!,
        .label: RGBAColor(hex: "#F0883E")!,
    ]

    private static let defaultLightSyntaxColors: [SyntaxTokenKind: RGBAColor] = [
        .plain: RGBAColor(hex: "#1D222B")!,
        .keyword: RGBAColor(hex: "#CF222E")!,
        .type: RGBAColor(hex: "#0550AE")!,
        .function: RGBAColor(hex: "#6E40C9")!,
        .string: RGBAColor(hex: "#0A3069")!,
        .number: RGBAColor(hex: "#9A3E00")!,
        .comment: RGBAColor(hex: "#57606A")!,
        .preprocessor: RGBAColor(hex: "#A62673")!,
        .operator: RGBAColor(hex: "#24292F")!,
        .attribute: RGBAColor(hex: "#8A5B00")!,
        .register: RGBAColor(hex: "#116329")!,
        .instruction: RGBAColor(hex: "#CF222E")!,
        .label: RGBAColor(hex: "#953800")!,
    ]

    private static let xtermCubeLevels: [UInt8] = [0, 95, 135, 175, 215, 255]

    private static let defaultDarkTerminalPalette: [RGBAColor] = [
        RGBAColor(hex: "#768091")!,
        RGBAColor(hex: "#F85149")!,
        RGBAColor(hex: "#3FB950")!,
        RGBAColor(hex: "#E3B341")!,
        RGBAColor(hex: "#58A6FF")!,
        RGBAColor(hex: "#BC8CFF")!,
        RGBAColor(hex: "#39C5CF")!,
        RGBAColor(hex: "#C7D0E0")!,
        RGBAColor(hex: "#8B949E")!,
        RGBAColor(hex: "#FF7B72")!,
        RGBAColor(hex: "#56D364")!,
        RGBAColor(hex: "#F2CC60")!,
        RGBAColor(hex: "#79C0FF")!,
        RGBAColor(hex: "#D2A8FF")!,
        RGBAColor(hex: "#56D4DD")!,
        RGBAColor(hex: "#F0F6FC")!,
    ]

    private static let defaultLightTerminalPalette: [RGBAColor] = [
        RGBAColor(hex: "#24292F")!,
        RGBAColor(hex: "#CF222E")!,
        RGBAColor(hex: "#1A7F37")!,
        RGBAColor(hex: "#8A5B00")!,
        RGBAColor(hex: "#0969DA")!,
        RGBAColor(hex: "#6E40C9")!,
        RGBAColor(hex: "#1B7C83")!,
        RGBAColor(hex: "#57606A")!,
        RGBAColor(hex: "#4B535D")!,
        RGBAColor(hex: "#A40E26")!,
        RGBAColor(hex: "#116329")!,
        RGBAColor(hex: "#7D4E00")!,
        RGBAColor(hex: "#0550AE")!,
        RGBAColor(hex: "#6639BA")!,
        RGBAColor(hex: "#136067")!,
        RGBAColor(hex: "#525B66")!,
    ]
}
