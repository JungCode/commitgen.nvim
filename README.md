# commitgen.nvim

[![Neovim](https://img.shields.io/badge/Neovim-0.10%2B-57A143?logo=neovim&logoColor=white)](https://neovim.io)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![No deps](https://img.shields.io/badge/dependencies-zero-blue)](#requirements)

Generate git commit messages with Gemini, right from Neovim (or headlessly from lazygit).
Bundles [gemini-web2api](https://github.com/Sophomoresty/gemini-web2api) (an
OpenAI-compatible proxy in front of the Gemini web UI) and **auto-starts/stops it
on demand** — **no API key needed**, no server to run yourself. Async, zero
external Lua dependencies, Neovim 0.10+.

![commitgen.nvim demo](assets/demo.gif)

## Quick start

1. Install with your plugin manager (lazy.nvim shown, others below):

   ```lua
   {
     "JungCode/commitgen.nvim",
     cmd = { "CommitGen", "CommitGenShort", "CommitGenAndCommit" },
     opts = {},
   }
   ```

2. Stage some changes: `git add .`
3. Run `:CommitGen`. First run takes ~15-20s (one-time: a private Python venv
   is created and `httpx` installed); after that it's a few seconds per
   generation. See [Usage](#usage) for the headless/lazygit flow.

No Python setup, no `pip install`, no manually running a server — commitgen
manages all of that for you (see [How it works](#how-it-works)).

## Features

- **Zero setup, zero API key** — the vendored gemini-web2api proxy is
  auto-started only while generating and killed right after, so nothing sits
  around consuming resources between uses. Needs `python3` on your `$PATH`
  the first time (to create its own private venv); no global `pip install`.
- **In-place progress toast** — a single floating-window toast (self-contained,
  no nvim-notify/snacks/noice dependency) tracks venv setup → server start →
  generation → done, with an animated spinner, instead of stacking notifications.
- **Copies to clipboard automatically** — every generated message is copied to
  the `+` register (and unnamed register, so `p` works even without system
  clipboard support), with a toast confirming it.
- **Fully customizable prompt** — override with a string template (`{diff}`
  placeholder) or a function for complete control over wording/style/rules.
- **Async everywhere** — uses `vim.system` + `curl`, never blocks the UI.
- **Three commands**:
  - `:CommitGen` — generate a full Conventional Commits message (subject +
    body), copy it to clipboard, and show it in a toast. If the current
    buffer is an editable `gitcommit` buffer, also inserts it there directly.
  - `:CommitGenShort` — same flow, but forces a subject-only prompt (no body)
    regardless of your configured `prompt_template` — for when you don't want
    the description.
  - `:CommitGenAndCommit` — generate and run `git commit -F <tmpfile>`
    directly, no editor step, fully async. Designed for headless use too
    (lazygit, scripts) via `{ blocking = true }`.
- Clear toast errors for every failure mode: empty staged diff, server
  failed to start, curl failure, unparseable response, git commit failure.

## Requirements

- Neovim **0.10+**
- `git` and `curl` on your `$PATH`
- `python3` on your `$PATH` (Python 3.8+) — only needed the first time, to
  create commitgen's private venv. Skip this by setting `server.python_cmd`
  yourself, or `server.enabled = false` to point at your own gemini-web2api
  instance instead (see [Setup](#setup)).

## Installation

### [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
{
  "JungCode/commitgen.nvim",
  cmd = { "CommitGen", "CommitGenShort", "CommitGenAndCommit" },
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
  endpoint_url = nil,    -- derived from server.host/server.port if left nil
  model = "gemini-3.5-flash-thinking", -- see gemini-web2api's README for available models
  api_key = nil,         -- only needed if you configure gemini-web2api to require auth
  max_tokens = 300,
  prompt_template = nil, -- string with "{diff}", or function(diff) -> string; see below
  server = {
    enabled = true,      -- auto-start the vendored gemini-web2api if nothing answers at endpoint_url
    host = "127.0.0.1",
    port = 8081,
    python_cmd = nil,    -- nil = auto-manage a private venv (created + httpx-installed on first use)
    startup_timeout_ms = 20000,
    poll_interval_ms = 400,
  },
})
```

Config is merged over sane defaults with `vim.tbl_deep_extend("force", ...)`,
so you only need to set what differs.

### Pointing at an already-running or remote gemini-web2api instead of auto-starting

```lua
require("commitgen").setup({
  endpoint_url = "http://my-server:8081/v1/chat/completions",
  api_key = "sk-your-key", -- if that instance's config.json defines api_keys
  server = { enabled = false }, -- don't try to auto-manage a server at this endpoint
})
```

### Using your own Python instead of the auto-managed venv

```lua
require("commitgen").setup({
  server = { python_cmd = "/usr/bin/python3" }, -- must already have `httpx` installed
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
`:CommitGenShort` always uses its own dedicated subject-only template
(`short_prompt_template` in the same file), independent of this setting.

## Usage

1. Stage your changes: `git add ...`
2. Run `:CommitGen` (or `:CommitGenShort` for a subject-only message). The
   message is copied to your clipboard and shown in a toast — paste it
   wherever you need it (commit editor, terminal, etc). If you're already in
   an editable `gitcommit` buffer, it's also inserted there directly, **or**
3. Run `:CommitGenAndCommit` to generate and commit in one step, no editor
   opened.

![CommitGen showing the generated message in a toast, copied to clipboard](assets/screenshot.png)

### Keymaps (optional)

```lua
vim.keymap.set("n", "<leader>gm", "<cmd>CommitGen<cr>", { desc = "Generate commit message" })
vim.keymap.set("n", "<leader>gM", "<cmd>CommitGenAndCommit<cr>", { desc = "Generate + commit" })
vim.keymap.set("n", "<leader>gs", "<cmd>CommitGenShort<cr>", { desc = "Generate commit subject only" })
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
- `generate(callback, opts)` builds the prompt, asks `commitgen.server` to
  make sure gemini-web2api is reachable (auto-starting it if needed), POSTs
  an OpenAI-shaped request body to `endpoint_url` via `curl` through
  `vim.system` (fully async), and calls `callback(message)` on success or
  `callback(nil, err)` on any failure — always exactly once, on the main loop.
- `commitgen.server` (`lua/commitgen/server.lua`) health-checks `endpoint_url`
  first; only if nothing answers does it spawn the vendored
  `vendor/gemini-web2api/gemini_web2api.py`, creating (once) a private venv
  under `stdpath("data")/commitgen/venv` with `httpx` installed if
  `server.python_cmd` isn't set. Once the response comes back, the server
  process is stopped again — unless it was already running before commitgen
  touched it, in which case it's left alone.
- `commitgen.toast` (`lua/commitgen/toast.lua`) renders one floating-window
  toast, updated in place across every stage (spinner while in-progress, a
  final icon on completion), with no dependency on any notification plugin.
- `insert_message(message)` writes the result into a `gitcommit` buffer.
- `commit_with_generated_message(opts)` writes the message to a tempfile and
  runs `git commit -F <tmpfile>`, cleaning up the tempfile afterward. Fully
  async unless `opts.blocking = true`.

## Caveats

gemini-web2api works by reverse-engineering the Gemini web app's internal
protocol rather than using an official API — so it can break whenever Google
changes the web UI, and it may sit in a legal gray area with respect to
Google's Terms of Service. Use at your own risk, and prefer an official API
key (Anthropic/OpenAI/etc.) for anything you depend on being stable.

## License

[MIT](LICENSE)
