# Axiom Roadmap

The v1.x series focuses on the native editor and its workflow on Apple Silicon Macs running macOS 26 or later.

| Release | Status | Focus |
| :--- | :--- | :--- |
| v1.0.x | Completed | Harden the text engine, core editing operations, AppKit interface, and language server integration. |
| v1.1.0 | Completed | Add grapheme-aware editing, faster cached syntax redraws, split divider restoration, editor scrollbars, syntax font styles and ligatures, terminal resize and query support, and scrollable, reorderable tabs. |
| v1.2.x | Completed | Build floating Liquid Glass chrome with AppKit's `NSGlassEffectView` and `NSGlassEffectContainerView`, extend custom TOML themes for chrome styling, and harden overlays and search replacement safety. |
| v1.3.0 | Completed | Add interactive symbol breadcrumbs, inline LSP diagnostic messages, multi-file search replacement previews, full-height Tahoe sidebar and `.iconOnly` toolbar layout, scoped glass containers, WCAG AA theme palettes, SF Symbol controls, and unified `NSSearchField` overlays. |
| v1.3.1 | Completed | Package the native Axiom app icon, launch bundled CLI sessions through LaunchServices, resolve CLI symlinks, and transition distribution to the prebuilt Homebrew Cask. |
| v1.3.2 | Completed | Harden large-workspace responsiveness with cooperative search and scan cancellation, ordered LSP diagnostics, rope-cached line widths, Tahoe full-bleed `Assets.car` icon packaging, bounded replacement previews, wide inline diagnostic clipping, and paused hidden terminal rendering. |
| v1.4.0 | Completed | Deliver 120Hz ProMotion rendering and sub-8.33ms performance across rope traversal, suffix-reusing syntax highlighting, indexed diagnostics, gitignore scanning, `CAMetalDisplayLink` pacing with zero idle wakeups, dirty-line ring buffers and cursor-blink fast paths, unified quad Metal pipelines with precompiled `.metallib` shaders and shared GPU resources, texture-array GPU-blit glyph atlases with LRU eviction, and a deterministic 120Hz Metal benchmark suite. |
| v2.0.0 | Planned | Reserve this major release for the future macOS 27+ platform transition. |
