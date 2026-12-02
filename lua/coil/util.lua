local uv = vim.uv or vim.loop
local M = {}

---Wrap `fn` so it only runs once calls stop arriving for `ms` milliseconds
---@param ms integer
---@param fn fun()
---@return fun() debounced
---@return fun() cancel
M.debounce = function(ms, fn)
  local timer = assert(uv.new_timer())
  local function debounced()
    if timer:is_closing() then
      return
    end
    timer:stop()
    timer:start(ms, 0, vim.schedule_wrap(fn))
  end
  local function cancel()
    timer:stop()
    if not timer:is_closing() then
      timer:close()
    end
  end
  return debounced, cancel
end

---Set options for a window whose buffer coil swaps (a pane). Like `:set` in that window rather
---than `:setlocal`: a `:setlocal` value only holds for the buffer shown at the time, so it would be
---lost at the next swap. Windows later split off this one inherit the values.
---Global-local options (e.g. 'winbar') are the exception: they only hold until the next swap.
---@param winid integer
---@param options table<string, any>
M.set_win_options = function(winid, options)
  for name, value in pairs(options) do
    vim.api.nvim_set_option_value(name, value, { win = winid })
  end
end

---`cmd` with each `{name}` replaced by vars[name]; unknown names are left as they are
---@param cmd string[]
---@param vars table<string, string|number>
---@return string[]
M.expand = function(cmd, vars)
  return vim.tbl_map(function(arg)
    return (
      arg:gsub("{(%w+)}", function(key)
        return vars[key] ~= nil and tostring(vars[key]) or nil
      end)
    )
  end, cmd)
end

---Run a program in the background; `cb` gets its result on the main loop (an exit code of -1
---when it couldn't start)
---@param cmd string[]
---@param cb fun(result: vim.SystemCompleted)
M.spawn = function(cmd, cb)
  local ok, err = pcall(vim.system, cmd, { text = true }, function(result)
    vim.schedule(function()
      cb(result)
    end)
  end)
  if not ok then
    vim.schedule(function()
      cb({ code = -1, signal = 0, stdout = "", stderr = tostring(err) })
    end)
  end
end

---Why a program failed: the first line of what it printed to stderr, else its exit code
---@param result vim.SystemCompleted
---@return string
M.first_error_line = function(result)
  local msg = vim.trim(result.stderr or ""):match("^[^\n]*")
  return msg ~= "" and msg or string.format("exit code %d", result.code)
end

---ImageMagick's command: `magick` (version 7) or `convert` (version 6)
---@return nil|string
M.magick = function()
  if vim.fn.executable("magick") == 1 then
    return "magick"
  elseif vim.fn.executable("convert") == 1 then
    return "convert"
  end
end

return M
