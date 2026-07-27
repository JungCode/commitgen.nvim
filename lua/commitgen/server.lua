-- lua/commitgen/server.lua
--
-- Launches the vendored gemini-web2api (vendor/gemini-web2api/) on demand so
-- the user never has to start it manually — and stops it again once the
-- request is done, so it doesn't sit around consuming resources between
-- uses. Health-checks first; only spawns if nothing is already listening on
-- the configured host:port. If something else is already listening (started
-- outside commitgen), it's left alone — commitgen only stops instances it
-- started itself.
--
-- If cfg.server.python_cmd is left nil, a private venv (with `httpx`
-- installed) is created once under stdpath("data") .. "/commitgen/venv" and
-- reused afterward — avoids polluting/needing write access to system Python
-- (many systems, e.g. Homebrew's, refuse global `pip install` (PEP 668)).

local toast = require("commitgen.toast")

local M = {}

local function plugin_root()
  local source = debug.getinfo(1, "S").source:sub(2)
  return vim.fn.fnamemodify(source, ":h:h:h")
end

function M.script_path()
  return plugin_root() .. "/vendor/gemini-web2api/gemini_web2api.py"
end

function M.data_dir()
  return vim.fn.stdpath("data") .. "/commitgen"
end

function M.config_path()
  return M.data_dir() .. "/gemini-web2api.json"
end

function M.venv_dir()
  return M.data_dir() .. "/venv"
end

function M.venv_python()
  return M.venv_dir() .. "/bin/python3"
end

function M.base_url(cfg)
  return string.format("http://%s:%d", cfg.server.host, cfg.server.port)
end

--- Writes the config.json consumed by the vendored server, derived from
--- commitgen's own config (so the auto-started server's port/auth always
--- matches what commitgen is about to talk to).
function M.write_config(cfg)
  vim.fn.mkdir(M.data_dir(), "p")

  local api_keys = {}
  if cfg.api_key and cfg.api_key ~= "" then
    api_keys = { cfg.api_key }
  end

  local config = {
    port = cfg.server.port,
    host = "127.0.0.1",
    api_keys = api_keys,
    log_requests = false,
  }

  local fd = io.open(M.config_path(), "w")
  if not fd then
    return false
  end
  fd:write(vim.json.encode(config))
  fd:close()
  return true
end

--- Async health probe. curl's exit code (connection succeeded at all) is
--- what matters here, not the HTTP status — even a 401 means the server
--- process is alive and listening.
function M.is_running(cfg, cb)
  local url = M.base_url(cfg) .. "/v1/models"
  vim.system(
    { "curl", "-s", "-o", "/dev/null", "--max-time", "1", url },
    { text = true },
    function(result)
      vim.schedule(function()
        cb(result.code == 0)
      end)
    end
  )
end

--- Creates (once) a private venv with `httpx` installed, and calls
--- callback(python_path) or callback(nil, err). Reused on every later call.
function M.ensure_venv(callback)
  if vim.fn.executable(M.venv_python()) == 1 then
    callback(M.venv_python())
    return
  end

  if vim.fn.executable("python3") == 0 then
    callback(nil, "'python3' not found on $PATH — install Python 3.8+, or set server.python_cmd yourself")
    return
  end

  toast.progress("setting up Python environment for gemini-web2api (one-time)...")
  vim.fn.mkdir(M.data_dir(), "p")

  vim.system({ "python3", "-m", "venv", M.venv_dir() }, { text = true }, function(venv_result)
    vim.schedule(function()
      if venv_result.code ~= 0 then
        callback(nil, "failed to create venv: " .. (venv_result.stderr or "unknown error"))
        return
      end

      vim.system(
        { M.venv_python(), "-m", "pip", "install", "-q", "httpx" },
        { text = true },
        function(pip_result)
          vim.schedule(function()
            if pip_result.code ~= 0 then
              callback(nil, "failed to install httpx: " .. (pip_result.stderr or "unknown error"))
              return
            end
            callback(M.venv_python())
          end)
        end
      )
    end)
  end)
end

--- Stops a server this module started (a handle returned via M.ensure's
--- callback). No-op if handle is nil (meaning we didn't start it — either it
--- was already running, or server.enabled = false).
function M.stop(handle)
  if not handle then
    return
  end
  pcall(function()
    handle:kill("sigterm")
  end)
end

M._starting = false
M._waiters = {}

local function resolve_waiters(ok, err, handle)
  local waiters = M._waiters
  M._waiters = {}
  M._starting = false
  for _, w in ipairs(waiters) do
    w(ok, err, handle)
  end
end

local function spawn_and_wait(cfg, python_cmd)
  if not M.write_config(cfg) then
    local msg = "failed to write " .. M.config_path()
    toast.done("commitgen: " .. msg, vim.log.levels.ERROR)
    resolve_waiters(false, msg)
    return
  end

  toast.progress("starting gemini-web2api...")

  local handle = vim.system(
    { python_cmd, M.script_path(), "--config", M.config_path(), "--port", tostring(cfg.server.port) },
    { detach = true }
  )

  local waited = 0
  local interval = cfg.server.poll_interval_ms
  local timer = vim.uv.new_timer()
  timer:start(
    interval,
    interval,
    vim.schedule_wrap(function()
      waited = waited + interval
      M.is_running(cfg, function(is_up)
        if is_up then
          timer:stop()
          timer:close()
          toast.progress("gemini-web2api ready")
          resolve_waiters(true, nil, handle)
        elseif waited >= cfg.server.startup_timeout_ms then
          timer:stop()
          timer:close()
          M.stop(handle)
          local msg = "gemini-web2api did not start within " .. cfg.server.startup_timeout_ms .. "ms"
          toast.done("commitgen: " .. msg, vim.log.levels.ERROR)
          resolve_waiters(false, msg)
        end
      end)
    end)
  )
end

--- Ensures the server is reachable, starting it (and its private venv, if
--- needed) if not. Calls callback(ok, err, handle):
---   - ok=true, handle=nil       -> already running; not ours to stop
---   - ok=true, handle=<handle>  -> we started it; pass to M.stop() when done
---   - ok=false, err=<string>    -> failed to start
--- Concurrent callers while a start is already in flight are queued and
--- resolved together (sharing the same handle).
function M.ensure(cfg, callback)
  if not cfg.server.enabled then
    callback(true)
    return
  end

  M.is_running(cfg, function(up)
    if up then
      callback(true, nil, nil)
      return
    end

    table.insert(M._waiters, callback)
    if M._starting then
      return
    end
    M._starting = true

    if vim.fn.filereadable(M.script_path()) == 0 then
      local msg = "vendored gemini_web2api.py not found at " .. M.script_path()
      toast.done("commitgen: " .. msg, vim.log.levels.ERROR)
      resolve_waiters(false, msg)
      return
    end

    if cfg.server.python_cmd then
      if vim.fn.executable(cfg.server.python_cmd) == 0 then
        local msg = "'" .. cfg.server.python_cmd .. "' not found — check server.python_cmd"
        toast.done("commitgen: " .. msg, vim.log.levels.ERROR)
        resolve_waiters(false, msg)
        return
      end
      spawn_and_wait(cfg, cfg.server.python_cmd)
    else
      M.ensure_venv(function(python_path, verr)
        if not python_path then
          toast.done("commitgen: " .. verr, vim.log.levels.ERROR)
          resolve_waiters(false, verr)
          return
        end
        spawn_and_wait(cfg, python_path)
      end)
    end
  end)
end

return M
