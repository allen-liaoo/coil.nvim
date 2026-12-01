-- Previewers: which files get which preview. A previewer matches files by extension (or a
-- function) and says what to show: the text, a program's output, a picture, or nothing. The
-- user's previewers are tried before coil's own; the first that matches the file and can run is
-- used.
local M = {}

---@alias coil.PreviewerType "text"|"output"|"thumbnail"|"none"

---Produces lines from a file: calls back with them, or an error
---@alias coil.LinesAction fun(src: string, cb: fun(lines?: string[], err?: string))

---@class (exact) coil.Previewer
---@field type coil.PreviewerType
---@field exts? string[] Extensions it handles, without the first dot ("zip", "tar.gz"); nil for any
---@field match? fun(path: string, name: string): boolean Handles files this returns true for (with `exts`, both must)
---@field action? string[]|coil.LinesAction|string What to run (see the README); `{src}` in a command is the file
---@field requires? string[] Programs it needs; default: a command's own program
---@field parse? fun(line: string): nil|string output: what to show for a line of output (nil skips it)

local function set(list)
  local ret = {}
  for _, v in ipairs(list) do
    ret[v] = true
  end
  return ret
end

---coil's own previewers, after the user's. Images, videos and PDFs are drawn by the thumbnail
---makers in thumbnail.lua, named by `action`; the formats below show no preview, whatever their
---content; any other file shows its text, if it is text.
---@type coil.Previewer[]
M.builtin = {
  {
    type = "thumbnail",
    exts = {
      "png",
      "jpg",
      "jpeg",
      "gif",
      "webp",
      "bmp",
      "tif",
      "tiff",
      "ico",
      "avif",
      "heic",
      "svg",
    },
    action = "image",
  },
  {
    type = "thumbnail",
    exts = { "mp4", "mkv", "webm", "mov", "avi", "m4v", "flv", "wmv" },
    action = "video",
  },
  { type = "thumbnail", exts = { "pdf" }, action = "pdf" },
  {
    type = "none",
    exts = { "mp3", "flac", "wav", "ogg", "opus", "m4a", "aac" },
  },
  {
    type = "none",
    exts = { "zip", "tar", "gz", "tgz", "xz", "bz2", "zst", "7z", "rar" },
  },
  { type = "text" },
}

-- The thumbnail makers coil has, by the name a previewer's `action` gives
local THUMBNAILERS = set({ "image", "video", "pdf" })

---The extension of `name` that `previewer` matched ("tar.gz"), true when it matched without one,
---or nil when it doesn't match
---@param previewer coil.Previewer
---@param path string
---@param name string
---@return nil|string|true
M.matches = function(previewer, path, name)
  local ext = true
  if previewer.exts then
    ext = nil
    local lower = name:lower()
    for _, e in ipairs(previewer.exts) do
      local suffix = "." .. e:lower()
      if #lower > #suffix and lower:sub(-#suffix) == suffix then
        ext = e
        break
      end
    end
    if not ext then
      return nil
    end
  end
  if previewer.match then
    local ok, matched = pcall(previewer.match, path, name)
    if not (ok and matched) then
      return nil
    end
  end
  return ext
end

---The programs `previewer` needs
---@param previewer coil.Previewer
---@return string[]
M.programs = function(previewer)
  if previewer.requires then
    return previewer.requires
  elseif type(previewer.action) == "table" then
    return { previewer.action[1] }
  end
  return {}
end

---The first program `previewer` needs that isn't installed
---@param previewer coil.Previewer
---@return nil|string
M.missing = function(previewer)
  for _, program in ipairs(M.programs(previewer)) do
    if vim.fn.executable(program) ~= 1 then
      return program
    end
  end
end

---The built-in thumbnail maker a thumbnail previewer names, if any
---@param previewer coil.Previewer
---@return nil|coil.ThumbnailKind
M.thumbnailer = function(previewer)
  local action = previewer.action
  if type(action) == "string" and THUMBNAILERS[action] then
    return action --[[@as coil.ThumbnailKind]]
  end
end

local TYPES = set({ "text", "output", "thumbnail", "none" })

---What is wrong with a list of previewers, if anything
---@param list any
---@return nil|string err Starting with "previewers"
M.check = function(list)
  if list == nil then
    return nil
  elseif not vim.islist(list) then
    return "previewers must be a list, got " .. vim.inspect(list)
  end
  ---@param i integer
  ---@param field string
  ---@param value any
  ---@param ok boolean
  ---@param want string
  local function bad(i, field, value, ok, want)
    if not ok then
      return string.format(
        "previewers[%d].%s must be %s, got %s",
        i,
        field,
        want,
        vim.inspect(value)
      )
    end
  end
  ---@param value any
  ---@return boolean
  local function strings(value)
    return vim.islist(value)
      and #value > 0
      and #vim.tbl_filter(function(s)
          return type(s) ~= "string"
        end, value)
        == 0
  end
  for i, p in ipairs(list) do
    if type(p) ~= "table" then
      return string.format("previewers[%d] must be a table, got %s", i, vim.inspect(p))
    end
    local action = p.action
    local err = bad(
      i,
      "type",
      p.type,
      TYPES[p.type] ~= nil,
      'one of "text", "output", "thumbnail", "none"'
    ) or bad(i, "exts", p.exts, p.exts == nil or strings(p.exts), "a list of extensions") or bad(
      i,
      "match",
      p.match,
      p.match == nil or vim.is_callable(p.match),
      "a function"
    ) or bad(
      i,
      "requires",
      p.requires,
      p.requires == nil or strings(p.requires),
      "a list of programs"
    ) or bad(i, "parse", p.parse, p.parse == nil or vim.is_callable(p.parse), "a function") or bad(
      i,
      "action",
      action,
      p.type ~= "output" or strings(action) or vim.is_callable(action),
      "a command (list of strings) or a function"
    ) or bad(
      i,
      "action",
      action,
      p.type ~= "text" or action == nil or strings(action) or vim.is_callable(action),
      "a command (list of strings), a function or nil"
    )
    if err then
      return err
    end
  end
end

---The user's previewers, then coil's
---@param user coil.Previewer[]
---@return coil.Previewer[]
M.all = function(user)
  return vim.list_extend(vim.list_extend({}, user), M.builtin)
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

return M
