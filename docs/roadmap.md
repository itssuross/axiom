# Axiom Roadmap

The v1.x series focuses on native Apple Silicon speed, craft, and zero-AI-bloat editor ergonomics on macOS 26 (Tahoe) and later.

| Release | Status | Focus |
| :--- | :--- | :--- |
| v1.0.x | Completed | Harden the text engine, core editing operations, AppKit interface, and language server integration. |
| v1.1.0 | Completed | Add grapheme-aware editing, faster cached syntax redraws, split divider restoration, editor scrollbars, syntax font styles and ligatures, terminal resize and query support, and scrollable, reorderable tabs. |
| v1.2.x | Completed | Build floating Liquid Glass chrome with AppKit's `NSGlassEffectView` and `NSGlassEffectContainerView`, extend custom TOML themes for chrome styling, and harden overlays and search replacement safety. |
| v1.3.0 | Completed | Add interactive symbol breadcrumbs, inline LSP diagnostic messages, multi-file search replacement previews, full-height Tahoe sidebar and `.iconOnly` toolbar layout, scoped glass containers, WCAG AA theme palettes, SF Symbol controls, and unified `NSSearchField` overlays. |
| v1.3.1 | Completed | Package the native Axiom app icon, launch bundled CLI sessions through LaunchServices, resolve CLI symlinks, and transition distribution to the prebuilt Homebrew Cask. |
| v1.3.2 | Completed | Harden large-workspace responsiveness with cooperative search and scan cancellation, ordered LSP diagnostics, rope-cached line widths, Tahoe full-bleed `Assets.car` icon packaging, bounded replacement previews, wide inline diagnostic clipping, and paused hidden terminal rendering. |
| v1.4.0 | Completed | Deliver 120Hz ProMotion rendering and sub-8.33ms performance across rope traversal, suffix-reusing syntax highlighting, indexed diagnostics, gitignore scanning, `CAMetalDisplayLink` pacing with zero idle wakeups, dirty-line ring buffers and cursor-blink fast paths, unified quad Metal pipelines with precompiled `.metallib` shaders and shared GPU resources, texture-array GPU-blit glyph atlases with LRU eviction, and a deterministic 120Hz Metal benchmark suite. |
| v1.5.0 | Completed | Deliver soft word wrap, indent guides with active scope highlighting, whitespace indicators, vertical column ruler, LSP inlay hints, semantic tokens, signature help popovers, interactive Git hunk staging and reversion, terminal scrollback find bar, clickable URL and OSC 8 hyperlinks, OSC 133 prompt navigation, and post-v1.4.0 Metal and window lifecycle hardening. |
| v1.6.0 | Planned | Refine native Liquid Glass chrome (`NSGlassEffectView` and `NSGlassEffectContainerView` shared across macOS 26 Tahoe and macOS 27 Golden Gate) and modernize the native Settings window. |
| v1.7.0 | Planned | Add Modal Editing (Vim motions and operators), Editable Multibuffer Search, Structural Code Folding, and Sticky Scroll Headers. |
| v1.8.0 | Planned | Add a Native Graphical DAP Debugger (`AxiomDAP`) and Project Task Runner. |
| v1.9.0 | Planned | Add an Interactive Git Staging Workbench and Remote SSH Workspace (`AxiomRemote`). |
| v2.0.0 | Planned | Reserve this major release for the future macOS 27+ platform transition. |
