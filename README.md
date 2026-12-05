# Axiom

Axiom is a native macOS 26+ Apple Silicon code editor written in Swift 6.4 using AppKit, CoreText, and Metal, with zero third-party dependencies.

## Requirements

- macOS 26 (Tahoe) or later
- Apple Silicon (`arm64`)
- Swift 6.4+

## Build, Test, and Bundle

```sh
swift build
swift test
./scripts/bundle.sh
./build/axiom --version
./build/axiom
```

`./scripts/bundle.sh` builds a release binary and packages `build/Axiom.app` along with the `./build/axiom` CLI launcher.

## Documentation

- [Getting Started](docs/getting-started.md): Prerequisites, building from source, app bundling, CLI flags, and Cold Launch session restoration.
- [Configuration](docs/configuration.md): Full reference for `~/.config/axiom/config.toml` and `~/.config/axiom/keymap.toml`.
- [Themes](docs/themes.md): Built-in themes and custom TOML theme schema.
- [Keyboard Shortcuts](docs/shortcuts.md): Complete macOS shortcut reference.
- [Languages and LSP](docs/languages-and-lsp.md): Built-in syntax lexers and language server setup.
- [Architecture](docs/architecture.md): 7-module DAG overview and roadmap.

## What’s new in v0.10.0

- Scroll through terminal output with the mouse wheel or trackpad. Drag to select text, copy with `Cmd+C`, and paste with `Cmd+V`. Press `Cmd+K` to clear the active terminal session’s scrollback.
- Set the terminal’s font with `font_family` and startup arguments with `shell_args` under `[terminal]`. Set environment variables for new sessions under `[terminal.env]` in `~/.config/axiom/config.toml`.
- Press `Cmd+L` and enter a line number or `line:column` to jump within the active file.
- A dot marks tabs with unsaved changes. Axiom prompts before closing a tab with unsaved changes.
- Press `Cmd+Shift+T` to reopen a closed file. Use `Cmd+1` through `Cmd+8` to select a numbered tab or `Cmd+9` to select the last tab in the active pane.
- Right-click a tab to close it, close other tabs, close tabs to its right, copy the file path, or reveal the file in Finder.
- Enable `trim_trailing_whitespace` or `insert_final_newline` under `[editor]` or in `Axiom > Settings…` (`Cmd+,`) to clean up files on save.

## Editor features

- Command Palette (`Cmd+Shift+P`) with fuzzy search and current keyboard shortcuts.
- Custom keyboard shortcut overrides in `~/.config/axiom/keymap.toml` applied to menus and command dispatch.
- LSP Rename Symbol (`F2`) with `prepareRename` validation and multi-file workspace edit application.
- LSP Find All References (`Shift+F12`) with jump-to-source navigation across the workspace.
- LSP Document Formatting (`Option+Shift+F`) plus optional `editor.format_on_save` in `config.toml`.
- Explorer file operations context menu: New File, New Folder, Rename, Reveal in Finder, and Move to Trash.
- Workspace Problems panel (`Cmd+Shift+M`) grouping live LSP diagnostics by file and severity.
- `Axiom > Settings…` (`Cmd+,`) edits appearance, editor, terminal, workspace, and task settings in `~/.config/axiom/config.toml`.
- Source Control sidebar (`Ctrl+Shift+G`) with staged and unstaged file lists, unified diff preview, stage/unstage/discard actions, and commit support.
- Integrated workspace build and test tasks (`Cmd+Shift+B`, `Cmd+Shift+U`) with automatic project detection and `[tasks]` overrides, plus `Cmd+Click` navigation on `file:line` references inside the integrated terminal.
- Document Symbol Outline (`Cmd+Shift+O`) with fuzzy filtering across functions, types, and members in the active file.
- Workspace Symbol Search (`Cmd+T`) querying active language servers across the project.
- Quick Fix and Code Actions (`Cmd+.`) with workspace edit application directly to open buffers and files on disk.
- Configurable workspace session persistence (`workspace.restore_session = "auto" | "always" | "never"`) restoring workspace folders, split panes, open tabs, active tab, and cursor positions across launches.
- Floating in-file Find and Replace bar (`Cmd+F`, `Cmd+Option+F`, `Cmd+G`, `Cmd+Shift+G`) with case sensitivity, whole-word, and regex toggles, plus live match counts.
- Live Metal rendering for search match highlights, active match emphasis, and matching bracket pair highlights.
- Multi-cursor occurrence selection (`Cmd+D` for next occurrence, `Cmd+Shift+L` for all occurrences) with selection count in the status bar.
- Language-aware line comment toggling (`Cmd+/`), line moving (`Option+Up`, `Option+Down`), and line duplication (`Option+Shift+Down`).
- Auto-closing brackets and quotes with selection wrapping, overtype skip, and paired backspace.
- Integrated Metal-rendered PTY terminal (`AxiomTerminal`) backed by `forkpty`, a VT100/xterm ANSI parser, 16/256/24-bit truecolor SGR, alternate screen buffer, and scrollback history (`Cmd+J`, `` Ctrl+` ``, `` Ctrl+Shift+` ``).
- UTF-8 rope text buffer with line and UTF-16 indexing, undo/redo coalescing, and dirty state tracking.
- GPU-accelerated Metal text renderer with a CoreText glyph atlas, pixel-snapped font metrics, tab stop expansion, and 2-cell wide glyph support (CJK and emoji).
- Workspace file tree sidebar powered by `AxiomFS` with FSEvents directory watching and Git status indicators. Use `Cmd+B` to toggle the sidebar.
- Parallel zero-copy `mmap` project-wide search and replace across indexed workspace files (`Cmd+Shift+F`).
- Inline Git diff gutter bars showing added, modified, and deleted lines, plus the active Git branch in the status bar.
- Recursive horizontal and vertical split panes with independent tab strips and active-pane focus highlights (`Cmd+\`, `Cmd+Shift+\`, `Cmd+Shift+W`, `Cmd+Option+Left`, `Cmd+Option+Right`).
- Fuzzy Quick Open (`Cmd+P`) across indexed workspace files.
- Zero-copy `Span<UInt8>` syntax highlighting via `AxiomSyntax` for Swift, Rust, C, C++, ARM64 Assembly, TOML, JSON, and Markdown.
- Language intelligence via `AxiomLSP` over JSON-RPC 2.0 stdio transport, with auto-discovery for `sourcekit-lsp`, `rust-analyzer`, and `clangd`, live diagnostics (`F8`, `Shift+F8`), completion (`Ctrl+Space`), hover (`F1`), and go-to-definition (`F12`, `Cmd+Click`).
- Built-in `axiom-dark` and `axiom-light` themes, custom TOML themes in `~/.config/axiom/themes/`, and live reload on save.

## License

MIT License. See [LICENSE](LICENSE).
