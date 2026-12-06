import AppKit
import AxiomCore
import Foundation

public struct IDECommandDescriptor: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let category: String
    public let defaultBinding: KeystrokeBinding?
    public let activeBinding: KeystrokeBinding?

    public init(
        id: String,
        title: String,
        category: String,
        defaultBinding: KeystrokeBinding? = nil,
        activeBinding: KeystrokeBinding? = nil
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.defaultBinding = defaultBinding
        self.activeBinding = activeBinding
    }
}

@MainActor
public final class CommandRegistry {
    private struct CommandDefinition {
        let title: String
        let category: String
        let defaultBinding: KeystrokeBinding?
    }

    private static let previousMoveCommandIDs = [
        "editor.moveLineUp": "edit.moveLineUp",
        "editor.moveLineDown": "edit.moveLineDown",
    ]

    public private(set) var keymap: KeymapConfig

    private var orderedIDs: [String] = []
    private var definitionsByID: [String: CommandDefinition] = [:]

    public init(keymap: KeymapConfig = .empty) {
        self.keymap = keymap
        registerCanonicalCommands()
    }

    public func register(
        id: String,
        title: String,
        category: String,
        defaultBinding: KeystrokeBinding? = nil
    ) {
        if definitionsByID[id] == nil {
            orderedIDs.append(id)
        }
        definitionsByID[id] = CommandDefinition(
            title: title,
            category: category,
            defaultBinding: defaultBinding
        )
    }

    public func applyKeymap(_ keymap: KeymapConfig) {
        self.keymap = keymap
    }

    public func activeBinding(for commandID: String) -> KeystrokeBinding? {
        let canonicalID = canonicalCommandID(for: commandID)
        if let override = keymap.bindingsByCommandID[canonicalID] {
            return override
        }
        if let previousID = Self.previousMoveCommandIDs[canonicalID],
           let override = keymap.bindingsByCommandID[previousID]
        {
            return override
        }
        return definitionsByID[canonicalID]?.defaultBinding
    }

    public func command(withID commandID: String) -> IDECommandDescriptor? {
        guard let definition = definitionsByID[canonicalCommandID(for: commandID)] else { return nil }
        return IDECommandDescriptor(
            id: commandID,
            title: definition.title,
            category: definition.category,
            defaultBinding: definition.defaultBinding,
            activeBinding: activeBinding(for: commandID)
        )
    }

    private func canonicalCommandID(for commandID: String) -> String {
        Self.previousMoveCommandIDs.first { $0.value == commandID }?.key ?? commandID
    }

    public func allCommands() -> [IDECommandDescriptor] {
        orderedIDs.compactMap { command(withID: $0) }
    }

    public func applyBindings(to menu: NSMenu) {
        for item in menu.items {
            if let submenu = item.submenu {
                applyBindings(to: submenu)
            }
            guard let commandID = item.representedObject as? String,
                  definitionsByID[canonicalCommandID(for: commandID)] != nil || keymap.bindingsByCommandID[commandID] != nil
            else {
                continue
            }
            if let binding = activeBinding(for: commandID) {
                let mapped = Self.menuKeyEquivalent(for: binding)
                item.keyEquivalent = mapped.keyEquivalent
                item.keyEquivalentModifierMask = mapped.modifierMask
            } else {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
            }
        }
    }

    // AppKit encodes function and navigation keys as Private Use Area Unicode scalars (e.g. NSF2FunctionKey = 0xF705).
    public static func menuKeyEquivalent(
        for binding: KeystrokeBinding
    ) -> (keyEquivalent: String, modifierMask: NSEvent.ModifierFlags) {
        var modifiers: NSEvent.ModifierFlags = []
        if binding.command { modifiers.insert(.command) }
        if binding.shift { modifiers.insert(.shift) }
        if binding.option { modifiers.insert(.option) }
        if binding.control { modifiers.insert(.control) }

        let keyEquivalent = menuKeyString(for: binding.key)
        return (keyEquivalent, modifiers)
    }

    private static func menuKeyString(for key: String) -> String {
        switch key {
        case "return":
            return "\r"
        case "escape":
            return "\u{1B}"
        case "tab":
            return "\t"
        case "space":
            return " "
        case "backspace":
            return "\u{08}"
        case "delete":
            return UnicodeScalar(NSDeleteFunctionKey).map(String.init) ?? ""
        case "up":
            return UnicodeScalar(NSUpArrowFunctionKey).map(String.init) ?? ""
        case "down":
            return UnicodeScalar(NSDownArrowFunctionKey).map(String.init) ?? ""
        case "left":
            return UnicodeScalar(NSLeftArrowFunctionKey).map(String.init) ?? ""
        case "right":
            return UnicodeScalar(NSRightArrowFunctionKey).map(String.init) ?? ""
        case "home":
            return UnicodeScalar(NSHomeFunctionKey).map(String.init) ?? ""
        case "end":
            return UnicodeScalar(NSEndFunctionKey).map(String.init) ?? ""
        case "pageup":
            return UnicodeScalar(NSPageUpFunctionKey).map(String.init) ?? ""
        case "pagedown":
            return UnicodeScalar(NSPageDownFunctionKey).map(String.init) ?? ""
        default:
            if key.hasPrefix("f"),
               let number = Int(key.dropFirst()),
               (1...20).contains(number),
               let scalar = UnicodeScalar(NSF1FunctionKey + (number - 1))
            {
                return String(scalar)
            }
            return key
        }
    }

    private func registerCanonicalCommands() {
        register(id: "workbench.commandPalette", title: "Command Palette…", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+P"))

        register(id: "file.newTab", title: "New Tab", category: "File", defaultBinding: KeystrokeBinding.parse("Cmd+N"))
        register(id: "file.newWindow", title: "New Window", category: "File", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+N"))
        register(id: "file.open", title: "Open…", category: "File", defaultBinding: KeystrokeBinding.parse("Cmd+O"))
        register(id: "file.clearRecentWorkspaces", title: "Clear Recent Workspaces", category: "File")
        register(id: "file.save", title: "Save", category: "File", defaultBinding: KeystrokeBinding.parse("Cmd+S"))
        register(id: "file.saveAs", title: "Save As…", category: "File", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+S"))
        register(id: "file.closeTab", title: "Close Tab", category: "File", defaultBinding: KeystrokeBinding.parse("Cmd+W"))
        register(id: "file.reopenClosedTab", title: "Reopen Closed Tab", category: "File", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+T"))

        register(id: "edit.undo", title: "Undo", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+Z"))
        register(id: "edit.redo", title: "Redo", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+Z"))
        register(id: "edit.toggleLineComment", title: "Toggle Line Comment", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+/"))
        register(id: "editor.moveLineUp", title: "Move Line Up", category: "Edit", defaultBinding: KeystrokeBinding.parse("Option+Up"))
        register(id: "editor.moveLineDown", title: "Move Line Down", category: "Edit", defaultBinding: KeystrokeBinding.parse("Option+Down"))
        register(id: "edit.duplicateLineDown", title: "Duplicate Line Down", category: "Edit", defaultBinding: KeystrokeBinding.parse("Option+Shift+Down"))
        register(id: "editor.duplicateLine", title: "Duplicate Line or Selection", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+D"))
        register(id: "editor.deleteLine", title: "Delete Line", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+K"))
        register(id: "editor.joinLines", title: "Join Lines", category: "Edit", defaultBinding: KeystrokeBinding.parse("Ctrl+J"))
        register(id: "editor.indentLines", title: "Indent Lines", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+]"))
        register(id: "editor.outdentLines", title: "Outdent Lines", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+["))
        register(id: "editor.formatDocument", title: "Format Document", category: "Edit", defaultBinding: KeystrokeBinding.parse("Option+Shift+F"))
        register(id: "edit.find", title: "Find…", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+F"))
        register(id: "edit.replace", title: "Replace…", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+Option+F"))
        register(id: "edit.findNext", title: "Find Next", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+G"))
        register(id: "edit.findPrevious", title: "Find Previous", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+G"))
        register(id: "edit.findInProject", title: "Find in Project…", category: "Edit", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+F"))

        register(id: "selection.selectNextOccurrence", title: "Select Next Occurrence", category: "Selection", defaultBinding: KeystrokeBinding.parse("Cmd+D"))
        register(id: "selection.selectAllOccurrences", title: "Select All Occurrences", category: "Selection", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+L"))

        register(id: "view.explorer", title: "Explorer", category: "View")
        register(id: "view.search", title: "Search", category: "View", defaultBinding: nil)
        register(id: "view.sourceControl", title: "Source Control", category: "View", defaultBinding: KeystrokeBinding.parse("Ctrl+Shift+G"))
        register(id: "view.problems", title: "Toggle Problems", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+M"))
        register(id: "view.toggleSidebar", title: "Toggle Sidebar", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+B"))
        register(id: "view.splitRight", title: "Split Right", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+\\"))
        register(id: "view.splitDown", title: "Split Down", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+\\"))
        register(id: "view.closePane", title: "Close Pane", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+W"))
        register(id: "view.focusNextPane", title: "Focus Next Pane", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+Option+Right"))
        register(id: "view.focusPreviousPane", title: "Focus Previous Pane", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+Option+Left"))
        register(id: "view.nextTab", title: "Next Tab", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+]"))
        register(id: "view.previousTab", title: "Previous Tab", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+["))
        for index in 1...9 {
            register(
                id: "view.selectTab\(index)",
                title: "Select Tab \(index)",
                category: "View",
                defaultBinding: KeystrokeBinding.parse("Cmd+\(index)")
            )
        }
        register(id: "view.toggleTheme", title: "Toggle Theme", category: "View")
        register(id: "view.toggleWordWrap", title: "Toggle Word Wrap", category: "View", defaultBinding: KeystrokeBinding.parse("Option+Z"))
        register(id: "view.zoomIn", title: "Zoom In", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+="))
        register(id: "view.zoomOut", title: "Zoom Out", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+-"))
        register(id: "view.resetZoom", title: "Actual Size", category: "View", defaultBinding: KeystrokeBinding.parse("Cmd+0"))

        register(id: "navigation.quickOpen", title: "Quick Open…", category: "Navigation", defaultBinding: KeystrokeBinding.parse("Cmd+P"))
        register(id: "navigation.goToLine", title: "Go to Line…", category: "Navigation", defaultBinding: KeystrokeBinding.parse("Cmd+L"))
        register(id: "navigation.nextDiagnostic", title: "Next Diagnostic", category: "Navigation", defaultBinding: KeystrokeBinding.parse("F8"))
        register(id: "navigation.previousDiagnostic", title: "Previous Diagnostic", category: "Navigation", defaultBinding: KeystrokeBinding.parse("Shift+F8"))
        register(id: "git.previewHunk", title: "Preview Git Hunk", category: "Git", defaultBinding: nil)
        register(id: "git.stageHunk", title: "Stage Git Hunk", category: "Git", defaultBinding: nil)
        register(id: "git.revertHunk", title: "Revert Git Hunk", category: "Git", defaultBinding: nil)
        register(id: "navigation.nextGitHunk", title: "Next Git Hunk", category: "Navigation", defaultBinding: KeystrokeBinding.parse("Option+F8"))
        register(id: "navigation.previousGitHunk", title: "Previous Git Hunk", category: "Navigation", defaultBinding: KeystrokeBinding.parse("Option+Shift+F8"))

        register(id: "lsp.signatureHelp", title: "Show Signature Help", category: "LSP", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+Space"))
        register(id: "lsp.triggerCompletion", title: "Complete", category: "LSP", defaultBinding: KeystrokeBinding.parse("Ctrl+Space"))
        register(id: "lsp.codeActions", title: "Quick Fix / Code Actions…", category: "LSP", defaultBinding: KeystrokeBinding.parse("Cmd+."))
        register(id: "lsp.showHover", title: "Show Hover", category: "LSP", defaultBinding: KeystrokeBinding.parse("F1"))
        register(id: "lsp.showLineDiagnostics", title: "Show Line Diagnostics", category: "LSP")
        register(id: "lsp.goToDefinition", title: "Go to Definition", category: "LSP", defaultBinding: KeystrokeBinding.parse("F12"))
        register(id: "lsp.findReferences", title: "Find All References", category: "LSP", defaultBinding: KeystrokeBinding.parse("Shift+F12"))
        register(id: "lsp.renameSymbol", title: "Rename Symbol…", category: "LSP", defaultBinding: KeystrokeBinding.parse("F2"))
        register(id: "lsp.documentSymbols", title: "Go to Symbol in Editor…", category: "LSP", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+O"))
        register(id: "lsp.workspaceSymbols", title: "Go to Symbol in Workspace…", category: "LSP", defaultBinding: KeystrokeBinding.parse("Cmd+T"))

        register(id: "tasks.runBuild", title: "Run Build Task", category: "Tasks", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+B"))
        register(id: "tasks.runTest", title: "Run Test Task", category: "Tasks", defaultBinding: KeystrokeBinding.parse("Cmd+Shift+U"))

        register(id: "terminal.toggle", title: "Toggle Terminal", category: "Terminal", defaultBinding: KeystrokeBinding.parse("Cmd+J"))
        register(id: "terminal.newTab", title: "New Terminal", category: "Terminal", defaultBinding: KeystrokeBinding.parse("Ctrl+Shift+`"))
        register(id: "terminal.closeTab", title: "Close Terminal", category: "Terminal", defaultBinding: nil)
        register(id: "terminal.clear", title: "Clear Terminal", category: "Terminal", defaultBinding: nil)
        register(id: "terminal.clearScrollback", title: "Clear Scrollback", category: "Terminal", defaultBinding: KeystrokeBinding.parse("Cmd+K"))
        register(id: "terminal.find", title: "Find in Terminal…", category: "Terminal", defaultBinding: nil)
        register(id: "terminal.previousPrompt", title: "Jump to Previous Prompt", category: "Terminal", defaultBinding: KeystrokeBinding.parse("Cmd+Up"))
        register(id: "terminal.nextPrompt", title: "Jump to Next Prompt", category: "Terminal", defaultBinding: KeystrokeBinding.parse("Cmd+Down"))

        register(id: "app.about", title: "About Axiom", category: "Axiom")
        register(id: "app.settings", title: "Settings…", category: "App", defaultBinding: KeystrokeBinding.parse("Cmd+,"))
    }
}
