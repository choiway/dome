# Dome.nvim

Dome saves small, structured Neovim context snapshots for use by Pi.

The MVP command appends JSONL records to:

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
      context_lines = 30,
      max_diagnostics = 20,
      lsp_timeout_ms = 500,
      output_file = ".pi/dome-contexts.jsonl",
      include_references = true,
      include_call_hierarchy = true,
      max_references = 25,
      max_incoming_calls = 20,
      max_outgoing_calls = 20,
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
