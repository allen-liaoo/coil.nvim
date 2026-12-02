local action = require("coil.preview.action")
local h = require("tests.helpers")
local previewers = require("coil.preview.previewers")
local uv = vim.uv or vim.loop

describe("previewer actions", function()
  local dir, file, stat

  before_each(function()
    action.clear_cache()
    dir = h.tmpdir()
    file = dir .. "/a.zip"
    h.write(file, { "" })
    stat = assert(uv.fs_stat(file))
  end)

  ---Run `previewer`'s action and wait for its output
  ---@param previewer table
  ---@param max? integer
  ---@return coil.ActionOutput
  local function run(previewer, max)
    previewer.type = previewer.type or "output"
    local result
    action.run(previewer, file, stat, max or 100, function(output)
      result = output
    end)
    h.wait(function()
      return result ~= nil
    end)
    return assert(result)
  end

  it("collects a command's lines", function()
    local output = run({ action = { "printf", "a/\\na/b.txt\\nc" } })
    assert.same({ "a/", "a/b.txt", "c" }, output.lines)
    assert.is_false(output.more)
    assert.is_nil(output.err)
  end)

  it("passes the file's path as {src}", function()
    assert.same({ file }, run({ action = { "echo", "{src}" } }).lines)
  end)

  it("stops the command after max lines", function()
    local start = uv.hrtime()
    local output = run({ action = { "seq", "1", "1000000000" } }, 3)
    assert.same({ "1", "2", "3" }, output.lines)
    assert.is_true(output.more)
    assert.is_nil(output.err)
    assert.is_true((uv.hrtime() - start) / 1e6 < 2000)
  end)

  it("stops the command after 4 MiB, however few lines it printed", function()
    local output = run({ action = { "sh", "-c", "head -c 100000000 /dev/zero | tr '\\0' x" } })
    assert.equals(1, #output.lines)
    assert.is_true(#output.lines[1] >= 4 * 1024 * 1024)
    assert.is_true(#output.lines[1] < 5 * 1024 * 1024)
    assert.is_true(output.more)
  end)

  it("shows what parse makes of each line", function()
    local output = run({
      action = { "printf", "header\\n= a\\n= b c\\n" },
      parse = function(line)
        return line:match("^= (.*)")
      end,
    })
    assert.same({ "a", "b c" }, output.lines)
  end)

  it("reports the command's error with what it printed", function()
    local output = run({ action = { "sh", "-c", "echo a; echo oops >&2; exit 2" } })
    assert.same({ "a" }, output.lines)
    assert.equals("oops", output.err)
  end)

  it("reports a command that can't start", function()
    local output = run({ action = { "no-such-program-here" } })
    assert.same({}, output.lines)
    assert.truthy(output.err)
  end)

  it("calls Lua actions, keeping at most max lines", function()
    local output = run({
      action = function(src, cb)
        cb({ src, "2", "3" })
      end,
    }, 2)
    assert.same({ file, "2" }, output.lines)
    assert.is_true(output.more)
    output = run({
      action = function(_, cb)
        cb(nil, "no luck")
      end,
    })
    assert.same({ {}, "no luck" }, { output.lines, output.err })
    output = run({
      action = function()
        error("boom", 0)
      end,
    })
    assert.equals("boom", output.err)
  end)

  it("keeps outputs until the file changes", function()
    local previewer = { type = "output", action = { "echo", "x" } }
    run(previewer)
    local now
    assert.is_nil(action.run(previewer, file, stat, 100, function(output)
      now = output
    end))
    assert.same({ "x" }, now.lines)

    h.write(file, { "changed" })
    stat = assert(uv.fs_stat(file))
    local later = false
    assert.is_function(action.run(previewer, file, stat, 100, function()
      later = true
    end))
    assert.is_false(later)
  end)

  it("calls back nothing once cancelled", function()
    local called = false
    local cancel = action.run(
      { type = "output", action = { "echo", "x" } },
      file,
      stat,
      100,
      function()
        called = true
      end
    )
    assert(cancel)()
    assert.is_false(h.wait(function()
      return called
    end, 200))
  end)
end)

describe("previewers", function()
  it("match extensions, compound ones too, never as the whole name", function()
    local p = { type = "none", exts = { "tar.gz", "ZIP" } }
    assert.equals("tar.gz", previewers.matches(p, "/x/A.TAR.GZ", "A.TAR.GZ"))
    assert.equals("ZIP", previewers.matches(p, "/x/a.zip", "a.zip"))
    assert.is_nil(previewers.matches(p, "/x/tar.gz", "tar.gz"))
    assert.is_nil(previewers.matches(p, "/x/a.gz", "a.gz"))
    assert.is_true(previewers.matches({ type = "text" }, "/x/a", "a"))
  end)

  it("need a command's program unless they say otherwise", function()
    assert.same(
      { "bsdtar" },
      previewers.programs({ type = "output", action = { "bsdtar", "-tf" } })
    )
    assert.same(
      { "a", "b" },
      previewers.programs({ type = "output", action = { "x" }, requires = { "a", "b" } })
    )
    assert.same({}, previewers.programs({ type = "output", action = function() end }))
  end)

  it("fill in placeholders", function()
    assert.same(
      { "x", "-o", "/out.png", "{other}", "600x900" },
      require("coil.util").expand(
        { "x", "-o", "{out}", "{other}", "{w}x{h}" },
        { out = "/out.png", w = 600, h = 900 }
      )
    )
  end)
end)
