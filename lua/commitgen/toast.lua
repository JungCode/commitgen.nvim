-- lua/commitgen/toast.lua
--
-- A single, in-place-updating status toast for the whole :CommitGen lifecycle
-- (venv setup -> server start -> generate -> done), instead of one new toast
-- per stage. Self-contained: a small floating window in the bottom-right
-- corner, no dependency on nvim-notify/snacks/noice or any other plugin —
-- works in stock Neovim 0.10+.

local M = {}

local SPINNER = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local ICONS = { [vim.log.levels.INFO] = "✓", [vim.log.levels.WARN] = "!", [vim.log.levels.ERROR] = "✗" }
local HL = { [vim.log.levels.INFO] = "None", [vim.log.levels.WARN] = "WarningMsg", [vim.log.levels.ERROR] = "ErrorMsg" }

local MAX_WIDTH_RATIO = 0.5
local MIN_WIDTH = 24
local CLOSE_DELAY_MS = 6000

local state = {
  win = nil,
  buf = nil,
  spin_timer = nil,
  close_timer = nil,
  spin_i = 1,
  msg = nil,
}

local function stop_timer(key)
  local t = state[key]
  if t then
    pcall(function()
      t:stop()
      t:close()
    end)
    state[key] = nil
  end
end

local function ensure_win()
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    return
  end
  state.buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.buf].bufhidden = "wipe"
  state.win = vim.api.nvim_open_win(state.buf, false, {
    relative = "editor",
    anchor = "SE",
    row = vim.o.lines - 2,
    col = vim.o.columns - 1,
    width = MIN_WIDTH,
    height = 1,
    style = "minimal",
    border = "rounded",
    focusable = false,
    noautocmd = true,
    zindex = 200,
  })
  vim.wo[state.win].wrap = false
end

--- Truncates a line to fit within `width` display columns, appending an
--- ellipsis if anything was cut — avoids text spilling past the floating
--- window's border (which nvim does not clip on its own with wrap=false).
local function truncate(line, width)
  if vim.fn.strdisplaywidth(line) <= width then
    return line
  end
  local out = vim.fn.strcharpart(line, 0, math.max(width - 1, 1))
  while vim.fn.strdisplaywidth(out) > width - 1 do
    out = vim.fn.strcharpart(out, 0, vim.fn.strchars(out) - 1)
  end
  return out .. "…"
end

local function render(icon, msg, hl)
  ensure_win()

  local lines = vim.split(msg, "\n", { plain = true })
  lines[1] = icon .. " commitgen: " .. lines[1]

  local width = MIN_WIDTH
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  width = math.min(width, math.floor(vim.o.columns * MAX_WIDTH_RATIO))

  for i, l in ipairs(lines) do
    lines[i] = truncate(l, width)
  end

  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.api.nvim_win_set_config(state.win, {
    relative = "editor",
    anchor = "SE",
    row = vim.o.lines - 2,
    col = vim.o.columns - 1,
    width = width,
    height = #lines,
  })

  if hl and hl ~= "None" then
    vim.api.nvim_buf_add_highlight(state.buf, -1, hl, 0, 0, -1)
  end
end

--- Update the status toast in place; use for any in-progress step. Persists
--- (animated spinner) until replaced by another progress()/done() call.
function M.progress(msg)
  state.msg = msg
  stop_timer("close_timer")

  if not state.spin_timer then
    state.spin_i = 1
    render(SPINNER[state.spin_i], state.msg, nil)
    state.spin_timer = vim.uv.new_timer()
    state.spin_timer:start(
      80,
      80,
      vim.schedule_wrap(function()
        state.spin_i = (state.spin_i % #SPINNER) + 1
        render(SPINNER[state.spin_i], state.msg, nil)
      end)
    )
  else
    render(SPINNER[state.spin_i], state.msg, nil)
  end
end

--- Finish the toast — replaces the spinner with a final icon and
--- auto-closes the window after a short delay.
function M.done(msg, level)
  level = level or vim.log.levels.INFO
  stop_timer("spin_timer")
  render(ICONS[level] or "✓", msg, HL[level])

  stop_timer("close_timer")
  state.close_timer = vim.uv.new_timer()
  state.close_timer:start(
    CLOSE_DELAY_MS,
    0,
    vim.schedule_wrap(function()
      stop_timer("close_timer")
      if state.win and vim.api.nvim_win_is_valid(state.win) then
        vim.api.nvim_win_close(state.win, true)
      end
      state.win = nil
      state.buf = nil
    end)
  )
end

return M
