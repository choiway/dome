# dome.nvim

Small, structured Neovim context snapshots for Pi.

Dome captures the current editor state into JSONL so Pi can work with what you are actually looking at in Neovim, including unsaved buffer text, selections, diagnostics, Tree-sitter context, LSP hover, references, and call hierarchy.

By default Dome uses the `lean` profile to keep snapshots small and relevant.

> [!IMPORTANT]
> Dome is both a **Neovim plugin** and a **Pi extension**. You need to install **both** pieces for the intended workflow: the Neovim plugin saves contexts, and the Pi extension lets Pi read and attach them.

## Why use it?

- bring unsaved editor state into Pi
- capture a function or selection without pasting it manually
- include diagnostics and symbol intelligence next to the code
- let Pi search or attach saved Neovim contexts later

## What Dome saves

`:DomeSaveContext [title]` can capture:

- current file, cursor position, and filetype
- unsaved buffer text around the cursor
- a visual/range selection
- diagnostics from the current buffer
- Tree-sitter node and ancestor chain when available
- LSP hover for the selected/current symbol
- LSP references for the selected/current symbol
- LSP call hierarchy (incoming and outgoing) when the server supports it

Saved contexts are appended to:

```text
<project-root>/.pi/dome-contexts.jsonl
```

Project root is detected from `.git` or `.pi` by default. If no marker is found, Dome falls back to Neovim's current working directory.

## Installation

Dome has two installable parts, and both are required:

1. the **Neovim plugin**, which saves editor context into `.pi/dome-contexts.jsonl`
2. the **Pi extension**, which adds the `dome_contexts` tool and `/dome*` commands so Pi can read those saved contexts

If you install only the Neovim plugin, contexts will be saved but Pi will not have the Dome commands/tooling. If you install only the Pi extension, Pi can look for Dome contexts but Neovim will not be saving them.

### 1. Neovim plugin

Use your plugin manager against this repository. Example with `lazy.nvim`:

```lua
{
  dir = "/path/to/dome", -- replace with your checkout or published repo
  config = function()
    require("dome").setup({
      profile = "lean", -- default
      lsp_timeout_ms = 500,
      output_file = ".pi/dome-contexts.jsonl",
    })
  end,
}
```

If you do not need custom options, Dome works with its defaults out of the box.

### 2. Pi extension

This repo also includes a Pi extension in `pi-extension/`.

Load it for one Pi session:

```bash
pi -e /path/to/dome/pi-extension/index.ts
```

Or install/register it with Pi:

```bash
pi install /path/to/dome/pi-extension
```

## Quick start

After installing both the Neovim plugin and the Pi extension:

1. In Neovim, save a context:

   ```vim
   :DomeSaveContext debugging auth handler
   ```

2. In Pi, attach the newest one:

   ```text
   /dome-latest
   ```

3. Ask Pi to help with the problem.

For symbol-aware context, place the cursor on a function name or visually select a function before saving.

## Usage

Normal mode:

```vim
:DomeSaveContext debugging auth handler
```

Visual or range mode:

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

## Profiles

### `lean` (default)

- fewer surrounding context lines
- fewer diagnostics, biased toward `WARN` and `ERROR`
- smaller reference and call hierarchy limits
- call hierarchy limited to files under the current project root
- omits `surroundingText` when a selection is captured

### `full`

Use `profile = "full"` to keep the more verbose behavior.

## Configuration

Common options:

```lua
require("dome").setup({
  profile = "lean",                  -- "lean" or "full"
  output_file = ".pi/dome-contexts.jsonl",
  root_markers = { ".git", ".pi" },
  context_lines = 20,                 -- lean default
  lsp_timeout_ms = 500,
  call_hierarchy_timeout_ms = 800,
  include_references = true,
  include_call_hierarchy = true,
  max_references = 15,                -- lean default
  max_incoming_calls = 8,             -- lean default
  max_outgoing_calls = 8,             -- lean default
  max_text_bytes = 200000,
})
```

Notes:

- relative `output_file` paths are resolved from the detected project root
- absolute `output_file` paths are used as-is
- `Tree-sitter` and `LSP` data are best-effort and may be absent

## Pi integration

Once the Pi extension is installed, it adds:

- `dome_contexts` tool for agents
  - `action: "list"`
  - `action: "search"`
  - `action: "get"`
  - `action: "path"`
- `/dome [query]` to pick a saved context and attach it to the next prompt
- `/dome-latest` to attach the newest saved context
- `/dome-clear` to remove the pending context
- `/dome-path` to show the JSONL path Pi will read

By default the extension reads `.pi/dome-contexts.jsonl` relative to Pi's current working directory. In practice, that means Pi should usually be started from the same project root that Dome used when saving the context.

If needed, the `dome_contexts` tool also accepts `contextFile` to read a different JSONL file.

## LSP references and call hierarchy

References and call hierarchy are best-effort features. They require:

- an LSP client attached to the current buffer (`:LspInfo`)
- server support for `textDocument/references`
- server support for call hierarchy if you want caller/callee data
- a request position that resolves to the symbol name, not just the function body

Dome uses Tree-sitter when available and falls back to simple text patterns for common function and class definitions.

If references or call hierarchy do not appear:

1. Check the save path with `/dome-path` in Pi or inspect `.pi/dome-contexts.jsonl` under the project root.
2. Confirm Neovim has an attached LSP with `:LspInfo`.
3. Put the cursor directly on the function name and run `:DomeSaveContext test symbol`.
4. Try Neovim's built-in LSP references on the same symbol.
5. Install the matching Tree-sitter parser for better selected-function detection.

It is normal for `references` or `callHierarchy` to be missing when the language server returns no result or does not support that method.

## Saved record format

Each line in `.pi/dome-contexts.jsonl` is one JSON object. Example:

```json
{
  "source": "dome.nvim",
  "version": 1,
  "id": "2026-04-29T18-02-13Z-src-foo-ts-42-123456",
  "createdAt": "2026-04-29T18:02:13Z",
  "cwd": "/path/to/project",
  "file": "src/foo.ts",
  "absoluteFile": "/path/to/project/src/foo.ts",
  "filetype": "typescript",
  "buftype": "",
  "modified": true,
  "profile": "lean",
  "cursor": { "line": 42, "col": 13 },
  "symbolPosition": { "line": 42, "col": 10 },
  "title": "debugging auth handler",
  "selection": null,
  "surroundingText": {
    "startLine": 22,
    "endLine": 62,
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
    ]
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
    "incoming": [],
    "outgoing": []
  },
  "diagnostics": []
}
```

## Notes

- Dome is append-only; contexts accumulate until you rotate or delete the file yourself.
- Saved contexts can include source code and unsaved changes. Treat the JSONL file as sensitive project data.
