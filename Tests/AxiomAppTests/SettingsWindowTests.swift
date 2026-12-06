import AppKit
import AxiomApp
import AxiomCore
import Foundation
import XCTest

@MainActor
final class SettingsWindowTests: XCTestCase {
    private func makeTempDirectory(prefix: String = "axiom-settings-tests") throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func triggerAction(of control: NSControl) {
        guard let action = control.action, let target = control.target else {
            XCTFail("Expected target and action on \(control)")
            return
        }
        _ = NSApp.sendAction(action, to: target, from: control)
    }

    func testLoadingNonDefaultConfigPopulatesAllPaneControlsAndDiscoversThemes() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let configURL = root.appendingPathComponent("config.toml")
        let themesDir = root.appendingPathComponent("themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themesDir, withIntermediateDirectories: true)
        try "[palette]\nbackground = \"#111111\"\n".write(
            to: themesDir.appendingPathComponent("solarized-dark.toml"),
            atomically: true,
            encoding: .utf8
        )

        let expected = AxiomConfig(
            fontFamily: "JetBrains Mono",
            fontSize: 16.0,
            lineHeightMultiplier: 1.5,
            tabWidth: 2,
            insertSpaces: false,
            autoIndent: true,
            autoCloseBrackets: false,
            showLineNumbers: false,
            highlightCurrentLine: false,
            theme: "solarized-dark",
            lspServers: [
                "rust": ["rust-analyzer"],
                "swift": ["/usr/bin/sourcekit-lsp", "--log-level", "debug"],
            ],
            terminalShell: "/bin/bash",
            terminalFontSize: 14.0,
            restoreSession: .always,
            buildCommand: "swift build --configuration release",
            testCommand: "swift test --parallel"
        )
        try expected.serializedTOML().write(to: configURL, atomically: true, encoding: .utf8)

        let settings = SettingsWindowController(configFileURL: configURL, themesDirectory: themesDir)

        XCTAssertEqual(settings.currentConfig, expected)
        XCTAssertEqual(settings.availableThemeNames(), ["axiom-dark", "axiom-light", "solarized-dark"])
        XCTAssertEqual(settings.themePopUp.titleOfSelectedItem, "solarized-dark")
        XCTAssertEqual(settings.restoreSessionPopUp.titleOfSelectedItem, "Always Restore")

        XCTAssertEqual(settings.fontFamilyField.stringValue, "JetBrains Mono")
        XCTAssertEqual(settings.fontSizeField.stringValue, "16")
        XCTAssertEqual(settings.fontSizeStepper.doubleValue, 16.0)
        XCTAssertEqual(settings.tabWidthPopUp.selectedItem?.tag, 2)
        XCTAssertEqual(settings.insertSpacesCheckbox.state, .off)
        XCTAssertEqual(settings.showLineNumbersCheckbox.state, .off)
        XCTAssertEqual(settings.highlightCurrentLineCheckbox.state, .off)
        XCTAssertEqual(settings.autoCloseBracketsCheckbox.state, .off)

        XCTAssertEqual(settings.terminalShellField.stringValue, "/bin/bash")
        XCTAssertEqual(settings.terminalFontSizeField.stringValue, "14")
        XCTAssertEqual(settings.terminalFontSizeStepper.doubleValue, 14.0)

        XCTAssertEqual(settings.buildCommandField.stringValue, "swift build --configuration release")
        XCTAssertEqual(settings.testCommandField.stringValue, "swift test --parallel")
        XCTAssertEqual(
            settings.lspServersField.stringValue,
            "rust = rust-analyzer\nswift = /usr/bin/sourcekit-lsp --log-level debug"
        )

        for pane in SettingsWindowController.Pane.allCases {
            settings.selectPane(pane)
            XCTAssertEqual(settings.activePane, pane)
            XCTAssertEqual(settings.window?.title, pane.title)
        }
    }

    func testMutatingControlsWritesRoundTrippableTOMLToDisk() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let configURL = root.appendingPathComponent("nested/config.toml")
        let themesDir = root.appendingPathComponent("themes", isDirectory: true)
        let settings = SettingsWindowController(configFileURL: configURL, themesDirectory: themesDir)

        var notifiedConfigs: [AxiomConfig] = []
        settings.onConfigChanged = { updated in
            notifiedConfigs.append(updated)
        }

        settings.themePopUp.selectItem(withTitle: "axiom-light")
        triggerAction(of: settings.themePopUp)

        settings.restoreSessionPopUp.selectItem(withTitle: "Never Restore")
        triggerAction(of: settings.restoreSessionPopUp)

        settings.fontFamilyField.stringValue = "Menlo"
        triggerAction(of: settings.fontFamilyField)

        settings.fontSizeStepper.doubleValue = 18.0
        triggerAction(of: settings.fontSizeStepper)

        settings.tabWidthPopUp.selectItem(withTag: 8)
        triggerAction(of: settings.tabWidthPopUp)

        settings.autoCloseBracketsCheckbox.state = .off
        triggerAction(of: settings.autoCloseBracketsCheckbox)

        settings.terminalShellField.stringValue = "/opt/homebrew/bin/fish"
        triggerAction(of: settings.terminalShellField)

        settings.terminalFontSizeField.stringValue = "12"
        triggerAction(of: settings.terminalFontSizeField)

        settings.buildCommandField.stringValue = "cargo build"
        triggerAction(of: settings.buildCommandField)

        settings.testCommandField.stringValue = "cargo test"
        triggerAction(of: settings.testCommandField)

        settings.lspServersField.stringValue = "c = clangd --background-index"
        triggerAction(of: settings.lspServersField)

        XCTAssertEqual(notifiedConfigs.count, 11)
        XCTAssertTrue(FileManager.default.fileExists(atPath: configURL.path))

        let diskSource = try String(contentsOf: configURL, encoding: .utf8)
        let roundTripped = try AxiomConfig.load(fromTOML: diskSource)

        XCTAssertEqual(roundTripped, settings.currentConfig)
        XCTAssertEqual(roundTripped.theme, "axiom-light")
        XCTAssertEqual(roundTripped.restoreSession, .never)
        XCTAssertEqual(roundTripped.fontFamily, "Menlo")
        XCTAssertEqual(roundTripped.fontSize, 18.0)
        XCTAssertEqual(roundTripped.tabWidth, 8)
        XCTAssertFalse(roundTripped.autoCloseBrackets)
        XCTAssertEqual(roundTripped.terminalShell, "/opt/homebrew/bin/fish")
        XCTAssertEqual(roundTripped.terminalFontSize, 12.0)
        XCTAssertEqual(roundTripped.buildCommand, "cargo build")
        XCTAssertEqual(roundTripped.testCommand, "cargo test")
        XCTAssertEqual(roundTripped.lspServers, ["c": ["clangd", "--background-index"]])
    }

    func testApplyExternalConfigSkipsDiskWriteAndResetDefaultsRestoresDefaults() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let configURL = root.appendingPathComponent("config.toml")
        let themesDir = root.appendingPathComponent("themes", isDirectory: true)
        let settings = SettingsWindowController(configFileURL: configURL, themesDirectory: themesDir)

        var changeNotifications = 0
        settings.onConfigChanged = { _ in
            changeNotifications += 1
        }

        let external = AxiomConfig(
            fontFamily: "Berkeley Mono",
            fontSize: 15.0,
            tabWidth: 2,
            insertSpaces: false,
            autoCloseBrackets: false,
            showLineNumbers: false,
            highlightCurrentLine: false,
            theme: "axiom-light",
            lspServers: ["swift": ["sourcekit-lsp"]],
            terminalShell: "/bin/zsh",
            terminalFontSize: 13.0,
            restoreSession: .never,
            buildCommand: "make",
            testCommand: "make test"
        )

        settings.applyExternalConfig(external)

        XCTAssertEqual(changeNotifications, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: configURL.path))
        XCTAssertEqual(settings.currentConfig, external)
        XCTAssertEqual(settings.themePopUp.titleOfSelectedItem, "axiom-light")
        XCTAssertEqual(settings.restoreSessionPopUp.titleOfSelectedItem, "Never Restore")
        XCTAssertEqual(settings.fontFamilyField.stringValue, "Berkeley Mono")
        XCTAssertEqual(settings.fontSizeField.stringValue, "15")
        XCTAssertEqual(settings.tabWidthPopUp.selectedItem?.tag, 2)
        XCTAssertEqual(settings.autoCloseBracketsCheckbox.state, .off)
        XCTAssertEqual(settings.buildCommandField.stringValue, "make")
        XCTAssertEqual(settings.testCommandField.stringValue, "make test")

        var openedURL: URL?
        settings.onOpenConfigFile = { url in
            openedURL = url
        }
        triggerAction(of: settings.openConfigButton)
        XCTAssertEqual(openedURL, configURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: configURL.path))

        triggerAction(of: settings.resetDefaultsButton)

        XCTAssertEqual(changeNotifications, 1)
        XCTAssertEqual(settings.currentConfig, AxiomConfig.default)
        XCTAssertEqual(settings.themePopUp.titleOfSelectedItem, AxiomConfig.default.theme)
        XCTAssertEqual(settings.restoreSessionPopUp.titleOfSelectedItem, "Auto (Follow macOS)")
        XCTAssertEqual(settings.fontFamilyField.stringValue, AxiomConfig.default.fontFamily)
        XCTAssertEqual(settings.fontSizeField.stringValue, "13")
        XCTAssertEqual(settings.tabWidthPopUp.selectedItem?.tag, AxiomConfig.default.tabWidth)
        XCTAssertEqual(settings.insertSpacesCheckbox.state, .on)
        XCTAssertEqual(settings.showLineNumbersCheckbox.state, .on)
        XCTAssertEqual(settings.highlightCurrentLineCheckbox.state, .on)
        XCTAssertEqual(settings.autoCloseBracketsCheckbox.state, .on)
        XCTAssertEqual(settings.terminalShellField.stringValue, "")
        XCTAssertEqual(settings.terminalFontSizeField.stringValue, "")
        XCTAssertEqual(settings.buildCommandField.stringValue, "")
        XCTAssertEqual(settings.testCommandField.stringValue, "")
        XCTAssertEqual(settings.lspServersField.stringValue, "")

        let diskSource = try String(contentsOf: configURL, encoding: .utf8)
        let diskConfig = try AxiomConfig.load(fromTOML: diskSource)
        XCTAssertEqual(diskConfig, AxiomConfig.default)
    }

    func testMalformedConfigReloadPreservesValidConfigAndSessionThemeToggleDoesNotOverwriteDisk() async throws {
        _ = NSApplication.shared
        let root = try makeTempDirectory(prefix: "axiom-malformed-config")
        defer { try? FileManager.default.removeItem(at: root) }

        let configDir = root.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let configURL = configDir.appendingPathComponent("config.toml")
        let keymapURL = configDir.appendingPathComponent("keymap.toml")

        let initial = AxiomConfig(
            fontFamily: "Menlo",
            fontSize: 15.0,
            showLineNumbers: true,
            theme: "auto",
            buildCommand: "swift build"
        )
        try initial.serializedTOML().write(to: configURL, atomically: true, encoding: .utf8)

        let delegate = AppDelegate(
            sessionStore: WorkspaceSessionStore(baseDirectoryURL: root.appendingPathComponent("sessions", isDirectory: true)),
            configFileURL: configURL,
            keymapFileURL: keymapURL
        )
        let windowController = delegate.openWindow(url: nil)
        defer { windowController.window?.close() }
        windowController.suppressWelcomeView = true

        delegate.showSettings(nil)
        let settings = try XCTUnwrap(delegate.settingsWindowController)
        defer { settings.window?.close() }
        XCTAssertEqual(settings.currentConfig, initial)

        try "[appearance]\ntheme = \"auto\n".write(to: configURL, atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(250))

        windowController.workspace.reloadConfiguration(configURL: configURL)
        settings.reloadFromDisk()
        XCTAssertEqual(windowController.workspace.config, initial)
        XCTAssertEqual(settings.currentConfig, initial)

        windowController.toggleTheme(nil)
        XCTAssertEqual(settings.currentConfig.theme, "auto")

        settings.showLineNumbersCheckbox.state = .off
        triggerAction(of: settings.showLineNumbersCheckbox)

        let saved = try AxiomConfig.load(fromTOML: String(contentsOf: configURL, encoding: .utf8))
        XCTAssertEqual(saved.theme, "auto")
        XCTAssertEqual(saved.fontFamily, "Menlo")
        XCTAssertEqual(saved.fontSize, 15.0)
        XCTAssertEqual(saved.buildCommand, "swift build")
        XCTAssertFalse(saved.showLineNumbers)
    }
}
