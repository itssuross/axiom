## Summary

Briefly describe the change and link any related issue (for example, `Fixes #123`).

## Checklist

- [ ] Pure Swift 6.4 with strict concurrency (`Sendable` everywhere, zero data races)
- [ ] Apple first-party frameworks only, with zero third-party dependencies
- [ ] `swift build` compiles cleanly with zero warnings (`.treatAllWarnings(as: .error)`)
- [ ] `swift test` passes 100% locally with regression tests for behavioral changes
- [ ] Single-file-per-commit history using Conventional Commits
- [ ] Plain human prose with zero em dashes in code, docs, and commit messages
