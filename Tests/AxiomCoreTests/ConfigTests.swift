import XCTest
@testable import AxiomCore

final class ConfigTests: XCTestCase {
    func testSyntaxFontPreferencesRoundTrip() throws {
        let config = try AxiomConfig.load(fromTOML: """
            [appearance]
            font_ligatures = true
            syntax_font_styles = false
            """)
        XCTAssertTrue(config.fontLigatures)
        XCTAssertFalse(config.syntaxFontStyles)
        XCTAssertEqual(try AxiomConfig.load(fromTOML: config.serializedTOML()), config)
        XCTAssertFalse(AxiomConfig.default.fontLigatures)
        XCTAssertTrue(AxiomConfig.default.syntaxFontStyles)
    }

    func testAppearanceThemeNamesRoundTrip() throws {
        let config = try AxiomConfig.load(fromTOML: """
            [appearance]
            light_theme = "paper"
            dark_theme = "midnight"
            """)
        XCTAssertEqual(config.theme, "auto")
        XCTAssertEqual(config.lightTheme, "paper")
        XCTAssertEqual(config.darkTheme, "midnight")
        XCTAssertEqual(try AxiomConfig.load(fromTOML: config.serializedTOML()), config)
    }

    func testTOMLCommentsAndSections() throws {
        let source = """
        # Top-level comment
        title = "Axiom" # inline comment

        [editor]
        tab_width = 4

        [editor.lsp.swift]
        enabled = true
        """

        let parsed = try TOMLParser.parse(source)
        XCTAssertEqual(parsed["title"]?.stringValue, "Axiom")
        XCTAssertEqual(parsed["editor"]?["tab_width"]?.intValue, 4)
        XCTAssertEqual(parsed["editor"]?["lsp"]?["swift"]?["enabled"]?.boolValue, true)
    }

    func testTOMLDottedAndQuotedKeys() throws {
        let source = """
        editor.tab_width = 2
        "quoted.key" = "value"
        'literal key'.nested = 99
        """

        let parsed = try TOMLParser.parse(source)
        XCTAssertEqual(parsed["editor"]?["tab_width"]?.intValue, 2)
        XCTAssertEqual(parsed["quoted.key"]?.stringValue, "value")
        XCTAssertEqual(parsed["literal key"]?["nested"]?.intValue, 99)
    }

    func testTOMLStringsAndEscapes() throws {
        let source = #"""
        basic = "line1\n\t\"quoted\"\\end\r\b\f"
        unicode = "\u0041\U0001F680"
        literal = 'C:\Users\axiom\no-escape\n'
        """#

        let parsed = try TOMLParser.parse(source)
        XCTAssertEqual(parsed["basic"]?.stringValue, "line1\n\t\"quoted\"\\end\r\u{08}\u{0C}")
        XCTAssertEqual(parsed["unicode"]?.stringValue, "A\u{1F680}")
        XCTAssertEqual(parsed["literal"]?.stringValue, #"C:\Users\axiom\no-escape\n"#)
    }

    func testTOMLNumbersAndBooleans() throws {
        let source = """
        dec = 1_000_000
        neg = -42
        pos = +7
        hex = 0xDEAD_BEEF
        oct = 0o755
        bin = 0b1101_0110
        flt = 3.14_15
        exp = 1.5e2
        neg_exp = -2E-3
        yes = true
        no = false
        """

        let parsed = try TOMLParser.parse(source)
        XCTAssertEqual(parsed["dec"]?.intValue, 1_000_000)
        XCTAssertEqual(parsed["neg"]?.intValue, -42)
        XCTAssertEqual(parsed["pos"]?.intValue, 7)
        XCTAssertEqual(parsed["hex"]?.intValue, 0xDEAD_BEEF)
        XCTAssertEqual(parsed["oct"]?.intValue, 0o755)
        XCTAssertEqual(parsed["bin"]?.intValue, 0b1101_0110)
        XCTAssertEqual(parsed["flt"]?.doubleValue ?? 0, 3.1415, accuracy: 1e-9)
        XCTAssertEqual(parsed["exp"]?.doubleValue ?? 0, 150.0, accuracy: 1e-9)
        XCTAssertEqual(parsed["neg_exp"]?.doubleValue ?? 0, -0.002, accuracy: 1e-9)
        XCTAssertEqual(parsed["yes"]?.boolValue, true)
        XCTAssertEqual(parsed["no"]?.boolValue, false)
    }

    func testTOMLMultilineArraysAndInlineTables() throws {
        let source = """
        languages = [
            "swift", # primary
            "c",
            "metal",
        ]
        point = { x = 10, y = 20, meta.label = "origin" }
        empty_array = []
        empty_table = {}
        """

        let parsed = try TOMLParser.parse(source)
        XCTAssertEqual(
            parsed["languages"]?.arrayValue,
            [.string("swift"), .string("c"), .string("metal")]
        )
        XCTAssertEqual(parsed["point"]?["x"]?.intValue, 10)
        XCTAssertEqual(parsed["point"]?["y"]?.intValue, 20)
        XCTAssertEqual(parsed["point"]?["meta"]?["label"]?.stringValue, "origin")
        XCTAssertEqual(parsed["empty_array"]?.arrayValue, [])
        XCTAssertEqual(parsed["empty_table"]?.tableValue, [:])
    }

    func testTOMLParseErrorsReportLineNumbers() {
        let missingEquals = """
        ok = 1
        broken_line
        """
        XCTAssertThrowsError(try TOMLParser.parse(missingEquals)) { error in
            guard let parseError = error as? TOMLParseError else {
                return XCTFail("Expected TOMLParseError")
            }
            XCTAssertEqual(parseError.line, 2)
        }

        let duplicateKey = """
        [editor]
        tab_width = 4
        tab_width = 8
        """
        XCTAssertThrowsError(try TOMLParser.parse(duplicateKey)) { error in
            guard let parseError = error as? TOMLParseError else {
                return XCTFail("Expected TOMLParseError")
            }
            XCTAssertEqual(parseError.line, 3)
        }

        let unterminatedString = """
        a = 1
        b = 2
        c = "unterminated
        """
        XCTAssertThrowsError(try TOMLParser.parse(unterminatedString)) { error in
            guard let parseError = error as? TOMLParseError else {
                return XCTFail("Expected TOMLParseError")
            }
            XCTAssertEqual(parseError.line, 3)
        }
    }

    func testAxiomConfigDefaultsAndURL() {
        let config = AxiomConfig.default
        XCTAssertEqual(config.fontFamily, "SF Mono")
        XCTAssertEqual(config.fontSize, 13.0)
        XCTAssertEqual(config.lineHeightMultiplier, 1.35)
        XCTAssertEqual(config.tabWidth, 4)
        XCTAssertEqual(config.insertSpaces, true)
        XCTAssertEqual(config.autoIndent, true)
        XCTAssertEqual(config.showLineNumbers, true)
        XCTAssertEqual(config.highlightCurrentLine, true)
        XCTAssertEqual(config.theme, "axiom-dark")

        let url = AxiomConfig.defaultConfigURL
        XCTAssertTrue(url.path.hasSuffix("/.config/axiom/config.toml"))
    }

    func testAxiomConfigPartialOverridePreservesDefaults() throws {
        let source = """
        [appearance]
        font_size = 15.5

        [editor]
        insert_spaces = false
        """

        let config = try AxiomConfig.load(fromTOML: source)
        XCTAssertEqual(config.fontFamily, "SF Mono")
        XCTAssertEqual(config.fontSize, 15.5)
        XCTAssertEqual(config.lineHeightMultiplier, 1.35)
        XCTAssertEqual(config.tabWidth, 4)
        XCTAssertEqual(config.insertSpaces, false)
        XCTAssertEqual(config.autoIndent, true)
        XCTAssertEqual(config.showLineNumbers, true)
        XCTAssertEqual(config.highlightCurrentLine, true)
        XCTAssertEqual(config.theme, "axiom-dark")
    }

    func testAxiomConfigClamping() throws {
        let tooLow = """
        [appearance]
        font_size = 2.0
        line_height_multiplier = 0.5

        [editor]
        tab_width = 0
        """
        let lowConfig = try AxiomConfig.load(fromTOML: tooLow)
        XCTAssertEqual(lowConfig.fontSize, 8.0)
        XCTAssertEqual(lowConfig.lineHeightMultiplier, 1.0)
        XCTAssertEqual(lowConfig.tabWidth, 1)

        let tooHigh = """
        [appearance]
        font_size = 200
        line_height_multiplier = 9.5

        [editor]
        tab_width = 64
        """
        let highConfig = try AxiomConfig.load(fromTOML: tooHigh)
        XCTAssertEqual(highConfig.fontSize, 72.0)
        XCTAssertEqual(highConfig.lineHeightMultiplier, 3.0)
        XCTAssertEqual(highConfig.tabWidth, 16)
    }

    func testAxiomConfigFullParse() throws {
        let source = """
        [appearance]
        font_family = "JetBrains Mono"
        font_size = 14.0
        line_height_multiplier = 1.5
        theme = "axiom-light"

        [editor]
        tab_width = 2
        insert_spaces = false
        auto_indent = false
        show_line_numbers = false
        highlight_current_line = false
        """

        let config = try AxiomConfig.load(fromTOML: source)
        XCTAssertEqual(config.fontFamily, "JetBrains Mono")
        XCTAssertEqual(config.fontSize, 14.0)
        XCTAssertEqual(config.lineHeightMultiplier, 1.5)
        XCTAssertEqual(config.theme, "axiom-light")
        XCTAssertEqual(config.tabWidth, 2)
        XCTAssertEqual(config.insertSpaces, false)
        XCTAssertEqual(config.autoIndent, false)
        XCTAssertEqual(config.showLineNumbers, false)
        XCTAssertEqual(config.highlightCurrentLine, false)
    }

    func testAxiomConfigTerminalOverridesAndClamping() throws {
        XCTAssertNil(AxiomConfig.default.terminalShell)
        XCTAssertNil(AxiomConfig.default.terminalFontSize)

        let valid = """
        [terminal]
        shell = "/bin/zsh"
        font_size = 12.5
        """
        let validConfig = try AxiomConfig.load(fromTOML: valid)
        XCTAssertEqual(validConfig.terminalShell, "/bin/zsh")
        XCTAssertEqual(validConfig.terminalFontSize, 12.5)

        let lowAndEmpty = """
        [terminal]
        shell = ""
        font_size = 4.0
        """
        let lowConfig = try AxiomConfig.load(fromTOML: lowAndEmpty)
        XCTAssertNil(lowConfig.terminalShell)
        XCTAssertEqual(lowConfig.terminalFontSize, 8.0)

        let high = """
        [terminal]
        font_size = 96
        """
        let highConfig = try AxiomConfig.load(fromTOML: high)
        XCTAssertNil(highConfig.terminalShell)
        XCTAssertEqual(highConfig.terminalFontSize, 48.0)
    }

    func testTerminalAndSaveHygieneSettingsRoundTrip() throws {
        let defaults = AxiomConfig.default
        XCTAssertNil(defaults.terminalFontFamily)
        XCTAssertEqual(defaults.terminalShellArgs, [])
        XCTAssertEqual(defaults.terminalEnv, [:])
        XCTAssertFalse(defaults.trimTrailingWhitespace)
        XCTAssertFalse(defaults.insertFinalNewline)

        let source = #"""
        [terminal]
        font_family = "JetBrainsMono Nerd Font"
        shell_args = ["-l", "with spaces", "", "\"quoted\""]

        [terminal.env]
        COLORTERM = "truecolor"
        "custom.key" = "one\ntwo\\three"
        EMPTY = ""

        [editor]
        trim_trailing_whitespace = true
        insert_final_newline = true
        """#

        let config = try AxiomConfig.load(fromTOML: source)
        XCTAssertEqual(config.terminalFontFamily, "JetBrainsMono Nerd Font")
        XCTAssertEqual(config.terminalShellArgs, ["-l", "with spaces", "", "\"quoted\""])
        XCTAssertEqual(config.terminalEnv, [
            "COLORTERM": "truecolor",
            "custom.key": "one\ntwo\\three",
            "EMPTY": "",
        ])
        XCTAssertTrue(config.trimTrailingWhitespace)
        XCTAssertTrue(config.insertFinalNewline)
        XCTAssertEqual(try AxiomConfig.load(fromTOML: config.serializedTOML()), config)

        var envOnly = defaults
        envOnly.terminalEnv = config.terminalEnv
        XCTAssertEqual(try AxiomConfig.load(fromTOML: envOnly.serializedTOML()), envOnly)
    }

    func testAxiomConfigTasksParsing() throws {
        XCTAssertNil(AxiomConfig.default.buildCommand)
        XCTAssertNil(AxiomConfig.default.testCommand)

        let source = """
        [tasks]
        build_command = "swift build --configuration release"
        test_command = "swift test --parallel"
        """
        let config = try AxiomConfig.load(fromTOML: source)
        XCTAssertEqual(config.buildCommand, "swift build --configuration release")
        XCTAssertEqual(config.testCommand, "swift test --parallel")

        let emptySource = """
        [tasks]
        build_command = ""
        test_command = ""
        """
        let emptyConfig = try AxiomConfig.load(fromTOML: emptySource)
        XCTAssertNil(emptyConfig.buildCommand)
        XCTAssertNil(emptyConfig.testCommand)
    }

    func testAxiomConfigSerializedTOMLRoundTrip() throws {
        let defaultSerialized = AxiomConfig.default.serializedTOML()
        XCTAssertEqual(try AxiomConfig.load(fromTOML: defaultSerialized), AxiomConfig.default)

        let custom = AxiomConfig(
            fontFamily: "JetBrains \"Mono\" \\ Dev",
            fontSize: 15.5,
            lineHeightMultiplier: 1.45,
            tabWidth: 2,
            insertSpaces: false,
            autoIndent: false,
            autoCloseBrackets: false,
            showLineNumbers: false,
            highlightCurrentLine: false,
            theme: "solarized-dark",
            lspServers: [
                "swift": ["/usr/bin/xcrun", "sourcekit-lsp"],
                "c++": ["/opt/homebrew/bin/clangd", "--background-index", "--header-insertion=never"],
            ],
            terminalShell: "/Applications/My \"Shell\"\\bin/zsh",
            terminalFontSize: 14.5,
            restoreSession: .always,
            buildCommand: "swift build -Xswiftc \"-DDEBUG\"\n#next",
            testCommand: "swift test --filter \"ConfigTests\"\\t1"
        )

        let firstSerialized = custom.serializedTOML()
        let secondSerialized = custom.serializedTOML()
        XCTAssertEqual(firstSerialized, secondSerialized)

        let reparsed = try AxiomConfig.load(fromTOML: firstSerialized)
        XCTAssertEqual(reparsed, custom)
    }
    func testTOMLNumericUnderscoresRequireDigitsOnBothSides() throws {
        for invalid in ["_12", "12_", "1__2", "1_.5", "1._5", "1_e2", "1e_2", "+_1", "-_1", "1e+_2", "1e-_2", "0x_FF", "0b1_2"] {
            XCTAssertThrowsError(try TOMLParser.parse("v=\(invalid)"), invalid)
        }
        XCTAssertEqual(try TOMLParser.parse("v=1_000.5")["v"], .float(1000.5))
        XCTAssertEqual(try TOMLParser.parse("v=1e1_0")["v"], .float(1e10))
        XCTAssertEqual(try TOMLParser.parse("v=0xF_F")["v"], .integer(255))
    }

    func testTOMLUnicodeEscapesRequireHexDigits() throws {
        for invalid in [#"\u+041"#, #"\U+0000041"#, #"\u00G1"#, #"\U0000004g"#, #"\uD800"#] {
            XCTAssertThrowsError(try TOMLParser.parse("v=\"\(invalid)\""), invalid)
        }
        XCTAssertEqual(try TOMLParser.parse(#"v="\u0041\U0001F680""#)["v"], .string("A🚀"))
    }

    func testTOMLInlineTablesCannotBeExtendedAfterClosing() throws {
        XCTAssertThrowsError(try TOMLParser.parse("x={a=1}\nx.b=2")) { error in
            XCTAssertEqual((error as? TOMLParseError)?.line, 2)
        }
        for invalid in ["x={a=1}\n[x]", "x={a=1}\n[x.b]", "x={a={b=1}, a.c=2}", "x.a={b=1}\nx.a.c=2"] {
            XCTAssertThrowsError(try TOMLParser.parse(invalid), invalid)
        }
        let expected: TOMLValue = .table(["a": .integer(1), "b": .integer(2)])
        XCTAssertEqual(try TOMLParser.parse("x.a=1\nx.b=2")["x"], expected)
        XCTAssertEqual(try TOMLParser.parse("x={a=1,b=2}")["x"], expected)
    }

    func testTOMLMultilineBasicAndLiteralStrings() throws {
        let source = #"""
        single_line_basic = """Example theme"""
        single_line_literal = '''C:\Users\axiom'''
        trimmed_basic = """
        line one
        line two"""
        trimmed_literal = '''
        raw \n line one
        line two'''
        line_ending_backslash = """
        hello \
          world"""
        embedded_quotes = """"quoted" and ""pair"""""
        embedded_single_quotes = ''''one' and ''two'''''
        empty_basic = """"""
        empty_literal = ''''''
        """#

        let parsed = try TOMLParser.parse(source)
        XCTAssertEqual(parsed["single_line_basic"]?.stringValue, "Example theme")
        XCTAssertEqual(parsed["single_line_literal"]?.stringValue, #"C:\Users\axiom"#)
        XCTAssertEqual(parsed["trimmed_basic"]?.stringValue, "line one\nline two")
        XCTAssertEqual(parsed["trimmed_literal"]?.stringValue, "raw \\n line one\nline two")
        XCTAssertEqual(parsed["line_ending_backslash"]?.stringValue, "hello world")
        XCTAssertEqual(parsed["embedded_quotes"]?.stringValue, "\"quoted\" and \"\"pair\"\"")
        XCTAssertEqual(parsed["embedded_single_quotes"]?.stringValue, "'one' and ''two''")
        XCTAssertEqual(parsed["empty_basic"]?.stringValue, "")
        XCTAssertEqual(parsed["empty_literal"]?.stringValue, "")

        XCTAssertThrowsError(try TOMLParser.parse("bad = \"\"\"unterminated"))
        XCTAssertThrowsError(try TOMLParser.parse("bad = '''unterminated"))
        XCTAssertThrowsError(try TOMLParser.parse("bad = \"\"\"a\"\"\"\"\"\""))
        XCTAssertThrowsError(try TOMLParser.parse("bad = '''a''''''"))
    }

    func testShowInlineDiagnosticsConfigDefaultsAndRoundTrips() throws {
        XCTAssertTrue(AxiomConfig.default.showInlineDiagnostics)

        let disabled = try AxiomConfig.load(fromTOML: """
        [editor]
        show_inline_diagnostics = false
        """)
        XCTAssertFalse(disabled.showInlineDiagnostics)

        let serialized = disabled.serializedTOML()
        XCTAssertTrue(serialized.contains("show_inline_diagnostics = false"))
        let reparsed = try AxiomConfig.load(fromTOML: serialized)
        XCTAssertEqual(reparsed.showInlineDiagnostics, false)
    }

    func testWordWrapConfigDefaultsAliasesClampingAndRoundTrip() throws {
        XCTAssertEqual(AxiomConfig.default.wordWrap, .off)
        XCTAssertEqual(AxiomConfig.default.wordWrapColumn, 80)

        let columnWrap = try AxiomConfig.load(fromTOML: """
        [editor]
        word_wrap = "column"
        word_wrap_column = 100
        """)
        XCTAssertEqual(columnWrap.wordWrap, .column)
        XCTAssertEqual(columnWrap.wordWrapColumn, 100)
        XCTAssertEqual(try AxiomConfig.load(fromTOML: columnWrap.serializedTOML()), columnWrap)

        let boolWrap = try AxiomConfig.load(fromTOML: """
        [editor]
        soft_wrap = true
        word_wrap_column = 9999
        """)
        XCTAssertEqual(boolWrap.wordWrap, .viewport)
        XCTAssertEqual(boolWrap.wordWrapColumn, 500)
    }

    func testVisualGuidesConfigDefaultsClampingAndRoundTrip() throws {
        XCTAssertTrue(AxiomConfig.default.showIndentGuides)
        XCTAssertEqual(AxiomConfig.default.renderWhitespace, .selection)
        XCTAssertNil(AxiomConfig.default.rulerColumn)

        let configured = try AxiomConfig.load(fromTOML: """
        [editor]
        show_indent_guides = false
        render_whitespace = "trailing"
        ruler_column = 100
        """)
        XCTAssertFalse(configured.showIndentGuides)
        XCTAssertEqual(configured.renderWhitespace, .trailing)
        XCTAssertEqual(configured.rulerColumn, 100)
        XCTAssertEqual(try AxiomConfig.load(fromTOML: configured.serializedTOML()), configured)

        let clamped = try AxiomConfig.load(fromTOML: """
        [editor]
        render_whitespace = "all"
        ruler_column = 900
        """)
        XCTAssertEqual(clamped.renderWhitespace, .all)
        XCTAssertEqual(clamped.rulerColumn, 500)

        let disabledRuler = try AxiomConfig.load(fromTOML: """
        [editor]
        ruler_column = 0
        """)
        XCTAssertNil(disabledRuler.rulerColumn)
    }

}
