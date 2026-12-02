-- What each type of previewer does. A type is a module; everything about it that the rest of the
-- preview asks is one of its fields, so adding a type is adding a module here.

---@class (exact) coil.PreviewerTypeModule
---@field action "required"|"optional"|"unused" Whether its previewers have an action
---@field show fun(slot: coil.PreviewSlot, target: coil.PreviewTarget, info: coil.ClassifyInfo, opts: coil.PreviewOpts): nil|integer Shows the preview; returns the buffer when it is the file's own text, whose lines are the file's
---@field blocked? fun(previewer: coil.Previewer, opts: coil.PreviewOpts): nil|string Why a previewer can't run, besides a missing program
---@field max_bytes? fun(previewer: coil.Previewer, opts: coil.PreviewOpts): nil|integer Larger files get no preview from it (and remote ones aren't downloaded)
---@field accept? fun(previewer: coil.Previewer, head: fun(): nil|string, nil|string): nil|boolean, nil|string Whether it previews a file it matched, from the file's first bytes (false: the next previewer may; nil and an error: the file can't be read)
---@field prefetch? fun(slot: coil.PreviewSlot, files: coil.PrefetchFile[], opts: coil.PreviewOpts) Prepares previews of files near the cursor, in this order

---A local file near the cursor, and the previewer that would show it
---@class (exact) coil.PrefetchFile
---@field path string
---@field previewer coil.Previewer

---@type table<coil.PreviewerType, coil.PreviewerTypeModule>
return {
  text = require("coil.preview.types.text"),
  output = require("coil.preview.types.output"),
  thumbnail = require("coil.preview.types.thumbnail"),
  none = require("coil.preview.types.none"),
}
