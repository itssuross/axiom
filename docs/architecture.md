# Axiom Architecture

## Module DAG

Axiom is organized as a strict 7-module Directed Acyclic Graph (DAG). Dependencies flow strictly downward and cycles are forbidden.

### Implemented Targets (v0.7.0)

| Module | Role | Internal Dependencies |
| :--- | :--- | :--- |
| `AxiomCore` | UTF-8 rope buffer, selections, text document commands, in-file search and replace, bracket matching, occurrence selection, line comment/move/duplicate, undo/redo, TOML parser, config (`[appearance]`, `[editor]`, `[terminal]`, `[lsp]`, `[workspace]`), workspace session models, version | None |
| `AxiomFS` | Directory scanning, workspace indexing, fuzzy path matching, FSEvents watching, parallel zero-copy `mmap` project search and replace, Git status and line-diff queries | `AxiomCore` |
| `AxiomSyntax` | Language detection, comment prefix and quote rules, zero-copy `Span<UInt8>` token lexing for Swift, Rust, C, C++, ARM64 Assembly, TOML, JSON, Markdown | `AxiomCore` |
| `AxiomLSP` | Language Server Protocol JSON-RPC 2.0 stdio transport, server discovery, document sync, diagnostics, completion, hover, definition, document symbols, workspace symbols, code actions, and workspace edit application | `AxiomCore`, `AxiomFS`, `AxiomSyntax` |
| `AxiomTerminal` | Integrated PTY session (`forkpty`), VT100/xterm ANSI state machine, 16/256/24-bit SGR attributes, alternate screen buffer, terminal grid and scrollback | `AxiomCore` |
| `AxiomRender` | CoreText font metrics, glyph atlas, viewport layout, diagnostic underlines, search match and bracket pair highlights, Git diff gutter bars, TOML theme loader, Metal editor and terminal renderers | `AxiomCore`, `AxiomSyntax`, `AxiomTerminal` |
| `AxiomApp` | AppKit shell, windows, multi-tab workspace, recursive split panes, session persistence across launches, floating Find and Replace bar, integrated bottom terminal drawer with multi-session tabs, Explorer and Project Search sidebar with Git badges, Quick Open, Document Symbol Outline, Workspace Symbol Search, Quick Fix code action menu, status bar with Git branch and multi-cursor selection count, completion popup, hover popover, auto-closing brackets, `NSTextInputClient` input dispatch, CLI entrypoint | `AxiomCore`, `AxiomFS`, `AxiomLSP`, `AxiomRender`, `AxiomSyntax`, `AxiomTerminal` |

### Upcoming Daily-Driver Milestones (Toward v1.0.0)

| Area | Scope |
| :--- | :--- |
| Workflow and Preferences (v0.8.0) | Source Control sidebar panel (stage, unstage, diff, commit), native Settings window backed by `config.toml`, and integrated build/test task runner |
| Debugging (`lldb-dap`) | Debug Adapter Protocol client integration for stepping, breakpoints, and variable inspection |

## Versioning Discipline

- `0.1.0` -> `0.2.0` -> `0.3.0` -> ... : Major milestone releases.
- `0.x.y` : Patch releases and bug fixes.
- `1.0.0` : Daily-driver release.

## Configuration Paths

- User configuration: `~/.config/axiom/config.toml`
- Custom themes directory: `~/.config/axiom/themes/`
