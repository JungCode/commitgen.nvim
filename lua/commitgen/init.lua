-- lua/commitgen/init.lua
--
-- commitgen.nvim — generate git commit messages with an LLM (provider-agnostic).
--
-- ============================================================================
-- EXAMPLE SETUP — swap providers just by changing config, no code edits
-- ============================================================================
--
-- Anthropic (default):
--   require("commitgen").setup({
--     provider = "anthropic",
--     model = "claude-sonnet-4-5",
--     api_key_env = "ANTHROPIC_API_KEY",
--     max_tokens = 300,
--   })
--
-- OpenAI:
--   require("commitgen").setup({
--     provider = "openai",
--     model = "gpt-4o-mini",
--     api_key_env = "OPENAI_API_KEY",
--     max_tokens = 300,
--   })
--
-- Ollama (local, no API key):
--   require("commitgen").setup({
--     provider = "ollama",
--     model = "llama3.1",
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
-- Registering an entirely custom provider (e.g. an internal proxy):
--   require("commitgen").setup({
--     provider = "myproxy",
--     providers = {
--       myproxy = {
--         endpoint_url = "https://llm-proxy.internal/v1/chat",
--         headers = function(api_key)
--           return { ["Authorization"] = "Bearer " .. api_key, ["Content-Type"] = "application/json" }
--         end,
--         build_request_body = function(prompt, opts)
--           return { model = opts.model, messages = { { role = "user", content = prompt } }, max_tokens = opts.max_tokens }
--         end,
--         parse_response = function(decoded)
--           return decoded.choices[1].message.content
--         end,
--       },
--     },
--   })
--
-- ============================================================================

local M = {}

-- ----------------------------------------------------------------------------
-- Built-in providers
-- ----------------------------------------------------------------------------

local builtin_providers = {
  anthropic = {
    endpoint_url = "https://api.anthropic.com/v1/messages",
    requires_key = true,
    headers = function(api_key)
      return {
        ["x-api-key"] = api_key,
        ["anthropic-version"] = "2023-06-01",
        ["content-type"] = "application/json",
      }
    end,
    build_request_body = function(prompt, opts)
      return {
        model = opts.model,
        max_tokens = opts.max_tokens,
        messages = { { role = "user", content = prompt } },
      }
    end,
    parse_response = function(decoded)
      if decoded.content and decoded.content[1] and decoded.content[1].text then
        return decoded.content[1].text
      end
      return nil, "unexpected Anthropic response shape"
    end,
  },

  openai = {
    endpoint_url = "https://api.openai.com/v1/chat/completions",
    requires_key = true,
    headers = function(api_key)
      return {
        ["Authorization"] = "Bearer " .. api_key,
        ["content-type"] = "application/json",
      }
    end,
    build_request_body = function(prompt, opts)
      return {
        model = opts.model,
        max_tokens = opts.max_tokens,
        messages = { { role = "user", content = prompt } },
      }
    end,
    parse_response = function(decoded)
      if decoded.choices and decoded.choices[1] and decoded.choices[1].message then
        return decoded.choices[1].message.content
      end
      return nil, "unexpected OpenAI response shape"
    end,
  },

  ollama = {
    endpoint_url = "http://localhost:11434/api/chat",
    requires_key = false,
    headers = function(_)
      return { ["content-type"] = "application/json" }
    end,
    build_request_body = function(prompt, opts)
      return {
        model = opts.model,
        stream = false,
        messages = { { role = "user", content = prompt } },
      }
    end,
    parse_response = function(decoded)
      if decoded.message and decoded.message.content then
        return decoded.message.content
      end
      return nil, "unexpected Ollama response shape"
    end,
  },
}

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

local defaults = {
  provider = "anthropic",
  model = "claude-sonnet-4-5",
  api_key_env = "ANTHROPIC_API_KEY",
  max_tokens = 300,
  prompt_template = default_prompt_template,
  providers = {}, -- user-registered custom providers merge in here
}

M._config = vim.deepcopy(defaults)
M._providers = vim.deepcopy(builtin_providers)

function M.setup(opts)
  opts = opts or {}
  M._config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts)

  -- merge custom providers on top of builtins
  M._providers = vim.tbl_deep_extend("force", vim.deepcopy(builtin_providers), M._config.providers or {})

  vim.api.nvim_create_user_command("CommitGen", function()
    M.generate(function(message, err)
      if err then
        return -- M.generate already notified the user
      end
      M.insert_message(message)
    end)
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
local function build_prompt(diff)
  local tmpl = M._config.prompt_template
  if type(tmpl) == "function" then
    return tmpl(diff)
  end
  return (tmpl:gsub("{diff}", function()
    return diff
  end))
end

--- Generate a commit message asynchronously.
--- Calls callback(message) on success, or callback(nil, err) on any failure
--- (missing key, empty diff, curl failure, unparseable response). Always
--- calls callback exactly once, synchronously or from the event loop, so
--- callers can reliably detect completion (see commit_with_generated_message).
--- Also still notifies the user directly via vim.notify on every failure.
function M.generate(callback)
  local cfg = M._config
  local provider = M._providers[cfg.provider]

  if not provider then
    local msg = "unknown provider '" .. tostring(cfg.provider) .. "'"
    vim.notify("commitgen: " .. msg, vim.log.levels.ERROR)
    callback(nil, msg)
    return
  end

  local api_key = nil
  if provider.requires_key then
    api_key = cfg.api_key_env and vim.env[cfg.api_key_env] or nil
    if not api_key or api_key == "" then
      local msg = "missing API key — set $" .. tostring(cfg.api_key_env) .. " for provider '" .. cfg.provider .. "'"
      vim.notify("commitgen: " .. msg, vim.log.levels.ERROR)
      callback(nil, msg)
      return
    end
  end

  local diff, err = M.get_staged_diff()
  if not diff then
    vim.notify("commitgen: " .. err, vim.log.levels.WARN)
    callback(nil, err)
    return
  end

  local prompt = build_prompt(diff)
  local body = provider.build_request_body(prompt, cfg)
  local ok_encode, encoded_body = pcall(vim.json.encode, body)
  if not ok_encode then
    local msg = "failed to encode request body: " .. tostring(encoded_body)
    vim.notify("commitgen: " .. msg, vim.log.levels.ERROR)
    callback(nil, msg)
    return
  end

  local headers = provider.headers(api_key)
  local curl_args = { "curl", "-sS", "-X", "POST", provider.endpoint_url, "--data-binary", "@-" }
  for k, v in pairs(headers) do
    table.insert(curl_args, "-H")
    table.insert(curl_args, k .. ": " .. v)
  end

  vim.system(curl_args, { text = true, stdin = encoded_body }, function(result)
    vim.schedule(function()
      if result.code ~= 0 then
        local msg = "curl failed (exit " .. result.code .. "): " .. (result.stderr or "unknown error")
        vim.notify("commitgen: " .. msg, vim.log.levels.ERROR)
        callback(nil, msg)
        return
      end

      if not result.stdout or vim.trim(result.stdout) == "" then
        local msg = "empty response from provider"
        vim.notify("commitgen: " .. msg, vim.log.levels.ERROR)
        callback(nil, msg)
        return
      end

      local ok_decode, decoded = pcall(vim.json.decode, result.stdout)
      if not ok_decode then
        local msg = "could not parse JSON response: " .. tostring(decoded)
        vim.notify("commitgen: " .. msg, vim.log.levels.ERROR)
        callback(nil, msg)
        return
      end

      if decoded.error then
        local msg = type(decoded.error) == "table" and (decoded.error.message or vim.inspect(decoded.error))
          or tostring(decoded.error)
        vim.notify("commitgen: provider returned error: " .. msg, vim.log.levels.ERROR)
        callback(nil, msg)
        return
      end

      local message, parse_err = provider.parse_response(decoded)
      if not message then
        local msg = "failed to parse response: " .. tostring(parse_err)
        vim.notify("commitgen: " .. msg, vim.log.levels.ERROR)
        callback(nil, msg)
        return
      end

      callback(vim.trim(message))
    end)
  end)
end

--- Insert message into a gitcommit buffer (replacing contents) or below cursor otherwise.
function M.insert_message(message)
  local lines = vim.split(message, "\n", { plain = true })
  local bufnr = vim.api.nvim_get_current_buf()

  if vim.bo[bufnr].filetype == "gitcommit" then
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  else
    local row = vim.api.nvim_win_get_cursor(0)[1]
    vim.api.nvim_buf_set_lines(bufnr, row, row, false, lines)
  end
end

--- Generate a message and run `git commit -F <tmpfile>` directly (no editor step).
--- Suitable for headless invocation (e.g. from lazygit). Blocks (via vim.wait)
--- until the whole async chain settles, so a headless caller that immediately
--- follows this with `-c "qa"` won't quit before the commit actually happens.
function M.commit_with_generated_message()
  local done = false

  M.generate(function(message, err)
    if err then
      done = true
      return -- M.generate already notified the user
    end

    local tmpfile = vim.fn.tempname()
    local fd = io.open(tmpfile, "w")
    if not fd then
      vim.notify("commitgen: failed to write temp commit message file", vim.log.levels.ERROR)
      done = true
      return
    end
    fd:write(message)
    fd:close()

    vim.system({ "git", "commit", "-F", tmpfile }, { text = true }, function(result)
      vim.schedule(function()
        os.remove(tmpfile)
        if result.code ~= 0 then
          vim.notify(
            "commitgen: git commit failed (exit " .. result.code .. "): " .. (result.stderr or ""),
            vim.log.levels.ERROR
          )
        else
          vim.notify("commitgen: committed successfully", vim.log.levels.INFO)
        end
        done = true
      end)
    end)
  end)

  -- generate() always calls its callback exactly once (sync on early
  -- failure, or async once curl+commit settle), so this reliably blocks a
  -- headless caller until real completion rather than guessing a delay.
  vim.wait(60000, function()
    return done
  end, 50)
end

return M
