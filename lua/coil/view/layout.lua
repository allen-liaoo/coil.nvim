-- Creates and sizes the three pane windows. Everything else in coil only deals with the window
-- IDs this returns, so a floating-window layout could replace this module later.
local buffer = require("coil.preview.buffer")
local util = require("coil.util")
local M = {}

-- Stop :edit and friends from replacing the pane's buffer; coil swaps buffers itself
local fixed = { winfixbuf = true }

---@type table<coil.PaneRole, table<string, any>>
local pane_options = {
  -- A compact list; the directory the middle pane shows is marked by the cursorline (see side.lua)
  parent = vim.tbl_extend("force", fixed, {
    number = false,
    relativenumber = false,
    signcolumn = "no",
    foldcolumn = "0",
    wrap = false,
    winfixwidth = true,
    winhighlight = "CursorLine:CoilParentSelected",
  }),
  -- oil applies its own window options to the middle pane
  current = { winfixwidth = true },
  -- Otherwise an ordinary window (see M.plain). It absorbs width changes, so no winfixwidth.
  preview = fixed,
}

-- Window options coil sets itself, or that belong to one window and its size
local own_options = {
  winfixbuf = true,
  winfixwidth = true,
  winfixheight = true,
  previewwindow = true,
  scroll = true,
}

-- Each preview pane's plain window options (see M.plain)
---@type table<integer, table<string, any>>
local plain_values = {}

---The window options a new window would get: their global values (line numbers, sign column,
---wrapping, ... as the user set them), except coil's own and global-local ones. Neovim keeps a
---window option's global value per window, so this reads the current window's.
---@return table<string, any>
local function global_window_options()
  local values = {}
  for name, info in pairs(vim.api.nvim_get_all_options_info()) do
    if info.scope == "win" and not info.global_local and not own_options[name] then
      values[name] = vim.api.nvim_get_option_value(name, { scope = "global" })
    end
  end
  return values
end

---Give the preview pane `winid` its plain window options back: the ones a new window got when the
---view opened. oil's buffers (directory previews) and files' ftplugins set their own. Sets both
---the window's values and its global ones, which a buffer that enters the window next starts with.
---@param winid integer
M.plain = function(winid)
  for name, value in pairs(plain_values[winid] or {}) do
    pcall(vim.api.nvim_set_option_value, name, value, { win = winid })
  end
end

---Split `total` columns between the three panes by `ratio`, leaving room for the two separators
---@param total integer Columns available to the panes, including separators
---@param ratio integer[]
---@return integer[] widths Parent, current and preview widths
M.compute_widths = function(total, ratio)
  local available = math.max(total - 2, 3)
  local sum = ratio[1] + ratio[2] + ratio[3]
  local parent = math.max(math.floor(available * ratio[1] / sum), 1)
  local current = math.max(math.floor(available * ratio[2] / sum), 1)
  return { parent, current, math.max(available - parent - current, 1) }
end

---Create the parent and preview panes on either side of `current`
---@param current integer The window that becomes the middle pane
---@return coil.Panes
M.open = function(current)
  local parent = vim.api.nvim_open_win(buffer.message({}), false, { split = "left", win = current })
  local preview =
    vim.api.nvim_open_win(buffer.message({}), false, { split = "right", win = current })
  ---@type coil.Panes
  local panes = { parent = parent, current = current, preview = preview }
  -- A window split from an oil window starts with oil's options
  plain_values[preview] = global_window_options()
  M.plain(preview)
  for role, winid in pairs(panes) do
    util.set_win_options(winid, pane_options[role])
    vim.w[winid].coil_pane = role
  end
  return panes
end

---Re-apply the width ratio. Uses the panes' combined width, so windows the user opened beside
---them keep their size.
---@param panes coil.Panes
---@param ratio integer[]
M.reflow = function(panes, ratio)
  local total = 2
  for _, winid in pairs(panes) do
    if not vim.api.nvim_win_is_valid(winid) then
      return
    end
    total = total + vim.api.nvim_win_get_width(winid)
  end
  local widths = M.compute_widths(total, ratio)
  vim.api.nvim_win_set_width(panes.parent, widths[1])
  vim.api.nvim_win_set_width(panes.current, widths[2])
end

return M
