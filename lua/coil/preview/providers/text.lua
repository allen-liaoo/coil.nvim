-- Text files: the first lines in a scratch buffer, highlighted without running FileType autocmds
-- (so no ftplugins or LSP clients attach to a preview).
local buffer = require("coil.preview.buffer")
local M = {}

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
M.show_lines = function(path, lines)
  if #lines == 0 then
    return buffer.message({ "(empty file)" })
  end
  local bufnr = buffer.scratch(lines)
  highlight(bufnr, path, lines)
  return bufnr
end

---@param path string
---@param opts coil.PreviewOpts
---@return integer bufnr
---@return boolean own_text The buffer has the file's lines (not a message)
M.render = function(path, opts)
  local ok, lines = pcall(vim.fn.readfile, path, "", opts.max_lines)
  if not ok then
    return buffer.message({ "Cannot read file: " .. tostring(lines) }), false
  end
  return M.show_lines(path, lines), #lines > 0
end

---Add the lines of the file at `path` past those its preview `bufnr` has (render() reads at most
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
