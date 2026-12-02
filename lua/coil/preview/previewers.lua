-- Previewers: which files get which preview. A previewer matches files by extension (or a
-- function) and says what to show: the text, a program's output, a picture, or nothing. The
-- user's previewers are tried before coil's own; the first that matches the file and can run is
-- used. coil's own are in builtin.lua, what each type of previewer does in types/.
local builtin = require("coil.preview.builtin")
local types = require("coil.preview.types")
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
---@field tree? boolean output: the lines are paths ("a/b.txt", directories may end in "/"), shown as a tree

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
    -- field, whether it is right, what it should be
    local checks = {
      { "type", types[p.type] ~= nil, 'one of "text", "output", "thumbnail", "none"' },
      { "exts", p.exts == nil or strings(p.exts), "a list of extensions" },
      { "match", p.match == nil or vim.is_callable(p.match), "a function" },
      { "requires", p.requires == nil or strings(p.requires), "a list of programs" },
      { "parse", p.parse == nil or vim.is_callable(p.parse), "a function" },
      { "tree", p.tree == nil or type(p.tree) == "boolean", "true or false" },
    }
    local action = types[p.type] and types[p.type].action
    if action == "required" then
      local ok = command_or_function(p.action)
      table.insert(checks, { "action", ok, "a command (list of strings) or a function" })
    elseif action == "optional" then
      local ok = p.action == nil or command_or_function(p.action)
      table.insert(checks, { "action", ok, "a command (list of strings), a function or nil" })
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
  return vim.list_extend(vim.list_extend({}, user), builtin.previewers)
end

return M
