# Axiom Engineering Contract

## Technical Standards

- Support macOS 26 (Tahoe) and later on Apple Silicon (`arm64`) only.
- Build with Swift 6.4 and SwiftPM. Use only Apple first-party frameworks (`AppKit`, `CoreText`, `Metal`, `Darwin`, `Dispatch`, and `Synchronization`). Keep third-party package dependencies at zero.
- Set `swiftSettings: [.treatAllWarnings(as: .error)]` on every SwiftPM target.
- Enforce strict Swift 6 concurrency. Use `Sendable` across concurrency boundaries and eliminate data races.
- Write self-documenting Swift. Reserve comments for non-obvious invariants, unsafe or Darwin FFI contracts, and subtle algorithmic constraints.
- Use plain human prose. Keep em dashes out of tracked files, including `AGENTS.md`, workflows, comments, `README.md`, and `docs/`. Apply the same rule to commit messages and GitHub release metadata.

## Milestone Lifecycle

### Stage 1 | Issue Scoping

- Map every task to a GitHub issue. Use an existing issue or open one, and apply at least one of `bug`, `enhancement`, `performance`, `rendering`, `lsp`, `terminal`, `ui`, or `infra`.
- Record the scope, acceptance criteria, affected modules, and verification commands in the issue. Agree on file ownership and implementation order before overlapping work starts.

### Stage 2 | Atomic Implementation

- Commit each file separately in dependency order. Use an imperative Conventional Commit subject in the form `<type>(<scope>): <summary>`. Keep em dashes out of the entire message.
- Put `Fixes #<number>` in the message of the final test commit for each resolved issue.
- Apply the technical standards throughout implementation, including strict `Sendable` checking and zero warnings. Verify each commit touches exactly one file with `git show --stat`.
- Keep working trees clean. Stage only the file being committed and keep build artifacts and temporary files out of Git.

### Stage 3 | Local Verification Gate

- Run `swift build` and `swift test` successfully with zero warnings and zero errors before claiming success or pushing.
- Run `./scripts/bundle.sh`. Verify that `build/Axiom.app/Contents/Resources/` contains `Assets.car`, `AppIcon.icns`, and `AxiomShaders.metallib`. Check that `Contents/Info.plist` sets `CFBundleIconName` to `AppIcon` and that `CFBundleShortVersionString` matches `AxiomVersion.current`.
- Verify that `git status --short` is empty. Before completing a release, check both repositories for leftover build and zip artifacts, including ignored files.

### Stage 4 | CI-First Release and Homebrew Cask Pipeline

1. Bump `Sources/AxiomCore/AxiomVersion.swift`, `README.md`, `docs/getting-started.md`, and `docs/roadmap.md` in that order. Commit each file separately and complete the local verification gate.
2. Push Axiom's `main` to `origin`. Run `gh run list --branch main --limit 5` and match the `.github/workflows/ci.yml` run to the pushed commit SHA. Wait for it to succeed with `gh run watch <run-id> --exit-status`.
3. Create the annotated tag `vX.Y.Z` on that verified commit and push it. Match the `.github/workflows/release.yml` run to the tag and wait for it to succeed. Verify that GitHub published the release with the exact title `Axiom vX.Y.Z` and assets `Axiom-X.Y.Z-arm64.zip` and `Axiom-X.Y.Z-arm64.zip.sha256`. The workflow checks the bundle resources, icon name, and version against the tag before packaging.
4. Download the published zip and checksum, then verify the zip with `shasum -a 256 -c Axiom-X.Y.Z-arm64.zip.sha256`. In `itssuross/homebrew-tap`, update `Casks/axiom.rb` with the version and verified SHA-256 in a single-file commit.
5. Run `brew audit --cask --strict --online itssuross/tap/axiom` and `brew reinstall --cask itssuross/tap/axiom` against the updated cask. Confirm that `/Applications/Axiom.app` is installed and `axiom --version` reports `X.Y.Z`. Confirm both working trees pass the clean tree and artifact checks, then push the tap's `main`.

## Multi-Agent Handoff

- Phase 1 owns backend and engine changes along with their tests. Phase 2 owns UI, Metal, and release work along with their tests. Assign each shared file a single owner before editing it and record ownership in the relevant issue.
- Phase 1 hands off the integration branch and base SHA, the ordered list of commits and issues, the changed interfaces, verification results, and remaining work. Phase 2 confirms receipt and checks which commits are already in its history before integrating the Phase 1 changes. When ownership changes, hand over the last committed SHA before the next agent edits the file.
- Phase 2 assigns one release owner to coordinate the milestone version and update the four version files, tag, release, and cask. Phase 1 leaves those updates to the release owner. The release owner checks existing tags and releases before selecting the next version and uses the CI-verified SHA for the release.

## Completion Report

Every agent summary must include these four sections. Mark a check as pending, blocked, or outside the task scope when applicable.

1. **Commits & Closed Issues** lists each commit SHA, its file, and the issues GitHub closed.
2. **Build, Test & Benchmark Results** records the commands, outcomes, warning counts, bundle checks, and benchmark results when benchmarks ran.
3. **GitHub Actions CI & Release Run Status** records the commit SHA or tag, run links, conclusions, and published asset links when applicable.
4. **Homebrew Cask Verification** records the cask commit, checksum verification, audit and reinstall results, bundle path, installed version, and tap push status when applicable.

## Read-Only Audits

Read `AGENTS.md` and `docs/roadmap.md` and run `gh issue list --state open`. Leave all files untouched.

## Architecture and Documentation Reference

- Read `docs/architecture.md` first for module boundaries, versioning, and configuration paths.
- The user guides in `docs/` are `getting-started.md`, `configuration.md`, `themes.md`, `shortcuts.md`, `languages-and-lsp.md`, and `architecture.md`.
