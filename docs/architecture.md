# Axiom Architecture

## Module DAG

Axiom has seven SwiftPM modules. The table lists each module’s direct dependencies.

### Implemented Targets (v0.10.0)

| Module | Role | Internal Dependencies |
| :--- | :--- | :--- |
| `AxiomCore` | UTF-8 rope buffer, selections, text document commands, in-file search and replace, bracket matching, occurrence selection, line comment/move/duplicate, undo/redo, TOML parser and serializer, config (`[appearance]`, `[editor]`, `[terminal]`, `[lsp]`, `[workspace]`, `[tasks]`), `KeymapConfig` (`keymap.toml` binding overrides), workspace session models, version | None |
| `AxiomFS` | Directory scanning, workspace indexing, fuzzy path matching, FSEvents watching, `WorkspaceFileOperations` (create file/folder, rename, move to trash), parallel zero-copy `mmap` project search and replace, Git status and line-diff queries, `GitRepositoryClient` (stage, unstage, diff, commit), `WorkspaceTaskResolver` (build and test command resolution) | `AxiomCore` |
| `AxiomSyntax` | Language detection, comment prefix and quote rules, zero-copy `Span<UInt8>` token lexing for Swift, Rust, C, C++, ARM64 Assembly, TOML, JSON, Markdown | `AxiomCore` |
| `AxiomLSP` | Language Server Protocol JSON-RPC 2.0 stdio transport, server discovery, document sync, diagnostics, completion, hover, definition, references, prepareRename/rename, document formatting, document symbols, workspace symbols, code actions, and workspace edit application | `AxiomCore`, `AxiomSyntax` |
| `AxiomTerminal` | Integrated PTY session (`forkpty`), VT100/xterm ANSI state machine, 16/256/24-bit SGR attributes, alternate screen buffer, terminal grid, scrollback history, and viewport snapshots | `AxiomCore` |
| `AxiomRender` | CoreText font metrics, glyph atlas, viewport layout, diagnostic underlines, search match and bracket pair highlights, Git diff gutter bars, TOML theme loader, Metal editor and terminal renderers | `AxiomCore`, `AxiomFS`, `AxiomSyntax`, `AxiomLSP`, `AxiomTerminal` |
| `AxiomApp` | AppKit shell, windows, multi-tab workspace, recursive split panes, session persistence across launches, `SettingsWindowController` backed by `config.toml`, `CommandRegistry`, `CommandPaletteController`, `ReferencesAndRenameControllers`, `ProblemsPanelViewController`, floating Find and Replace bar, integrated bottom terminal drawer with multi-session tabs, build/test task runner and `file:line` navigation, Explorer (with file operations), Project Search, and `SourceControlViewController` sidebar panels, Quick Open, Document Symbol Outline, Workspace Symbol Search, Quick Fix code action menu, status bar with Git branch and multi-cursor selection count, completion popup, hover popover, auto-closing brackets, `NSTextInputClient` input dispatch, CLI entrypoint | `AxiomCore`, `AxiomFS`, `AxiomLSP`, `AxiomRender`, `AxiomSyntax`, `AxiomTerminal` |

## Terminal and Editor Workflows

`AxiomTerminal` stores scrollback for each PTY session. `TerminalView` handles wheel and trackpad scrolling, tracks the text selection, and copies selected text through the macOS pasteboard. Paste sends text to the PTY and respects bracketed paste mode. Clear Scrollback drops the active session’s history, and `AxiomRender` draws the updated viewport.

`GoToLinePanelController` accepts a one-based line number with an optional column. It checks the location against the active document’s rope and passes it to the editor window controller.

`TabBarView` shows unsaved changes with a dot and exposes the tab context menu. The editor window controller prompts before closing a tab with unsaved changes. `WorkspaceController` tracks recently closed files, restores their editor positions when reopened, and handles numbered tab selection in the active pane. It also applies the configured whitespace and newline rules before writing a file.

## Toward v1.0.0

The v1.0.0 release is planned to focus on stability, performance tuning, and an `lldb-dap` debugger client for breakpoints, stepping, stack frames, and variable inspection.

## Versioning Discipline

- `0.1.0` -> `0.2.0` -> `0.3.0` -> ... : Major milestone releases.
- `0.x.y` : Patch releases and bug fixes.
- `1.0.0` : Daily-driver release.

## Configuration Paths

- User configuration: `~/.config/axiom/config.toml`
- Keymap overrides: `~/.config/axiom/keymap.toml`
- Custom themes directory: `~/.config/axiom/themes/`
