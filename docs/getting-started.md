# Getting Started with Axiom v1.4.0

## Requirements

- macOS 26 (Tahoe) or later
- Apple Silicon (`arm64`)
- Swift 6.4 or later for source builds

Axiom uses Apple system frameworks and has zero third-party dependencies.

## Homebrew

```sh
brew tap itssuross/tap
brew install --cask axiom
```

With Homebrew 7 or later, run `brew trust --cask itssuross/tap/axiom` after tapping and before installing. If you installed an earlier version with the formula, run `brew uninstall --formula axiom` before installing the cask.

Homebrew installs the prebuilt app at `/Applications/Axiom.app` and links `axiom` into Homebrew's bin directory on your PATH. Open Axiom from Applications or run `axiom` in a terminal. Check the installed version with:

```sh
axiom --version
# Axiom 1.4.0
```

## Build, Test, and Bundle

From the repository root, run these commands to build and test Axiom, then package the release build.

```sh
swift build
swift test
./scripts/bundle.sh
./build/axiom --version
```

The bundle script creates `build/Axiom.app` and the `./build/axiom` launcher. The version command prints `Axiom 1.4.0` and exits with status `0`.

## Open Axiom

Open `build/Axiom.app` in Finder, or use the launcher from a terminal.

```sh
./build/axiom
./build/axiom path/to/file.swift
./build/axiom path/to/project
```

Use `File > Open…` (`Cmd+O`) to open a file or folder from the app.

## Welcome and Recent Workspaces

Axiom shows the Welcome screen in an empty window. Choose **Open Folder…** to open a workspace, **New File** to start an untitled document, or **Settings…** to open native Settings. Double-click a folder under **Recent Workspaces** to reopen it.

Use `File > Open Recent` from any window to reopen a workspace folder. Axiom uses the active window if it is empty and opens a new window otherwise. **Clear Recent** on the Welcome screen and **Clear Menu** in `File > Open Recent` both clear the folder history.

## Binary Files and Changes on Disk

Axiom checks files before opening them as text. If it detects a binary file, it leaves the file unopened and shows a message in the status bar.

When an open text file changes on disk, Axiom automatically reloads buffers with no unsaved edits. If a buffer has unsaved edits, Axiom shows a **Changed on Disk** prompt. Choose **Reload from Disk** to discard the unsaved edits and load the file from disk, or **Keep Local Changes** to continue editing the current buffer.

## Session Restoration

When you launch without a file or folder argument, `workspace.restore_session` in `~/.config/axiom/config.toml` controls whether Axiom restores the saved session.

- `auto` (default) follows the macOS setting for keeping windows open when quitting an app.
- `always` restores the saved session when one is available.
- `never` starts with an empty window.

Axiom saves the workspace folder, open tabs, split layout, active tab, and cursor positions as you work and when you quit. See [Configuration](configuration.md) for more settings.
