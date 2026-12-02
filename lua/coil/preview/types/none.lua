-- `none` previewers: no preview, only a line saying so.
local buffer = require("coil.preview.buffer")
local messages = require("coil.preview.messages")
local M = {}

M.action = "unused"

---@param slot coil.PreviewSlot
---@param info coil.ClassifyInfo
---@param opts coil.PreviewOpts
M.show = function(slot, _, info, opts)
  slot.place(buffer.message({ messages.message("none", info, opts) }))
end

return M
