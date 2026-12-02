local M = {}

---@return string
M.tmpdir = function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  -- Resolve symlinks (e.g. /tmp on macOS) so paths match what oil reports
  return assert((vim.uv or vim.loop).fs_realpath(dir))
end

---@param path string
---@param lines string[]
M.write = function(path, lines)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  vim.fn.writefile(lines, path)
end

---@param path string
---@param data string
M.write_bytes = function(path, data)
  local f = assert(io.open(path, "wb"))
  f:write(data)
  f:close()
end

---@param cond fun(): boolean
---@param ms? integer
---@return boolean
M.wait = function(cond, ms)
  return vim.wait(ms or 3000, cond, 10)
end

---@param opts? table More oil options
M.setup_oil = function(opts)
  require("oil").setup(vim.tbl_deep_extend("force", {
    default_file_explorer = false,
    -- oil.setup() doesn't undo oil.set_sort() or a hidden-files toggle (they change oil's default
    -- view_options in place), so reset them explicitly between tests
    view_options = {
      show_hidden = false,
      sort = { { "type", "asc" }, { "name", "asc" } },
    },
  }, opts or {}))
end

---Open oil on `dir` in the current window and wait for the listing
---@param dir string
---@return integer bufnr
M.open_oil = function(dir)
  require("oil").open(dir)
  local bufnr = vim.api.nvim_get_current_buf()
  assert(M.wait(function()
    return vim.b[bufnr].oil_ready == true
  end))
  return bufnr
end

---Put the cursor of `winid` on the line whose text contains `text`
---@param winid integer
---@param text string
M.cursor_to = function(winid, text)
  local bufnr = vim.api.nvim_win_get_buf(winid)
  for i, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
    if line:find(text, 1, true) then
      vim.api.nvim_win_set_cursor(winid, { i, 0 })
      return
    end
  end
  error(string.format("No line containing %q", text))
end

---Whether `winid` is a coil side pane showing an oil buffer (the parent pane, a directory preview)
---@param winid integer
---@return boolean
local function side_oil_pane(winid)
  local pane = vim.w[winid].coil_pane
  return (pane == "parent" or pane == "preview")
    and vim.bo[vim.api.nvim_win_get_buf(winid)].filetype == "oil"
end

---The lines a window shows. For an oil buffer in a side pane, that's without oil's line IDs and
---without what coil conceals there (every column but icon and name).
---@param winid integer
---@return string[]
M.win_lines = function(winid)
  local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(winid), 0, -1, false)
  if not side_oil_pane(winid) then
    return lines
  end
  ---@type table<integer, integer[][]> lnum -> {col, len}
  local hidden = {}
  for _, match in ipairs(vim.fn.getmatches(winid)) do
    if match.group == "Conceal" then
      for key, pos in pairs(match) do
        if key:match("^pos%d+$") then
          hidden[pos[1]] = hidden[pos[1]] or {}
          table.insert(hidden[pos[1]], { pos[2], pos[3] or 1 })
        end
      end
    end
  end
  return vim.tbl_map(function(i)
    local line = lines[i]
    local ranges = hidden[i] or {}
    -- Cut from the right, so earlier columns stay put
    table.sort(ranges, function(a, b)
      return a[1] > b[1]
    end)
    for _, r in ipairs(ranges) do
      line = line:sub(1, r[1] - 1) .. line:sub(r[1] + r[2])
    end
    return (line:gsub("^/%d+ ", ""):gsub("^%s+", ""))
  end, vim.fn.range(1, #lines))
end

---Wait until a window shows exactly `expected`, then assert it
---@param winid integer
---@param expected string[]
M.wait_lines = function(winid, expected)
  M.wait(function()
    return vim.deep_equal(expected, M.win_lines(winid))
  end)
  assert.same(expected, M.win_lines(winid))
end

---Run :Coil on `dir` and wait for the middle pane's listing
---@param dir string
---@return coil.View
M.open_view = function(dir)
  vim.cmd("Coil " .. dir)
  local view = assert(require("coil.view.state").get())
  local bufnr = vim.api.nvim_win_get_buf(view.panes.current)
  assert(M.wait(function()
    return vim.b[bufnr].oil_ready == true
  end))
  return view
end

---Line numbers (1-based) carrying the parent pane's selection highlight
---@param winid integer
---@return integer[]
M.selected_lines = function(winid)
  -- The cursorline, which the parent pane draws with CoilParentSelected
  if side_oil_pane(winid) and vim.wo[winid].cursorline then
    return { vim.api.nvim_win_get_cursor(winid)[1] }
  end
  return {}
end

---Type keys as the user would, running mappings
---@param keys string
M.press = function(keys)
  vim.api.nvim_feedkeys(vim.keycode(keys), "mx", false)
end

---Start each test in a fresh tab with a single window
M.reset_tab = function()
  vim.cmd.tabnew()
  vim.cmd("silent! tabonly!")
end

---Keep thumbnails in `dir`, made at coil's default size, without a cache size limit unless `opts`
---gives one
---@param dir string
---@param opts? table More of coil.ThumbnailConfig
M.thumbnail_cache = function(dir, opts)
  require("coil.preview.thumbnail_cache").setup(
    vim.tbl_extend("force", { dir = dir, size = { 600, 900 }, max_bytes = false }, opts or {})
  )
end

---What coil's own previewers make thumbnails of `path` with: the first thumbnail previewer for it
---whose programs are installed
---@param path string
---@return coil.Thumbnailer
M.own_thumbnailer = function(path)
  local previewers = require("coil.preview.previewers")
  for _, previewer in ipairs(require("coil.preview.builtin").previewers) do
    if
      previewer.type == "thumbnail"
      and previewer.action
      and previewers.matches(previewer, path, vim.fs.basename(path))
      and not previewers.missing(previewer)
    then
      return assert(require("coil.preview.types.thumbnail").thumbnailer(previewer))
    end
  end
  error("no thumbnail previewer for " .. path)
end

return M
