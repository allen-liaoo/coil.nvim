-- `text` previewers: the first lines of a text file in a scratch buffer, or the text the
-- previewer's action decodes, highlighted without running FileType autocmds (so no ftplugins or
-- LSP clients attach to a preview).
local action = require("coil.preview.action")
local buffer = require("coil.preview.buffer")
local messages = require("coil.preview.messages")
local M = {}

M.action = "optional"

---The file's own text (no action) is only shown for files up to `max_bytes`
---@param previewer coil.Previewer
---@param opts coil.PreviewOpts
---@return nil|integer
M.max_bytes = function(previewer, opts)
  if not previewer.action then
    return opts.max_bytes
  end
end

---The file's own text (no action) is only shown when the file is text: a NUL byte means it isn't
---@param previewer coil.Previewer
---@param head fun(): nil|string, nil|string The file's first bytes, or an error
---@return nil|boolean
---@return nil|string err
M.accept = function(previewer, head)
  if previewer.action then
    return true
  end
  local data, err = head()
  if not data then
    return nil, err
  end
  return not data:find("\0", 1, true)
end

---@param bufnr integer
---@param path string
---@param lines string[]
local function highlight(bufnr, path, lines)
  local ft = vim.filetype.match({ filename = path, contents = lines })
  if not ft or ft == "" then
    return
  end
  local lang = vim.treesitter.language.get_lang(ft)
  if not lang or not pcall(vim.treesitter.start, bufnr, lang) then
    vim.bo[bufnr].syntax = ft
  end
end

---A preview of `lines`, highlighted as the file at `path` would be
---@param path string
---@param lines string[]
---@return integer bufnr
local function show_lines(path, lines)
  if #lines == 0 then
    return buffer.message({ "(empty file)" })
  end
  local bufnr = buffer.scratch(lines)
  highlight(bufnr, path, lines)
  return bufnr
end

---@param slot coil.PreviewSlot
---@param target coil.PreviewTarget
---@param info coil.ClassifyInfo
---@param opts coil.PreviewOpts
---@return nil|integer bufnr The preview, when it is the file's own text (see read_rest)
M.show = function(slot, target, info, opts)
  local path = assert(target.path)
  if assert(info.previewer).action then
    return action.show(slot, target, info, opts, function(lines)
      if table.concat(lines, "\n"):find("\0", 1, true) then
        -- Decoded, but not to text (a tarball through gzip)
        return buffer.message({ messages.message("binary", {}, opts) })
      end
      -- Highlighted as the file without the extension the previewer matched, so `notes.md.gz`
      -- decoded is markdown
      return show_lines(info.ext and path:sub(1, -#info.ext - 2) or path, lines)
    end, "lines")
  end
  local ok, lines = pcall(vim.fn.readfile, path, "", opts.max_lines)
  if not ok then
    return slot.place(buffer.message({ "Cannot read file: " .. tostring(lines) }))
  end
  local bufnr = show_lines(path, lines)
  slot.place(bufnr)
  return bufnr
end

---Add the lines of the file at `path` past those its preview `bufnr` has (show() reads at most
---max_lines). Lines are only added, so windows keep their cursor.
---@param bufnr integer
---@param path string
M.read_rest = function(bufnr, path)
  local ok, lines = pcall(vim.fn.readfile, path)
  local have = vim.api.nvim_buf_line_count(bufnr)
  if not ok or #lines <= have then
    return
  end
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, have, -1, false, vim.list_slice(lines, have + 1))
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].modified = false
end

return M
