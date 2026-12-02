local M = {}

---@class (exact) coil.Config
---@field ratio integer[] Relative widths of the parent, current and preview panes
---@field debounce_ms integer Wait this long after the cursor stops before updating the preview
---@field winbar boolean Show each pane's path in a title line (winbar)
---@field tab_title boolean Name the column view's tab after the current directory (t:tabname)
---@field open_external boolean Open files that aren't text in the system's default program
---@field edit_here boolean Open text files in this Neovim (otherwise in the system's text editor)
---@field preview table Options for the preview module (see coil.PreviewOpts)
---@field keymaps table<string, any> Keys in the middle pane, set like oil's `keymaps`
---@field standalone table Options that replace the others when Neovim runs as a file manager

---@type coil.Config
local defaults = {
  ratio = { 1, 4, 3 },
  debounce_ms = 30,
  winbar = false,
  -- Sets the tab variable `tabname`, which tab lines such as lualine's `tabs` component show
  tab_title = true,
  -- Open files that aren't text (images, videos, audio, PDFs, archives, other
  -- binary files) in the system's default program (vim.ui.open) instead of the editor. Local files
  -- only; the split and tab keys still open them in the editor.
  open_external = false,
  -- Open text files in this Neovim. When false, they open in the system's text
  -- editor: XDG's default for text/plain, otherwise $VISUAL or $EDITOR, otherwise here. Editors
  -- that need a terminal open in a new terminal window (xdg-terminal-exec or $TERMINAL). Local
  -- files only; the split and tab keys still open them here.
  edit_here = true,
  preview = {},
  -- coil's keys in the middle pane, set like oil's `keymaps`: a key maps to one of coil's actions
  -- ("actions.<name>"), a function, keys to type, or a table with one of those and `mode`, `desc`
  -- or `opts`; false removes a default. Several keys can share an action.
  keymaps = {
    ["L"] = "actions.go_in",
    ["<Right>"] = "actions.go_in",
    ["H"] = "actions.go_out",
    ["<Left>"] = "actions.go_out",
    ["j"] = "actions.down",
    ["<Down>"] = "actions.down",
    ["k"] = "actions.up",
    ["<Up>"] = "actions.up",
    ["q"] = "actions.close",
  },
  -- Options for when Neovim was started as a file manager (g:coil_standalone, set with
  -- `nvim --cmd "let g:coil_standalone = 1"`). Takes any option except itself. These defaults
  -- give way to the options you set; your own `standalone` options win over everything.
  standalone = {
    open_external = true,
    edit_here = false,
    keymaps = { ["q"] = "actions.quit", ["Q"] = "actions.cancel" },
  },
}

---Whether Neovim was started as a file manager
---@return boolean
M.standalone = function()
  local value = vim.g.coil_standalone
  return value ~= nil and value ~= false and value ~= 0
end

---The options in effect in either mode. Later layers win: coil's defaults, coil's standalone
---defaults, the user's options, the user's standalone options.
---@param opts table What the user passed
---@param standalone boolean
---@return coil.Config
local function resolve(opts, standalone)
  local function without_standalone(t)
    local ret = vim.deepcopy(t)
    ret.standalone = nil
    return ret
  end
  local layers = { without_standalone(defaults) }
  if standalone then
    table.insert(layers, defaults.standalone)
  end
  table.insert(layers, without_standalone(opts))
  if standalone and type(opts.standalone) == "table" then
    table.insert(layers, opts.standalone)
  end
  local ret = vim.tbl_deep_extend("force", unpack(layers))
  ret.standalone = vim.tbl_deep_extend(
    "force",
    defaults.standalone,
    type(opts.standalone) == "table" and opts.standalone or {}
  )
  return ret
end

---@type coil.Config
local config = resolve({}, M.standalone())

---@param msg string
local function fail(msg, ...)
  error("[coil] " .. string.format(msg, ...), 0)
end

---Check the options' types. `prefix` names where they came from in error messages.
---@param new table
---@param prefix string
local function check_types(new, prefix)
  local ratio = new.ratio
  local valid = type(ratio) == "table" and #ratio == 3
  for _, r in ipairs(valid and ratio or {}) do
    valid = valid and type(r) == "number" and r > 0
  end
  if not valid then
    fail("%sratio must be a list of three positive numbers, got %s", prefix, vim.inspect(ratio))
  end
  if type(new.debounce_ms) ~= "number" or new.debounce_ms < 0 then
    fail(
      "%sdebounce_ms must be a non-negative number, got %s",
      prefix,
      vim.inspect(new.debounce_ms)
    )
  end
  if type(new.winbar) ~= "boolean" then
    fail("%swinbar must be true or false, got %s", prefix, vim.inspect(new.winbar))
  end
  if type(new.tab_title) ~= "boolean" then
    fail("%stab_title must be true or false, got %s", prefix, vim.inspect(new.tab_title))
  end
  if type(new.open_external) ~= "boolean" then
    fail("%sopen_external must be true or false, got %s", prefix, vim.inspect(new.open_external))
  end
  if type(new.edit_here) ~= "boolean" then
    fail("%sedit_here must be true or false, got %s", prefix, vim.inspect(new.edit_here))
  end
  if type(new.preview) ~= "table" then
    fail("%spreview must be a table, got %s", prefix, vim.inspect(new.preview))
  end
  for _, group in ipairs({ "thumbnails", "remote" }) do
    local value = new.preview[group]
    if value ~= nil and type(value) ~= "table" then
      fail("%spreview.%s must be a table, got %s", prefix, group, vim.inspect(value))
    end
  end
  local previewers_err = require("coil.preview.previewers").check(new.preview.previewers)
  if previewers_err then
    fail("%spreview.%s", prefix, previewers_err)
  end
  if type(new.keymaps) ~= "table" then
    fail("%skeymaps must be a table, got %s", prefix, vim.inspect(new.keymaps))
  end
  local actions = require("coil.view.actions")
  for lhs, rhs in pairs(new.keymaps) do
    if type(lhs) ~= "string" or lhs == "" then
      fail("%skeymaps must have keys (strings) as keys, got %s", prefix, vim.inspect(lhs))
    end
    local _, err = actions.resolve(rhs)
    if err then
      fail('%skeymaps["%s"]: %s, got %s', prefix, lhs, err, vim.inspect(rhs))
    end
  end
end

-- Options that are tables of options, whose names are checked too (unlike `keymaps`, whose keys
-- are the user's)
local GROUPS = { preview = true, ["preview.thumbnails"] = true, ["preview.remote"] = true }

---Option names in `opts` that coil doesn't have
---@param opts table
---@param known table The options there are, with their defaults
---@param path string Where `opts` is ("" at the top, "preview", ...)
---@param prefix string Put before each name ("standalone.")
---@param unknown string[] Appended to
local function find_unknown(opts, known, path, prefix, unknown)
  for key, value in pairs(opts) do
    local name = path == "" and tostring(key) or path .. "." .. tostring(key)
    if known[key] == nil or (prefix ~= "" and name == "standalone") then
      table.insert(unknown, prefix .. name)
    elseif GROUPS[name] and type(value) == "table" and type(known[key]) == "table" then
      find_unknown(value, known[key], name, prefix, unknown)
    end
  end
end

---Type errors are fatal; unknown keys (likely typos) only warn. Both modes' options are checked,
---so mistakes show up before Neovim is started as a file manager.
---@param opts table What the user passed
local function validate(opts)
  if opts.standalone ~= nil and type(opts.standalone) ~= "table" then
    fail("standalone must be a table, got %s", vim.inspect(opts.standalone))
  end
  check_types(resolve(opts, false), "")
  check_types(resolve(opts, true), "standalone.")

  local known = vim.deepcopy(defaults)
  known.preview = require("coil.preview").defaults()
  local unknown = {}
  find_unknown(opts, known, "", "", unknown)
  if type(opts.standalone) == "table" then
    find_unknown(opts.standalone, known, "", "standalone.", unknown)
  end
  if not vim.tbl_isempty(unknown) then
    table.sort(unknown)
    vim.notify(
      "[coil] Unknown setup option(s), ignored: " .. table.concat(unknown, ", "),
      vim.log.levels.WARN
    )
  end
end

---@param opts? table
M.setup = function(opts)
  opts = opts or {}
  validate(opts)
  config = resolve(opts, M.standalone())
end

---@return coil.Config
M.get = function()
  return config
end

return M
