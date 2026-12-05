import AxiomCore
import Foundation
import XCTest

final class KeymapConfigTests: XCTestCase {
    func testKeystrokeBindingParseAndDisplayString() {
        let palette = KeystrokeBinding.parse("Cmd+Shift+P")
        XCTAssertEqual(
            palette,
            KeystrokeBinding(key: "p", command: true, shift: true, option: false, control: false)
        )
        XCTAssertEqual(palette?.displayString, "⇧⌘P")
        XCTAssertEqual(palette?.chordString, "Cmd+Shift+P")

        let format = KeystrokeBinding.parse("Option+Shift+F")
        XCTAssertEqual(
            format,
            KeystrokeBinding(key: "f", command: false, shift: true, option: true, control: false)
        )
        XCTAssertEqual(format?.displayString, "⌥⇧F")
        XCTAssertEqual(format?.chordString, "Option+Shift+F")

        let sourceControl = KeystrokeBinding.parse("Ctrl+Shift+G")
        XCTAssertEqual(
            sourceControl,
            KeystrokeBinding(key: "g", command: false, shift: true, option: false, control: true)
        )
        XCTAssertEqual(sourceControl?.displayString, "⌃⇧G")

        let rename = KeystrokeBinding.parse("F2")
        XCTAssertEqual(rename, KeystrokeBinding(key: "f2"))
        XCTAssertEqual(rename?.displayString, "F2")

        let quickFix = KeystrokeBinding.parse("Cmd+.")
        XCTAssertEqual(quickFix, KeystrokeBinding(key: ".", command: true))
        XCTAssertEqual(quickFix?.displayString, "⌘.")

        let zoomIn = KeystrokeBinding.parse("Cmd++")
        XCTAssertEqual(zoomIn, KeystrokeBinding(key: "+", command: true))
        XCTAssertEqual(zoomIn?.displayString, "⌘+")

        let specialReturn = KeystrokeBinding.parse("Command+Alt+Return")
        XCTAssertEqual(specialReturn, KeystrokeBinding(key: "return", command: true, option: true))
        XCTAssertEqual(specialReturn?.displayString, "⌥⌘↩")

        let arrow = KeystrokeBinding.parse("Ctrl+Option+Left")
        XCTAssertEqual(arrow, KeystrokeBinding(key: "left", option: true, control: true))
        XCTAssertEqual(arrow?.displayString, "⌃⌥←")

        XCTAssertEqual(KeystrokeBinding.parse("Escape")?.displayString, "⎋")
        XCTAssertEqual(KeystrokeBinding.parse("Tab")?.displayString, "⇥")
        XCTAssertEqual(KeystrokeBinding.parse("F12")?.displayString, "F12")
    }

    func testUnicodeShortcutSurvivesSerialization() throws {
        let binding = try XCTUnwrap(KeystrokeBinding.parse("Cmd+ß"))
        let keymap = KeymapConfig(bindingsByCommandID: ["editor.joinLines": binding])
        XCTAssertEqual(binding.chordString, "Cmd+ß")
        XCTAssertEqual(KeymapConfig.load(fromTOML: keymap.serializedTOML()), keymap)
    }

    func testKeystrokeBindingRejectsInvalidChords() {
        XCTAssertNil(KeystrokeBinding.parse(""))
        XCTAssertNil(KeystrokeBinding.parse("   "))
        XCTAssertNil(KeystrokeBinding.parse("Cmd+"))
        XCTAssertNil(KeystrokeBinding.parse("+P"))
        XCTAssertNil(KeystrokeBinding.parse("Cmd+Shift"))
        XCTAssertNil(KeystrokeBinding.parse("Unknown+P"))
        XCTAssertNil(KeystrokeBinding.parse("Cmd+UnknownKey"))
        XCTAssertNil(KeystrokeBinding.parse("Cmd+F99"))
    }

    func testAxiomConfigFormatOnSaveTOMLRoundTrip() throws {
        XCTAssertFalse(AxiomConfig.default.formatOnSave)

        let enabledTOML = """
        [editor]
        format_on_save = true
        """
        let enabledConfig = try AxiomConfig.load(fromTOML: enabledTOML)
        XCTAssertTrue(enabledConfig.formatOnSave)

        let serialized = enabledConfig.serializedTOML()
        XCTAssertTrue(serialized.contains("format_on_save = true"))
        let reparsed = try AxiomConfig.load(fromTOML: serialized)
        XCTAssertEqual(reparsed, enabledConfig)
        XCTAssertTrue(reparsed.formatOnSave)

        let defaultSerialized = AxiomConfig.default.serializedTOML()
        XCTAssertTrue(defaultSerialized.contains("format_on_save = false"))
        XCTAssertEqual(try AxiomConfig.load(fromTOML: defaultSerialized), AxiomConfig.default)
    }

    func testKeymapConfigSparseTOMLRoundTripAndDottedKeys() {
        let toml = """
        [bindings]
        "editor.formatDocument" = "Option+Shift+F"
        "lsp.renameSymbol" = "F2"
        lsp.findReferences = "Shift+F12"
        "workbench.commandPalette" = "Cmd+Shift+P"
        "invalid.entry" = "NotAModifier+Z"
        """

        let loaded = KeymapConfig.load(fromTOML: toml)
        XCTAssertEqual(loaded.bindingsByCommandID.count, 4)
        XCTAssertEqual(
            loaded.bindingsByCommandID["editor.formatDocument"],
            KeystrokeBinding.parse("Option+Shift+F")
        )
        XCTAssertEqual(
            loaded.bindingsByCommandID["lsp.renameSymbol"],
            KeystrokeBinding.parse("F2")
        )
        XCTAssertEqual(
            loaded.bindingsByCommandID["lsp.findReferences"],
            KeystrokeBinding.parse("Shift+F12")
        )
        XCTAssertEqual(
            loaded.bindingsByCommandID["workbench.commandPalette"],
            KeystrokeBinding.parse("Cmd+Shift+P")
        )
        XCTAssertNil(loaded.bindingsByCommandID["invalid.entry"])

        let serialized = loaded.serializedTOML()
        let reparsed = KeymapConfig.load(fromTOML: serialized)
        XCTAssertEqual(reparsed, loaded)
    }

    func testKeymapConfigLoadFromDiskAndMalformedFallback() throws {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("axiom-missing-keymap-\(UUID().uuidString).toml")
        XCTAssertEqual(KeymapConfig.loadFromDisk(at: missingURL), .empty)

        let malformed = KeymapConfig.load(fromTOML: "[bindings\nbroken")
        XCTAssertEqual(malformed, .empty)

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("axiom-keymap-\(UUID().uuidString).toml")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let config = KeymapConfig(bindingsByCommandID: [
            "editor.formatDocument": try XCTUnwrap(KeystrokeBinding.parse("Option+Shift+F")),
            "lsp.renameSymbol": try XCTUnwrap(KeystrokeBinding.parse("F2")),
        ])
        try Data(config.serializedTOML().utf8).write(to: tempURL)

        let loadedFromDisk = KeymapConfig.loadFromDisk(at: tempURL)
        XCTAssertEqual(loadedFromDisk, config)
    }
}
