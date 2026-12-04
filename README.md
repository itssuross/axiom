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

## v0.1.0 Capabilities

- UTF-8 rope text buffer with line and UTF-16 indexing, undo/redo coalescing, and dirty state tracking.
- Multi-cursor editing, word/line selection, clipboard copy/cut/paste, and IME composition via `NSTextInputClient`.
- GPU-accelerated Metal text renderer with a CoreText glyph atlas, pixel-snapped font metrics, tab stop expansion, and 2-cell wide glyph support (CJK and emoji).
- Smooth trackpad and mouse-wheel scrolling with finite horizontal and vertical clamping.
- Native AppKit multi-window shell with transparent titlebar, status bar, file open/save/save-as, font zoom, and `Axiom Dark` / `Axiom Light` themes.
- TOML configuration loader reading `~/.config/axiom/config.toml` with safe defaults.

## Keyboard Shortcuts

| Action | Shortcut |
| :--- | :--- |
| New Window | `Cmd+N` |
| Open File | `Cmd+O` |
| Save | `Cmd+S` |
| Save As | `Cmd+Shift+S` |
| Undo / Redo | `Cmd+Z` / `Cmd+Shift+Z` |
| Cut / Copy / Paste | `Cmd+X` / `Cmd+C` / `Cmd+V` |
| Select All | `Cmd+A` |
| Add Cursor | `Option+Click` |
| Collapse to Primary Cursor | `Escape` |
| Zoom In / Out / Reset | `Cmd++` / `Cmd+-` / `Cmd+0` |
| Toggle Dark / Light Theme | `Cmd+Shift+T` |

## Configuration

Axiom reads user settings from `~/.config/axiom/config.toml` on launch. Missing or invalid keys fall back to defaults.

```toml
font_family = "SF Mono"
font_size = 13.0
line_height_multiplier = 1.35
tab_width = 4
insert_spaces = true
show_line_numbers = true
theme = "axiom-dark" # or "axiom-light"
```

## License

MIT License. See [LICENSE](LICENSE).
