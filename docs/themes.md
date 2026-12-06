# Themes

Axiom ships with two built-in themes and supports custom TOML theme files loaded from `~/.config/axiom/themes/`. Theme files are watched on disk and reload automatically when saved.

## Built-in Themes

- `axiom-dark` (default): Dark palette designed for low glare.
- `axiom-light`: Light palette for bright environments.

Choose **Toggle Theme** in the **View** menu or in the Command Palette (`Cmd+Shift+P`) to switch between dark and light. To assign a shortcut, bind `"view.toggleTheme"` in `~/.config/axiom/keymap.toml`.

To choose a theme in your configuration, set `appearance.theme` in `~/.config/axiom/config.toml`.

```toml
[appearance]
theme = "axiom-dark"
```

## Custom Themes

Create a TOML file at `~/.config/axiom/themes/<name>.toml` and set `appearance.theme = "<name>"` in `config.toml`.

All color values use `#RRGGBB` or `#RRGGBBAA` hex strings. Any omitted key inherits from `axiom-dark` when `theme.is_dark = true` (default) or from `axiom-light` when `theme.is_dark = false`.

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

- `[theme]`: `name` (display name) and `is_dark` (boolean, selects the fallback base palette and macOS window appearance).
- `[colors]`: Editor viewport, gutter, selection, cursor, search highlights, bracket match, diagnostic underlines, and Git diff gutter bar colors.
- `[syntax]`: Token colors for all `AxiomSyntax` token kinds, including ARM64 assembly tokens (`register`, `instruction`, `label`).
- `[terminal]`: Terminal background, foreground, and the 16-color ANSI palette (`ansi_0` through `ansi_15`). 256-color and 24-bit truecolor escape sequences render directly.
