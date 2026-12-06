# Axiom Agent Manual

## Tech Stack
- **Platform:** macOS 26 (Tahoe)+, Apple Silicon (`arm64`) only.
- **Language & Build:** Swift 6.4 via `SwiftPM`.
- **Dependencies:** Zero third-party dependencies. Apple first-party frameworks only (`AppKit`, `CoreText`, `Metal`, `Darwin`, `Dispatch`, `Synchronization`).

## Code Style
- Write clean, self-documenting Swift.
- **No unnecessary comments.** Add comments only for genuinely non-obvious invariants, `unsafe`/Darwin FFI contracts, or subtle algorithmic constraints.
- Use plain, human-written prose with zero em dashes in `README.md` and all `docs/` files.
- Use plain prose with zero em dashes in `AGENTS.md`, commit messages, and GitHub release metadata.

## Build & Concurrency Rules
- Every SwiftPM target must enforce `swiftSettings: [.treatAllWarnings(as: .error)]`.
- Strict Swift 6 concurrency: `Sendable` everywhere, zero data races.
- Never claim success without running `swift build` and `swift test` with zero warnings and zero errors.

## Git Rules
- **Single-file-per-commit** in dependency order using concise Conventional Commits.
- Maintain a clean working tree; never stage build artifacts or temporary files.
- `swift test` must pass before pushing.

## Release and Audit Gates
- **CI verification.** Push Axiom's `main` to `origin` first. Run `gh run list --branch main --limit 5` and match the CI run to the pushed commit SHA. Wait for it to pass with `gh run watch <run-id> --exit-status` before creating a release tag or updating `itssuross/homebrew-tap`.
- **Bundle and release naming.** Run `./scripts/bundle.sh`. Verify that the app bundle contains `Assets.car`, `AppIcon.icns`, and `AxiomShaders.metallib`, and that `Info.plist` sets `CFBundleIconName` to `AppIcon` and `CFBundleShortVersionString` to `X.Y.Z`. Verify these before packaging `Axiom-X.Y.Z-arm64.zip`. Create an annotated tag named `vX.Y.Z` and publish the GitHub release with the exact title `Axiom vX.Y.Z`.
- **Docs and issue sync.** Close every resolved issue with `Fixes #<number>` in the commit message for its final test commit. Keep `Sources/AxiomCore/AxiomVersion.swift`, `README.md`, `docs/getting-started.md`, and `docs/roadmap.md` in sync on every release. Commit each file separately.
- **Homebrew cask.** In `itssuross/homebrew-tap`, update `Casks/axiom.rb` with the exact SHA-256 of the published release zip. Run `brew audit --cask --strict --online itssuross/tap/axiom` and `brew reinstall --cask itssuross/tap/axiom`. Verify that `/Applications/Axiom.app` is installed and that `axiom --version` reports `X.Y.Z` before pushing the tap's `main`.
- **Clean tree and read-only audits.** Make sure `git status --short` returns no output in either repository and that neither working tree contains leftover build or zip artifacts, including ignored artifacts. In a read-only audit, inspect `AGENTS.md` and `docs/roadmap.md` and run `gh issue list --state open`. Leave all files untouched.

## Architecture and Documentation Reference
- Read `docs/architecture.md` first for module boundaries, versioning, and configuration paths instead of scanning the full repository.
- Top-level user guides live in `docs/`: `getting-started.md`, `configuration.md`, `themes.md`, `shortcuts.md`, `languages-and-lsp.md`, and `architecture.md`.
