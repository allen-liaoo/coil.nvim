-- Decide how to preview a target without relying on external tools like file(1): the first
-- previewer (see previewers.lua) that matches the file and can run.
local previewers = require("coil.preview.previewers")
local types = require("coil.preview.types")
local uv = vim.uv or vim.loop
local M = {}

---@alias coil.PreviewKind "directory"|coil.PreviewerType|"binary"|"too_large"|"special"|"unreadable"|"remote"

---@class (exact) coil.ClassifyInfo
---@field stat? uv.fs_stat.result
---@field err? string
---@field previewer? coil.Previewer The previewer that shows the file, or would if it could run
---@field ext? string The extension the previewer matched
---@field reason? string Why the previewer can't run (a program isn't installed, ...)

---Why a previewer can't run right now, or nil when it can
---@alias coil.PreviewerBlocked fun(previewer: coil.Previewer): nil|string

---@param path string
---@param nbytes integer
---@return nil|string data
---@return nil|string err
local function read_head(path, nbytes)
  local fd, open_err = uv.fs_open(path, "r", 0)
  if not fd then
    return nil, open_err
  end
  local data, read_err = uv.fs_read(fd, nbytes, 0)
  uv.fs_close(fd)
  return data, read_err
end

---Go through `list` for a file called `name`, calling `visit` with each previewer that matches
---it and can run, until `visit` returns a result. Without one, the result is about the first
---matching previewer that can't run, if any. Once a previewer for some files (`exts` or `match`)
---has matched, previewers for any file are skipped: a PDF whose tool is missing says so instead
---of showing its text.
---@param list coil.Previewer[]
---@param path string
---@param name string
---@param blocked coil.PreviewerBlocked
---@param visit fun(previewer: coil.Previewer, ext?: string): nil|coil.PreviewKind, coil.ClassifyInfo?
---@return nil|coil.PreviewKind
---@return coil.ClassifyInfo
local function walk(list, path, name, blocked, visit)
  local first_blocked, named
  for _, previewer in ipairs(list) do
    local specific = previewer.exts ~= nil or previewer.match ~= nil
    local matched = (specific or not named) and previewers.matches(previewer, path, name)
    local ext = type(matched) == "string" and matched or nil
    named = named or (matched and specific)
    if matched then
      local reason = blocked(previewer)
      if reason then
        first_blocked = first_blocked or { previewer = previewer, ext = ext, reason = reason }
      elseif previewer.type == "none" and first_blocked then
        -- What to install says more than "no preview"
        break
      else
        local kind, info = visit(previewer, ext)
        if kind then
          return kind, info or {}
        end
      end
    end
  end
  if first_blocked then
    return first_blocked.previewer.type, first_blocked
  end
  return nil, {}
end

---The previewer a file's name alone picks, without reading it (for remote files and prefetch).
---A plain text previewer picks every file this way; only the content says whether it is text.
---@param list coil.Previewer[]
---@param path string Path or URL
---@param name string
---@param blocked coil.PreviewerBlocked
---@return nil|coil.PreviewerType
---@return coil.ClassifyInfo
M.by_name = function(list, path, name, blocked)
  return walk(list, path, name, blocked, function(previewer, ext)
    return previewer.type, { previewer = previewer, ext = ext }
  end)
end

---@param target coil.PreviewTarget
---@param opts coil.PreviewOpts
---@param list coil.Previewer[]
---@param blocked coil.PreviewerBlocked
---@return coil.PreviewKind
---@return coil.ClassifyInfo
M.classify = function(target, opts, list, blocked)
  local path = target.path
  if not path then
    return "remote", {}
  end
  local stat, stat_err = uv.fs_stat(path)
  if not stat then
    return "unreadable", { err = stat_err }
  end
  if stat.type == "directory" then
    return "directory", { stat = stat }
  elseif stat.type ~= "file" then
    -- Reading a fifo or device could block, so never open one
    return "special", { stat = stat }
  end

  -- Read once, by the first previewer that asks
  local head, read_err
  local function get_head()
    if not head and not read_err then
      head, read_err = read_head(path, opts.sniff_bytes)
    end
    return head, read_err
  end
  local kind, info = walk(list, path, target.name, blocked, function(previewer, ext)
    local found = { stat = stat, previewer = previewer, ext = ext }
    local previewer_type = types[previewer.type]
    local limit = previewer_type.max_bytes and previewer_type.max_bytes(previewer, opts)
    if limit and stat.size > limit then
      return "too_large", found
    end
    if not previewer_type.accept then
      return previewer.type, found
    end
    local accepted, err = previewer_type.accept(previewer, get_head)
    if accepted == nil then
      return "unreadable", { stat = stat, err = err }
    elseif accepted then
      return previewer.type, found
    end
  end)
  if not kind then
    return "binary", { stat = stat }
  end
  info.stat = stat
  return kind, info
end

return M
