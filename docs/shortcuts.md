# Keyboard Shortcuts

These are the default shortcuts in Axiom v1.0.0. See [Configuration](configuration.md#keymap-overrides-keymaptoml) for commands you can rebind in `~/.config/axiom/keymap.toml`.

## File

| Action | Shortcut |
| :--- | :--- |
| New Tab | `Cmd+N` |
| New Window | `Cmd+Shift+N` |
| Open File or Folder | `Cmd+O` |
| Save | `Cmd+S` |
| Save As | `Cmd+Shift+S` |
| Close Tab | `Cmd+W` |
| Reopen Closed Tab | `Cmd+Shift+T` |
| Settings… | `Cmd+,` |
| Quit Axiom | `Cmd+Q` |

## Edit

| Action | Shortcut |
| :--- | :--- |
| Undo | `Cmd+Z` |
| Redo | `Cmd+Shift+Z` |
| Cut | `Cmd+X` |
| Copy | `Cmd+C` |
| Paste | `Cmd+V` |
| Select All | `Cmd+A` |
| Toggle Line Comment | `Cmd+/` |
| Move Line Up | `Option+Up` |
| Move Line Down | `Option+Down` |
| Duplicate Line Down | `Option+Shift+Down` |
| Duplicate Line or Selection | `Cmd+Shift+D` |
| Delete Line | `Cmd+Shift+K` |
| Join Lines | `Ctrl+J` |
| Indent Lines | `Cmd+]` |
| Outdent Lines | `Cmd+[` |
| Format Document | `Option+Shift+F` |

## Navigation and Symbols

| Action | Shortcut |
| :--- | :--- |
| Command Palette | `Cmd+Shift+P` |
| Quick Open File | `Cmd+P` |
| Go to Line | `Cmd+L` |
| Go to Symbol in Document | `Cmd+Shift+O` |
| Go to Symbol in Workspace | `Cmd+T` |
| Quick Fix / Code Actions | `Cmd+.` |
| Trigger Completion | `Ctrl+Space` |
| Show Hover Documentation | `F1` |
| Rename Symbol | `F2` |
| Go to Definition | `F12` or `Cmd+Click` |
| Find All References | `Shift+F12` |
| Next Diagnostic | `F8` |
| Previous Diagnostic | `Shift+F8` |
| Next Git Change (Next Git Hunk) | `Option+F8` |
| Previous Git Change (Previous Git Hunk) | `Option+Shift+F8` |

Typing `.` or `::` can also trigger completion.

## Search and Multi-Cursor

| Action | Shortcut |
| :--- | :--- |
| Find in File | `Cmd+F` |
| Find and Replace in File | `Cmd+Option+F` |
| Find Next Match | `Cmd+G` |
| Find Previous Match | `Cmd+Shift+G` |
| Project Search and Replace | `Cmd+Shift+F` |
| Select Next Occurrence | `Cmd+D` |
| Select All Occurrences | `Cmd+Shift+L` |
| Add Cursor at Click | `Option+Click` |
| Collapse to Primary Cursor | `Escape` |

## View and Splits

| Action | Shortcut |
| :--- | :--- |
| Toggle Sidebar | `Cmd+B` |
| Focus Source Control Sidebar | `Ctrl+Shift+G` |
| Toggle Problems | `Cmd+Shift+M` |
| Split Pane Right | `Cmd+\` |
| Split Pane Down | `Cmd+Shift+\` |
| Close Active Split Pane | `Cmd+Shift+W` |
| Focus Previous Split Pane | `Cmd+Option+Left` |
| Focus Next Split Pane | `Cmd+Option+Right` |
| Previous Tab | `Cmd+Shift+[` |
| Next Tab | `Cmd+Shift+]` |
| Select Tab 1–8 / Last Tab | `Cmd+1`–`Cmd+8` / `Cmd+9` |
| Zoom In | `Cmd+=` |
| Zoom Out | `Cmd+-` |
| Reset Zoom | `Cmd+0` |

Tab selection applies to the active split pane. Explorer and Toggle Theme are available from the View menu and the Command Palette (`Cmd+Shift+P`). To assign shortcuts, bind `view.explorer` and `view.toggleTheme` in `~/.config/axiom/keymap.toml`.

## Terminal

| Action | Shortcut |
| :--- | :--- |
| Toggle Terminal Panel | `Cmd+J` or `` Ctrl+` `` |
| New Terminal Session | `` Ctrl+Shift+` `` |
| Clear Terminal Scrollback | `Cmd+K` |
| Run Build Task | `Cmd+Shift+B` |
| Run Test Task | `Cmd+Shift+U` |
| Open `file:line` Reference in Terminal | `Cmd+Click` |

Clear Terminal Scrollback clears the history of the active terminal session.
