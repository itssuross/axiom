# Axiom Architecture Reference

## Module DAG

Axiom is organized as a strict 7-module Directed Acyclic Graph (DAG). Dependencies flow strictly downward and cycles are forbidden.

### Implemented Targets (v0.5.0)

| Module | Role | Internal Dependencies |
| :--- | :--- | :--- |
| `AxiomCore` | UTF-8 rope buffer, selections, text document commands, undo/redo, TOML parser and config, version | None |
| `AxiomFS` | Directory scanning, workspace indexing, fuzzy path matching, FSEvents watching, parallel zero-copy `mmap` project search and replace, Git status and line-diff queries | `AxiomCore` |
| `AxiomSyntax` | Language detection and token lexing for Swift, Rust, C, C++, ARM64 Assembly, TOML, JSON, Markdown | `AxiomCore` |
| `AxiomLSP` | Language Server Protocol JSON-RPC 2.0 stdio transport, server discovery, document sync, diagnostics, completion, hover, definition | `AxiomCore`, `AxiomFS`, `AxiomSyntax` |
| `AxiomTerminal` | Integrated PTY session (`forkpty`), VT100/xterm ANSI state machine, 16/256/24-bit SGR attributes, alternate screen buffer, terminal grid and scrollback | `AxiomCore` |
| `AxiomRender` | CoreText font metrics, glyph atlas, viewport layout, diagnostic underlines, Git diff gutter bars, TOML theme loader, Metal editor and terminal renderers | `AxiomCore`, `AxiomSyntax`, `AxiomTerminal` |
| `AxiomApp` | AppKit shell, windows, multi-tab workspace, recursive split panes, integrated bottom terminal drawer with multi-session tabs, Explorer and Project Search sidebar with Git badges, Quick Open, status bar with Git branch display, completion popup, hover popover, `NSTextInputClient` input dispatch, CLI entrypoint | `AxiomCore`, `AxiomFS`, `AxiomLSP`, `AxiomRender`, `AxiomSyntax`, `AxiomTerminal` |

### Upcoming Daily-Driver Milestones (Toward v1.0.0)

| Area | Scope |
| :--- | :--- |
| Editing Polish | In-file find and replace, `Cmd+D` multi-cursor occurrence selection, comment toggling, and bracket matching |
| Navigation & Workspace | Symbol outline and session persistence across launches |
| Debugging (`lldb-dap`) | Debug Adapter Protocol client integration for stepping, breakpoints, and variable inspection |

## Versioning Discipline

- `0.1.0` -> `0.2.0` -> `0.3.0` -> ... : Major milestone releases.
- `0.x.y` : Patch releases and bug fixes.
- `1.0.0` : Daily-driver release.

## Configuration

- User configuration path: `~/.config/axiom/config.toml`
- Custom themes directory: `~/.config/axiom/themes/`
