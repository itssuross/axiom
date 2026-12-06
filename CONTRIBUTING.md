# Contributing to Axiom

Axiom targets macOS 26 or later on Apple Silicon. Use Swift 6.4 and SwiftPM, and use Apple first-party frameworks only. Keep the project free of third-party dependencies.

Use strict Swift 6 concurrency. Make values that cross isolation boundaries `Sendable` and keep AppKit work on the main actor. Every SwiftPM target must use `.treatAllWarnings(as: .error)`.

Run these commands from the repository root before submitting:

```sh
swift build
swift test
./scripts/bundle.sh
./build/axiom --version
```

The bundle script produces `build/Axiom.app` and the `build/axiom` launcher. Both the build and test suite must pass with zero warnings.

Keep each Conventional Commit to exactly one file. Order commits so that dependencies come first. Use plain prose and avoid em dashes in code comments, documentation, and commit messages.

Describe the change and how you verified it in the pull request. For larger proposals, start with a feature request and refer to the [roadmap](docs/roadmap.md).
