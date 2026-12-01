-- Lines from a previewer's action (`output`, and `text` with an action): a command's output, or
-- what a Lua function calls back with. A command is stopped once it has printed `max_lines`
-- lines, so a large file costs no more than a small one.
local previewers = require("coil.preview.previewers")
local M = {}

---@class (exact) coil.CommandOutput
---@field lines string[]
---@field more boolean Stopped after `max_lines` lines
---@field err? string Why it failed (some lines may have come anyway)

-- Finished outputs, by file and previewer. Cleared when it gets too large: outputs are small,
-- and each is a single run.
---@type table<string, coil.CommandOutput>
local cache = {}
local cached = 0
local MAX_CACHED = 50

---@param result vim.SystemCompleted
---@return string
local function first_error_line(result)
  local msg = vim.trim(result.stderr or ""):match("^[^\n]*")
  return msg ~= "" and msg or string.format("exit code %d", result.code)
end

---Run `cmd` and collect what it prints, a line at a time, stopping it after `max` lines.
---`cb` runs on the main loop, unless the returned function cancels it first.
---@param cmd string[]
---@param max integer
---@param cb fun(lines: string[], more: boolean, err?: string)
---@return fun() cancel Stops the program; `cb` isn't called
local function read_lines(cmd, max, cb)
  local lines, partial = {}, ""
  local stopped, cancelled, exited = false, false, false
  ---@type vim.SystemObj
  local proc

  local function stop()
    if not exited and proc then
      pcall(proc.kill, proc, "sigterm")
    end
  end

  ---@param data? string
  local function on_stdout(_, data)
    if stopped or not data then
      return
    end
    partial = partial .. data
    for line in partial:gmatch("([^\n]*)\n") do
      table.insert(lines, line)
      if #lines >= max then
        stopped = true
        return stop()
      end
    end
    partial = partial:match("[^\n]*$")
  end

  local ok, err = pcall(vim.system, cmd, { text = true, stdout = on_stdout }, function(result)
    exited = true
    vim.schedule(function()
      if cancelled then
        return
      end
      if not stopped and partial ~= "" then
        table.insert(lines, partial)
      end
      cb(lines, stopped, (not stopped and result.code ~= 0) and first_error_line(result) or nil)
    end)
  end)
  if not ok then
    exited = true
    vim.schedule(function()
      if not cancelled then
        cb({}, false, tostring(err))
      end
    end)
  else
    proc = err
  end
  return function()
    cancelled = true
    stop()
  end
end

---Call a Lua action, keeping at most `max` of its lines
---@param action coil.LinesAction
---@param src string
---@param max integer
---@param cb fun(lines: string[], more: boolean, err?: string)
---@return fun() cancel `cb` isn't called
local function call(action, src, max, cb)
  local cancelled = false
  local ok, err = pcall(action, src, function(lines, action_err)
    vim.schedule(function()
      if cancelled then
        return
      end
      lines = lines or {}
      local more = #lines > max
      cb(more and vim.list_slice(lines, 1, max) or lines, more, action_err)
    end)
  end)
  if not ok then
    vim.schedule(function()
      if not cancelled then
        cb({}, false, tostring(err))
      end
    end)
  end
  return function()
    cancelled = true
  end
end

---The output of `previewer`'s action for the file at `path`. `cb` runs at once when the output is
---cached, otherwise on the main loop once the action is done.
---@param previewer coil.Previewer
---@param path string
---@param stat uv.fs_stat.result
---@param max integer Keep at most this many lines
---@param cb fun(output: coil.CommandOutput)
---@return nil|fun() cancel Stops the action, and `cb` isn't called; nil when `cb` already ran
M.run = function(previewer, path, stat, max, cb)
  local action = previewer.action
  local key = table.concat({
    path,
    stat.size,
    stat.mtime.sec,
    stat.mtime.nsec,
    max,
    type(action) == "table" and table.concat(action, "\0") or tostring(action),
    tostring(previewer.parse),
  }, "|")
  if cache[key] then
    return cb(cache[key])
  end
  ---@param lines string[]
  ---@param more boolean
  ---@param err? string
  local function done(lines, more, err)
    if previewer.parse then
      local parsed = {}
      for _, line in ipairs(lines) do
        local ok, shown = pcall(previewer.parse, line)
        if ok and shown then
          table.insert(parsed, shown)
        end
      end
      lines = parsed
    end
    ---@type coil.CommandOutput
    local output = { lines = lines, more = more, err = err }
    if cached >= MAX_CACHED then
      cache, cached = {}, 0
    end
    cache[key], cached = output, cached + 1
    cb(output)
  end
  if type(action) == "function" then
    return call(action, path, max, done)
  end
  return read_lines(previewers.expand(action --[[@as string[] ]], { src = path }), max, done)
end

---Forget every output, for tests
M.clear_cache = function()
  cache, cached = {}, 0
end

return M
