# commitgen.nvim

[![Neovim](https://img.shields.io/badge/Neovim-0.10%2B-57A143?logo=neovim&logoColor=white)](https://neovim.io)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![No deps](https://img.shields.io/badge/dependencies-zero-blue)](#requirements)

Generate git commit messages with an LLM, right from Neovim (or headlessly from lazygit).
Provider-agnostic — swap between **Anthropic**, **OpenAI**, or a **local Ollama model**
by changing config, no code edits required. Async, zero external Lua dependencies,
Neovim 0.10+.

![commitgen.nvim demo](assets/demo.gif)

## Quick start

1. Install with your plugin manager (lazy.nvim shown, others below):

   ```lua
   {
     "JungCode/commitgen.nvim",
     cmd = { "CommitGen", "CommitGenAndCommit" },
     opts = {
       provider = "anthropic",              -- or "openai" / "ollama"
       model = "claude-sonnet-4-5",
       api_key_env = "ANTHROPIC_API_KEY",   -- export this in your shell
     },
   }
   ```

2. Export your key once in your shell profile: `export ANTHROPIC_API_KEY=sk-...`
3. Stage some changes: `git add .`
4. Run `:CommitGen` — done. See [Usage](#usage) for the headless/lazygit flow.

## Features

- **Provider abstraction** — built-in support for Anthropic, OpenAI, and Ollama.
  Register your own provider (internal proxy, different API) via `setup()`.
- **Fully customizable prompt** — override with a string template (`{diff}` placeholder)
  or a function for complete control over wording/style/rules.
- **Async everywhere** — uses `vim.system` + `curl`, never blocks the UI, never crashes
  on a bad response.
- **Two workflows**:
  - `:CommitGen` — generate and insert the message into the current buffer
    (replaces contents of a `gitcommit` buffer, or inserts below cursor elsewhere).
  - `:CommitGenAndCommit` — generate and run `git commit -F <tmpfile>` directly,
    no editor step. Designed for headless use (lazygit, scripts).
- Clear `vim.notify` errors for every failure mode: missing API key, empty staged
  diff, curl failure, unparseable response, git commit failure.

## Requirements

- Neovim **0.10+**
- `git` and `curl` on your `$PATH`
- An API key for your chosen provider (not needed for Ollama)

## Installation

### [lazy.nvim](https://github.com/folke/lazy.nvim)

```lua
{
  "JungCode/commitgen.nvim",
  cmd = { "CommitGen", "CommitGenAndCommit" },
  opts = {
    provider = "anthropic",
    model = "claude-sonnet-4-5",
    api_key_env = "ANTHROPIC_API_KEY",
  },
}
```

### [packer.nvim](https://github.com/wbthomason/packer.nvim)

```lua
use({
  "JungCode/commitgen.nvim",
  config = function()
    require("commitgen").setup({
      provider = "anthropic",
      model = "claude-sonnet-4-5",
      api_key_env = "ANTHROPIC_API_KEY",
    })
  end,
})
```

### vim-plug

```vim
Plug 'JungCode/commitgen.nvim'
```

```lua
require("commitgen").setup({
  provider = "anthropic",
  model = "claude-sonnet-4-5",
  api_key_env = "ANTHROPIC_API_KEY",
})
```

## Setup

```lua
require("commitgen").setup({
  provider = "anthropic",      -- "anthropic" | "openai" | "ollama" | your custom key
  model = "claude-sonnet-4-5", -- provider-specific model string
  api_key_env = "ANTHROPIC_API_KEY", -- env var to read the key from (ignored by Ollama)
  max_tokens = 300,
  prompt_template = nil,       -- string with "{diff}", or function(diff) -> string; see below
  providers = {},              -- register custom providers here
})
```

Config is merged over sane defaults with `vim.tbl_deep_extend("force", ...)`,
so you only need to set what differs.

### Switching providers

Just change config — no code edits.

**Anthropic (Claude):**

```lua
require("commitgen").setup({
  provider = "anthropic",
  model = "claude-sonnet-4-5",
  api_key_env = "ANTHROPIC_API_KEY",
  max_tokens = 300,
})
```

**OpenAI:**

```lua
require("commitgen").setup({
  provider = "openai",
  model = "gpt-4o-mini",
  api_key_env = "OPENAI_API_KEY",
  max_tokens = 300,
})
```

**Ollama (local, no API key):**

```lua
require("commitgen").setup({
  provider = "ollama",
  model = "llama3.1",
})
```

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

### Registering a custom provider

Point at an internal proxy or any other chat-completion-shaped API:

```lua
require("commitgen").setup({
  provider = "myproxy",
  providers = {
    myproxy = {
      endpoint_url = "https://llm-proxy.internal/v1/chat",
      requires_key = true,
      headers = function(api_key)
        return { ["Authorization"] = "Bearer " .. api_key, ["Content-Type"] = "application/json" }
      end,
      build_request_body = function(prompt, opts)
        return {
          model = opts.model,
          messages = { { role = "user", content = prompt } },
          max_tokens = opts.max_tokens,
        }
      end,
      parse_response = function(decoded)
        return decoded.choices[1].message.content
      end,
    },
  },
})
```

Each provider entry needs:

| Field                 | Type                              | Purpose                                              |
| --------------------- | ---------------------------------- | ----------------------------------------------------- |
| `endpoint_url`        | `string`                           | HTTP endpoint to POST to                              |
| `requires_key`        | `boolean`                          | whether `api_key_env` must resolve to a non-empty value |
| `headers(api_key)`    | `function -> table<string,string>` | auth/content headers (differs per provider)           |
| `build_request_body(prompt, opts)` | `function -> table`   | request payload shape (differs per provider)          |
| `parse_response(decoded)` | `function -> string, string?` | extracts message text from the decoded JSON response  |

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
      nvim --headless -c "lua require('commitgen').commit_with_generated_message()" -c "qa"
    loadingText: "Generating commit message..."
    subprocess: true
```

`commit_with_generated_message()` blocks (via `vim.wait`, up to 60s) until the
whole async generate-and-commit chain actually settles, so the headless
`nvim` instance won't quit (`qa`) before the commit happens.

## How it works

![architecture](assets/architecture.svg)

- `get_staged_diff()` runs `git diff --cached` synchronously (cheap, local) and
  returns `nil, err` if there's nothing staged or the cwd isn't a git repo.
- `generate(callback)` builds the prompt from `prompt_template`, asks the active
  provider to build the request body + headers, POSTs via `curl` through
  `vim.system` (fully async), and calls `callback(message)` on success or
  `callback(nil, err)` on any failure — always exactly once, on the main loop.
- `insert_message(message)` writes the result into the buffer.
- `commit_with_generated_message()` writes the message to a tempfile and runs
  `git commit -F <tmpfile>`, cleaning up the tempfile afterward.

## License

[MIT](LICENSE)
