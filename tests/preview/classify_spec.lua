local builtin = require("coil.preview.builtin")
local classify = require("coil.preview.classify")
local h = require("tests.helpers")
local previewers = require("coil.preview.previewers")

local opts = { max_bytes = 100, sniff_bytes = 8192 }

describe("preview.classify", function()
  local dir

  before_each(function()
    dir = h.tmpdir()
  end)

  ---@param name string
  ---@return coil.PreviewTarget
  local function target(name)
    local path = dir .. "/" .. name
    return { name = name, url = path, path = path, is_dir = false }
  end

  ---Classify `name` with the user's previewers `user`, nothing blocked unless `blocked` says so
  ---@param name string
  ---@param user? coil.Previewer[]
  ---@param blocked? coil.PreviewerBlocked
  ---@return coil.PreviewKind
  ---@return coil.ClassifyInfo
  local function classify_name(name, user, blocked)
    return classify.classify(target(name), opts, previewers.all(user or {}), blocked or function()
      return nil
    end)
  end

  it("detects text", function()
    h.write(dir .. "/a.lua", { "print(1)" })
    local kind, info = classify_name("a.lua")
    assert.equals("text", kind)
    assert.equals(builtin.previewers[#builtin.previewers], info.previewer)
  end)

  it("detects binary content by NUL bytes", function()
    h.write_bytes(dir .. "/blob.dat", "ab\0cd")
    assert.equals("binary", (classify_name("blob.dat")))
  end)

  it("skips text preview for large files", function()
    h.write(dir .. "/big.txt", { string.rep("x", 200) })
    local kind, info = classify_name("big.txt")
    assert.equals("too_large", kind)
    assert.equals(201, info.stat.size)
  end)

  it("matches coil's previewers by extension, case-insensitively", function()
    for name, want in pairs({
      ["pic.PNG"] = { "thumbnail", "png" },
      ["clip.mp4"] = { "thumbnail", "mp4" },
      ["paper.pdf"] = { "thumbnail", "pdf" },
      ["song.flac"] = { "none", "flac" },
      ["src.tar.gz"] = { "output", "tar.gz" },
      ["disk.ISO"] = { "output", "iso" },
      ["notes.txt.gz"] = { "output", "gz" },
    }) do
      h.write(dir .. "/" .. name, { "x" })
      local kind, info = classify_name(name)
      assert.same(want, { kind, info.ext }, name)
    end
  end)

  it("tries the user's previewers first", function()
    h.write(dir .. "/a.tar.gz", { "x" })
    h.write(dir .. "/song.mp3", { "x" })
    h.write(dir .. "/notes.txt", { "x" })
    local user = {
      { type = "output", exts = { "tar.gz" }, action = { "tar", "-tf", "{src}" } },
      { type = "none", exts = { "TXT" } },
      { type = "text", exts = { "mp3" }, action = { "mediainfo", "{src}" } },
    }
    local kind, info = classify_name("a.tar.gz", user)
    assert.same({ "output", "tar.gz", user[1] }, { kind, info.ext, info.previewer })
    kind, info = classify_name("notes.txt", user)
    assert.same({ "none", "TXT" }, { kind, info.ext })
    -- With an action, the content isn't read
    kind, info = classify_name("song.mp3", user)
    assert.same({ "text", user[3] }, { kind, info.previewer })
  end)

  it("matches with a function too", function()
    h.write(dir .. "/Makefile", { "all:" })
    h.write(dir .. "/Makefile.bak", { "all:" })
    local user = {
      {
        type = "output",
        action = { "make", "-pn" },
        match = function(_, name)
          return name == "Makefile"
        end,
      },
      {
        type = "none",
        exts = { "bak" },
        match = function()
          return false
        end,
      },
    }
    assert.equals("output", (classify_name("Makefile", user)))
    -- Both exts and match must agree
    assert.equals("text", (classify_name("Makefile.bak", user)))
  end)

  it("moves on from previewers that can't run, and says why when none can", function()
    h.write(dir .. "/song.mp3", { "x" })
    h.write(dir .. "/doc.pdf", { "%PDF-1.4" })
    local user = {
      { type = "text", exts = { "mp3" }, action = { "lister-a", "{src}" } },
      { type = "text", exts = { "mp3" }, action = { "lister-b", "{src}" } },
    }
    ---@param missing string[]
    local function without(missing)
      return function(p)
        local program = previewers.programs(p)[1] or p.action
        if vim.tbl_contains(missing, program) then
          return "Install " .. program
        end
      end
    end
    local kind, info = classify_name("song.mp3", user, without({ "lister-a" }))
    assert.same({ "text", user[2] }, { kind, info.previewer })
    kind, info = classify_name("song.mp3", user, without({ "lister-a", "lister-b" }))
    -- Rather than coil's own `none` for mp3, which comes after them: what to install
    assert.same({ "text", "Install lister-a" }, { kind, info.reason })

    -- The text previewer is for any file, so a PDF's text isn't shown instead of its picture
    kind, info = classify_name("doc.pdf", {}, without({ "pdftoppm" }))
    assert.same({ "thumbnail", "Install pdftoppm" }, { kind, info.reason })
  end)

  it("reports missing files as unreadable", function()
    local kind, info = classify_name("missing.txt")
    assert.equals("unreadable", kind)
    assert.truthy(info.err:match("ENOENT"))
  end)

  it("detects directories", function()
    vim.fn.mkdir(dir .. "/sub")
    assert.equals("directory", (classify_name("sub")))
  end)

  it("treats targets without a local path as remote", function()
    local kind = classify.classify(
      { name = "x", url = "oil-ssh://host/x", is_dir = false },
      opts,
      previewers.all({}),
      function() end
    )
    assert.equals("remote", kind)
  end)
end)
