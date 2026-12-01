-- Keymaps for the column view. Neovim has no window-local keymaps, so coil wraps keys in the oil
-- buffers it shows: in the middle pane a wrapper runs the coil action, and anywhere else it runs
-- whatever the key did before (oil's mapping, a global mapping, or Vim's built-in key).
local actions = require("coil.view.actions")
local bridge = require("coil.oil_bridge")
local choose = require("coil.view.choose")
local config = require("coil.config")
local open = require("coil.view.open")
local preview = require("coil.preview")
local side = require("coil.view.side")
local state = require("coil.view.state")
local sync = require("coil.view.sync")
local M = {}

local DESC_PREFIX = "coil: "

---@param view coil.View
---@param how coil.OpenHow
---@param cursor? integer[] Where to put the cursor in the file, if it opens in this Neovim
local function select_entry(view, how, cursor)
  local choosing = choose.file() ~= nil
  if choosing and choose.visual() then
    return choose.selection()
  end
  bridge.select(function(bufnr, is_dir)
    if is_dir and (how == nil or choosing) then
      -- Directories open in place; the middle pane's BufWinEnter re-syncs the side panes
      vim.api.nvim_win_set_buf(view.panes.current, bufnr)
    elseif choosing then
      -- Any open key chooses the file
      choose.buffer(bufnr)
    elseif how == nil and open.elsewhere(bufnr) then
      -- Opened in another program. (Split and tab keys always open here.)
      return
    else
      open.in_editing_tab(view, bufnr, how, cursor)
    end
  end)
end

---If `keymap` is one of oil's keys that open the entry: true, and how it opens (nil: in place)
---@param keymap coil.OilKeymap
---@return boolean
---@return coil.OpenHow
local function opens(keymap)
  local action, opts = keymap.action, keymap.opts
  if action == "select" then
    return true,
      (opts.vertical and "vsplit") or (opts.horizontal and "split") or (opts.tab and "tab")
  elseif action == "select_vsplit" or action == "select_split" or action == "select_tab" then
    return true, action:sub(#"select_" + 1) --[[@as coil.OpenHow]]
  end
  return false, nil
end

local close = actions.list.close.callback

---What an oil action does instead in the middle pane, if coil changes it
---@param keymap coil.OilKeymap
---@return nil|string name For the mapping's description
---@return nil|fun(view: coil.View) run
---@return boolean? visual Also in visual mode, where oil opens every selected entry
local function override(keymap)
  local action = keymap.action
  local is_open, how = opens(keymap)
  if is_open then
    -- Without the wrap, oil would open files (and the selection) in splits of the middle pane
    return how and ("open in a " .. how .. " in the editing tab") or "open",
      function(view)
        select_entry(view, how)
      end,
      true
  elseif action == "preview" then
    return "jump into the preview pane",
      function(view)
        vim.api.nvim_set_current_win(view.panes.preview)
      end
  elseif action == "toggle_hidden" then
    return "toggle hidden files in every pane",
      function(view)
        bridge.toggle_hidden(view.panes.current)
        sync.all(view)
      end
  elseif action == "close" then
    return "close the column view", close
  end
  return nil
end

---Whether a keymap's configured mode includes `mode` ("n" or "x")
---@param configured string|string[]|nil
---@param mode string
---@return boolean
local function covers(configured, mode)
  if configured == nil or configured == "" then
    return true
  elseif type(configured) == "table" then
    for _, m in ipairs(configured) do
      if covers(m, mode) then
        return true
      end
    end
    return false
  end
  return configured == mode or (mode == "x" and configured == "v")
end

---@class (exact) coil.KeyBinding
---@field lhs string
---@field modes string[]
---@field name string
---@field run fun(view: coil.View)

---Every key coil handles in the middle pane: its own, then oil's that it changes. A key in both
---gets coil's own action.
---@return coil.KeyBinding[]
local function bindings()
  local list = {}
  for lhs, rhs in pairs(config.get().keymaps) do
    local keymap = actions.resolve(rhs)
    if keymap then
      table.insert(list, { lhs = lhs, modes = keymap.modes, name = keymap.desc, run = keymap.run })
    end
  end
  for _, keymap in ipairs(bridge.oil_keymaps()) do
    local name, run, visual = override(keymap)
    if run then
      local modes = {}
      if covers(keymap.mode, "n") then
        table.insert(modes, "n")
      end
      if visual and covers(keymap.mode, "x") then
        table.insert(modes, "x")
      end
      table.insert(list, { lhs = keymap.lhs, modes = modes, name = name, run = run })
    end
  end
  return list
end

---The keys oil's config maps to `action`
---@param action string
---@return string[]
local function oil_keys(action)
  local keys = {}
  for _, keymap in ipairs(bridge.oil_keymaps()) do
    if keymap.action == action then
      table.insert(keys, keymap.lhs)
    end
  end
  return keys
end

---Run what `lhs` did before coil wrapped it
---@param lhs string
---@param original table maparg() dict of the previous mapping ({} if there was none)
local function fallback(lhs, original)
  if vim.tbl_isempty(original) then
    -- No mapping: Vim's built-in key, keeping any count (e.g. 5L)
    local count = vim.v.count > 0 and tostring(vim.v.count) or ""
    vim.api.nvim_feedkeys(count .. vim.keycode(lhs), "ni", false)
    return
  end
  local keys
  if original.callback then
    keys = original.callback()
    if original.expr ~= 1 then
      return
    end
  elseif original.expr == 1 then
    keys = vim.api.nvim_eval(original.rhs)
  else
    keys = original.rhs
  end
  if type(keys) == "string" and keys ~= "" then
    vim.api.nvim_feedkeys(vim.keycode(keys), (original.noremap == 1 and "n" or "m") .. "i", false)
  end
end

---Wrap coil's keys in an oil buffer. Safe to call repeatedly: keys that are already wrapped are
---skipped, and keys oil re-mapped (e.g. after reloading the buffer) are wrapped again.
---@param bufnr integer
M.wrap_buffer = function(bufnr)
  for _, binding in ipairs(bindings()) do
    for _, mode in ipairs(binding.modes) do
      local original = vim.api.nvim_buf_call(bufnr, function()
        return vim.fn.maparg(binding.lhs, mode, false, true)
      end)
      if not vim.startswith(original.desc or "", DESC_PREFIX) then
        vim.keymap.set(mode, binding.lhs, function()
          local view = state.get()
          if view and vim.api.nvim_get_current_win() == view.panes.current then
            binding.run(view)
          else
            fallback(binding.lhs, original)
          end
        end, {
          buffer = bufnr,
          nowait = true,
          desc = DESC_PREFIX .. binding.name .. " (column view only)",
        })
      end
    end
  end
end

---Keys in the preview pane's buffers, which coil creates, so no wrapping is needed: oil's
---preview keys go back to the middle pane, oil's open keys open the file (at the cursor's line,
---in a text preview), and the close keys (coil's and oil's) close the view
---@param view coil.View
---@param bufnr integer
local function map_preview_buffer(view, bufnr)
  for _, keymap in ipairs(bridge.oil_keymaps()) do
    local is_open, how = opens(keymap)
    if is_open and covers(keymap.mode, "n") then
      vim.keymap.set("n", keymap.lhs, function()
        local pane = view.panes.preview
        -- A text preview's lines are the file's; anything else (a listing) only opens the file
        local cursor = preview.shows_text(pane) and vim.api.nvim_win_get_cursor(pane) or nil
        vim.api.nvim_set_current_win(view.panes.current)
        select_entry(view, how, cursor)
      end, { buffer = bufnr, nowait = true, desc = DESC_PREFIX .. "open the file here" })
    end
  end
  for _, lhs in ipairs(oil_keys("preview")) do
    vim.keymap.set("n", lhs, function()
      vim.api.nvim_set_current_win(view.panes.current)
    end, { buffer = bufnr, nowait = true, desc = DESC_PREFIX .. "back to the middle pane" })
  end
  for _, lhs in ipairs(oil_keys("close")) do
    vim.keymap.set(
      "n",
      lhs,
      close,
      { buffer = bufnr, nowait = true, desc = DESC_PREFIX .. "close" }
    )
  end
  for lhs, rhs in pairs(config.get().keymaps) do
    local keymap = actions.resolve(rhs)
    local action = keymap and keymap.action
    if
      (action == "close" or action == "quit" or action == "cancel")
      and vim.tbl_contains(keymap.modes, "n")
    then
      vim.keymap.set("n", lhs, function()
        keymap.run(view)
      end, { buffer = bufnr, nowait = true, desc = DESC_PREFIX .. action })
    end
  end
end

local LEFT_MOUSE = vim.keycode("<LeftMouse>")
local click_ns = vim.api.nvim_create_namespace("coil_click")

---The entry at a mouse position, if it is in the parent pane or a directory preview
---@param view coil.View
---@param mouse {winid: integer, winrow: integer, line: integer} As from getmousepos()
---@return nil|string dir_url The listed directory
---@return nil|string name The clicked entry
M.clicked_entry = function(view, mouse)
  local winid = mouse.winid
  if winid ~= view.panes.parent and winid ~= view.panes.preview then
    return nil
  end
  if not vim.api.nvim_win_is_valid(winid) or mouse.line < 1 then
    return nil
  end
  -- Only directories are oil buffers there; text previews and messages aren't
  if not side.shows_dir(winid) then
    return nil
  end
  local bufnr = vim.api.nvim_win_get_buf(winid)
  -- Only accept a click on a row that shows `line` (not the empty rows below the text)
  local top = vim.api.nvim_win_call(winid, function()
    return vim.fn.line("w0")
  end)
  local winbar = vim.api.nvim_get_option_value("winbar", { win = winid }) ~= "" and 1 or 0
  if mouse.line ~= top + mouse.winrow - 1 - winbar then
    return nil
  end
  local name = bridge.name_on_line(bufnr, mouse.line)
  if not name then
    return nil
  end
  return vim.api.nvim_buf_get_name(bufnr), name
end

---Move the middle pane to the clicked entry's directory, with the cursor on the entry
---@param view coil.View
---@param mouse {winid: integer, winrow: integer, line: integer} As from getmousepos()
---@return boolean jumped
M.jump_to_click = function(view, mouse)
  local dir_url, name = M.clicked_entry(view, mouse)
  if not dir_url then
    return false
  end
  vim.api.nvim_set_current_win(view.panes.current)
  bridge.open_dir(dir_url, name)
  return true
end

---@param view coil.View
---@return fun() detach
M.attach = function(view)
  -- Mouse mappings are looked up in the buffer focused *before* the click, so a mapping in the
  -- parent pane's buffer would never run. Watch for clicks instead and act on where they landed.
  vim.on_key(function(key)
    if key == LEFT_MOUSE then
      vim.schedule(function()
        if state.is_open(view) then
          M.jump_to_click(view, vim.fn.getmousepos())
        end
      end)
    end
  end, click_ns)

  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = view.group,
    desc = "Wrap coil keys in buffers shown in the middle and preview panes",
    callback = function(args)
      local winid = vim.api.nvim_get_current_win()
      if winid == view.panes.current and bridge.is_oil_dir(args.buf) then
        -- oil sets its own keymaps once the listing is ready, so wrap after that
        bridge.on_ready(args.buf, function()
          M.wrap_buffer(args.buf)
        end)
      elseif winid == view.panes.preview and not bridge.is_oil_buffer(args.buf) then
        -- Not oil buffers: the middle pane may show the same buffer later
        map_preview_buffer(view, args.buf)
      end
    end,
  })
  vim.api.nvim_create_autocmd("User", {
    group = view.group,
    pattern = "OilEnter",
    desc = "Re-wrap coil keys after oil reloads the middle buffer",
    callback = function(args)
      -- A reload (<C-l>, :edit, :Coil on the same directory) re-runs oil's buffer setup, which sets
      -- oil's keymaps again over coil's wrappers. OilEnter fires after that, every time.
      local bufnr = args.data and args.data.buf
      if
        bufnr
        and vim.api.nvim_win_is_valid(view.panes.current)
        and vim.api.nvim_win_get_buf(view.panes.current) == bufnr
      then
        M.wrap_buffer(bufnr)
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = view.group,
    desc = "A text preview gets the rest of its file; the parent pane and directory previews are display-only",
    callback = function()
      local winid = vim.api.nvim_get_current_win()
      local msg
      if winid == view.panes.parent then
        msg = "The parent pane is display-only"
      elseif winid == view.panes.preview and side.shows_dir(winid) then
        -- An oil buffer, which the middle pane of this or another view may show too: entering
        -- it would let it be edited, and run oil's keys in the preview pane
        msg = "Directory previews are display-only"
      elseif winid == view.panes.preview then
        -- While browsing, a text preview has only the first max_lines lines; entered, it can
        -- be scrolled to the end
        preview.read_all(winid)
        -- Covers buffers placed before these autocmds existed
        return map_preview_buffer(view, vim.api.nvim_get_current_buf())
      else
        return
      end
      vim.schedule(function()
        -- Coil itself may briefly enter the pane (e.g. to scroll it); only bounce real visits
        if
          vim.api.nvim_get_current_win() == winid
          and vim.api.nvim_win_is_valid(view.panes.current)
        then
          vim.api.nvim_set_current_win(view.panes.current)
          vim.api.nvim_echo({ { "[coil] " .. msg, "WarningMsg" } }, false, {})
        end
      end)
    end,
  })

  return function()
    vim.on_key(nil, click_ns)
  end
end

return M
