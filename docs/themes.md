# Themes

Axiom ships with two built-in palettes and loads custom TOML themes from `~/.config/axiom/themes/`. Saving a theme or `config.toml` updates open editor panes, terminal views, and workspace chrome without a restart.

## Built-in Themes

- `axiom-dark` (default): Dark palette designed for low glare.
- `axiom-light`: Light palette for bright environments.

Choose **Toggle Theme** in the **View** menu or in the Command Palette (`Cmd+Shift+P`) to switch the current workspace to the other built-in palette for the session. To assign a shortcut, bind `"view.toggleTheme"` in `~/.config/axiom/keymap.toml`.

To follow the macOS appearance, choose `auto` in **Settings > Appearance > Theme** or set it in `~/.config/axiom/config.toml`.

```toml
[appearance]
theme = "auto"
light_theme = "axiom-light"
dark_theme = "axiom-dark"
```

Set either appearance-specific key to a custom theme name to use it automatically. If you omit `theme` and supply either key, Axiom also follows macOS. Set `theme` to a built-in or custom name to keep that palette regardless of macOS appearance.

## Custom Themes

Create a TOML file at `~/.config/axiom/themes/<name>.toml` and set `appearance.theme = "<name>"` in `config.toml`.

All color values use `#RRGGBB` or `#RRGGBBAA` hex strings. Missing or invalid color values inherit from `axiom-dark` when `theme.is_dark = true` (default) or from `axiom-light` when `theme.is_dark = false`. If an entire theme file is missing or its TOML cannot be parsed, automatic mode uses the built-in palette for the current system appearance. Explicit theme selection falls back to `axiom-dark`.

Use `colors.ui_accent` to style selected sidebar buttons, tabs, and find options. It defaults to the cursor color. `colors.chrome_tint` tints the Liquid Glass surfaces in the sidebar, tab bar, Find and Replace, status bar, palettes, and popovers. Omit it for a subtle tint based on the editor background. Axiom uses opaque editor and terminal backgrounds even if their color strings specify an alpha channel.

### Complete Theme Schema

```toml
[theme]
name = "my-theme"
is_dark = true

[colors]
background = "#14161B"
foreground = "#E6EAF2"
gutter_background = "#101216"
gutter_separator = "#252934"
line_number = "#5B6275"
active_line_number = "#C7D0E0"
current_line_highlight = "#1C2029"
selection = "#2B4C7E8C"
cursor = "#58A6FF"
ui_accent = "#77B7FF"
chrome_tint = "#30456840"
search_match = "#E3B34147"
active_search_match = "#F0883E8C"
bracket_match = "#58A6FF4D"
diagnostic_error = "#F85149"
diagnostic_warning = "#E3B341"
git_added = "#3FB950"
git_modified = "#58A6FF"
git_deleted = "#F85149"

[syntax]
plain = "#E6EAF2"
keyword = { color = "#FF7B72", bold = true }
type = "#79C0FF"
function = "#D2A8FF"
string = "#A5D6FF"
number = "#FFA657"
comment = { color = "#7D8590", italic = true }
preprocessor = "#F778BA"
operator = "#C9D1D9"
attribute = "#E3B341"
register = "#56D364"
instruction = "#FF7B72"
label = "#F0883E"

[terminal]
background = "#101216"
foreground = "#E6EAF2"
ansi_0 = "#1C2029"
ansi_1 = "#F85149"
ansi_2 = "#3FB950"
ansi_3 = "#E3B341"
ansi_4 = "#58A6FF"
ansi_5 = "#BC8CFF"
ansi_6 = "#39C5CF"
ansi_7 = "#C7D0E0"
ansi_8 = "#6E7681"
ansi_9 = "#FF7B72"
ansi_10 = "#56D364"
ansi_11 = "#F2CC60"
ansi_12 = "#79C0FF"
ansi_13 = "#D2A8FF"
ansi_14 = "#56D4DD"
ansi_15 = "#F0F6FC"
```

A syntax entry can use a color string or a table with optional `color`, `bold`, and `italic` keys. A table can set both font styles or inherit the token color from the base theme. Set `appearance.syntax_font_styles = false` in `config.toml` to display syntax tokens in the regular font.

### Table Reference

- `[theme]` defines the display name and appearance. The filename supplies the display name when `name` is omitted. `is_dark` selects the base palette and window appearance.
- `[colors]` controls the editor, gutter, selection, cursor, search highlights, bracket match, diagnostic underlines, Git gutter bars, and workspace chrome.
- `[syntax]` sets token colors for all `AxiomSyntax` token kinds, including ARM64 assembly tokens (`register`, `instruction`, `label`).
- `[terminal]` sets the background, foreground, and the 16-color ANSI palette (`ansi_0` through `ansi_15`). 256-color and 24-bit truecolor escape sequences render directly.
