# Axiom Agent Manual

## Tech Stack
- **Platform:** macOS 26 (Tahoe)+, Apple Silicon (`arm64`) only.
- **Language & Build:** Swift 6.4 via `SwiftPM`.
- **Dependencies:** Zero third-party dependencies. Apple first-party frameworks only (`AppKit`, `CoreText`, `Metal`, `Darwin`, `Dispatch`, `Synchronization`).

## Code Style
- Write clean, self-documenting Swift.
- **No unnecessary comments.** Add comments only for genuinely non-obvious invariants, `unsafe`/Darwin FFI contracts, or subtle algorithmic constraints.
- Use plain, human-written prose with zero em dashes in `README.md` and all `docs/` files.

## Build & Concurrency Rules
- Every SwiftPM target must enforce `swiftSettings: [.treatAllWarnings(as: .error)]`.
- Strict Swift 6 concurrency: `Sendable` everywhere, zero data races.
- Never claim success without running `swift build` and `swift test` with zero warnings and zero errors.

## Git Rules
- **Single-file-per-commit** in dependency order using concise Conventional Commits.
- Maintain a clean working tree; never stage build artifacts or temporary files.
- `swift test` must pass before pushing.

## Architecture and Documentation Reference
- Read `docs/architecture.md` first for module boundaries, versioning, and configuration paths instead of scanning the full repository.
- Top-level user guides live in `docs/`: `getting-started.md`, `configuration.md`, `themes.md`, `shortcuts.md`, `languages-and-lsp.md`, and `architecture.md`.
