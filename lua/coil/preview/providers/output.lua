-- A previewer's output shown as it is (`output` previewers), read-only.
local buffer = require("coil.preview.buffer")
local M = {}

---Notes after the output: cut short, or stopped by an error
---@param output coil.CommandOutput
---@return string[]
M.notes = function(output)
  local notes = {}
  if output.more then
    table.insert(notes, string.format("(only the first %d lines)", #output.lines))
  end
  if output.err then
    table.insert(notes, "Stopped by an error: " .. output.err)
  end
  return notes
end

---Add `notes` to the end of the preview `bufnr`, dimmed
---@param bufnr integer
---@param notes string[]
M.add_notes = function(bufnr, notes)
  if #notes == 0 then
    return
  end
  local first = vim.api.nvim_buf_line_count(bufnr)
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, first, first, false, notes)
  vim.bo[bufnr].modifiable = false
  vim.bo[bufnr].modified = false
  for i = first, first + #notes - 1 do
    vim.api.nvim_buf_set_extmark(bufnr, buffer.ns, i, 0, { line_hl_group = "Comment" })
  end
end

---A preview buffer of `output`, or a message when it has no lines
---@param output coil.CommandOutput
---@return integer bufnr
M.render = function(output)
  if #output.lines == 0 then
    return buffer.message({
      output.err and ("No preview: " .. output.err) or "(no output)",
    })
  end
  local bufnr = buffer.scratch(output.lines)
  M.add_notes(bufnr, M.notes(output))
  return bufnr
end

return M
