import AppKit
import AxiomCore
import AxiomFS
import AxiomLSP
import AxiomRender
import XCTest
@testable import AxiomApp

@MainActor
final class PatchReleaseOverlayTests: XCTestCase {
    func testGlassOverlaysUseAdaptiveSecondaryLabelsInBothThemes() throws {
        let commands = CommandPaletteController()
        let symbols = SymbolPalettePanelController()
        let references = ReferencesPaletteController()
        let actions = CodeActionPopoverController()
        let rename = RenameSymbolPopoverController()
        let hover = HoverPopoverController()

        for theme in [EditorTheme.axiomDark, .axiomLight] {
            commands.configure(commands: CommandRegistry().allCommands(), theme: theme)
            symbols.configure(mode: .documentSymbols([]), theme: theme)
            references.configure(locations: [], workspaceRootURL: nil, theme: theme)
            actions.configure(actions: [], theme: theme)
            rename.configure(initialName: "name", theme: theme)
            hover.applyTheme(theme)
            let expectedAppearance: NSAppearance.Name = theme.isDark ? .darkAqua : .aqua
            for overlay in [commands, symbols, references] as [NSViewController] {
                let glass = try XCTUnwrap(overlay.view as? NSGlassEffectView)
                XCTAssertEqual(glass.appearance?.name, expectedAppearance)
                XCTAssertNotNil(glass.tintColor)
                XCTAssertTrue(labels(in: glass).contains { $0.textColor == .secondaryLabelColor })
            }
            for popoverOverlay in [actions, rename] as [NSViewController] {
                XCTAssertFalse(popoverOverlay.view is NSGlassEffectView)
                XCTAssertTrue(allViews(in: popoverOverlay.view).allSatisfy { !($0 is NSGlassEffectView) })
                XCTAssertEqual(popoverOverlay.view.appearance?.name, expectedAppearance)
                XCTAssertTrue(labels(in: popoverOverlay.view).contains { $0.textColor == .secondaryLabelColor })
            }
            let hoverRoot = try XCTUnwrap(hover.popover.contentViewController?.view)
            XCTAssertFalse(hoverRoot is NSGlassEffectView)
            XCTAssertTrue(allViews(in: hoverRoot).allSatisfy { !($0 is NSGlassEffectView) })
            XCTAssertEqual(hover.popover.appearance?.name, expectedAppearance)
            XCTAssertEqual(hoverRoot.appearance?.name, expectedAppearance)

            let row = try XCTUnwrap(commands.tableView(commands.tableView, viewFor: nil, row: 0))
            for tag in [1, 3] {
                let label = try XCTUnwrap(row.viewWithTag(tag) as? NSTextField)
                XCTAssertEqual(label.textColor, .secondaryLabelColor)
            }
        }
    }

    func testPopoversAttachSelfToResponderChainAndHandleCancelOperation() throws {
        let hostView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(
            contentRect: hostView.frame,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostView
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)

        let actions = CodeActionPopoverController()
        actions.show(actions: [], relativeTo: NSRect(x: 20, y: 20, width: 20, height: 20), of: hostView)
        XCTAssertTrue(actions.isShown)
        XCTAssertTrue(actions.popover.contentViewController === actions)
        let actionsWindow = try XCTUnwrap(actions.view.window)
        XCTAssertTrue(actionsWindow.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil))
        XCTAssertFalse(actions.isShown)
        XCTAssertNil(actions.popover.contentViewController)

        let rename = RenameSymbolPopoverController()
        rename.show(initialName: "oldName", relativeTo: NSRect(x: 20, y: 20, width: 20, height: 20), of: hostView)
        XCTAssertTrue(rename.isShown)
        XCTAssertTrue(rename.popover.contentViewController === rename)
        let renameWindow = try XCTUnwrap(rename.view.window)
        XCTAssertTrue(renameWindow.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil))
        XCTAssertFalse(rename.isShown)
        XCTAssertNil(rename.popover.contentViewController)

        let hover = HoverPopoverController()
        hover.show(
            hover: LSPHover(contents: LSPMarkupContent(kind: "plaintext", value: "func foo()")),
            relativeTo: NSRect(x: 20, y: 20, width: 20, height: 20),
            of: hostView,
            theme: .axiomDark
        )
        XCTAssertTrue(hover.isShown)
        let hoverView = try XCTUnwrap(hover.popover.contentViewController?.view)
        XCTAssertTrue(allViews(in: hoverView).allSatisfy { !($0 is NSGlassEffectView) })
        hover.dismiss()
        XCTAssertFalse(hover.isShown)
    }

    func testRemainingGlassOverlaysAndSidebarsUseAdaptiveSecondaryLabelColor() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "axiom-contrast-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "src"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sampleFile = root.appending(path: "src/main.swift")
        try "let value = 42\n".write(to: sampleFile, atomically: true, encoding: .utf8)
        let projectIndex = try DirectoryScanner.scan(rootURL: root)

        let quickOpen = QuickOpenPanelController()
        let completion = CompletionPopupController()
        let findBar = FindReplaceBarView(frame: NSRect(x: 0, y: 0, width: 480, height: 44))
        let searchSidebar = ProjectSearchSidebarViewController()
        _ = searchSidebar.view
        let sourceControl = SourceControlViewController()
        _ = sourceControl.view
        let fileTree = FileTreeSidebarViewController()
        _ = fileTree.view
        fileTree.reload(projectIndex: projectIndex, gitStatus: nil, theme: .axiomDark)

        for theme in [EditorTheme.axiomDark, .axiomLight] {
            quickOpen.present(relativeTo: nil, projectIndex: projectIndex, theme: theme)
            defer { quickOpen.close() }
            let quickOpenContent = try XCTUnwrap(quickOpen.window?.contentView)
            let quickOpenTable = try XCTUnwrap(allViews(in: quickOpenContent).compactMap { $0 as? NSTableView }.first)
            let quickOpenRow = try XCTUnwrap(quickOpen.tableView(quickOpenTable, viewFor: nil, row: 0))
            let pathLabel = try XCTUnwrap(quickOpenRow.viewWithTag(2) as? NSTextField)
            XCTAssertEqual(pathLabel.textColor, .secondaryLabelColor)

            completion.present(
                items: [LSPCompletionItem(label: "value", detail: "Int")],
                prefix: "",
                caretScreenRect: NSRect(x: 100, y: 100, width: 2, height: 18),
                parentWindow: nil,
                theme: theme
            )
            defer { completion.dismiss() }
            let completionContent = try XCTUnwrap(completion.window?.contentView)
            let completionTable = try XCTUnwrap(allViews(in: completionContent).compactMap { $0 as? NSTableView }.first)
            let completionRow = try XCTUnwrap(completion.tableView(completionTable, viewFor: nil, row: 0))
            let detailLabel = try XCTUnwrap(completionRow.viewWithTag(2) as? NSTextField)
            XCTAssertEqual(detailLabel.textColor, .secondaryLabelColor)

            findBar.focusSearchField(prefill: "missing", expandReplace: false)
            findBar.update(matchIndex: nil, totalMatches: 0, isInvalidRegex: false, theme: theme)
            let statusLabel = try XCTUnwrap(labels(in: findBar).first { $0.stringValue == "No results" })
            XCTAssertEqual(statusLabel.textColor, .secondaryLabelColor)

            searchSidebar.update(projectIndex: projectIndex, theme: theme)
            XCTAssertTrue(labels(in: searchSidebar.view).contains { $0.textColor == .secondaryLabelColor })

            sourceControl.update(repositoryRoot: root, theme: theme)
            let diffHeader = try XCTUnwrap(labels(in: sourceControl.view).first { $0.stringValue.contains("Diff") || $0.stringValue.contains("Select a file") })
            XCTAssertEqual(diffHeader.textColor, .secondaryLabelColor)

            fileTree.reload(projectIndex: projectIndex, gitStatus: nil, theme: theme)
            let fileOutline = try XCTUnwrap(allViews(in: fileTree.view).compactMap { $0 as? NSOutlineView }.first)
            if fileOutline.numberOfRows > 0 {
                let firstItem = fileOutline.item(atRow: 0)
                if let item = firstItem, fileOutline.isExpandable(item) {
                    fileOutline.expandItem(item)
                }
                for row in 0..<fileOutline.numberOfRows {
                    if let item = fileOutline.item(atRow: row), !fileOutline.isExpandable(item),
                       let cell = fileTree.outlineView(fileOutline, viewFor: nil, item: item) as? NSTableCellView
                    {
                        XCTAssertEqual(cell.imageView?.contentTintColor, .secondaryLabelColor)
                    }
                }
            }
        }
    }

    func testDismissedPopoversLeaveTheOtherSplitPaneFocused() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = WorkspaceController(config: .default)
        let controller = EditorWindowController(workspace: workspace, sessionStore: WorkspaceSessionStore(baseDirectoryURL: root))
        controller.suppressWelcomeView = true
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        window.makeKeyAndOrderFront(nil)
        let first = controller.editorView
        controller.splitRight()
        let second = controller.editorView
        let secondPane = workspace.activePaneID
        XCTAssertFalse(first === second)
        let actions = CodeActionPopoverController()
        let rename = RenameSymbolPopoverController()

        for (show, dismiss, isShown) in [
            ({ actions.show(actions: [], relativeTo: NSRect(x: 10, y: 10, width: 1, height: 1), of: first) },
             { actions.dismiss() }, { actions.isShown }),
            ({ rename.show(initialName: "name", relativeTo: NSRect(x: 10, y: 10, width: 1, height: 1), of: first) },
             { rename.dismiss() }, { rename.isShown })
        ] {
            XCTAssertTrue(window.makeFirstResponder(first))
            show()
            XCTAssertTrue(isShown())
            dismiss()
            XCTAssertFalse(isShown())
            XCTAssertTrue(window.makeFirstResponder(second))
            dismiss()
            XCTAssertTrue(window.firstResponder === second)
            XCTAssertEqual(workspace.activePaneID, secondPane)
        }
    }

    func testDismissedOverlaysReleaseControllersAndContainers() {
        assertReleased { let overlay = CommandPaletteController(); overlay.dismiss(); return (overlay, overlay.panel) }
        assertReleased { let overlay = SymbolPalettePanelController(); overlay.dismiss(); return (overlay, overlay.panel) }
        assertReleased { let overlay = ReferencesPaletteController(); overlay.dismiss(); return (overlay, overlay.panel) }
        assertReleased { let overlay = GoToLinePanelController(); overlay.dismiss(); return (overlay, overlay.panel) }
        assertReleased { let overlay = CodeActionPopoverController(); overlay.dismiss(); return (overlay, overlay.popover) }
        assertReleased { let overlay = RenameSymbolPopoverController(); overlay.dismiss(); return (overlay, overlay.popover) }
    }

    private func assertReleased(
        _ makeOverlay: () -> (NSViewController, AnyObject),
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        weak var controller: NSViewController?
        weak var container: AnyObject?
        autoreleasepool {
            let overlay = makeOverlay()
            controller = overlay.0
            container = overlay.1
        }
        XCTAssertNil(controller, file: file, line: line)
        XCTAssertNil(container, file: file, line: line)
    }

    private func labels(in view: NSView) -> [NSTextField] {
        (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { labels(in: $0) }
    }

    private func allViews(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { allViews(in: $0) }
    }
}
