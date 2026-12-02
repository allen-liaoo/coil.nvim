local h = require("tests.helpers")
local preview = require("coil.preview")

describe("preview.show", function()
  local dir, win

  before_each(function()
    h.reset_tab()
    preview.setup()
    dir = h.tmpdir()
    win = vim.api.nvim_get_current_win()
  end)

  ---@param name string
  ---@return coil.PreviewTarget
  local function target(name)
    local path = dir .. "/" .. name
    return { name = name, url = path, path = path, is_dir = false }
  end

  it("shows text in a read-only scratch buffer without setting filetype", function()
    h.write(dir .. "/a.lua", { "local x = 1", "return x" })
    preview.show(win, target("a.lua"))
    local bufnr = vim.api.nvim_win_get_buf(win)
    assert.same({ "local x = 1", "return x" }, h.win_lines(win))
    assert.is_false(vim.bo[bufnr].modifiable)
    assert.equals("nofile", vim.bo[bufnr].buftype)
    assert.equals("", vim.bo[bufnr].filetype)
  end)

  it("says when a text file is empty", function()
    h.write_bytes(dir .. "/empty.txt", "")
    preview.show(win, target("empty.txt"))
    assert.same({ "(empty file)" }, h.win_lines(win))
    -- A file with one empty line isn't empty
    h.write(dir .. "/blank.txt", { "" })
    preview.show(win, target("blank.txt"))
    assert.same({ "" }, h.win_lines(win))
  end)

  it("reads at most max_lines lines", function()
    h.write(dir .. "/long.txt", { "1", "2", "3", "4", "5" })
    preview.show(win, target("long.txt"), { max_lines = 2 })
    assert.same({ "1", "2" }, h.win_lines(win))
  end)

  it("says why files without text or a picture have no preview", function()
    h.write_bytes(dir .. "/blob.dat", "ab\0cd")
    h.write(dir .. "/song.mp3", { "" })
    h.write(dir .. "/big.txt", { "too big" })
    vim.fn.system({ "mkfifo", dir .. "/pipe" })
    local cases = {
      { target("blob.dat"), "No preview for binary files" },
      { target("song.mp3"), "No preview for .mp3 files" },
      { target("big.txt"), "Larger than 4, so the text isn't shown", { max_bytes = 4 } },
      { target("pipe"), "Not a regular file (fifo)" },
      { target("missing.txt"), "^Cannot read this file: " },
      {
        { name = "r.txt", url = "oil-ssh://host/r.txt", is_dir = false },
        "No preview: coil can't download files from here",
      },
    }
    for _, case in ipairs(cases) do
      preview.show(win, case[1], case[3])
      local lines = h.win_lines(win)
      assert.equals(1, #lines, case[2])
      local pattern = case[2]:sub(1, 1) == "^" and case[2] or "^" .. vim.pesc(case[2]) .. "$"
      assert.truthy(lines[1]:find(pattern), lines[1])
      -- Dimmed
      local bufnr = vim.api.nvim_win_get_buf(win)
      local ns = vim.api.nvim_get_namespaces()["coil_preview"]
      local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
      assert.equals("Comment", marks[1] and marks[1][4].line_hl_group)
    end
  end)

  describe("with previewers", function()
    before_each(function()
      require("coil.preview.action").clear_cache()
    end)

    it("shows an action's output as it is", function()
      h.write(dir .. "/a.zip", { "" })
      local opts = {
        previewers = { { type = "output", exts = { "zip" }, action = { "printf", "x\\ny\\n" } } },
      }
      preview.show(win, target("a.zip"), opts)
      h.wait_lines(win, { "x", "y" })
      local bufnr = vim.api.nvim_win_get_buf(win)
      assert.is_false(vim.bo[bufnr].modifiable)
      assert.is_true(vim.b[bufnr].coil_preview)

      -- Cut short at max_lines, with a note
      opts.max_lines = 1
      preview.show(win, target("a.zip"), opts)
      h.wait_lines(win, { "x", "(only the first 1 lines)" })
    end)

    it("shows paths as a tree with `tree`", function()
      h.write(dir .. "/a.xyz", { "" })
      local opts = {
        previewers = {
          {
            type = "output",
            exts = { "xyz" },
            action = { "printf", "src/sub/f.txt\\nsrc/g.txt\\n" },
            tree = true,
          },
        },
      }
      preview.show(win, target("a.xyz"), opts)
      h.wait_lines(win, { "src/", "  sub/", "    f.txt", "  g.txt" })
      local bufnr = vim.api.nvim_win_get_buf(win)
      local ns = vim.api.nvim_get_namespaces()["coil_preview"]
      local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
      assert.same({ 0, 0, "Directory" }, { marks[1][2], marks[1][3], marks[1][4].hl_group })
      assert.same({ 1, 2, "Directory" }, { marks[2][2], marks[2][3], marks[2][4].hl_group })

      opts.max_lines = 1
      preview.show(win, target("a.xyz"), opts)
      h.wait_lines(win, { "src/", "  sub/", "    f.txt", "(only the first 1 entries)" })
    end)

    it("lists archives with coil's previewers", function()
      vim.fn.mkdir(dir .. "/src/sub", "p")
      h.write(dir .. "/src/sub/f.txt", { "f" })
      h.write(dir .. "/src/g.txt", { "g" })
      for _, name in ipairs({ "src.tar.gz", "src.zip" }) do
        -- bsdtar picks the format from the name
        local files = { "src/sub/f.txt", "src/g.txt" }
        vim.fn.system(
          vim.list_extend({ "bsdtar", "-a", "-cf", dir .. "/" .. name, "-C", dir }, files)
        )
        assert.equals(0, vim.v.shell_error)
        preview.show(win, target(name))
        h.wait_lines(win, { "src/", "  sub/", "    f.txt", "  g.txt" })
      end
    end)

    it("says why an action failed", function()
      h.write(dir .. "/bad.zip", { "" })
      local opts = {
        previewers = {
          {
            type = "output",
            exts = { "zip" },
            action = { "sh", "-c", "echo broken >&2; exit 1" },
          },
        },
      }
      preview.show(win, target("bad.zip"), opts)
      h.wait_lines(win, { "No preview: broken" })
    end)

    it("shows decoded text highlighted as the file it holds", function()
      h.write(dir .. "/notes.lua.rev", { "1 = x local" })
      local opts = {
        previewers = {
          {
            type = "text",
            exts = { "rev" },
            action = function(src, cb)
              local line = vim.fn.readfile(src)[1]
              cb({ table.concat(vim.fn.reverse(vim.split(line, " ")), " ") })
            end,
          },
        },
      }
      preview.show(win, target("notes.lua.rev"), opts)
      h.wait_lines(win, { "local x = 1" })
      local bufnr = vim.api.nvim_win_get_buf(win)
      assert.is_true(
        vim.treesitter.highlighter.active[bufnr] ~= nil or vim.bo[bufnr].syntax == "lua"
      )
      -- Not the file's own text, so its lines aren't the file's
      assert.is_false(preview.shows_text(win))
    end)

    it("decompresses single compressed files with coil's previewers", function()
      vim.fn.system({ "sh", "-c", "printf 'one\\ntwo\\n' | gzip > '" .. dir .. "/notes.txt.gz'" })
      assert.equals(0, vim.v.shell_error)
      preview.show(win, target("notes.txt.gz"))
      h.wait_lines(win, { "one", "two" })
    end)

    it("says so when an action's output isn't text", function()
      h.write(dir .. "/a.xyz", { "" })
      local opts = {
        previewers = { { type = "output", exts = { "xyz" }, action = { "printf", "a\\0b" } } },
      }
      preview.show(win, target("a.xyz"), opts)
      h.wait_lines(win, { "No preview for binary files" })
    end)

    it("says so when decoded text is binary", function()
      h.write(dir .. "/a.tar.gz", { "" })
      local opts = {
        previewers = {
          {
            type = "text",
            exts = { "gz" },
            action = function(_, cb)
              cb({ "ustar\0\0" })
            end,
          },
        },
      }
      preview.show(win, target("a.tar.gz"), opts)
      h.wait_lines(win, { "No preview for binary files" })
    end)

    it("turns off coil's previewers with none", function()
      h.write(dir .. "/a.lua", { "x" })
      preview.show(win, target("a.lua"), { previewers = { { type = "none", exts = { "lua" } } } })
      assert.same({ "No preview for .lua files" }, h.win_lines(win))
    end)

    it("says what to install when a previewer's program is missing", function()
      h.write(dir .. "/a.xyz", { "" })
      local opts = {
        previewers = {
          { type = "output", exts = { "xyz" }, action = { "no-such-lister", "{src}" } },
        },
      }
      preview.show(win, target("a.xyz"), opts)
      assert.same({ "Install no-such-lister to preview this file" }, h.win_lines(win))
      opts.previewers[1].requires = { "sh", "also-missing" }
      preview.show(win, target("a.xyz"), opts)
      assert.same({ "Install also-missing to preview this file" }, h.win_lines(win))
    end)

    it("drops a previewer's output once another file is shown", function()
      h.write(dir .. "/slow.zip", { "" })
      h.write(dir .. "/a.txt", { "a" })
      local opts = {
        previewers = {
          { type = "output", exts = { "zip" }, action = { "sh", "-c", "sleep 0.2; echo late" } },
        },
      }
      preview.show(win, target("slow.zip"), opts)
      preview.show(win, target("a.txt"))
      assert.is_false(h.wait(function()
        return h.win_lines(win)[1] == "late"
      end, 500))
      assert.same({ "a" }, h.win_lines(win))
    end)
  end)

  it("wipes the previous preview buffer", function()
    h.write(dir .. "/a.txt", { "a" })
    h.write(dir .. "/b.txt", { "b" })
    preview.show(win, target("a.txt"))
    local first = vim.api.nvim_win_get_buf(win)
    preview.show(win, target("b.txt"))
    assert.is_false(vim.api.nvim_buf_is_valid(first))
  end)

  it("works in windows with winfixbuf set", function()
    h.write(dir .. "/a.txt", { "a" })
    vim.api.nvim_set_option_value("winfixbuf", true, { scope = "local", win = win })
    preview.show(win, target("a.txt"))
    assert.same({ "a" }, h.win_lines(win))
    assert.is_true(vim.wo[win].winfixbuf)
  end)

  it("leaves directories to the caller", function()
    vim.fn.mkdir(dir .. "/sub")
    preview.show(win, { name = "sub", url = dir .. "/sub/", path = dir .. "/sub", is_dir = true })
    assert.same({ "No preview for directories" }, h.win_lines(win))
  end)

  it("explains entries that are not saved yet", function()
    preview.show(win, { name = "new", url = "oil:///new", is_dir = false, unsaved = true })
    assert.equals("Not saved yet", h.win_lines(win)[1])
  end)
end)
