# Axiom v1.5.0

Axiom is a native code editor for Apple Silicon Macs. It uses AppKit for the interface, CoreText for font metrics and glyphs, and Metal to draw the editor and terminal. It is written in Swift and has zero third-party package dependencies.

## Features

- Edit in tabs and split panes with multiple cursors, line commands, and syntax highlighting for Swift, Rust, C, C++, ARM64 assembly, TOML, JSON, and Markdown.
- Find and replace text or regular expressions in the current file or across the workspace. Use Quick Open to find files by name.
- Connect a language server for completion, hover, diagnostics, definitions, and references. Rename symbols across files, format documents, and apply code actions.
- Review Git changes in the Source Control sidebar, preview diffs, stage or unstage files, and commit. Jump between changes from the editor gutter.
- Run shells in the integrated Metal-rendered PTY terminal with multiple sessions and scrollback. Run workspace build and test tasks and open source locations from their output.
- Find commands and their shortcuts in the Command Palette. Use native Settings or edit `~/.config/axiom/config.toml` directly, define shortcuts in `~/.config/axiom/keymap.toml`, and add custom TOML themes.
- Open a folder or start a file from the Welcome screen. Reopen workspace folders from `File > Open Recent`. Axiom rejects binary opens, reloads clean text buffers when files change on disk, and asks before discarding unsaved edits.

## Requirements

- macOS 26 (Tahoe) or later
- Apple Silicon (`arm64`)
- Swift 6.4 or later for source builds

## Install with Homebrew

```sh
brew tap itssuross/tap
brew install --cask axiom
```

With Homebrew 7 or later, run `brew trust --cask itssuross/tap/axiom` after tapping and before installing. If you installed an earlier version with the formula, run `brew uninstall --formula axiom` before installing the cask.

The cask installs the prebuilt app at `/Applications/Axiom.app` and links `axiom` into Homebrew's bin directory on your PATH. Run `axiom --version` to see `Axiom 1.5.0`.

## Build, Test, and Bundle

Build, test, and package Axiom from the repository root.

```sh
swift build
swift test
./scripts/bundle.sh
./build/axiom --version
```

The bundle script builds and locally signs `build/Axiom.app` and creates the `./build/axiom` launcher. Open the app in Finder or run `./build/axiom` from the terminal.

## Documentation

- [Getting Started](docs/getting-started.md)
- [Configuration](docs/configuration.md)
- [Automatic appearance and custom TOML themes](docs/themes.md)
- [Keyboard Shortcuts](docs/shortcuts.md)
- [Languages and LSP](docs/languages-and-lsp.md)
- [Architecture](docs/architecture.md)
- [Roadmap](docs/roadmap.md)

## License

[MIT](LICENSE)
