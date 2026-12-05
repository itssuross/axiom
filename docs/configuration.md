# Configuration

Axiom reads user settings from `~/.config/axiom/config.toml` at startup and reloads them automatically when the file changes on disk. You can also open `Axiom > Settings…` (`Cmd+,`) to view and edit settings in a native window that reads and writes `~/.config/axiom/config.toml` two-way. Missing or invalid keys fall back to their defaults, and out-of-range numeric values are clamped.

## Full Example

```toml
[appearance]
font_family = "SF Mono"
font_size = 13.0
line_height_multiplier = 1.35
theme = "axiom-dark"

[editor]
tab_width = 4
insert_spaces = true
auto_indent = true
auto_close_brackets = true
show_line_numbers = true
highlight_current_line = true

[terminal]
shell = "/bin/zsh"
font_size = 13.0

[lsp]
swift = "/usr/bin/sourcekit-lsp"
rust = "rust-analyzer"
c = "clangd"
cpp = ["clangd", "--background-index"]

[workspace]
restore_session = "auto"

[tasks]
build_command = "swift build"
test_command = "swift test"
```

## `[appearance]`

| Key | Type | Default | Valid Range / Values | Description |
| :--- | :--- | :--- | :--- | :--- |
| `font_family` | String | `"SF Mono"` | Any installed monospaced font name | Primary editor and terminal font family. |
| `font_size` | Number | `13.0` | `8.0` to `72.0` | Editor font size in points. |
| `line_height_multiplier` | Number | `1.35` | `1.0` to `3.0` | Line height multiplier applied to font metrics. |
| `theme` | String | `"axiom-dark"` | `"axiom-dark"`, `"axiom-light"`, or custom theme name | Active color theme. See [Themes](themes.md). |

## `[editor]`

| Key | Type | Default | Valid Range / Values | Description |
| :--- | :--- | :--- | :--- | :--- |
| `tab_width` | Integer | `4` | `1` to `16` | Visual width of a tab stop in columns. |
| `insert_spaces` | Boolean | `true` | `true` or `false` | Insert spaces instead of a literal tab character when pressing Tab. |
| `auto_indent` | Boolean | `true` | `true` or `false` | Preserve indentation when inserting a newline. |
| `auto_close_brackets` | Boolean | `true` | `true` or `false` | Auto-close brackets and quotes, wrap selections, skip over closing delimiters, and delete paired delimiters on backspace. |
| `show_line_numbers` | Boolean | `true` | `true` or `false` | Show the line number gutter on the left side of the editor. |
| `highlight_current_line` | Boolean | `true` | `true` or `false` | Highlight the background of the active cursor line. |

## `[terminal]`

| Key | Type | Default | Valid Range / Values | Description |
| :--- | :--- | :--- | :--- | :--- |
| `shell` | String | User login shell (`$SHELL` or `/bin/zsh`) | Non-empty executable path | Shell binary launched for integrated terminal sessions. |
| `font_size` | Number | Matches `appearance.font_size` | `8.0` to `48.0` | Optional font size override for the integrated terminal panel. |

## `[lsp]`

Maps lowercase language identifiers (`swift`, `rust`, `c`, `cpp`) to either a single executable path string or an array of `[executable, arg1, arg2, ...]`.

If a language is omitted from `[lsp]`, Axiom auto-discovers standard language servers on `PATH` and in common macOS toolchain locations. See [Languages and LSP](languages-and-lsp.md) for details.

## `[workspace]`

| Key | Type | Default | Valid Range / Values | Description |
| :--- | :--- | :--- | :--- | :--- |
| `restore_session` | String (or Boolean) | `"auto"` | `"auto"`, `"always"`, `"never"` (`true` maps to `"always"`, `false` maps to `"never"`) | Controls whether Axiom restores the previous workspace folder, split panes, open tabs, and cursor positions on launch. |

## `[tasks]`

| Key | Type | Default | Valid Range / Values | Description |
| :--- | :--- | :--- | :--- | :--- |
| `build_command` | String | Auto-detected from workspace | Non-empty shell command | Command run by `Terminal > Run Build Task` (`Cmd+Shift+B`). When omitted, Axiom detects the project type (`Package.swift`, `Cargo.toml`, `CMakeLists.txt`, `Makefile`, `package.json`). |
| `test_command` | String | Auto-detected from workspace | Non-empty shell command | Command run by `Terminal > Run Test Task` (`Cmd+Shift+U`). When omitted, Axiom detects the project type automatically. |
