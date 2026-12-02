-- `thumbnail` previewers: a picture of the file, drawn by image.nvim once the cursor has rested on
-- it, from a thumbnail the previewer's action makes in the background (see ../thumbnail_cache.lua),
-- such as a video's frame or a PDF's first page. Without an action, image.nvim gets the file
-- itself, which it converts and scales while Neovim waits.
local buffer = require("coil.preview.buffer")
local image = require("coil.preview.image")
local thumbnail_cache = require("coil.preview.thumbnail_cache")
local util = require("coil.util")
local uv = vim.uv or vim.loop
local M = {}

M.action = "optional"

---Pictures are drawn by image.nvim
---@param opts coil.PreviewOpts
---@return nil|string
M.blocked = function(_, opts)
  if not opts.thumbnails.enabled then
    return "Thumbnails are off"
  elseif not image.available() then
    return "Set up image.nvim to see a picture of this file"
  end
end

---A name for a Lua function that is the same in every Neovim: where it is defined, which changes
---when its code moves. (Not its bytecode: LuaJIT patches that as it compiles hot code.)
---@param fn function
---@return string
local function function_key(fn)
  local info = debug.getinfo(fn, "S")
  return string.format("%s:%d-%d", info.source, info.linedefined, info.lastlinedefined)
end

---What makes the thumbnails of `previewer`: its action, a command with `{src}`, `{out}`, `{w}`
---and `{h}` filled in or a Lua function. Nil without an action (the file itself is drawn).
---@param previewer coil.Previewer
---@return nil|coil.Thumbnailer
M.thumbnailer = function(previewer)
  local action = previewer.action
  if type(action) == "table" then
    ---@cast action string[]
    return {
      key = table.concat(action, "\0"),
      make = function(src, out, w, h, cb)
        util.spawn(util.expand(action, { src = src, out = out, w = w, h = h }), function(result)
          if result.code == 0 and uv.fs_stat(out) then
            cb(out)
          else
            cb(nil, result.code == 0 and "no thumbnail written" or util.first_error_line(result))
          end
        end)
      end,
    }
  elseif vim.is_callable(action) then
    return {
      key = function_key(action --[[@as function]]),
      make = action --[[@as coil.ThumbnailMaker]],
    }
  end
end

---@param slot coil.PreviewSlot
---@param target coil.PreviewTarget
---@param info coil.ClassifyInfo
---@param opts coil.PreviewOpts
M.show = function(slot, target, info, opts)
  local path, stat = assert(target.path), assert(info.stat)
  local winid = slot.winid
  -- The picture fills the window below the buffer's only line, which says what is happening
  -- until the picture is drawn: during thumbnails.delay_ms, while the thumbnail is made, and while
  -- image.nvim scales an original
  local bufnr = buffer.scratch({ "" })
  buffer.set_status(bufnr, "Loading thumbnail...")
  local thumbnailer = M.thumbnailer(assert(info.previewer))
  slot.place(bufnr)

  local function current()
    return slot.current() and vim.api.nvim_win_get_buf(winid) == bufnr
  end
  ---@param file string
  local function draw(file)
    if current() then
      buffer.set_status(bufnr, nil)
      image.draw(winid, bufnr, 0, file)
    end
  end
  vim.defer_fn(function()
    if not current() then
      return
    elseif not thumbnailer then
      return draw(path)
    end
    -- Made at the size image.nvim will draw it, so it doesn't scale it while Neovim waits
    local fit = image.fitter(winid, 0)
    thumbnail_cache.get(path, stat, thumbnailer, function(thumb, err)
      if thumb then
        draw(thumb)
      elseif current() then
        buffer.set_status(bufnr, "No preview: " .. (err or "unknown error"))
      end
    end, fit)
  end, opts.thumbnails.delay_ms)
end

---Make the thumbnails of `files` in the background, so they are ready when the cursor reaches
---them. Like the picture the cursor is on, nothing starts until the preview has stayed the same
---for `thumbnails.delay_ms`.
---@param slot coil.PreviewSlot
---@param files coil.PrefetchFile[]
---@param opts coil.PreviewOpts
M.prefetch = function(slot, files, opts)
  vim.defer_fn(function()
    if not slot.current() then
      return
    end
    local thumbs = {}
    for _, file in ipairs(files) do
      local thumbnailer = M.thumbnailer(file.previewer)
      local stat = thumbnailer and uv.fs_stat(file.path)
      if stat and stat.type == "file" then
        table.insert(thumbs, { path = file.path, stat = stat, thumbnailer = thumbnailer })
      end
    end
    -- Every picture fills the window from its first line
    thumbnail_cache.prefetch(thumbs, image.estimated_fitter(slot.winid, 0))
  end, opts.thumbnails.delay_ms)
end

return M
