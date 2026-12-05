import AppKit
import AxiomCore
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

        for theme in [EditorTheme.axiomDark, .axiomLight] {
            commands.configure(commands: CommandRegistry().allCommands(), theme: theme)
            symbols.configure(mode: .documentSymbols([]), theme: theme)
            references.configure(locations: [], workspaceRootURL: nil, theme: theme)
            actions.configure(actions: [], theme: theme)
            rename.configure(initialName: "name", theme: theme)
            let expectedAppearance: NSAppearance.Name = theme.isDark ? .darkAqua : .aqua
            for overlay in [commands, symbols, references, actions, rename] as [NSViewController] {
                let glass = try XCTUnwrap(overlay.view as? NSGlassEffectView)
                XCTAssertEqual(glass.appearance?.name, expectedAppearance)
                XCTAssertNotNil(glass.tintColor)
                XCTAssertTrue(labels(in: glass).contains { $0.textColor == .secondaryLabelColor })
            }
            let row = try XCTUnwrap(commands.tableView(commands.tableView, viewFor: nil, row: 0))
            for tag in [1, 3] {
                let label = try XCTUnwrap(row.viewWithTag(tag) as? NSTextField)
                XCTAssertEqual(label.textColor, .secondaryLabelColor)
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
}
