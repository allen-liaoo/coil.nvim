-- Paths as a tree, for `output` previewers with `tree = true` (the paths in an archive).
local M = {}

---@class (exact) coil.TreeNode
---@field name string
---@field dir boolean
---@field children table<string, coil.TreeNode>
---@field order coil.TreeNode[] Children in the order the paths came

---The lines of a tree of `paths` ("a/b/c.txt", directories may end in "/"), two spaces of indent
---per level and directories ending in "/". Directories that aren't listed themselves are added;
---`.` and leading `/` are dropped. Entries keep the order of `paths`.
---@param paths string[]
---@return string[] lines
---@return integer[] dirs The lines (1-based) that are directories
M.lines = function(paths)
  ---@type coil.TreeNode
  local root = { name = "", dir = true, children = {}, order = {} }
  for _, path in ipairs(paths) do
    local is_dir = path:sub(-1) == "/"
    local parts = vim.tbl_filter(function(part)
      return part ~= "" and part ~= "."
    end, vim.split(path, "/", { plain = true }))
    local node = root
    for i, part in ipairs(parts) do
      local child = node.children[part]
      if not child then
        child = { name = part, dir = false, children = {}, order = {} }
        node.children[part] = child
        table.insert(node.order, child)
      end
      if i < #parts or is_dir then
        child.dir = true
      end
      node = child
    end
  end

  local lines, dirs = {}, {}
  ---@param node coil.TreeNode
  ---@param depth integer
  local function add(node, depth)
    for _, child in ipairs(node.order) do
      table.insert(lines, string.rep("  ", depth) .. child.name .. (child.dir and "/" or ""))
      if child.dir then
        table.insert(dirs, #lines)
      end
      add(child, depth + 1)
    end
  end
  add(root, 0)
  return lines, dirs
end

return M
