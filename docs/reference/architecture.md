# Axiom Architecture Reference

## Module DAG

Axiom is structured as a strict 7-module Directed Acyclic Graph (DAG). Dependencies flow strictly downward; cycles are forbidden.

| Module | Role | Allowed Internal Dependencies |
| :--- | :--- | :--- |
| `AxiomCore` | Core data structures (rope/buffer, selections, commands, config, version) | None |
| `AxiomFS` | File I/O, workspace indexing, FSEvents watching, git status | `AxiomCore` |
| `AxiomSyntax` | Lexing, incremental parsing, syntax highlighting, folding | `AxiomCore` |
| `AxiomLSP` | Language Server Protocol JSON-RPC transport and client | `AxiomCore`, `AxiomFS` |
| `AxiomTerminal` | PTY management, VT/ANSI state machine, terminal grid | `AxiomCore` |
| `AxiomRender` | CoreText glyph atlas and Metal GPU text/UI rendering | `AxiomCore`, `AxiomSyntax`, `AxiomTerminal` |
| `AxiomApp` | AppKit shell, windows, input dispatch, lifecycle entrypoint | All library modules |

## Versioning Discipline

- `0.1.0` -> `0.2.0` -> ... : Major milestone releases.
- `0.x.y` : Patch releases and bug fixes.
- `1.0.0` : Daily-driver release.

## Configuration

- User configuration path: `~/.config/axiom/config.toml`
