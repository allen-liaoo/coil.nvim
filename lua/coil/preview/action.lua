-- The lines a previewer's action makes (`output`, and `text` with an action), and their preview:
-- a command's output, or what a Lua function calls back with. A command is stopped once it has
-- printed `max_lines` lines (or MAX_BYTES, for output with few line breaks), so a large file costs
-- no more than a small one.
local buffer = require("coil.preview.buffer")
local messages = require("coil.preview.messages")
local util = require("coil.util")
local M = {}

---@class (exact) coil.ActionOutput
---@field lines string[]
---@field more boolean Stopped after `max_lines` lines
---@field err? string Why it failed (some lines may have come anyway)

-- Finished outputs, by file and previewer. Cleared when it gets too large: outputs are small,
-- and each is a single run.
---@type table<string, coil.ActionOutput>
local cache = {}
local cached = 0
local MAX_CACHED = 50

-- A command is stopped after printing this much, however few lines it was
local MAX_BYTES = 4 * 1024 * 1024

---Run `cmd` and collect what it prints, a line at a time, stopping it after `max` lines.
---`cb` runs on the main loop, unless the returned function cancels it first.
---@param cmd string[]
---@param max integer
---@param cb fun(lines: string[], more: boolean, err?: string)
---@return fun() cancel Stops the program; `cb` isn't called
local function read_lines(cmd, max, cb)
  local lines, partial, received = {}, "", 0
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
    -- Line breaks are only looked for in the new data: what was left over has none
    local start, search = 1, #partial + 1
    partial = partial .. data
    received = received + #data
    while true do
      local newline = partial:find("\n", search, true)
      if not newline then
        break
      end
      table.insert(lines, partial:sub(start, newline - 1))
      if #lines >= max then
        stopped = true
        return stop()
      end
      start, search = newline + 1, newline + 1
    end
    partial = partial:sub(start)
    if received >= MAX_BYTES then
      -- Its last line, cut short
      table.insert(lines, partial)
      stopped = true
      return stop()
    end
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
      cb(
        lines,
        stopped,
        (not stopped and result.code ~= 0) and util.first_error_line(result) or nil
      )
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
---@param cb fun(output: coil.ActionOutput)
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
    ---@type coil.ActionOutput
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
  return read_lines(util.expand(action --[[@as string[] ]], { src = path }), max, done)
end

---Notes after the output: cut short, or stopped by an error
---@param output coil.ActionOutput
---@param unit string What a line of output is ("lines", "entries")
---@return string[]
local function notes(output, unit)
  local ret = {}
  if output.more then
    table.insert(ret, string.format("(only the first %d %s)", #output.lines, unit))
  end
  if output.err then
    table.insert(ret, "Stopped by an error: " .. output.err)
  end
  return ret
end

---Add `lines` to the end of the preview `bufnr`, dimmed
---@param bufnr integer
---@param lines string[]
local function add_dimmed(bufnr, lines)
  if #lines == 0 then
    return
  end
  local first = vim.api.nvim_buf_line_count(bufnr)
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, first, first, false, lines)
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].modified = false
  for i = first, first + #lines - 1 do
    vim.api.nvim_buf_set_extmark(bufnr, buffer.ns, i, 0, { line_hl_group = "Comment" })
  end
end

---Preview the output of the action of the previewer in `info`: a dimmed "Loading..." until it is
---done, then what `to_buffer` makes of its lines, with notes when they were cut short or the
---action failed. Output that isn't text (a NUL byte: an image decompressed) says so instead.
---Moving on stops the action.
---@param slot coil.PreviewSlot
---@param target coil.PreviewTarget
---@param info coil.ClassifyInfo
---@param opts coil.PreviewOpts
---@param to_buffer fun(lines: string[]): integer Makes the preview buffer of (at least one) line
---@param unit string What a line of output is, for the note when it is cut short ("lines")
M.show = function(slot, target, info, opts, to_buffer, unit)
  local loading = buffer.scratch({ "" })
  buffer.set_status(loading, "Loading...")
  slot.place(loading)
  local stop = M.run(
    assert(info.previewer),
    assert(target.path),
    assert(info.stat),
    opts.max_lines,
    function(output)
      if not slot.current() then
        return
      elseif #output.lines == 0 then
        return slot.place(buffer.message({
          output.err and ("No preview: " .. output.err) or "(no output)",
        }))
      elseif table.concat(output.lines, "\n"):find("\0", 1, true) then
        return slot.place(buffer.message({ messages.message("binary", {}, opts) }))
      end
      local bufnr = to_buffer(output.lines)
      add_dimmed(bufnr, notes(output, unit))
      slot.place(bufnr)
    end
  )
  if stop then
    slot.on_stop(stop)
  end
end

---Forget every output, for tests
M.clear_cache = function()
  cache, cached = {}, 0
end

return M
