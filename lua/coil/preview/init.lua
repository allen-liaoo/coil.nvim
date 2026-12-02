-- File preview: show a file in any window. Directories are the caller's (the column view shows
-- them as oil buffers). Knows nothing about oil or coil's panes; downloading remote files is
-- injected via `fetch`.
local buffer = require("coil.preview.buffer")
local classify = require("coil.preview.classify")
local image = require("coil.preview.image")
local messages = require("coil.preview.messages")
local previewers = require("coil.preview.previewers")
local remote = require("coil.preview.remote")
local thumbnail_cache = require("coil.preview.thumbnail_cache")
local types = require("coil.preview.types")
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
---@field thumbnails coil.PreviewThumbnailOpts
---@field fetch? coil.Fetch Downloads remote targets (those without a local path)
---@field remote coil.PreviewRemoteOpts

---Thumbnail previews: pictures drawn by image.nvim
---@class (exact) coil.PreviewThumbnailOpts
---@field enabled boolean Draw them, when image.nvim is installed and set up
---@field delay_ms integer Wait this long after a thumbnail preview is shown before working on the thumbnail
---@field size integer[] Thumbnails fit {width, height} pixels (setup only)
---@field prefetch integer prefetch() prepares thumbnails up to this many entries from the cursor (0 for none)
---@field cache_mb number|false Size limit of the thumbnail cache in MiB (setup only; false for none)

---Previews of remote files, from downloaded copies
---@class (exact) coil.PreviewRemoteOpts
---@field delay_ms integer Wait this long after a remote file's preview is shown before downloading it
---@field max_bytes integer Remote files shown as a picture or a program's output larger than this aren't downloaded (other remote files: max_bytes)
---@field cache_mb number|false Size limit of the downloaded copies in MiB (setup only; false for none)

---@type coil.PreviewOpts
local defaults = {
  max_bytes = 2 * 1024 * 1024,
  max_lines = 1000,
  previewers = {},
  sniff_bytes = 8192,
  thumbnails = {
    enabled = true,
    delay_ms = 100,
    size = { 600, 900 },
    prefetch = 2,
    cache_mb = 200,
  },
  fetch = nil,
  remote = {
    delay_ms = 200,
    max_bytes = 20 * 1024 * 1024,
    cache_mb = 100,
  },
}

---The preview's options and their defaults, for checking option names
---@return coil.PreviewOpts
M.defaults = function()
  return vim.deepcopy(defaults)
end

---`opts` over `base`: the option groups (thumbnails, remote) merge option by option, and a
---`previewers` list replaces the base's instead of merging into it entry by entry
---@param base coil.PreviewOpts
---@param opts? table
---@return coil.PreviewOpts
local function merged(base, opts)
  local ret = vim.tbl_deep_extend("force", vim.deepcopy(base), opts or {})
  ret.previewers = opts and opts.previewers or base.previewers
  return ret
end

---@type coil.PreviewOpts
local config = vim.deepcopy(defaults)

---@param opts? table
M.setup = function(opts)
  config = merged(defaults, opts)
  local cache_mb = config.thumbnails.cache_mb
  thumbnail_cache.setup({
    size = config.thumbnails.size,
    max_bytes = cache_mb and cache_mb * 1024 * 1024,
  })
  local remote_mb = config.remote.cache_mb
  remote.setup({ max_bytes = remote_mb and remote_mb * 1024 * 1024 })
end

-- The thumbnail cache and remote copies get their options from here, so they start with the
-- defaults too
M.setup()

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

---Where a type of previewer shows one preview: a window, until the next show() there
---@class (exact) coil.PreviewSlot
---@field winid integer
---@field place fun(bufnr: integer) Show `bufnr` in the window, unless a newer preview has come
---@field current fun(): boolean Whether this is still the window's newest preview
---@field on_stop fun(stop: fun()) Call `stop` once the window moves on (stops work in progress)

---@param winid integer
---@param gen integer
---@return coil.PreviewSlot
local function slot_for(winid, gen)
  return {
    winid = winid,
    place = function(bufnr)
      place(winid, gen, bufnr)
    end,
    current = function()
      return is_latest(winid, gen)
    end,
    on_stop = function(stop)
      if is_latest(winid, gen) then
        runs[winid] = stop
      else
        stop()
      end
    end,
  }
end

---Why `previewer` can't run now (what to install or set up), or nil when it can
---@param previewer coil.Previewer
---@param opts coil.PreviewOpts
---@return nil|string
local function blocked(previewer, opts)
  local previewer_type = types[previewer.type]
  local reason = previewer_type.blocked and previewer_type.blocked(previewer, opts)
  if reason then
    return reason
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

---Preview a local file
---@param winid integer
---@param gen integer
---@param target coil.PreviewTarget
---@param opts coil.PreviewOpts
local function show_file(winid, gen, target, opts)
  local kind, info = classify.classify(target, opts, previewers_for(opts))
  local shows = not info.reason and info.previewer and types[kind]
  if not shows then
    return place(winid, gen, buffer.message({ messages.message(kind, info, opts) }))
  end
  local own_text = shows.show(slot_for(winid, gen), target, info, opts)
  if own_text then
    local cut = vim.api.nvim_buf_line_count(own_text) >= opts.max_lines
    texts[winid] = { path = assert(target.path), bufnr = own_text, cut = cut }
  end
end

---Preview a remote file from a local copy, downloaded once the cursor has rested on it
---@param winid integer
---@param gen integer
---@param target coil.PreviewTarget
---@param opts coil.PreviewOpts
local function show_remote(winid, gen, target, opts)
  if not opts.fetch then
    release_download(winid)
    return place(winid, gen, buffer.message({ messages.message("remote", {}, opts) }))
  end
  -- The previewer that would get the file, decided by name. When it shows nothing, or can't
  -- run, downloading the file wouldn't change the message.
  local list, is_blocked = previewers_for(opts)
  local kind, info = classify.by_name(list, target.url, target.name, is_blocked)
  -- A type's own limit (the file's text: max_bytes) instead of remote.max_bytes
  local previewer_type = kind and types[kind]
  local own_limit = previewer_type
    and previewer_type.max_bytes
    and previewer_type.max_bytes(assert(info.previewer), opts)
  local limit = own_limit or opts.remote.max_bytes
  local msg
  if info.reason or kind == "none" then
    msg = messages.message(assert(kind), info, opts)
  elseif target.size and target.size > limit then
    msg = own_limit and messages.message("too_large", {}, opts)
      or string.format("Larger than %s, so it isn't downloaded", messages.format_size(limit))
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
  end, opts.remote.delay_ms)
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
  local o = merged(config, opts)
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
    return place(winid, gen, buffer.message({ messages.message("directory", {}, o) }))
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
    types.text.read_rest(text_preview.bufnr, text_preview.path)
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

---How far from the cursor prefetch() should look, in entries (the `thumbnails.prefetch` option)
---@return integer
M.prefetch_distance = function()
  return config.thumbnails.prefetch
end

---Prepare previews of the local files among `targets` (entries near the cursor, nearest first) in
---the background, so they are ready when the cursor reaches them: the types of previewer that
---can (thumbnails) do, for the files their previewers would show. Call it after show(); a later
---show() in `winid` stops what hasn't started.
---@param winid integer The window show() last ran in
---@param targets coil.PreviewTarget[]
M.prefetch = function(winid, targets)
  local list, is_blocked = previewers_for(config)
  ---@type table<coil.PreviewerType, coil.PrefetchFile[]>
  local by_type = {}
  for _, target in ipairs(targets) do
    if target.path and not target.is_dir and not target.unsaved then
      local kind, info = classify.by_name(list, target.path, target.name, is_blocked)
      if kind and not info.reason and types[kind].prefetch then
        by_type[kind] = by_type[kind] or {}
        table.insert(by_type[kind], { path = target.path, previewer = assert(info.previewer) })
      end
    end
  end
  local slot = slot_for(winid, generations[winid])
  for kind, files in pairs(by_type) do
    types[kind].prefetch(slot, files, config)
  end
end

return M
