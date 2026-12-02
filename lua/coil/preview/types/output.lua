-- `output` previewers: the output of the previewer's action, read-only, as it is or (`tree`) as a
-- tree of the paths it lists.
local action = require("coil.preview.action")
local buffer = require("coil.preview.buffer")
local tree = require("coil.preview.tree")
local M = {}

M.action = "required"

---A preview of `paths` as a tree, directories highlighted
---@param paths string[]
---@return integer bufnr
local function tree_buffer(paths)
  local lines, dirs = tree.lines(paths)
  local bufnr = buffer.scratch(lines)
  for _, lnum in ipairs(dirs) do
    local indent = #lines[lnum]:match("^ *")
    vim.api.nvim_buf_set_extmark(bufnr, buffer.ns, lnum - 1, indent, {
      end_col = #lines[lnum],
      hl_group = "Directory",
    })
  end
  return bufnr
end

---@param slot coil.PreviewSlot
---@param target coil.PreviewTarget
---@param info coil.ClassifyInfo
---@param opts coil.PreviewOpts
M.show = function(slot, target, info, opts)
  if assert(info.previewer).tree then
    return action.show(slot, target, info, opts, tree_buffer, "entries")
  end
  action.show(slot, target, info, opts, buffer.scratch, "lines")
end

return M
