# Dome.nvim

Dome saves small, structured Neovim context snapshots for use by Pi.

By default Dome now uses a `lean` capture profile to keep snapshots smaller and more relevant.

The command appends JSONL records to:

```text
.pi/dome-contexts.jsonl
```

## Features

`:DomeSaveContext [title]` captures:

- current file and cursor position
- unsaved buffer text around the cursor
- visual/range selection, if provided
- buffer diagnostics
- Tree-sitter node ancestor chain
- LSP hover at the selected/current symbol
- LSP references for the selected/current symbol
- LSP call hierarchy (incoming callers and outgoing calls), when supported by the language server

## Installation

Use your plugin manager against this directory/repository. With lazy.nvim:

```lua
{
  dir = "/home/choiway/source/dome",
  config = function()
    require("dome").setup({
      profile = "lean", -- default; use "full" for the old more verbose behavior
      lsp_timeout_ms = 500,
      output_file = ".pi/dome-contexts.jsonl",
    })
  end,
}
```

## Usage

Normal mode:

```vim
:DomeSaveContext debugging auth handler
```

Visual/range mode:

```vim
:'<,'>DomeSaveContext selected broken function
```

Suggested keymaps:

```lua
vim.keymap.set("n", "<leader>ds", function()
  require("dome").save_context()
end, { desc = "Dome: save context" })

vim.keymap.set("v", "<leader>ds", ":DomeSaveContext<CR>", { desc = "Dome: save selected context" })
```

To capture symbol intelligence for a function, visually select the function and press `<leader>ds`. Dome will try to resolve the selected/current symbol, then ask the attached LSP for hover, references, and call hierarchy.

## Profiles

### `lean` (default)

- fewer surrounding context lines
- fewer diagnostics, biased toward `WARN`/`ERROR`
- smaller reference/call hierarchy limits
- call hierarchy limited to files under the current project root
- omits `surroundingText` when a selection is captured

### `full`

Use `profile = "full"` to restore the previous more verbose behavior.

## LSP references and call hierarchy

References and call hierarchy are best-effort LSP features. They require:

- an LSP client attached to the current buffer (`:LspInfo`)
- the language server to support `textDocument/references`
- the language server to support call hierarchy for `incomingCalls` / `outgoingCalls` if you want caller/callee data
- the request position to resolve to the symbol name, not only the function body

Dome uses Tree-sitter when available and falls back to simple text patterns such as Python `def name`, classes, JavaScript/TypeScript `function name`, and `const name = ...`.

If references or call hierarchy do not appear in the saved context:

1. Confirm the latest context file path with `/dome-path` in Pi or check `.pi/dome-contexts.jsonl` under the project root.
2. Confirm Neovim has an attached LSP with `:LspInfo`.
3. Put the cursor directly on the function name and run `:DomeSaveContext test symbol`.
4. Try Neovim's built-in LSP reference command on the same symbol, for example `vim.lsp.buf.references()`.
5. Install the matching Tree-sitter parser, e.g. `:TSInstall python`, for better selected-function detection.

It is normal for `references` or `callHierarchy` to be missing when the language server returns no result or does not support that method.

## Pi extension

This repo also includes a Pi extension at:

```text
pi-extension/index.ts
```

Load it for a Pi session:

```bash
pi -e /home/choiway/source/dome/pi-extension/index.ts
```

Or install/register it with Pi:

```bash
pi install /home/choiway/source/dome/pi-extension
```

The extension adds:

- `dome_contexts` tool for the agent:
  - `action: "list"` - list recent saved contexts
  - `action: "search"` - search by title/file/text/diagnostics/LSP hover
  - `action: "get"` - fetch a full context by `id` or recent `index` (`1` = newest)
  - `action: "path"` - show the JSONL path Pi will read
- `/dome [query]` - pick a saved context and attach it to your next prompt
- `/dome-latest` - attach the newest saved context to your next prompt
- `/dome-clear` - remove the pending context before sending your next prompt
- `/dome-path` - show the context file path

By default it reads `.pi/dome-contexts.jsonl` relative to Pi's current working directory.
The `/dome` commands show the full non-editable context above Pi's prompt and inject that context into the next agent turn.
The tool also accepts `contextFile` to read a different JSONL file.

## JSONL format

Each line is one context record:

```json
{
  "source": "dome.nvim",
  "version": 1,
  "id": "2026-04-29T18-02-13Z-src-foo-ts-42-123456",
  "createdAt": "2026-04-29T18:02:13Z",
  "cwd": "/path/to/project",
  "file": "src/foo.ts",
  "filetype": "typescript",
  "modified": true,
  "profile": "lean",
  "cursor": { "line": 42, "col": 13 },
  "title": "debugging auth handler",
  "selection": null,
  "surroundingText": {
    "startLine": 12,
    "endLine": 72,
    "text": "..."
  },
  "treesitter": {
    "node": "identifier",
    "ancestors": ["identifier", "call_expression", "function_declaration"]
  },
  "lsp": {
    "hover": {
      "client": "tsserver",
      "text": "..."
    }
  },
  "references": {
    "total": 12,
    "items": [
      {
        "file": "src/server.ts",
        "line": 92,
        "col": 15,
        "text": "return selectedFunction(req.user)"
      }
    ],
    "truncated": false
  },
  "callHierarchy": {
    "symbol": {
      "name": "selectedFunction",
      "kindName": "Function",
      "file": "src/service.ts",
      "line": 42
    },
    "totalIncoming": 3,
    "totalOutgoing": 2,
    "incoming": [
      {
        "from": { "name": "handleRequest", "file": "src/server.ts", "line": 80 },
        "calls": [{ "file": "src/server.ts", "line": 92, "text": "return selectedFunction(req.user)" }]
      }
    ],
    "outgoing": [
      {
        "to": { "name": "validateUser", "file": "src/validation.ts", "line": 10 },
        "calls": [{ "file": "src/service.ts", "line": 45, "text": "validateUser(user)" }]
      }
    ]
  },
  "diagnostics": []
}
```
