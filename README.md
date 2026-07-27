# commitgen.nvim

[![Neovim](https://img.shields.io/badge/Neovim-0.10%2B-57A143?logo=neovim&logoColor=white)](https://neovim.io)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![No deps](https://img.shields.io/badge/dependencies-zero-blue)](#requirements)

Generate git commit messages with Gemini, right from Neovim (or headlessly from lazygit).
Talks to a local [gemini-web2api](https://github.com/Sophomoresty/gemini-web2api) instance
(an OpenAI-compatible proxy in front of the Gemini web UI) — **no API key needed**.
Async, zero external Lua dependencies, Neovim 0.10+.

![commitgen.nvim demo](assets/demo.gif)

## Quick start

1. Run [gemini-web2api](https://github.com/Sophomoresty/gemini-web2api) locally (defaults
   to `http://localhost:8081`):

   ```bash
   pip install httpx
   python gemini_web2api.py
   ```

2. Install with your plugin manager (lazy.nvim shown, others below):

   ```lua
   {
     "JungCode/commitgen.nvim",
     cmd = { "CommitGen", "CommitGenAndCommit" },
     opts = {}, -- defaults already point at localhost:8081, no key required
   }
   ```

3. Stage some changes: `git add .`
4. Run `:CommitGen` — done. See [Usage](#usage) for the headless/lazygit flow.

## Features

- **Zero API key** — talks to a local gemini-web2api instance; no Anthropic/OpenAI
  billing account needed.
- **Fully customizable prompt** — override with a string template (`{diff}` placeholder)
  or a function for complete control over wording/style/rules.
- **Async everywhere** — uses `vim.system` + `curl`, never blocks the UI, never crashes
  on a bad response.
- **Two workflows**:
  - `:CommitGen` — generate and insert the message into the current buffer
    (replaces contents of a `gitcommit` buffer, or inserts below cursor elsewhere).
  - `:CommitGenAndCommit` — generate and run `git commit -F <tmpfile>` directly,
    no editor step. Designed for headless use (lazygit, scripts).
- Clear `vim.notify` errors for every failure mode: empty staged diff, curl failure,
  unparseable response, git commit failure.

## Requirements

- Neovim **0.10+**
- `git` and `curl` on your `$PATH`
- A running [gemini-web2api](https://github.com/Sophomoresty/gemini-web2api) instance
  (local process or Docker container)

## Installation

### [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
{
  "JungCode/commitgen.nvim",
  cmd = { "CommitGen", "CommitGenAndCommit" },
  opts = {},
}
```

### [packer.nvim](https://github.com/wbthomason/packer.nvim)

```lua
use({
  "JungCode/commitgen.nvim",
  config = function()
    require("commitgen").setup({})
  end,
})
```

### vim-plug

```vim
Plug 'JungCode/commitgen.nvim'
```

```lua
require("commitgen").setup({})
```

## Setup

```lua
require("commitgen").setup({
  endpoint_url = "http://localhost:8081/v1/chat/completions", -- your gemini-web2api instance
  model = "gemini-3.5-flash-thinking", -- see gemini-web2api's README for available models
  api_key = nil,        -- only needed if gemini-web2api's config.json sets `api_keys`
  max_tokens = 300,
  prompt_template = nil, -- string with "{diff}", or function(diff) -> string; see below
})
```

Config is merged over sane defaults with `vim.tbl_deep_extend("force", ...)`,
so you only need to set what differs.

### Pointing at a remote or custom gemini-web2api instance

```lua
require("commitgen").setup({
  endpoint_url = "http://my-server:8081/v1/chat/completions",
  api_key = "sk-your-key", -- if gemini-web2api's config.json defines api_keys
})
```

### Model options

gemini-web2api exposes several Gemini models (see its README for the full,
up-to-date list): `gemini-3.6-flash`, `gemini-3.5-flash`,
`gemini-3.5-flash-thinking` (default here — extended thinking, longest output),
`gemini-3.5-flash-thinking-lite`, `gemini-3.1-pro`, `gemini-auto`,
`gemini-flash-lite`. Append `@think=N` (0=deepest, 4=shallowest) to any
thinking-capable model to tune reasoning depth, e.g. `model = "gemini-3.5-flash-thinking@think=2"`.

### Customizing the prompt

Ship your own commit style/tone/rules without touching plugin internals.

**String template** — just reword or reposition `{diff}`:

```lua
require("commitgen").setup({
  prompt_template = "Diff:\n{diff}\n\nRespond with ONLY a one-line commit subject, no body.",
})
```

**Function** — full control, e.g. add repo-specific rules:

```lua
require("commitgen").setup({
  prompt_template = function(diff)
    return "Write a short, funny commit message for this diff:\n\n" .. diff
  end,
})
```

The default prompt template lives in `lua/commitgen/init.lua` right above `local defaults = {...}` —
edit it in place if you'd rather change the built-in default than override it in `setup()`.

## Usage

1. Stage your changes: `git add ...`
2. Run `:CommitGen` to generate a message and drop it into the current buffer
   (a `gitcommit` buffer's contents are replaced; anywhere else it's inserted
   below the cursor), **or**
3. Run `:CommitGenAndCommit` to generate and commit in one step, no editor
   opened.

![CommitGen filling a commit message buffer](assets/screenshot.png)

### Keymaps (optional)

```lua
vim.keymap.set("n", "<leader>gm", "<cmd>CommitGen<cr>", { desc = "Generate commit message" })
vim.keymap.set("n", "<leader>gM", "<cmd>CommitGenAndCommit<cr>", { desc = "Generate + commit" })
```

## lazygit integration

Bind a key in lazygit's `customCommands` to generate and commit headlessly,
no Neovim UI involved:

```yaml
customCommands:
  - key: "<c-g>"
    context: "files"
    description: "Generate commit msg with LLM and commit"
    command: >
      nvim --headless -c "lua require('commitgen').commit_with_generated_message({ blocking = true })" -c "qa"
    loadingText: "Generating commit message..."
    subprocess: true
```

`{ blocking = true }` makes it block (via `vim.wait`, up to 60s) until the
whole async generate-and-commit chain actually settles, so the headless
`nvim` instance won't quit (`qa`) before the commit happens. Omit it (as
`:CommitGenAndCommit` does) for interactive use — the editor stays responsive
and the toast tracks progress normally.

## How it works

![architecture](assets/architecture.svg)

- `get_staged_diff()` runs `git diff --cached` synchronously (cheap, local) and
  returns `nil, err` if there's nothing staged or the cwd isn't a git repo.
- `generate(callback)` builds the prompt from `prompt_template`, POSTs an
  OpenAI-shaped request body to `endpoint_url` via `curl` through `vim.system`
  (fully async), and calls `callback(message)` on success or `callback(nil, err)`
  on any failure — always exactly once, on the main loop.
- `insert_message(message)` writes the result into the buffer.
- `commit_with_generated_message()` writes the message to a tempfile and runs
  `git commit -F <tmpfile>`, cleaning up the tempfile afterward.

## Caveats

gemini-web2api works by reverse-engineering the Gemini web app's internal
protocol rather than using an official API — so it can break whenever Google
changes the web UI, and it may sit in a legal gray area with respect to
Google's Terms of Service. Use at your own risk, and prefer an official API
key (Anthropic/OpenAI/etc.) for anything you depend on being stable.

## License

[MIT](LICENSE)
