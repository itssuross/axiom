import AxiomCore
import AxiomRender
import AxiomSyntax
import Foundation
import XCTest

final class ThemeLoaderTests: XCTestCase {
    func testLoadFullTOMLTheme() throws {
        let toml = """
        [theme]
        name = "midnight-custom"
        is_dark = true

        [colors]
        background = "#0D1117"
        foreground = "#F0F6FC"
        gutter_background = "#090C10"
        gutter_separator = "#21262D"
        line_number = "#484F58"
        active_line_number = "#C9D1D9"
        current_line_highlight = "#161B22"
        selection = "#1F6FEB66"
        cursor = "#58A6FF"

        [syntax]
        plain = "#F0F6FC"
        keyword = "#FF7B72"
        type = "#79C0FF"
        function = "#D2A8FF"
        string = "#A5D6FF"
        number = "#FFA657"
        comment = "#8B949E"
        preprocessor = "#F778BA"
        operator = "#C9D1D9"
        attribute = "#E3B341"
        register = "#56D364"
        instruction = "#FF7B72"
        label = "#F0883E"
        """

        let theme = try EditorTheme.load(fromTOML: toml)
        XCTAssertEqual(theme.name, "midnight-custom")
        XCTAssertTrue(theme.isDark)
        XCTAssertEqual(theme.background, RGBAColor(hex: "#0D1117"))
        XCTAssertEqual(theme.foreground, RGBAColor(hex: "#F0F6FC"))
        XCTAssertEqual(theme.gutterBackground, RGBAColor(hex: "#090C10"))
        XCTAssertEqual(theme.gutterSeparator, RGBAColor(hex: "#21262D"))
        XCTAssertEqual(theme.lineNumber, RGBAColor(hex: "#484F58"))
        XCTAssertEqual(theme.activeLineNumber, RGBAColor(hex: "#C9D1D9"))
        XCTAssertEqual(theme.currentLineHighlight, RGBAColor(hex: "#161B22"))
        XCTAssertEqual(theme.selection, RGBAColor(hex: "#1F6FEB66"))
        XCTAssertEqual(theme.cursor, RGBAColor(hex: "#58A6FF"))
        XCTAssertEqual(theme.color(for: .comment), RGBAColor(hex: "#8B949E"))
        XCTAssertEqual(theme.color(for: .register), RGBAColor(hex: "#56D364"))
    }

    func testLoadPartialDarkAndLightFallbacks() throws {
        let partialDark = """
        [theme]
        name = "partial-dark"

        [colors]
        background = "#111111"

        [syntax]
        keyword = "#FF0000"
        """

        let darkTheme = try EditorTheme.load(fromTOML: partialDark)
        XCTAssertEqual(darkTheme.name, "partial-dark")
        XCTAssertTrue(darkTheme.isDark)
        XCTAssertEqual(darkTheme.background, RGBAColor(hex: "#111111"))
        XCTAssertEqual(darkTheme.foreground, EditorTheme.axiomDark.foreground)
        XCTAssertEqual(darkTheme.color(for: .keyword), RGBAColor(hex: "#FF0000"))
        XCTAssertEqual(darkTheme.color(for: .string), EditorTheme.axiomDark.color(for: .string))

        let partialLight = """
        [theme]
        name = "partial-light"
        is_dark = false

        [colors]
        foreground = "#222222"

        [syntax]
        type = "#0055AA"
        """

        let lightTheme = try EditorTheme.load(fromTOML: partialLight)
        XCTAssertEqual(lightTheme.name, "partial-light")
        XCTAssertFalse(lightTheme.isDark)
        XCTAssertEqual(lightTheme.background, EditorTheme.axiomLight.background)
        XCTAssertEqual(lightTheme.foreground, RGBAColor(hex: "#222222"))
        XCTAssertEqual(lightTheme.color(for: .plain), RGBAColor(hex: "#222222"))
        XCTAssertEqual(lightTheme.color(for: .type), RGBAColor(hex: "#0055AA"))
        XCTAssertEqual(lightTheme.color(for: .keyword), EditorTheme.axiomLight.color(for: .keyword))
    }

    func testResolveCustomThemeFromDirectory() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "axiom-theme-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customTOML = """
        [theme]
        name = "solar-custom"
        is_dark = false

        [colors]
        background = "#FDF6E3"
        cursor = "#268BD2"

        [syntax]
        instruction = "#DC322F"
        """
        let themeURL = tempDir.appending(path: "solar-custom.toml")
        try customTOML.write(to: themeURL, atomically: true, encoding: .utf8)

        let resolvedByName = EditorTheme.resolve(named: "solar-custom", themesDirectory: tempDir)
        XCTAssertEqual(resolvedByName.name, "solar-custom")
        XCTAssertFalse(resolvedByName.isDark)
        XCTAssertEqual(resolvedByName.background, RGBAColor(hex: "#FDF6E3"))
        XCTAssertEqual(resolvedByName.cursor, RGBAColor(hex: "#268BD2"))
        XCTAssertEqual(resolvedByName.color(for: .instruction), RGBAColor(hex: "#DC322F"))

        let resolvedByFile = EditorTheme.resolve(named: "solar-custom.toml", themesDirectory: tempDir)
        XCTAssertEqual(resolvedByFile, resolvedByName)

        XCTAssertEqual(EditorTheme.resolve(named: "axiom-light", themesDirectory: tempDir), .axiomLight)
        XCTAssertEqual(EditorTheme.resolve(named: "missing-theme", themesDirectory: tempDir), .axiomDark)
    }

    func testChromeColorsAndOpaqueViewports() throws {
        let theme = try EditorTheme.load(fromTOML: """
            [colors]
            background = "#12345622"
            ui_accent = "#AA4455"
            chrome_tint = "#ABCDEF33"
            selection = "#00112244"
            [terminal]
            background = "#45678922"
            """)
        XCTAssertEqual(theme.background, RGBAColor(hex: "#123456"))
        XCTAssertEqual(theme.terminalBackground, RGBAColor(hex: "#456789"))
        XCTAssertEqual(theme.uiAccent, RGBAColor(hex: "#AA4455"))
        XCTAssertEqual(theme.chromeTint, RGBAColor(hex: "#ABCDEF33"))
        XCTAssertEqual(theme.selection, RGBAColor(hex: "#00112244"))
    }

    func testAppearanceSelectionFallsBackToMatchingBuiltIn() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "[colors]\nui_accent = \"invalid\"".write(
            to: directory.appending(path: "night.toml"), atomically: true, encoding: .utf8
        )
        try "[colors".write(
            to: directory.appending(path: "broken.toml"), atomically: true, encoding: .utf8
        )
        var config = AxiomConfig(theme: "auto", lightTheme: "broken", darkTheme: "night")
        let night = EditorTheme.resolve(config: config, systemIsDark: true, themesDirectory: directory)
        XCTAssertEqual(night.name, "night")
        XCTAssertEqual(night.uiAccent, night.cursor)
        XCTAssertEqual(EditorTheme.resolve(config: config, systemIsDark: false, themesDirectory: directory), .axiomLight)
        config.theme = "axiom-light"
        XCTAssertEqual(EditorTheme.resolve(config: config, systemIsDark: true, themesDirectory: directory), .axiomLight)
        config.theme = "../night"
        XCTAssertEqual(EditorTheme.resolve(config: config, systemIsDark: false, themesDirectory: directory), .axiomDark)
    }

    func testResolveThemeWithMultilineTOMLStrings() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "axiom-multiline-theme-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customTOML = #"""
        [theme]
        name = """Example theme"""
        notes = '''
        Multiline literal metadata
        '''

        [colors]
        background = "#123456"
        """#
        try customTOML.write(
            to: tempDir.appending(path: "example.toml"),
            atomically: true,
            encoding: .utf8
        )

        let resolved = EditorTheme.resolve(named: "example", themesDirectory: tempDir)
        XCTAssertEqual(resolved.name, "Example theme")
        XCTAssertEqual(resolved.background, RGBAColor(hex: "#123456"))
    }

    func testVisualGuideThemeKeysAndPaletteFallbackDerivation() throws {
        let derived = try EditorTheme.load(fromTOML: """
        [theme]
        name = "derived-guides"
        is_dark = true

        [colors]
        gutter_separator = "#334455"
        line_number = "#778899"
        active_line_number = "#AABBCC"
        """)
        XCTAssertEqual(derived.indentGuide.r, RGBAColor(hex: "#334455")!.r, accuracy: 0.001)
        XCTAssertEqual(derived.activeIndentGuide.r, RGBAColor(hex: "#AABBCC")!.r, accuracy: 0.001)
        XCTAssertEqual(derived.whitespaceIndicator.r, RGBAColor(hex: "#778899")!.r, accuracy: 0.001)
        XCTAssertEqual(derived.ruler.r, RGBAColor(hex: "#334455")!.r, accuracy: 0.001)

        let explicit = try EditorTheme.load(fromTOML: """
        [theme]
        name = "explicit-guides"
        is_dark = false

        [colors]
        indent_guide = "#11223380"
        active_indent_guide = "#223344CC"
        whitespace_indicator = "#44556699"
        ruler = "#778899AA"
        """)
        XCTAssertEqual(explicit.indentGuide, RGBAColor(hex: "#11223380"))
        XCTAssertEqual(explicit.activeIndentGuide, RGBAColor(hex: "#223344CC"))
        XCTAssertEqual(explicit.whitespaceIndicator, RGBAColor(hex: "#44556699"))
        XCTAssertEqual(explicit.ruler, RGBAColor(hex: "#778899AA"))
    }

    func testBuiltInThemesMeetWCAGAAContrast() {
        for theme in [EditorTheme.axiomDark, .axiomLight] {
            XCTAssertGreaterThanOrEqual(contrastRatio(theme.foreground, theme.background), 4.5, "\(theme.name) foreground")
            XCTAssertGreaterThanOrEqual(contrastRatio(theme.lineNumber, theme.gutterBackground), 4.5, "\(theme.name) lineNumber")
            XCTAssertGreaterThanOrEqual(contrastRatio(theme.activeLineNumber, theme.gutterBackground), 4.5, "\(theme.name) activeLineNumber")
            XCTAssertGreaterThanOrEqual(contrastRatio(theme.diagnosticError, theme.background), 4.5, "\(theme.name) diagnosticError")
            XCTAssertGreaterThanOrEqual(contrastRatio(theme.diagnosticWarning, theme.background), 4.5, "\(theme.name) diagnosticWarning")
            XCTAssertGreaterThanOrEqual(contrastRatio(theme.diagnosticWarning, theme.currentLineHighlight), 4.5, "\(theme.name) diagnosticWarning on current line")

            for (kind, color) in theme.syntaxColors {
                XCTAssertGreaterThanOrEqual(
                    contrastRatio(color, theme.background), 4.5, "\(theme.name) syntax \(kind) on background"
                )
                XCTAssertGreaterThanOrEqual(
                    contrastRatio(color, theme.currentLineHighlight), 4.5, "\(theme.name) syntax \(kind) on currentLine"
                )
            }

            for (index, color) in theme.terminalPalette.enumerated() {
                XCTAssertGreaterThanOrEqual(
                    contrastRatio(color, theme.terminalBackground), 4.5, "\(theme.name) ansi_\(index)"
                )
            }
        }
    }

    private func contrastRatio(_ lhs: RGBAColor, _ rhs: RGBAColor) -> Double {
        let l1 = relativeLuminance(lhs)
        let l2 = relativeLuminance(rhs)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    private func relativeLuminance(_ color: RGBAColor) -> Double {
        func linearize(_ channel: Float) -> Double {
            let value = Double(channel)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(color.r) + 0.7152 * linearize(color.g) + 0.0722 * linearize(color.b)
    }

}
