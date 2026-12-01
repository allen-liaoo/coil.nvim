-- Previewers: which files get which preview. A previewer matches files by extension (or a
-- function) and says what to show: the text, a program's output, a picture, or nothing. The
-- user's previewers are tried before coil's own; the first that matches the file and can run is
-- used.
local thumbnail = require("coil.preview.thumbnail")
local M = {}

---@alias coil.PreviewerType "text"|"output"|"thumbnail"|"none"

---Produces lines from a file: calls back with them, or an error
---@alias coil.LinesAction fun(src: string, cb: fun(lines?: string[], err?: string))

---@class (exact) coil.Previewer
---@field type coil.PreviewerType
---@field exts? string[] Extensions it handles, without the first dot ("zip", "tar.gz"); nil for any
---@field match? fun(path: string, name: string): boolean Handles files this returns true for (with `exts`, both must)
---@field action? string[]|coil.LinesAction|coil.ThumbnailMaker What to run (see the README); `{src}` in a command is the file
---@field requires? string[] Programs it needs; default: a command's own program
---@field parse? fun(line: string): nil|string output: what to show for a line of output (nil skips it)

local function set(list)
  local ret = {}
  for _, v in ipairs(list) do
    ret[v] = true
  end
  return ret
end

local IMAGES = {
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
}

---coil's own previewers, after the user's: pictures of images, videos and PDFs (thumbnails made
---by thumbnail.lua's makers); the formats below show no preview, whatever their content; any
---other file shows its text, if it is text.
---@type coil.Previewer[]
M.builtin = {
  -- ImageMagick 7, or 6 (`convert`); without either, image.nvim gets the image itself
  { type = "thumbnail", exts = IMAGES, action = thumbnail.makers.image, requires = { "magick" } },
  { type = "thumbnail", exts = IMAGES, action = thumbnail.makers.image, requires = { "convert" } },
  { type = "thumbnail", exts = IMAGES },
  {
    type = "thumbnail",
    exts = { "mp4", "mkv", "webm", "mov", "avi", "m4v", "flv", "wmv" },
    action = thumbnail.makers.video,
    requires = { "ffmpeg", "ffprobe" },
  },
  {
    type = "thumbnail",
    exts = { "pdf" },
    action = thumbnail.makers.pdf,
    requires = { "pdftoppm" },
  },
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

local TYPES = set({ "text", "output", "thumbnail", "none" })

---@param value any
---@return boolean
local function strings(value)
  if not vim.islist(value) or #value == 0 then
    return false
  end
  for _, s in ipairs(value) do
    if type(s) ~= "string" then
      return false
    end
  end
  return true
end

---@param value any
---@return boolean
local function command_or_function(value)
  return strings(value) or vim.is_callable(value)
end

---What is wrong with a list of previewers, if anything
---@param list any
---@return nil|string err Starting with "previewers"
M.check = function(list)
  if list == nil then
    return nil
  elseif not vim.islist(list) then
    return "previewers must be a list, got " .. vim.inspect(list)
  end
  for i, p in ipairs(list) do
    if type(p) ~= "table" then
      return string.format("previewers[%d] must be a table, got %s", i, vim.inspect(p))
    end
    local optional_action = p.action == nil or command_or_function(p.action)
    -- field, whether it is right, what it should be
    local checks = {
      { "type", TYPES[p.type] ~= nil, 'one of "text", "output", "thumbnail", "none"' },
      { "exts", p.exts == nil or strings(p.exts), "a list of extensions" },
      { "match", p.match == nil or vim.is_callable(p.match), "a function" },
      { "requires", p.requires == nil or strings(p.requires), "a list of programs" },
      { "parse", p.parse == nil or vim.is_callable(p.parse), "a function" },
    }
    if p.type == "output" then
      local ok = command_or_function(p.action)
      table.insert(checks, { "action", ok, "a command (list of strings) or a function" })
    elseif p.type == "text" or p.type == "thumbnail" then
      local want = "a command (list of strings), a function or nil"
      table.insert(checks, { "action", optional_action, want })
    end
    for _, check in ipairs(checks) do
      local field, ok, want = unpack(check)
      if not ok then
        return string.format(
          "previewers[%d].%s must be %s, got %s",
          i,
          field,
          want,
          vim.inspect(p[field])
        )
      end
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
