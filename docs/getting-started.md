# Getting Started

This guide covers prerequisites, building Axiom from source, creating the macOS app bundle, CLI usage, and Cold Launch session restoration.

## Prerequisites

- macOS 26 (Tahoe) or later
- Apple Silicon (`arm64`)
- Swift 6.4 or later (Xcode or Swift toolchain)

Axiom has zero third-party dependencies and builds only against Apple system frameworks (`AppKit`, `CoreText`, `Metal`, `Darwin`, `Dispatch`, and `Synchronization`).

## Build and Test

Clone the repository and run the debug build and test suite:

```sh
swift build
swift test
```

All targets compile with strict Swift 6 concurrency and `-warnings-as-errors`.

## Creating the App Bundle

To build a release binary, package `build/Axiom.app`, and install the `./build/axiom` CLI launcher:

```sh
./scripts/bundle.sh
```

Verify the packaged binary:

```sh
./build/axiom --version
```

This prints `Axiom 0.7.0` and exits with status `0`.

## CLI Usage

Launch Axiom from the terminal using `./build/axiom`:

```sh
# Print version and exit
./build/axiom --version

# Cold launch (opens last session or an empty window, depending on config)
./build/axiom

# Open a specific file
./build/axiom path/to/file.swift

# Open a workspace folder
./build/axiom path/to/project
```

You can also open files or folders directly from the macOS menu bar with `Cmd+O` or by launching `build/Axiom.app`.

## Cold Launch and Session Restoration

When you launch Axiom without passing a file or folder argument, it checks `workspace.restore_session` in `~/.config/axiom/config.toml`:

- `auto` (default): Restores your previous workspace folder, open tabs, split pane layout, active tab, and cursor positions on cold launch. Explicit CLI path arguments override restoration.
- `always`: Always restores the saved session on launch.
- `never`: Starts with a clean empty window and does not restore previous tabs or folders.

Session state is saved automatically as you work and when quitting Axiom. See [Configuration](configuration.md) for full details.
