-- `output` previewers: the output of the previewer's action, shown as it is, read-only.
local action = require("coil.preview.action")
local buffer = require("coil.preview.buffer")
local M = {}

M.action = "required"

---@param slot coil.PreviewSlot
---@param target coil.PreviewTarget
---@param info coil.ClassifyInfo
---@param opts coil.PreviewOpts
M.show = function(slot, target, info, opts)
  action.show(slot, target, info, opts, buffer.scratch)
end

return M
