-- What a preview says when it shows no contents: one dimmed line saying why.
local M = {}

---@param size integer
---@return string
M.format_size = function(size)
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

---Why a file of `kind` has no preview
---@param kind coil.PreviewKind
---@param info coil.ClassifyInfo
---@param opts coil.PreviewOpts
---@return string
M.message = function(kind, info, opts)
  if info.reason then
    return info.reason
  elseif kind == "none" then
    return info.ext and string.format("No preview for .%s files", info.ext)
      or "No preview for this file"
  elseif kind == "too_large" then
    return string.format("Larger than %s, so the text isn't shown", M.format_size(opts.max_bytes))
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

return M
