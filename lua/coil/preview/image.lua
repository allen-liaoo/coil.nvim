-- Draws images into preview windows with image.nvim (https://github.com/3rd/image.nvim). Optional:
-- without image.nvim, an image's preview says so.
local buffer = require("coil.preview.buffer")
local M = {}

---@class (exact) coil.DrawnImage
---@field image table image.nvim's Image
---@field bufnr integer The preview buffer the image belongs to
---@field row integer 0-based buffer line the image starts at
---@field shown? table The geometry it was last drawn at, while it may be on screen

-- The image drawn in each window, at most one per window
---@type table<integer, coil.DrawnImage>
local drawn = {}

-- Smallest image worth drawing, in rows
local MIN_HEIGHT = 3

---image.nvim is installed and its setup() has run. It has no public check for the latter, but
---setup() is what defines :ImageReport, and from_file() throws until it has run.
---@return nil|table api
local function image_api()
  if vim.fn.exists(":ImageReport") ~= 2 then
    return nil
  end
  local ok, api = pcall(require, "image")
  if not ok or type(api.from_file) ~= "function" then
    return nil
  end
  return api
end

---@return boolean
M.available = function()
  return image_api() ~= nil
end

---The space below `row` in `winid`, which the image fills
---@param winid integer
---@param row integer 0-based buffer line
---@return nil|{x: integer, y: integer, width: integer, height: integer}
---@return nil|boolean too_small There is no geometry because the space is too small
local function geometry(winid, row)
  local info = vim.fn.getwininfo(winid)[1]
  if not info then
    return nil
  end
  -- Screen row of the anchor line (0 when it is scrolled out of view). Unlike counting buffer
  -- lines, this accounts for wrapped lines.
  local pos = vim.fn.screenpos(winid, row + 1, 1)
  if pos.row == 0 then
    return nil
  end
  local width = info.width - info.textoff
  -- image.nvim draws below the anchor line: from the next row to the window's last row. `winrow`
  -- is the winbar's row when there is one
  local height = info.winrow + info.winbar + info.height - 1 - pos.row
  if width < 1 or height < MIN_HEIGHT then
    return nil, true
  end
  return { x = 0, y = row, width = width, height = height }
end

---The exact size image.nvim will scale an image to when it fills `cols` x `rows` cells, so a copy
---can be made at that size in the background (see thumbnail_cache.lua's fit_thumb). image.nvim scales
---any image whose width differs, while Neovim waits. This follows image.nvim's renderer using its
---own terminal-size and aspect-ratio helpers; if they're missing or the result is off, image.nvim
---just scales the image itself, as it would anyway.
---@param cols integer
---@param rows integer
---@return nil|coil.ThumbnailFit
local function fitter(cols, rows)
  local ok_term, term = pcall(require, "image/utils/term")
  local ok_math, image_math = pcall(require, "image/utils/math")
  if
    not (ok_term and ok_math)
    or type(term.get_size) ~= "function"
    or type(image_math.adjust_to_aspect_ratio) ~= "function"
  then
    return nil
  end
  local size = term.get_size()
  if not size then
    return nil
  end
  cols = math.min(cols, size.screen_cols)
  return function(w, h)
    local fit_cols, fit_rows = image_math.adjust_to_aspect_ratio(size, w, h, cols, rows)
    local width, height = fit_cols * size.cell_width, fit_rows * size.cell_height
    -- image.nvim compares the width exactly; with fractional cell sizes it always scales
    if width % 1 ~= 0 or height % 1 ~= 0 then
      return nil
    end
    return width, height
  end
end

---The exact size image.nvim will draw an image at in `winid`, below line `row` of the buffer
---shown there
---@param winid integer
---@param row integer 0-based buffer line
---@return nil|coil.ThumbnailFit
M.fitter = function(winid, row)
  local geom = image_api() and geometry(winid, row)
  return geom and fitter(geom.width, geom.height) or nil
end

---Like fitter(), for a preview buffer that isn't shown yet: assumes it is shown from its first
---line and its lines don't wrap
---@param winid integer
---@param row integer 0-based line of that buffer the image would be drawn below
---@return nil|coil.ThumbnailFit
M.estimated_fitter = function(winid, row)
  local info = image_api() and vim.fn.getwininfo(winid)[1]
  local rows = info and info.height - row - 1
  if not rows or rows < MIN_HEIGHT then
    return nil
  end
  return fitter(info.width - info.textoff, rows)
end

---Take `entry`'s image off the screen. Clearing it isn't always enough: kitty's unicode
---placeholders are characters image.nvim writes past Neovim, which takes those cells for blank and
---never writes them again, so the image stays wherever the next preview has nothing to draw.
---`:mode` clears the terminal and has Neovim write every cell (`:redraw!` writes only what it
---thinks changed). It runs before anything new is drawn (the next preview, or a picture placed
---after this), so it can't erase that.
---@param entry coil.DrawnImage
---@param shallow? boolean image.nvim keeps the image's data, to draw it again
local function hide(entry, shallow)
  pcall(entry.image.clear, entry.image, shallow)
  if entry.shown then
    entry.shown = nil
    pcall(vim.cmd.mode)
  end
end

---@param winid integer
---@param entry coil.DrawnImage
local function render(winid, entry)
  local geom, too_small = geometry(winid, entry.row)
  buffer.set_status(entry.bufnr, too_small and "Window too small for the thumbnail" or nil)
  if not geom then
    return hide(entry, true)
  end
  if entry.shown and not vim.deep_equal(entry.shown, geom) then
    -- Smaller or elsewhere, it wouldn't cover all of what it was drawn over (see hide)
    hide(entry, true)
  end
  -- Neovim's pending updates (the status line just removed) go out first: image.nvim's writes move
  -- the terminal's cursor without Neovim knowing, so what Neovim writes after them by relative
  -- cursor moves can land elsewhere
  vim.cmd.redraw()
  if pcall(entry.image.render, entry.image, geom) then
    entry.shown = geom
  end
end

local group
-- image.nvim clears an image when its tab is left, and keeps the geometry it was given when the
-- window is resized or scrolled. Draw again with the window's current size and position.
local function ensure_autocmds()
  if group then
    return
  end
  group = vim.api.nvim_create_augroup("CoilPreviewImage", {})
  vim.api.nvim_create_autocmd({ "TabEnter", "WinResized", "VimResized", "WinScrolled" }, {
    group = group,
    callback = function()
      vim.schedule(function()
        local tab = vim.api.nvim_get_current_tabpage()
        for winid, entry in pairs(drawn) do
          if not vim.api.nvim_win_is_valid(winid) then
            drawn[winid] = nil
          elseif
            vim.api.nvim_win_get_tabpage(winid) == tab
            and vim.api.nvim_win_get_buf(winid) == entry.bufnr
          then
            render(winid, entry)
          end
        end
      end)
    end,
  })
end

---Draw the image at `path` in `winid`, below line `row` of the buffer shown there. While the
---window is too small for it, the buffer's status line (see buffer.set_status) says so instead.
---@param winid integer
---@param bufnr integer
---@param row integer 0-based buffer line
---@param path string
---@return boolean drawn
M.draw = function(winid, bufnr, row, path)
  M.clear(winid)
  local api = image_api()
  if not api or vim.api.nvim_win_get_buf(winid) ~= bufnr then
    return false
  end
  local ok, image = pcall(api.from_file, path, {
    window = winid,
    buffer = bufnr,
    -- The geometry already fits the window; without these image.nvim also caps the image at its
    -- global max_*_window_percentage (half the window's height by default)
    max_width_window_percentage = 100,
    max_height_window_percentage = 100,
  })
  if not ok or not image then
    return false
  end
  local entry = { image = image, bufnr = bufnr, row = row }
  drawn[winid] = entry
  ensure_autocmds()
  render(winid, entry)
  -- The preview buffer is wiped when the preview changes; take the image with it
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = bufnr,
    once = true,
    callback = function()
      if drawn[winid] == entry then
        M.clear(winid)
      end
    end,
  })
  return true
end

---Remove the image drawn in `winid`, if any
---@param winid integer
M.clear = function(winid)
  local entry = drawn[winid]
  drawn[winid] = nil
  if entry then
    hide(entry)
  end
end

return M
