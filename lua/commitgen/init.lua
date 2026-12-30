-- lua/commitgen/init.lua
--
-- commitgen.nvim — generate git commit messages using gemini-web2api
-- (https://github.com/Sophomoresty/gemini-web2api), a local OpenAI-compatible
-- proxy in front of the Gemini web UI. No API key required by default.
--
-- The server is vendored (vendor/gemini-web2api/) and auto-started on demand
-- by lua/commitgen/server.lua — no manual `python gemini_web2api.py` step.
--
-- ============================================================================
-- EXAMPLE SETUP
-- ============================================================================
--
-- Defaults (auto-starts the vendored server locally on first use, no key):
--   require("commitgen").setup({})
--
-- Custom model / key / server settings:
--   require("commitgen").setup({
--     model = "gemini-3.5-flash-thinking",
--     api_key = "sk-your-key", -- only if you want gemini-web2api to require auth
--     max_tokens = 300,
--     server = {
--       port = 8081,
--       python_cmd = "python3", -- or a venv's python, e.g. "~/.venvs/gemini/bin/python"
--       startup_timeout_ms = 20000,
--     },
--   })
--
-- Point at an already-running / remote gemini-web2api instead of auto-starting:
--   require("commitgen").setup({
--     endpoint_url = "http://my-server:8081/v1/chat/completions",
--     server = { enabled = false },
--   })
--
-- Custom / fully overridden prompt (function form — full control of prompt text):
--   require("commitgen").setup({
--     prompt_template = function(diff)
--       return "Write a short, funny commit message for this diff:\n\n" .. diff
--     end,
--   })
--
-- Custom prompt via string template (just reposition/reword {diff}):
--   require("commitgen").setup({
--     prompt_template = "Diff:\n{diff}\n\nRespond with ONLY a one-line commit subject, no body.",
--   })
--
-- ============================================================================

local toast = require("commitgen.toast")

local M = {}

-- ----------------------------------------------------------------------------
-- Default config
-- ----------------------------------------------------------------------------

-- EDIT HERE if you want your own commit style/tone/rules — this is the only
-- place you need to touch for prompt wording changes. Ship either:
--   * a string containing "{diff}" (simplest — just reword/reposition it), or
--   * a function(diff) -> string (full control, e.g. add repo-specific rules)
local default_prompt_template = [[
You are an expert software engineer writing a git commit message.
Follow the Conventional Commits format (e.g. "feat:", "fix:", "refactor:", "chore:", "docs:", "test:").
The first line (subject) must be under 72 characters, imperative mood, no trailing period.
If needed, add a blank line followed by a short body explaining WHY the change was made (not what — the diff shows that).
Respond with ONLY the commit message text, no markdown fences, no commentary.

Diff:
{diff}
]]

-- Used by :CommitGenShort — subject line only, no body, regardless of
-- whatever `prompt_template` is configured for the regular :CommitGen.
local short_prompt_template = [[
You are an expert software engineer writing a git commit message.
Follow the Conventional Commits format (e.g. "feat:", "fix:", "refactor:", "chore:", "docs:", "test:").
Respond with ONLY a single-line commit subject, under 72 characters, imperative mood, no trailing period.
Do not include a body, blank lines, markdown fences, or any commentary — the subject line only.

Diff:
{diff}
]]

local defaults = {
  endpoint_url = nil, -- derived from server.host/server.port if left nil
  model = "gemini-3.5-flash-thinking",
  api_key = nil, -- optional; set only if gemini-web2api's config.json defines api_keys
  max_tokens = 300,
  prompt_template = default_prompt_template,
  server = {
    enabled = true, -- auto-start the vendored gemini-web2api if nothing answers at endpoint_url
    host = "127.0.0.1",
    port = 8081,
    python_cmd = nil, -- nil = auto-manage a private venv (created + httpx-installed on first use)
    startup_timeout_ms = 20000,
    poll_interval_ms = 400,
  },
}

M._config = vim.deepcopy(defaults)

function M.setup(opts)
  opts = opts or {}
  M._config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts)

  if not M._config.endpoint_url then
    M._config.endpoint_url =
      string.format("http://%s:%d/v1/chat/completions", M._config.server.host, M._config.server.port)
  end

  local function generate_and_show(opts)
    M.generate(function(message, err)
      if err then
        return -- M.generate already notified the user
      end

      vim.fn.setreg("+", message)
      vim.fn.setreg('"', message)

      local bufnr = vim.api.nvim_get_current_buf()
      if vim.bo[bufnr].filetype == "gitcommit" and vim.bo[bufnr].modifiable then
        M.insert_message(message)
      end

      toast.done("copied to clipboard\n\n" .. message, vim.log.levels.INFO)
    end, opts)
  end

  vim.api.nvim_create_user_command("CommitGen", function()
    generate_and_show()
  end, {})

  vim.api.nvim_create_user_command("CommitGenShort", function()
    generate_and_show({ prompt_template = short_prompt_template })
  end, {})

  vim.api.nvim_create_user_command("CommitGenAndCommit", function()
    M.commit_with_generated_message()
  end, {})
end

-- ----------------------------------------------------------------------------
-- Core
-- ----------------------------------------------------------------------------

--- Returns staged diff text, or nil + error message.
function M.get_staged_diff()
  local result = vim.system({ "git", "diff", "--cached" }, { text = true }):wait()

  if result.code ~= 0 then
    return nil, "git diff failed: " .. (result.stderr or "not a git repository")
  end

  if not result.stdout or vim.trim(result.stdout) == "" then
    return nil, "no staged changes (git diff --cached is empty)"
  end

  return result.stdout
end

-- gsub replacement given as a function avoids treating diff text (which can
-- contain "%") as a gsub pattern-replacement escape sequence.
local function build_prompt(diff, tmpl)
  tmpl = tmpl or M._config.prompt_template
  if type(tmpl) == "function" then
    return tmpl(diff)
  end
  return (tmpl:gsub("{diff}", function()
    return diff
  end))
end

--- Generate a commit message asynchronously.
--- Calls callback(message) on success, or callback(nil, err) on any failure
--- (empty diff, server unreachable/failed to start, curl failure,
--- unparseable response). Always calls callback exactly once, synchronously
--- or from the event loop, so callers can reliably detect completion (see
--- commit_with_generated_message). Also still notifies the user directly
--- via vim.notify on every failure.
--- opts.prompt_template overrides the configured prompt_template for this
--- call only (see :CommitGenShort).
function M.generate(callback, opts)
  local cfg = M._config
  opts = opts or {}

  local diff, err = M.get_staged_diff()
  if not diff then
    toast.done("commitgen: " .. err, vim.log.levels.WARN)
    callback(nil, err)
    return
  end

  local server = require("commitgen.server")
  server.ensure(cfg, function(ok, start_err, handle)
    if not ok then
      local msg = start_err or "gemini-web2api is not reachable"
      toast.done("commitgen: " .. msg, vim.log.levels.ERROR)
      callback(nil, msg)
      return
    end
    M._request(diff, function(message, req_err)
      -- Only stop servers we started ourselves this call (handle ~= nil);
      -- an already-running instance we merely reused is left alone.
      if handle then
        server.stop(handle)
      end
      callback(message, req_err)
    end, opts.prompt_template)
  end)
end

--- Sends the actual chat-completion request once the server is confirmed up.
function M._request(diff, callback, prompt_template)
  local cfg = M._config
  local prompt = build_prompt(diff, prompt_template)
  local body = {
    model = cfg.model,
    max_tokens = cfg.max_tokens,
    messages = { { role = "user", content = prompt } },
  }
  local ok_encode, encoded_body = pcall(vim.json.encode, body)
  if not ok_encode then
    local msg = "failed to encode request body: " .. tostring(encoded_body)
    toast.done("commitgen: " .. msg, vim.log.levels.ERROR)
    callback(nil, msg)
    return
  end

  toast.progress("generating commit message (" .. cfg.model .. ")...")

  local curl_args = { "curl", "-sS", "-X", "POST", cfg.endpoint_url, "--data-binary", "@-" }
  table.insert(curl_args, "-H")
  table.insert(curl_args, "content-type: application/json")
  if cfg.api_key and cfg.api_key ~= "" then
    table.insert(curl_args, "-H")
    table.insert(curl_args, "Authorization: Bearer " .. cfg.api_key)
  end

  vim.system(curl_args, { text = true, stdin = encoded_body }, function(result)
    vim.schedule(function()
      if result.code ~= 0 then
        local msg = "curl failed (exit " .. result.code .. "): " .. (result.stderr or "unknown error")
        toast.done("commitgen: " .. msg, vim.log.levels.ERROR)
        callback(nil, msg)
        return
      end

      if not result.stdout or vim.trim(result.stdout) == "" then
        local msg = "empty response from gemini-web2api — is it running at " .. cfg.endpoint_url .. "?"
        toast.done("commitgen: " .. msg, vim.log.levels.ERROR)
        callback(nil, msg)
        return
      end

      local ok_decode, decoded = pcall(vim.json.decode, result.stdout)
      if not ok_decode then
        local msg = "could not parse JSON response: " .. tostring(decoded)
        toast.done("commitgen: " .. msg, vim.log.levels.ERROR)
        callback(nil, msg)
        return
      end

      local response = type(decoded) == "table" and decoded or {}
      if response.error and response.error ~= vim.NIL then
        local msg = response.error
        if type(msg) == "table" then
          msg = type(msg.message) == "string" and msg.message or vim.inspect(msg)
        end
        msg = tostring(msg)
        toast.done("commitgen: gemini-web2api returned error: " .. msg, vim.log.levels.ERROR)
        callback(nil, msg)
        return
      end

      local choices = response.choices
      local choice = type(choices) == "table" and choices[1]
      local message = type(choice) == "table" and choice.message
      local content = type(message) == "table" and message.content
      if type(content) == "string" then
        content = vim.trim(content)
      end

      if type(content) ~= "string" or content == "" then
        local msg = "gemini-web2api returned no usable commit message — try again"
        toast.done("commitgen: " .. msg, vim.log.levels.ERROR)
        callback(nil, msg)
        return
      end

      callback(content)
    end)
  end)
end

--- Insert message into a gitcommit buffer (replacing contents) or below cursor otherwise.
function M.insert_message(message)
  local bufnr = vim.api.nvim_get_current_buf()

  if not vim.bo[bufnr].modifiable then
    vim.notify(
      "commitgen: current buffer is not modifiable — open a gitcommit buffer or a normal file first\n\n" .. message,
      vim.log.levels.WARN
    )
    return
  end

  local lines = vim.split(message, "\n", { plain = true })
  if vim.bo[bufnr].filetype == "gitcommit" then
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  else
    local row = vim.api.nvim_win_get_cursor(0)[1]
    vim.api.nvim_buf_set_lines(bufnr, row, row, false, lines)
  end
end

--- Generate a message and run `git commit -F <tmpfile>` directly (no editor
--- step). Fully async — doesn't block the editor, toast tracks progress
--- normally. Pass opts.blocking = true (only for headless invocation, e.g.
--- lazygit) to block via vim.wait until the whole chain settles, so a
--- headless caller that immediately follows this with `-c "qa"` won't quit
--- before the commit actually happens.
function M.commit_with_generated_message(opts)
  opts = opts or {}
  local done = false

  M.generate(function(message, err)
    if err then
      done = true
      return -- M.generate already notified the user
    end

    local tmpfile = vim.fn.tempname()
    local fd = io.open(tmpfile, "w")
    if not fd then
      toast.done("commitgen: failed to write temp commit message file", vim.log.levels.ERROR)
      done = true
      return
    end
    fd:write(message)
    fd:close()

    toast.progress("committing...")
    vim.system({ "git", "commit", "-F", tmpfile }, { text = true }, function(result)
      vim.schedule(function()
        os.remove(tmpfile)
        if result.code ~= 0 then
          toast.done(
            "commitgen: git commit failed (exit " .. result.code .. "): " .. (result.stderr or ""),
            vim.log.levels.ERROR
          )
        else
          toast.done("commitgen: committed successfully", vim.log.levels.INFO)
        end
        done = true
      end)
    end)
  end)

  if opts.blocking then
    -- generate() always calls its callback exactly once (sync on early
    -- failure, or async once curl+commit settle), so this reliably blocks a
    -- headless caller until real completion rather than guessing a delay.
    vim.wait(60000, function()
      return done
    end, 50)
  end
end

return M
