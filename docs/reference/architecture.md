# Axiom Architecture Reference

## Module DAG

Axiom is organized as a strict 7-module Directed Acyclic Graph (DAG). Dependencies flow strictly downward and cycles are forbidden.

### Implemented Targets (v0.2.0)

| Module | Role | Internal Dependencies |
| :--- | :--- | :--- |
| `AxiomCore` | UTF-8 rope buffer, selections, text document commands, undo/redo, TOML parser and config, version | None |
| `AxiomFS` | Directory scanning, workspace indexing, fuzzy path matching, FSEvents watching | `AxiomCore` |
| `AxiomSyntax` | Language detection and token lexing for Swift, Rust, C, C++, ARM64 Assembly, TOML, JSON, Markdown | `AxiomCore` |
| `AxiomRender` | CoreText font metrics, glyph atlas, viewport layout, TOML theme loader, Metal renderer | `AxiomCore`, `AxiomSyntax` |
| `AxiomApp` | AppKit shell, windows, multi-tab workspace, sidebar, Quick Open, status bar, `NSTextInputClient` input dispatch, CLI entrypoint | `AxiomCore`, `AxiomFS`, `AxiomRender`, `AxiomSyntax` |

### Planned Module Roadmap

| Module | Role | Allowed Internal Dependencies |
| :--- | :--- | :--- |
| `AxiomLSP` | Language Server Protocol JSON-RPC transport and client | `AxiomCore`, `AxiomFS` |
| `AxiomTerminal` | PTY management, VT/ANSI state machine, terminal grid | `AxiomCore` |

As `AxiomTerminal` is added, `AxiomRender` will depend on it, and `AxiomApp` will depend on all library modules.

## Versioning Discipline

- `0.1.0` -> `0.2.0` -> ... : Major milestone releases.
- `0.x.y` : Patch releases and bug fixes.
- `1.0.0` : Daily-driver release.

## Configuration

- User configuration path: `~/.config/axiom/config.toml`
- Custom themes directory: `~/.config/axiom/themes/`
