# Configuration

Axiom reads user settings from `~/.config/axiom/config.toml` at startup and reloads them automatically when the file changes on disk. You can also open `Axiom > Settings…` (`Cmd+,`) to view and edit settings in a native window that reads and writes `~/.config/axiom/config.toml` two-way. Missing or invalid keys fall back to their defaults, and out-of-range numeric values are clamped.

## Full Example

```toml
[appearance]
font_family = "SF Mono"
font_size = 13.0
font_ligatures = false
syntax_font_styles = true
line_height_multiplier = 1.35
theme = "auto"
light_theme = "axiom-light"
dark_theme = "axiom-dark"

[editor]
tab_width = 4
insert_spaces = true
auto_indent = true
auto_close_brackets = true
show_line_numbers = true
highlight_current_line = true
format_on_save = false
trim_trailing_whitespace = false
insert_final_newline = false

[terminal]
shell = "/bin/zsh"
shell_args = ["-l"]
font_family = "Menlo"
font_size = 13.0

[terminal.env]
EDITOR = "vim"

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
| `font_family` | String | `"SF Mono"` | Any installed monospaced font name | Editor font family and fallback for the terminal. |
| `font_size` | Number | `13.0` | `8.0` to `72.0` | Editor font size in points. |
| `font_ligatures` | Boolean | `false` | `true` or `false` | Use ligatures from the selected editor font when shaping text. |
| `syntax_font_styles` | Boolean | `true` | `true` or `false` | Apply the bold and italic syntax styles defined by the current theme. |
| `line_height_multiplier` | Number | `1.35` | `1.0` to `3.0` | Line height multiplier applied to font metrics. |
| `theme` | String | `"axiom-dark"` | `"auto"`, built-in theme name, or custom theme name | Follow macOS or pin a theme. If omitted with either appearance-specific key set, defaults to `"auto"`. See [Themes](themes.md). |
| `light_theme` | String | `"axiom-light"` | Built-in or custom theme name | Theme used by automatic mode in Light appearance. |
| `dark_theme` | String | `"axiom-dark"` | Built-in or custom theme name | Theme used by automatic mode in Dark appearance. |

## `[editor]`

| Key | Type | Default | Valid Range / Values | Description |
| :--- | :--- | :--- | :--- | :--- |
| `tab_width` | Integer | `4` | `1` to `16` | Visual width of a tab stop in columns. |
| `insert_spaces` | Boolean | `true` | `true` or `false` | Insert spaces instead of a literal tab character when pressing Tab. |
| `auto_indent` | Boolean | `true` | `true` or `false` | Preserve indentation when inserting a newline. |
| `auto_close_brackets` | Boolean | `true` | `true` or `false` | Auto-close brackets and quotes, wrap selections, skip over closing delimiters, and delete paired delimiters on backspace. |
| `show_line_numbers` | Boolean | `true` | `true` or `false` | Show the line number gutter on the left side of the editor. |
| `highlight_current_line` | Boolean | `true` | `true` or `false` | Highlight the background of the active cursor line. |
| `format_on_save` | Boolean | `false` | `true` or `false` | Run LSP document formatting before writing the file to disk when saving. |
| `trim_trailing_whitespace` | Boolean | `false` | `true` or `false` | Remove spaces and tabs at the ends of lines on save. |
| `insert_final_newline` | Boolean | `false` | `true` or `false` | Add a final newline on save when the file has content and is missing one. |

The Editor pane in `Axiom > Settings…` (`Cmd+,`) has checkboxes for both save options. Changes in either place update the other.

## `[terminal]`

| Key | Type | Default | Valid Range / Values | Description |
| :--- | :--- | :--- | :--- | :--- |
| `shell` | String | User login shell (`$SHELL` or `/bin/zsh`) | Non-empty executable path | Shell binary launched for integrated terminal sessions. |
| `shell_args` | Array of strings | `["-l"]` | One string per argument | Arguments for new terminal sessions. Omit the key or use an empty array to start a login shell. |
| `font_family` | String | Matches `appearance.font_family` | Any installed monospaced font name | Font family override for the integrated terminal. |
| `font_size` | Number | Matches `appearance.font_size` | `8.0` to `48.0` | Optional font size override for the integrated terminal panel. |

The Terminal pane in `Axiom > Settings…` (`Cmd+,`) reads and writes the shell, shell arguments, font family, and font size in `config.toml`. Settings splits shell arguments at whitespace. Use the TOML array when an argument needs to contain spaces. Clear the font family field to inherit the editor font.

### `[terminal.env]`

Add environment variables as string values under `[terminal.env]` in `config.toml`. They override matching inherited variables when a terminal session starts. Edit this table in the file. Settings preserves it when saving other changes.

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

## Keymap Overrides (`keymap.toml`)

Axiom loads sparse keyboard shortcut overrides from `~/.config/axiom/keymap.toml` at startup. Only the commands listed in `keymap.toml` are overridden; all other commands keep their default macOS bindings.

```toml
[bindings]
"workbench.commandPalette" = "Cmd+Shift+P"
"editor.formatDocument" = "Option+Shift+F"
"lsp.renameSymbol" = "F2"
"lsp.findReferences" = "Shift+F12"
"view.problems" = "Cmd+Shift+M"
```

### Chord Syntax

Keystrokes are written as `+`-separated modifiers followed by a key name:

- **Modifiers:** `Cmd` (`Command`), `Shift`, `Option` (`Opt`, `Alt`), `Ctrl` (`Control`).
- **Keys:** Single characters (`A` to `Z`, `0` to `9`, punctuation), function keys (`F1` to `F20`), and named keys (`Return`, `Escape`, `Tab`, `Space`, `Backspace`, `Delete`, `Up`, `Down`, `Left`, `Right`, `Home`, `End`, `PageUp`, `PageDown`, `Plus`, `Minus`).
- **Literal `+`:** Use a trailing `++` (for example `Cmd++`) or `Plus`.

### Common Command IDs

| Command ID | Action | Default Binding |
| :--- | :--- | :--- |
| `workbench.commandPalette` | Command Palette | `Cmd+Shift+P` |
| `file.newTab` | New Tab | `Cmd+N` |
| `file.open` | Open File or Folder | `Cmd+O` |
| `file.save` | Save | `Cmd+S` |
| `edit.toggleLineComment` | Toggle Line Comment | `Cmd+/` |
| `editor.formatDocument` | Format Document | `Option+Shift+F` |
| `edit.find` | Find in File | `Cmd+F` |
| `edit.findInProject` | Find in Project | `Cmd+Shift+F` |
| `navigation.quickOpen` | Quick Open | `Cmd+P` |
| `navigation.nextDiagnostic` | Next Diagnostic | `F8` |
| `navigation.previousDiagnostic` | Previous Diagnostic | `Shift+F8` |
| `lsp.codeActions` | Quick Fix / Code Actions | `Cmd+.` |
| `lsp.goToDefinition` | Go to Definition | `F12` |
| `lsp.findReferences` | Find All References | `Shift+F12` |
| `lsp.renameSymbol` | Rename Symbol | `F2` |
| `lsp.documentSymbols` | Go to Symbol in Editor | `Cmd+Shift+O` |
| `lsp.workspaceSymbols` | Go to Symbol in Workspace | `Cmd+T` |
| `view.explorer` | Explorer | None |
| `view.toggleTheme` | Toggle Theme | None |
| `view.sourceControl` | Focus Source Control | `Ctrl+Shift+G` |
| `view.problems` | Toggle Problems | `Cmd+Shift+M` |
| `view.toggleSidebar` | Toggle Sidebar | `Cmd+B` |
| `tasks.runBuild` | Run Build Task | `Cmd+Shift+B` |
| `tasks.runTest` | Run Test Task | `Cmd+Shift+U` |
| `terminal.toggle` | Toggle Terminal | `Cmd+J` |
| `app.settings` | Settings | `Cmd+,` |
