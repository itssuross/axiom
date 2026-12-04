# Axiom Architecture Reference

## Module DAG

Axiom is organized as a strict 7-module Directed Acyclic Graph (DAG). Dependencies flow strictly downward and cycles are forbidden.

### Implemented Targets (v0.1.0)

| Module | Role | Internal Dependencies |
| :--- | :--- | :--- |
| `AxiomCore` | UTF-8 rope buffer, selections, text document commands, undo/redo, TOML config, version | None |
| `AxiomRender` | CoreText font metrics, glyph atlas, viewport layout, theme definitions, Metal renderer | `AxiomCore` |
| `AxiomApp` | AppKit shell, windows, status bar, `NSTextInputClient` input dispatch, CLI entrypoint | `AxiomCore`, `AxiomRender` |

### Planned Module Roadmap

| Module | Role | Allowed Internal Dependencies |
| :--- | :--- | :--- |
| `AxiomFS` | File I/O, workspace indexing, FSEvents watching, git status | `AxiomCore` |
| `AxiomSyntax` | Lexing, incremental parsing, syntax highlighting, folding | `AxiomCore` |
| `AxiomLSP` | Language Server Protocol JSON-RPC transport and client | `AxiomCore`, `AxiomFS` |
| `AxiomTerminal` | PTY management, VT/ANSI state machine, terminal grid | `AxiomCore` |

As `AxiomSyntax` and `AxiomTerminal` are added, `AxiomRender` will depend on them, and `AxiomApp` will depend on all library modules.

## Versioning Discipline

- `0.1.0` -> `0.2.0` -> ... : Major milestone releases.
- `0.x.y` : Patch releases and bug fixes.
- `1.0.0` : Daily-driver release.

## Configuration

- User configuration path: `~/.config/axiom/config.toml`
