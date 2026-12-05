# Languages and LSP

Axiom pairs built-in zero-copy syntax lexers (`AxiomSyntax`) with a native Language Server Protocol client (`AxiomLSP`) over JSON-RPC 2.0 stdio transport.

## Built-in Syntax Highlighting

`AxiomSyntax` lexes source buffers directly over `Span<UInt8>` without intermediate string allocations. Supported languages:

- Swift (`.swift`)
- Rust (`.rs`)
- C (`.c`, `.h`)
- C++ (`.cc`, `.cpp`, `.cxx`, `.hh`, `.hpp`, `.hxx`)
- ARM64 Assembly (`.s`, `.S`, `.asm`)
- TOML (`.toml`)
- JSON (`.json`)
- Markdown (`.md`, `.markdown`)

Each language also provides comment prefix rules for `Cmd+/` line comment toggling and quote/bracket rules for smart auto-closing.

## Language Server Support

`AxiomLSP` manages one server process per workspace and language. Supported LSP features include:

- Live diagnostics (`textDocument/publishDiagnostics`) with wavy underlines, status bar error/warning counts, and `F8` / `Shift+F8` navigation.
- Code completion (`textDocument/completion`) via `Ctrl+Space` or trigger characters (`.`, `::`).
- Hover documentation (`textDocument/hover`) via `F1`.
- Go to definition (`textDocument/definition`) via `F12` or `Cmd+Click`.
- Document symbol outline (`textDocument/documentSymbol`) via `Cmd+Shift+O`.
- Workspace symbol search (`workspace/symbol`) via `Cmd+T`.
- Quick Fix and code actions (`textDocument/codeAction`) via `Cmd+.`, applying workspace edits directly to open buffers and files on disk.

## Auto-Discovery

When you open a supported file, Axiom searches `PATH` and standard macOS toolchain locations for:

| Language | Default Server |
| :--- | :--- |
| Swift | `sourcekit-lsp` |
| Rust | `rust-analyzer` |
| C / C++ | `clangd` |

## Custom Server Configuration

Override the executable path or pass custom flags in `~/.config/axiom/config.toml` under `[lsp]`:

```toml
[lsp]
swift = "/usr/bin/sourcekit-lsp"
rust = "/opt/homebrew/bin/rust-analyzer"
c = ["clangd", "--background-index"]
cpp = ["clangd", "--background-index", "--clang-tidy"]
```

Values can be either a single executable string or an array of `[executable, arg1, arg2, ...]`. Changes to `[lsp]` take effect on the next workspace or server start.
