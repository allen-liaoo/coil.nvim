-- File preview: show a file in any window. Directories are the caller's (the column view shows
-- them as oil buffers). Knows nothing about oil or coil's panes; downloading remote files is
-- injected via `fetch`.
local buffer = require("coil.preview.buffer")
local classify = require("coil.preview.classify")
local command = require("coil.preview.command")
local image = require("coil.preview.image")
local output = require("coil.preview.providers.output")
local previewers = require("coil.preview.previewers")
local remote = require("coil.preview.remote")
local text = require("coil.preview.providers.text")
local thumbnail = require("coil.preview.thumbnail")
local uv = vim.uv or vim.loop
local M = {}

---@class (exact) coil.PreviewTarget
---@field name string Display name
---@field url string Where the target lives (oil URL or plain path)
---@field path? string Local filesystem path; nil for remote targets
---@field is_dir boolean
---@field is_link? boolean A symbolic link (to a directory if is_dir)
---@field unsaved? boolean The entry only exists in an unsaved oil buffer
---@field size? integer Size in bytes, if known without reading the file (remote targets)
---@field mtime? string|number When it last changed, in any form (remote targets)

---@class (exact) coil.PreviewOpts
---@field max_bytes integer Files larger than this get no text preview
---@field max_lines integer Read at most this many lines of a text file or a previewer's output
---@field previewers coil.Previewer[] Tried before coil's own previewers (see previewers.lua)
---@field sniff_bytes integer Bytes read to detect binary content
---@field images boolean Draw images with image.nvim when it is installed and set up
---@field image_delay_ms integer Wait this long after an image's preview is shown before working on the image
---@field thumbnail_size integer[] Images are drawn from thumbnails at most {width, height} pixels (setup only)
---@field prefetch integer prefetch() prepares images up to this many entries from the cursor (0 for none)
---@field thumbnail_cache_mb number|false Size limit of the thumbnail cache in MiB (setup only; false for none)
---@field fetch? coil.Fetch Downloads remote targets (those without a local path)
---@field remote_max_bytes integer Remote files shown as a picture or a program's output larger than this aren't downloaded (other remote files: max_bytes)
---@field remote_delay_ms integer Wait this long after a remote file's preview is shown before downloading it
---@field remote_cache_mb number|false Size limit of the downloaded copies in MiB (setup only; false for none)

---@type coil.PreviewOpts
local defaults = {
  max_bytes = 2 * 1024 * 1024,
  max_lines = 1000,
  previewers = {},
  sniff_bytes = 8192,
  images = true,
  image_delay_ms = 100,
  thumbnail_size = { 600, 900 },
  prefetch = 2,
  thumbnail_cache_mb = 200,
  fetch = nil,
  remote_max_bytes = 20 * 1024 * 1024,
  remote_delay_ms = 200,
  remote_cache_mb = 100,
}

---@type coil.PreviewOpts
local config = vim.deepcopy(defaults)

---@param opts? table
M.setup = function(opts)
  config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
  -- A list replaces the default instead of merging into it entry by entry
  config.previewers = opts and opts.previewers or {}
  thumbnail.setup({
    size = config.thumbnail_size,
    max_bytes = config.thumbnail_cache_mb and config.thumbnail_cache_mb * 1024 * 1024,
  })
  remote.setup({ max_bytes = config.remote_cache_mb and config.remote_cache_mb * 1024 * 1024 })
end

-- Bumped on every show/clear. Async work compares its generation before touching the window,
-- so a slow download or thumbnail can never overwrite a newer preview.
---@type table<integer, integer>
local generations = {}

---@class (exact) coil.PreviewText
---@field path string
---@field bufnr integer
---@field cut boolean Only the first max_lines lines were read

-- Each window's preview of a file's own text
---@type table<integer, coil.PreviewText>
local texts = {}
-- Each window's previewer action in progress, as the function that stops it
---@type table<integer, fun()>
local runs = {}

---@param winid integer
---@return integer
local function next_generation(winid)
  image.clear(winid)
  texts[winid] = nil
  if runs[winid] then
    runs[winid]()
    runs[winid] = nil
  end
  generations[winid] = (generations[winid] or 0) + 1
  return generations[winid]
end

---@param winid integer
---@param gen integer
---@return boolean
local function is_latest(winid, gen)
  return generations[winid] == gen and vim.api.nvim_win_is_valid(winid)
end

-- The download each window waits for, as the function that gives it up
---@type table<integer, fun()>
local downloads = {}

---Stop waiting for the download `winid` asked for last, if any
---@param winid integer
local function release_download(winid)
  local release = downloads[winid]
  downloads[winid] = nil
  if release then
    release()
  end
end

---@param winid integer
---@param gen integer
---@param bufnr integer
local function place(winid, gen, bufnr)
  if not is_latest(winid, gen) or not buffer.set_win_buf(winid, bufnr) then
    buffer.discard(bufnr)
  end
end

-- What each thumbnail maker's picture shows
---@type table<coil.ThumbnailKind, string>
local pictures = {
  image = "the image",
  video = "a frame from the video",
  pdf = "the first page",
}

---@param size integer
---@return string
local function format_size(size)
  if size >= 1e9 then
    return string.format("%.1fG", size / 1e9)
  elseif size >= 1e6 then
    return string.format("%.1fM", size / 1e6)
  elseif size >= 1e3 then
    return string.format("%.1fk", size / 1e3)
  else
    return string.format("%d", size)
  end
end

---Why `previewer` can't run now (what to install or set up), or nil when it can
---@param previewer coil.Previewer
---@param opts coil.PreviewOpts
---@return nil|string
local function blocked(previewer, opts)
  if previewer.type == "thumbnail" then
    -- Drawn by image.nvim, from a thumbnail (images can do without: image.nvim scales the original)
    local kind = previewers.thumbnailer(previewer)
    if not kind then
      return "No preview: unknown thumbnail maker " .. vim.inspect(previewer.action)
    elseif not opts.images then
      return "Image previews are off"
    elseif not image.available() then
      return "Set up image.nvim to see " .. pictures[kind]
    elseif kind ~= "image" and not thumbnail.available(kind) then
      return string.format("Install %s to see %s", thumbnail.tool_name(kind), pictures[kind])
    end
    return nil
  end
  local program = previewers.missing(previewer)
  if program then
    return string.format("Install %s to preview this file", program)
  end
end

---The previewers for `opts` (the user's, then coil's), and what stops each one
---@param opts coil.PreviewOpts
---@return coil.Previewer[]
---@return coil.PreviewerBlocked
local function previewers_for(opts)
  return previewers.all(opts.previewers),
    function(previewer)
      return blocked(previewer, opts)
    end
end

---What the preview says for a file it shows no contents of
---@param kind coil.PreviewKind
---@param info coil.ClassifyInfo
---@param opts coil.PreviewOpts
---@return string
local function message_for(kind, info, opts)
  if info.reason then
    return info.reason
  elseif kind == "none" then
    return info.ext and string.format("No preview for .%s files", info.ext)
      or "No preview for this file"
  elseif kind == "too_large" then
    return string.format("Larger than %s, so the text isn't shown", format_size(opts.max_bytes))
  elseif kind == "special" then
    return string.format("Not a regular file (%s)", info.stat and info.stat.type or "unknown")
  elseif kind == "unreadable" then
    return "Cannot read this file: " .. (info.err or "unknown error")
  elseif kind == "remote" then
    return "No preview: coil can't download files from here"
  elseif kind == "directory" then
    return "No preview for directories"
  end
  return string.format("No preview for %s files", kind)
end

---Draw a picture of an image, video or PDF once the cursor has rested on it. The picture is a
---thumbnail made in the background (see thumbnail.lua): the image itself, a frame of the video,
---the PDF's first page. For images without ImageMagick, image.nvim gets the original, which it
---converts and scales while Neovim waits.
---@param winid integer
---@param gen integer
---@param target coil.PreviewTarget
---@param kind coil.ThumbnailKind
---@param info coil.ClassifyInfo
---@param opts coil.PreviewOpts
local function show_picture(winid, gen, target, kind, info, opts)
  local path, stat = assert(target.path), assert(info.stat)
  -- The picture fills the window below the buffer's only line, which says what is happening
  -- until the picture is drawn: during image_delay_ms, while the thumbnail is made, and while
  -- image.nvim scales an original
  local bufnr = buffer.scratch({ "" })
  buffer.set_status(bufnr, "Loading thumbnail...")
  local use_thumbnail = thumbnail.available(kind)
  place(winid, gen, bufnr)

  local function current()
    return is_latest(winid, gen) and vim.api.nvim_win_get_buf(winid) == bufnr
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
    elseif not use_thumbnail then
      return draw(path)
    end
    -- Made at the size image.nvim will draw it, so it doesn't scale it while Neovim waits
    local fit = image.fitter(winid, 0)
    thumbnail.get(path, stat, function(thumb, err)
      if thumb then
        draw(thumb)
      elseif current() then
        buffer.set_status(bufnr, "No preview: " .. (err or "unknown error"))
      end
    end, fit)
  end, opts.image_delay_ms)
end

---Show the output of a previewer's action: as it is, text highlighted like the file
---@param winid integer
---@param gen integer
---@param target coil.PreviewTarget
---@param kind "text"|"output"
---@param info coil.ClassifyInfo
---@param opts coil.PreviewOpts
local function show_output(winid, gen, target, kind, info, opts)
  local path = assert(target.path)
  local loading = buffer.scratch({ "" })
  buffer.set_status(loading, "Loading...")
  place(winid, gen, loading)
  local cancel = command.run(
    assert(info.previewer),
    path,
    assert(info.stat),
    opts.max_lines,
    function(result)
      if not is_latest(winid, gen) then
        return
      end
      runs[winid] = nil
      local bufnr
      if kind == "output" or #result.lines == 0 then
        bufnr = output.render(result)
      elseif table.concat(result.lines, "\n"):find("\0", 1, true) then
        -- Decoded, but not to text (a tarball through gzip)
        bufnr = buffer.message({ message_for("binary", {}, opts) })
      else
        -- Highlighted as the file without the extension the previewer matched, so `notes.md.gz`
        -- decoded is markdown
        local name = info.ext and path:sub(1, -#info.ext - 2) or path
        bufnr = text.show_lines(name, result.lines)
        output.add_notes(bufnr, output.notes(result))
      end
      place(winid, gen, bufnr)
    end
  )
  if cancel and is_latest(winid, gen) then
    runs[winid] = cancel
  end
end

---Preview a local file
---@param winid integer
---@param gen integer
---@param target coil.PreviewTarget
---@param opts coil.PreviewOpts
local function show_file(winid, gen, target, opts)
  local kind, info = classify.classify(target, opts, previewers_for(opts))
  local previewer = info.previewer
  if info.reason or not previewer then
    -- Nothing to run
  elseif kind == "text" and not previewer.action then
    local bufnr, own_text = text.render(assert(target.path), opts)
    place(winid, gen, bufnr)
    if own_text then
      local cut = vim.api.nvim_buf_line_count(bufnr) >= opts.max_lines
      texts[winid] = { path = assert(target.path), bufnr = bufnr, cut = cut }
    end
    return
  elseif kind == "text" or kind == "output" then
    return show_output(winid, gen, target, kind, info, opts)
  elseif kind == "thumbnail" then
    local thumbnailer = assert(previewers.thumbnailer(previewer))
    return show_picture(winid, gen, target, thumbnailer, info, opts)
  end
  place(winid, gen, buffer.message({ message_for(kind, info, opts) }))
end

---Preview a remote file from a local copy, downloaded once the cursor has rested on it
---@param winid integer
---@param gen integer
---@param target coil.PreviewTarget
---@param opts coil.PreviewOpts
local function show_remote(winid, gen, target, opts)
  if not opts.fetch then
    release_download(winid)
    return place(winid, gen, buffer.message({ message_for("remote", {}, opts) }))
  end
  -- The previewer that would get the file, decided by name. When it shows nothing, or can't
  -- run, downloading the file wouldn't change the message.
  local list, is_blocked = previewers_for(opts)
  local kind, info = classify.walk(list, target.url, target.name, is_blocked, function(p, ext)
    return p.type, { previewer = p, ext = ext }
  end)
  -- The file's own text, decided by its content once downloaded
  local plain = not kind or (kind == "text" and not info.previewer.action)
  local limit = plain and opts.max_bytes or opts.remote_max_bytes
  local msg
  if info.reason or kind == "none" then
    msg = message_for(assert(kind), info, opts)
  elseif target.size and target.size > limit then
    msg = plain and message_for("too_large", {}, opts)
      or string.format("Larger than %s, so it isn't downloaded", format_size(limit))
  end
  if msg then
    release_download(winid)
    return place(winid, gen, buffer.message({ msg }))
  end

  ---@param path string
  local function show_copy(path)
    show_file(
      winid,
      gen,
      { name = target.name, url = target.url, path = path, is_dir = false },
      opts
    )
  end
  local cached = remote.cached(target)
  if cached then
    release_download(winid)
    return show_copy(cached)
  end
  -- The window's previous download keeps going until this one starts, so showing the same file
  -- again (a redraw) doesn't restart it
  place(winid, gen, buffer.message({ "Downloading..." }))
  vim.defer_fn(function()
    if not is_latest(winid, gen) then
      return
    end
    local done = false
    local release = remote.download(target, opts.fetch, function(path, err)
      done = true
      if not is_latest(winid, gen) then
        return
      elseif path then
        return show_copy(path)
      end
      local line = vim.trim(err or ""):match("^[^\n]*")
      place(
        winid,
        gen,
        buffer.message({ "Cannot download: " .. (line ~= "" and line or "unknown error") })
      )
    end)
    release_download(winid)
    if not done then
      downloads[winid] = release
    end
  end, opts.remote_delay_ms)
end

---The kind of preview `target` gets (text, thumbnail, binary, ...), whether or not its previewer
---can run here: what the file is doesn't depend on what is installed
---@param target coil.PreviewTarget
---@return coil.PreviewKind
M.kind = function(target)
  return (
    classify.classify(target, config, previewers.all(config.previewers), function()
      return nil
    end)
  )
end

---Show a preview of `target` in `winid`
---@param winid integer
---@param target coil.PreviewTarget
---@param opts? table Overrides for this call (see coil.PreviewOpts)
M.show = function(winid, target, opts)
  ---@type coil.PreviewOpts
  local o = vim.tbl_extend("force", config, opts or {})
  local gen = next_generation(winid)
  if target.unsaved then
    return place(
      winid,
      gen,
      buffer.message({ "Not saved yet", "Write the oil buffer to create it" })
    )
  end
  if target.is_dir then
    release_download(winid)
    return place(winid, gen, buffer.message({ message_for("directory", {}, o) }))
  elseif not target.path then
    return show_remote(winid, gen, target, o)
  end
  release_download(winid)
  show_file(winid, gen, target, o)
end

---Whether `winid` shows a file's own text, so its lines are the file's lines
---@param winid integer
---@return boolean
M.shows_text = function(winid)
  local text = texts[winid]
  return text ~= nil
    and vim.api.nvim_win_is_valid(winid)
    and vim.api.nvim_win_get_buf(winid) == text.bufnr
end

---Add the rest of the file to `winid`'s text preview, when show() read only the first max_lines
---lines, so all of it can be scrolled. The cursor stays where it is.
---@param winid integer
M.read_all = function(winid)
  local text_preview = texts[winid]
  if text_preview and text_preview.cut and M.shows_text(winid) then
    text.read_rest(text_preview.bufnr, text_preview.path)
    text_preview.cut = false
  end
end

---Stop previewing in `winid` without placing a buffer, because something else will show there:
---drops the image and any download, and keeps pending results from landing
---@param winid integer
M.stop = function(winid)
  release_download(winid)
  next_generation(winid)
end

---Show an empty buffer (or a message) in `winid`
---@param winid integer
---@param lines? string[]
M.clear = function(winid, lines)
  release_download(winid)
  place(winid, next_generation(winid), buffer.message(lines or {}))
end

---How far from the cursor prefetch() should look, in entries (the `prefetch` option)
---@return integer
M.prefetch_distance = function()
  return config.prefetch
end

---Prepare the images, videos and PDFs among `targets` (entries near the cursor, nearest first) in the background,
---so they are ready when the cursor reaches them. Call it after show(): like the image the cursor
---is on, nothing starts until the preview has stayed the same for `image_delay_ms`.
---@param winid integer The window show() last ran in
---@param targets coil.PreviewTarget[]
M.prefetch = function(winid, targets)
  if not (config.images and image.available()) then
    return
  end
  local gen = generations[winid]
  vim.defer_fn(function()
    if generations[winid] ~= gen then
      return
    end
    local files = {}
    local list, is_blocked = previewers_for(config)
    for _, target in ipairs(targets) do
      if target.path and not target.is_dir and not target.unsaved then
        -- Decided by name: a previewer that reads the content (text) stops the search
        local kind, info = classify.walk(list, target.path, target.name, is_blocked, function(p)
          return p.type, { previewer = p }
        end)
        local thumbnailer = kind == "thumbnail"
          and not info.reason
          and previewers.thumbnailer(assert(info.previewer))
        local stat = thumbnailer and thumbnail.available(thumbnailer) and uv.fs_stat(target.path)
        if stat and stat.type == "file" then
          table.insert(files, { path = target.path, stat = stat })
        end
      end
    end
    -- Every picture fills the window from its first line
    thumbnail.prefetch(files, image.estimated_fitter(winid, 0))
  end, config.image_delay_ms)
end

return M
