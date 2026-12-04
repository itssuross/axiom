import AxiomCore
import AxiomFS
import AxiomRender
import Dispatch
import Foundation

@MainActor
public final class WorkspaceController {
    public private(set) var rootURL: URL?
    public private(set) var projectIndex: ProjectIndex?
    public private(set) var tabs: [EditorController]
    public private(set) var activeTabIndex: Int
    public var config: AxiomConfig
    public var theme: EditorTheme
    public var onWorkspaceChanged: (() -> Void)?
    public var onActiveTabChanged: (() -> Void)?

    private var watcher: FileSystemWatcher?
    private var configWatcher: FileSystemWatcher?
    private var watchGeneration: UInt64 = 0

    public var activeEditor: EditorController {
        tabs[activeTabIndex]
    }

    public init(config: AxiomConfig = EditorController.loadDefaultConfig()) {
        self.config = config
        self.theme = EditorTheme.resolve(named: config.theme)
        let initialTab = EditorController(config: config)
        initialTab.theme = self.theme
        self.tabs = [initialTab]
        self.activeTabIndex = 0
        startConfigWatcher()
    }

    public func openDirectory(url: URL) throws {
        let standardized = url.standardizedFileURL
        let index = try DirectoryScanner.scan(rootURL: standardized)

        watcher?.stop()
        watchGeneration &+= 1
        let generation = watchGeneration

        rootURL = standardized
        projectIndex = index

        let newWatcher = FileSystemWatcher(rootURL: standardized) { [weak self] _ in
            guard let controller = self else { return }
            DispatchQueue.global(qos: .userInitiated).async { [weak controller] in
                guard let updated = try? DirectoryScanner.scan(rootURL: standardized) else {
                    return
                }
                guard let controller else { return }
                Task { @MainActor in
                    guard controller.watchGeneration == generation else { return }
                    controller.projectIndex = updated
                    controller.onWorkspaceChanged?()
                }
            }
        }
        newWatcher.start()
        watcher = newWatcher

        onWorkspaceChanged?()
    }

    public func openFile(url: URL) throws {
        let standardized = url.standardizedFileURL

        if let existingIndex = tabs.firstIndex(where: { $0.fileURL?.standardizedFileURL == standardized }) {
            let changed = existingIndex != activeTabIndex
            activeTabIndex = existingIndex
            if rootURL == nil {
                try? openDirectory(url: standardized.deletingLastPathComponent())
            }
            if changed {
                onWorkspaceChanged?()
                onActiveTabChanged?()
            }
            return
        }

        if tabs.count == 1 {
            let only = tabs[0]
            if only.fileURL == nil && !only.document.isDirty && only.document.rope.isEmpty {
                try only.open(url: standardized)
                if rootURL == nil {
                    try? openDirectory(url: standardized.deletingLastPathComponent())
                }
                onWorkspaceChanged?()
                onActiveTabChanged?()
                return
            }
        }

        let editor = makeEditorController()
        try editor.open(url: standardized)
        tabs.append(editor)
        activeTabIndex = tabs.count - 1

        if rootURL == nil {
            try? openDirectory(url: standardized.deletingLastPathComponent())
        }

        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func newUntitledTab() {
        let editor = makeEditorController()
        tabs.append(editor)
        activeTabIndex = tabs.count - 1
        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func selectTab(at index: Int) {
        guard tabs.indices.contains(index), index != activeTabIndex else { return }
        activeTabIndex = index
        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func selectNextTab() {
        guard tabs.count > 1 else { return }
        selectTab(at: (activeTabIndex + 1) % tabs.count)
    }

    public func selectPreviousTab() {
        guard tabs.count > 1 else { return }
        selectTab(at: (activeTabIndex - 1 + tabs.count) % tabs.count)
    }

    public func closeTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }

        if tabs.count == 1 {
            tabs = [makeEditorController()]
            activeTabIndex = 0
        } else {
            tabs.remove(at: index)
            if index < activeTabIndex {
                activeTabIndex -= 1
            } else if activeTabIndex >= tabs.count {
                activeTabIndex = tabs.count - 1
            }
        }

        onWorkspaceChanged?()
        onActiveTabChanged?()
    }

    public func reloadConfiguration(
        configURL: URL = AxiomConfig.defaultConfigURL,
        themesDirectory: URL = EditorTheme.defaultThemesDirectory
    ) {
        let updatedConfig = EditorController.loadDefaultConfig(from: configURL)
        let updatedTheme = EditorTheme.resolve(named: updatedConfig.theme, themesDirectory: themesDirectory)
        config = updatedConfig
        theme = updatedTheme
        for tab in tabs {
            tab.config = updatedConfig
            tab.document.tabWidth = updatedConfig.tabWidth
            tab.document.insertSpaces = updatedConfig.insertSpaces
            tab.document.autoIndent = updatedConfig.autoIndent
            tab.theme = updatedTheme
            tab.notifyStateChanged()
        }
        onWorkspaceChanged?()
    }

    public func toggleTheme() {
        theme = theme.isDark ? .axiomLight : .axiomDark
        config.theme = theme.name
        for tab in tabs {
            tab.theme = theme
            tab.config.theme = theme.name
            tab.notifyStateChanged()
        }
        onWorkspaceChanged?()
    }

    private func startConfigWatcher() {
        let configDirectory = AxiomConfig.defaultConfigURL.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: configDirectory.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            return
        }

        let watcher = FileSystemWatcher(rootURL: configDirectory) { [weak self] batch in
            let relevant = batch.requiresFullRescan || batch.changedPaths.contains { path in
                path.hasSuffix("/config.toml") || path.hasSuffix(".toml")
            }
            guard relevant, let controller = self else { return }
            Task { @MainActor in
                controller.reloadConfiguration()
            }
        }
        watcher.start()
        configWatcher = watcher
    }

    private func makeEditorController() -> EditorController {
        let editor = EditorController(config: config)
        editor.theme = theme
        return editor
    }
}
