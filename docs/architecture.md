# Axiom v1.0.0 Architecture

Axiom is a native editor for macOS 26 and later on Apple Silicon. SwiftPM builds seven modules with Swift 6.4, Swift 6 concurrency checking, and `.treatAllWarnings(as: .error)` on every target. The package has zero third-party dependencies. Git and language servers run as separate processes when those features are used.

## Modules

| Module | Direct dependencies | Responsibility |
| :--- | :--- | :--- |
| `AxiomCore` | None | Text storage and editing, buffer search, fuzzy matching, TOML configuration and keymaps, workspace state, task resolution, and the version string. |
| `AxiomFS` | `AxiomCore` | Directory indexing, FSEvents, file operations, binary detection, project search and replace, and Git queries and operations. |
| `AxiomSyntax` | `AxiomCore` | Language detection, comment and quote rules, and syntax tokens. |
| `AxiomLSP` | `AxiomCore`, `AxiomSyntax` | Language server discovery, process transport, protocol models, and document synchronization. |
| `AxiomTerminal` | `AxiomCore` | PTY sessions, ANSI parsing, the terminal grid, scrollback, and viewport snapshots. |
| `AxiomRender` | `AxiomCore`, `AxiomFS`, `AxiomSyntax`, `AxiomLSP`, `AxiomTerminal` | CoreText font metrics and glyph atlas, viewport layout, TOML themes, and Metal rendering for the editor and terminal. |
| `AxiomApp` | `AxiomCore`, `AxiomFS`, `AxiomSyntax`, `AxiomLSP`, `AxiomTerminal`, `AxiomRender` | CLI entry point, AppKit windows and panels, document lifecycle, and integration of the other modules. |

## Editing and Rendering

`AxiomCore` stores text in a UTF-8 rope with line and UTF-16 indexing. `TextDocument` owns selections, undo and redo history, and dirty state. It implements multi-cursor editing, line operations, bracket matching, and literal and regex search and replace within the buffer.

In `AxiomApp`, `EditorView` handles AppKit input through `NSTextInputClient`. The editor controller updates the document, and `AxiomRender` lays out the visible text and draws it with Metal using a CoreText glyph atlas. The editor draws selections, carets, search matches, matching brackets, diagnostic underlines, and Git changes in the gutter. `AxiomSyntax` scans UTF-8 byte spans for Swift, Rust, C, C++, ARM64 assembly, TOML, JSON, and Markdown.

## Windows, Files, and Workspaces

`AppDelegate` creates the main menu and opens the initial files or workspace. `EditorWindowController` coordinates the Welcome screen, recursive split panes, tabs, the command palette, and the Explorer, Project Search, Source Control, and Problems views. `CommandRegistry` supplies command names and bindings to the palette and menus, using overrides from `keymap.toml`.

`WorkspaceController` manages open documents and the workspace folder. `AxiomFS` scans the folder using Git ignore rules and supplies the index for Explorer and Quick Open. Project search scans indexed files in parallel using bounded reads into byte snapshots. The file operations layer creates files and folders, renames them, and moves them to the Trash. Git services query status, branch names, and line diffs and perform staging, unstaging, discard, and commit operations for Source Control.

A bounded file check detects binary content before the workspace opens a text buffer. FSEvents tracks changes in the workspace and in directories containing open files outside it. The workspace compares changed files with their last known disk contents, reloads clean text buffers, and sends dirty-buffer conflicts to the window controller. The window prompts to reload or keep the local edits. Tabs show unsaved changes, and closing a dirty tab prompts the user. The workspace remembers recently closed files and applies configured whitespace and newline rules when writing.

`AxiomCore` stores recent workspace folders and session snapshots. The Welcome screen and `File > Open Recent` share the recent workspace list. Session snapshots record the workspace folder, open tabs, split layout, active tab, and cursor and scroll positions. Launch restoration follows `workspace.restore_session` when the CLI supplies no paths.

## Language Servers

`AxiomLSP` discovers servers such as `sourcekit-lsp`, `rust-analyzer`, and `clangd`, with overrides in `config.toml`. The workspace manager and client are actors. They manage server processes by workspace and language, exchanging JSON-RPC 2.0 messages over standard input and output.

The client synchronizes open documents and receives diagnostics. It sends requests for completion, hover, definitions, references, document and workspace symbols, formatting, rename, and code actions. `AxiomApp` presents the results and applies server edits to open buffers and files on disk.

## Terminal and Tasks

`AxiomTerminal` starts a shell with `forkpty` for each session. Its VT100 and xterm parser updates the terminal grid and handles 16-color, 256-color, and truecolor attributes, the alternate screen, and scrollback. `AxiomRender` draws terminal snapshots with Metal. The terminal panel in `AxiomApp` manages session tabs, selection and clipboard actions, scrollback controls, and bracketed paste.

`WorkspaceTaskResolver` in `AxiomCore` reads build and test commands from `[tasks]` or selects defaults from project files. `AxiomApp` runs the commands in the integrated terminal and opens source locations from `file:line` references in its output.

## Concurrency

AppKit controllers and Metal renderers run on the main actor. LSP actors isolate protocol state. Filesystem and PTY work use Dispatch, with synchronized access to shared state. Models sent across concurrency boundaries conform to `Sendable`.

## Configuration and Local State

| Path | Contents |
| :--- | :--- |
| `~/.config/axiom/config.toml` | Appearance, editor, terminal, LSP, workspace, and task settings. Native Settings writes to this file. |
| `~/.config/axiom/keymap.toml` | Command binding overrides. |
| `~/.config/axiom/themes/` | Custom TOML themes. |
| `~/Library/Application Support/Axiom/recent-workspaces.json` | Recent workspace folders. |
| `~/Library/Application Support/Axiom/sessions/` | Per-window session snapshots and `last-session.json`. |

## Version and Packaging

`AxiomVersion.current` in `AxiomCore` supplies the version shown by `axiom --version`, Welcome, and About. The bundle script reads the same value for `CFBundleShortVersionString`, builds the release executable, packages and signs `build/Axiom.app` locally, and links `build/axiom` to the bundled executable.
