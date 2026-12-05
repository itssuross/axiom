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

## v0.6.0 Capabilities

- Floating in-file Find and Replace bar (`Cmd+F`, `Cmd+Option+F`, `Cmd+G`, `Cmd+Shift+G`) with case sensitivity, whole-word, and regex toggles, plus live match counts.
- Live Metal rendering for search match highlights, active match emphasis, and matching bracket pair highlights.
- Multi-cursor occurrence selection (`Cmd+D` for next occurrence, `Cmd+Shift+L` for all occurrences) with selection count in the status bar.
- Language-aware line comment toggling (`Cmd+/`), line moving (`Option+Up`, `Option+Down`), and line duplication (`Option+Shift+Down`).
- Smart auto-closing brackets and quotes with selection wrapping, overtype skip, and paired backspace, configurable via `editor.auto_close_brackets`.
- Integrated Metal-rendered PTY terminal (`AxiomTerminal`) backed by `forkpty`, a VT100/xterm ANSI parser, 16/256/24-bit truecolor SGR, alternate screen buffer, and scrollback history.
- Bottom terminal drawer (`Cmd+J` or `Ctrl+\``) with multi-session terminal tabs (`Ctrl+Shift+\``), bracketed paste, and trackpad scrollback.
- Optional `[terminal]` overrides in `~/.config/axiom/config.toml` (`shell`, `font_size`) and custom terminal colors in theme files.
- UTF-8 rope text buffer with line and UTF-16 indexing, undo/redo coalescing, and dirty state tracking.
- Multi-cursor editing, word/line selection, clipboard copy/cut/paste, and IME composition via `NSTextInputClient`.
- GPU-accelerated Metal text renderer with a CoreText glyph atlas, pixel-snapped font metrics, tab stop expansion, and 2-cell wide glyph support (CJK and emoji).
- Smooth trackpad and mouse-wheel scrolling with finite horizontal and vertical clamping.
- Workspace file tree sidebar powered by `AxiomFS` with FSEvents directory watching (`Cmd+B` / `Cmd+1`) and live Git status badges.
- Parallel zero-copy `mmap` project-wide search and replace across indexed workspace files (`Cmd+Shift+F`).
- Inline Git diff gutter bars showing added, modified, and deleted lines, plus the active Git branch in the status bar.
- Recursive horizontal and vertical split panes with independent tab strips and active-pane focus highlights (`Cmd+\`, `Cmd+Shift+\`, `Cmd+Shift+W`, `Cmd+Option+Left`, `Cmd+Option+Right`).
- Fuzzy Quick Open (`Cmd+P`) across indexed workspace files.
- Multi-tab editing (`Cmd+T`, `Cmd+W`, `Cmd+Shift+[`, `Cmd+Shift+]`).
- Syntax highlighting via `AxiomSyntax` for Swift, Rust, C, C++, ARM64 Assembly, TOML, JSON, and Markdown.
- Language intelligence via `AxiomLSP` over JSON-RPC 2.0 stdio transport, with auto-discovery for `sourcekit-lsp`, `rust-analyzer`, and `clangd`, plus custom `[lsp]` server overrides in `~/.config/axiom/config.toml`.
- Live diagnostics with wavy underlines in the editor viewport, status bar error and warning counters, and keyboard diagnostic navigation (`F8`, `Shift+F8`).
- Code completion (`Ctrl+Space`, `.`, `::`), hover documentation (`F1`), and go-to-definition (`F12`, `Cmd+Click`).
- Built-in `axiom-dark` and `axiom-light` themes, plus custom TOML themes loaded from `~/.config/axiom/themes/`.
- Live configuration and theme reload when `~/.config/axiom/config.toml` or theme files change on disk.

## Keyboard Shortcuts

| Action | Shortcut |
| :--- | :--- |
| New Window | `Cmd+Shift+N` |
| New Tab | `Cmd+T` |
| Close Tab | `Cmd+W` |
| Previous / Next Tab | `Cmd+Shift+[` / `Cmd+Shift+]` |
| Open File | `Cmd+O` |
| Quick Open | `Cmd+P` |
| Find / Find & Replace | `Cmd+F` / `Cmd+Option+F` |
| Next / Previous Match | `Cmd+G` / `Cmd+Shift+G` |
| Project Search & Replace | `Cmd+Shift+F` |
| Toggle / Focus Sidebar | `Cmd+B` / `Cmd+1` |
| Toggle Terminal Panel | `Cmd+J` or `Ctrl+\`` |
| New Terminal Session | `Ctrl+Shift+\`` |
| Split Pane Right / Down | `Cmd+\` / `Cmd+Shift+\` |
| Close Active Split Pane | `Cmd+Shift+W` |
| Focus Previous / Next Split Pane | `Cmd+Option+Left` / `Cmd+Option+Right` |
| Save | `Cmd+S` |
| Save As | `Cmd+Shift+S` |
| Undo / Redo | `Cmd+Z` / `Cmd+Shift+Z` |
| Cut / Copy / Paste | `Cmd+X` / `Cmd+C` / `Cmd+V` |
| Select All | `Cmd+A` |
| Select Next / All Occurrences | `Cmd+D` / `Cmd+Shift+L` |
| Toggle Line Comment | `Cmd+/` |
| Move Line Up / Down | `Option+Up` / `Option+Down` |
| Duplicate Line Down | `Option+Shift+Down` |
| Trigger Completion | `Ctrl+Space` (or `.`, `::`) |
| Show Hover | `F1` |
| Go to Definition | `F12` or `Cmd+Click` |
| Next / Previous Diagnostic | `F8` / `Shift+F8` |
| Add Cursor | `Option+Click` |
| Collapse to Primary Cursor | `Escape` |
| Zoom In / Out / Reset | `Cmd++` / `Cmd+-` / `Cmd+0` |
| Toggle Dark / Light Theme | `Cmd+Shift+T` |

## Configuration

Axiom reads user settings from `~/.config/axiom/config.toml` on launch and reloads them automatically when the file changes. Missing or invalid keys fall back to defaults.

```toml
[appearance]
font_family = "SF Mono"
font_size = 13.0
line_height_multiplier = 1.35
theme = "axiom-dark" # "axiom-dark", "axiom-light", or a custom theme name

[editor]
tab_width = 4
insert_spaces = true
auto_indent = true
auto_close_brackets = true
show_line_numbers = true
highlight_current_line = true

[lsp]
# Optional per-language executable overrides (falls back to auto-discovery)
swift = "/usr/bin/sourcekit-lsp"
rust = "rust-analyzer"
c = "clangd"
cpp = "clangd"

[terminal]
# Optional shell path and font size overrides for integrated terminal sessions
shell = "/bin/zsh"
font_size = 13.0
```

Custom themes can be placed in `~/.config/axiom/themes/<name>.toml` with `[theme]`, `[colors]`, `[syntax]`, and optional `[terminal]` tables. Omitted colors inherit from `axiom-dark` or `axiom-light` based on `is_dark`.

## License

MIT License. See [LICENSE](LICENSE).
