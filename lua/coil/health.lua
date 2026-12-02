-- :checkhealth coil
local uv = vim.uv or vim.loop
local M = {}

local function check_requirements()
  vim.health.start("coil")
  if vim.fn.has("nvim-0.10") == 1 then
    vim.health.ok("Neovim " .. tostring(vim.version()))
  else
    vim.health.error("coil needs Neovim 0.10 or newer")
  end
  if pcall(require, "oil") then
    vim.health.ok("oil.nvim is installed")
  else
    vim.health.error("oil.nvim isn't installed", "Install stevearc/oil.nvim")
  end
end

local function check_thumbnails()
  vim.health.start("coil: thumbnails in previews")
  -- The user's preview options, which default to enabled thumbnails
  local thumbnails = require("coil.config").get().preview.thumbnails or {}
  if thumbnails.enabled == false then
    return vim.health.info("Turned off (preview.thumbnails.enabled = false)")
  end
  if not require("coil.preview.image").available() then
    return vim.health.info(
      "image.nvim isn't installed and set up, so previews of images, videos and PDFs show their "
        .. "details instead"
    )
  end
  vim.health.ok("image.nvim is set up")
end

---What a previewer shows, for which files: "thumbnail previews of .png, .jpg and 3 more"
---@param previewer coil.Previewer
---@return string
local function describe(previewer)
  local files
  if previewer.exts then
    local shown = vim.tbl_map(function(ext)
      return "." .. ext
    end, vim.list_slice(previewer.exts, 1, 3))
    files = table.concat(shown, ", ")
    if #previewer.exts > 3 then
      files = string.format("%s and %d more", files, #previewer.exts - 3)
    end
  elseif previewer.match then
    files = "the files its match function picks"
  else
    files = "any file"
  end
  return string.format("%s previews of %s", previewer.type, files)
end

---Whether another previewer in `list` that can run shows something for every extension
---`previewer` handles
---@param list coil.Previewer[]
---@param previewer coil.Previewer
---@return boolean
local function covered(list, previewer)
  local previewers = require("coil.preview.previewers")
  if not previewer.exts then
    return false
  end
  for _, other in ipairs(list) do
    if
      other ~= previewer
      and other.type ~= "none"
      and other.exts
      and not previewers.missing(other)
    then
      local all = true
      for _, ext in ipairs(previewer.exts) do
        all = all and vim.tbl_contains(other.exts, ext)
      end
      if all then
        return true
      end
    end
  end
  return false
end

local function check_previewers()
  vim.health.start("coil: previewers")
  local previewers = require("coil.preview.previewers")
  -- The user's, then coil's, as the preview tries them
  local list = previewers.all(require("coil.config").get().preview.previewers or {})
  for _, previewer in ipairs(list) do
    local programs = previewers.programs(previewer)
    local missing = previewers.missing(previewer)
    if #programs == 0 then
      -- Nothing to check
    elseif not missing then
      vim.health.ok(string.format("%s, for %s", table.concat(programs, ", "), describe(previewer)))
    elseif covered(list, previewer) then
      vim.health.info(
        string.format(
          "%s isn't installed; another previewer makes %s",
          missing,
          describe(previewer)
        )
      )
    else
      vim.health.warn(
        string.format("%s isn't installed, so there are no %s", missing, describe(previewer))
      )
    end
  end
end

local function check_command()
  vim.health.start("coil: the `coil` command")
  local cli = require("coil.cli")
  local launcher = cli.launcher()
  -- Without bin/, so `coil` comes from Nix packages, which run their own bash
  local nix_build = vim.startswith(launcher, "/nix/store/") and not uv.fs_stat(launcher)
  if not nix_build then
    if vim.fn.executable(launcher) ~= 1 then
      vim.health.error(
        launcher .. " is missing or not executable",
        "Reinstall coil.nvim with a plugin manager that keeps file modes (git clones do)"
      )
    end
    if vim.fn.executable("bash") ~= 1 then
      vim.health.warn("bash isn't on PATH, and `coil` is a bash script")
    end
  end
  ---Advice for a `coil` link in PATH that should be this coil.nvim's
  ---@param link string
  ---@return string
  local function relink(link)
    if nix_build then
      return cli.nix_advice
    end
    local dir = vim.fn.fnamemodify(link, ":h")
    return string.format(
      "Run :CoilInstallCli %s to link it to this coil.nvim",
      vim.fn.fnameescape(dir)
    )
  end
  for _, broken in ipairs(cli.broken_links()) do
    vim.health.warn(
      string.format("%s is a broken link (to %s)", broken[1], broken[2]),
      relink(broken[1])
    )
  end

  local found = vim.fn.exepath("coil")
  if found == "" then
    return vim.health.info(
      "No `coil` on PATH. To use coil as a file manager from a shell, "
        .. (nix_build and cli.nix_advice or "run :CoilInstallCli")
    )
  end
  local real = uv.fs_realpath(found)
  if real == uv.fs_realpath(launcher) then
    vim.health.ok(string.format("`coil` runs this coil.nvim's %s", launcher))
  elseif real and cli.is_launcher(real) then
    -- Another install's (another plugin manager or NVIM_APPNAME), whose launcher may be older.
    -- It still starts the same `nvim`, so it isn't a warning.
    local msg = string.format("`coil` runs another coil.nvim's launcher, %s", real)
    vim.health.info(uv.fs_readlink(found) and msg .. ". " .. relink(found) or msg)
  else
    -- Such as the Nix `coil`, which wraps its own copy
    vim.health.info(string.format("`coil` on PATH is %s, not this coil.nvim's", found))
  end
end

M.check = function()
  check_requirements()
  check_thumbnails()
  check_previewers()
  check_command()
end

return M
