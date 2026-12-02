local h = require("tests.helpers")
local preview = require("coil.preview")
local thumbnail = require("coil.preview.thumbnail_cache")
local uv = vim.uv or vim.loop

-- A stand-in for image.nvim that records what coil asks of it. Headless Neovim has no terminal
-- to draw in, so the real plugin can't be checked here beyond loading (see the last test).
local fake = {}

---@return table image.nvim's API, as far as coil uses it
local function fake_image_nvim()
  fake.created = {}
  return {
    from_file = function(path, opts)
      local img = {
        path = path,
        opts = opts,
        renders = {},
        cleared = false,
      }
      function img:render(geometry)
        table.insert(self.renders, geometry)
        self.cleared = false
      end
      function img:clear()
        self.cleared = true
      end
      table.insert(fake.created, img)
      return img
    end,
  }
end

describe("image previews", function()
  local dir, cache, win

  ---@param name string
  local function make_image(name)
    vim.fn.system({ "magick", "-size", "40x30", "xc:red", dir .. "/" .. name })
    assert.equals(0, vim.v.shell_error)
  end

  ---@param name string
  ---@return nil|string
  local function thumb_of(name)
    local path = dir .. "/" .. name
    return thumbnail.cached(path, assert(uv.fs_stat(path)), h.own_thumbnailer(path))
  end

  before_each(function()
    h.reset_tab()
    preview.setup({ thumbnails = { delay_ms = 0 } })
    cache = h.tmpdir()
    h.thumbnail_cache(cache)
    package.loaded["image"] = fake_image_nvim()
    -- image.nvim defines :ImageReport in its setup()
    vim.api.nvim_create_user_command("ImageReport", "", {})
    dir = h.tmpdir()
    win = vim.api.nvim_get_current_win()
    make_image("pic.png")
    h.write(dir .. "/a.txt", { "a" })
  end)

  after_each(function()
    h.wait(function()
      return thumbnail.pending() == 0
    end)
    package.loaded["image"] = nil
    pcall(vim.api.nvim_del_user_command, "ImageReport")
  end)

  ---@param name string
  ---@return coil.PreviewTarget
  local function target(name)
    local path = dir .. "/" .. name
    return { name = name, url = path, path = path, is_dir = false }
  end

  local function wait_drawn(n)
    assert.is_true(h.wait(function()
      return #fake.created >= n and #fake.created[n].renders > 0
    end))
    return fake.created[n]
  end

  it("draws the image alone, filling the window below the first line", function()
    preview.show(win, target("pic.png"))
    local img = wait_drawn(1)
    local bufnr = vim.api.nvim_win_get_buf(win)
    assert.same({ "" }, h.win_lines(win))
    -- image.nvim gets the thumbnail, not the original
    assert.equals(thumb_of("pic.png"), img.path)
    assert.equals(cache, vim.fs.dirname(img.path))
    assert.equals(win, img.opts.window)
    assert.equals(bufnr, img.opts.buffer)
    local geom = img.renders[1]
    assert.equals(0, geom.y)
    assert.equals(0, geom.x)
    assert.equals(vim.api.nvim_win_get_width(win), geom.width)
    -- image.nvim draws below line `y`, so the first row is left for "Loading thumbnail..."
    assert.equals(vim.api.nvim_win_get_height(win) - 1, geom.height)
  end)

  it("draws a copy at the size image.nvim will draw it at", function()
    -- image.nvim's helpers, as coil uses them: 10x20-pixel cells, and a fit that keeps the
    -- width and takes 5 rows
    package.loaded["image/utils/term"] = {
      get_size = function()
        return { cell_width = 10, cell_height = 20, screen_cols = 200, screen_rows = 50 }
      end,
    }
    local asked
    package.loaded["image/utils/math"] = {
      adjust_to_aspect_ratio = function(_, w, h, cols, rows)
        asked = { w, h, cols, rows }
        return cols, 5
      end,
    }
    preview.show(win, target("pic.png"))
    local img = wait_drawn(1)
    package.loaded["image/utils/term"] = nil
    package.loaded["image/utils/math"] = nil
    local cols = vim.api.nvim_win_get_width(win)
    -- Asked with the thumbnail's size (the 40x30 image keeps its size) and the window's size
    assert.same({ 40, 30, cols, img.renders[1].height }, asked)
    assert.equals(
      thumb_of("pic.png"):gsub("%.png$", "") .. ("-%dx100.png"):format(cols * 10),
      img.path
    )
  end)

  it("removes the image when the preview changes", function()
    preview.show(win, target("pic.png"))
    local img = wait_drawn(1)
    preview.show(win, target("a.txt"))
    assert.is_true(img.cleared)
    assert.same({ "a" }, h.win_lines(win))
  end)

  ---Count screen clears (`:mode`) while `fn` runs
  ---@param fn fun()
  ---@return integer
  local function repaints(fn)
    local count = 0
    vim.cmd.mode = function()
      count = count + 1
    end
    local ok, err = pcall(fn)
    vim.cmd.mode = nil
    assert(ok, err)
    return count
  end

  it("sends Neovim's pending updates before image.nvim draws past it", function()
    local calls = {}
    vim.cmd.redraw = function()
      table.insert(calls, "redraw")
    end
    local from_file = package.loaded["image"].from_file
    package.loaded["image"].from_file = function(...)
      local img = from_file(...)
      local render = img.render
      function img:render(geometry)
        table.insert(calls, "render")
        render(self, geometry)
      end
      return img
    end
    preview.show(win, target("pic.png"))
    local ok = h.wait(function()
      return vim.tbl_contains(calls, "render")
    end)
    vim.cmd.redraw = nil
    assert.is_true(ok)
    assert.same({ "redraw", "render" }, calls)
  end)

  it("repaints the screen once a drawn image is removed, so none of it stays", function()
    preview.show(win, target("pic.png"))
    wait_drawn(1)
    assert.equals(
      1,
      repaints(function()
        preview.show(win, target("a.txt"))
      end)
    )
    -- Not for an image that wasn't drawn yet
    assert.equals(
      0,
      repaints(function()
        preview.show(win, target("pic.png"), { thumbnails = { delay_ms = 1000 } })
        preview.show(win, target("a.txt"))
      end)
    )
  end)

  it("only draws the image the cursor rests on", function()
    make_image("other.png")
    preview.show(win, target("pic.png"), { thumbnails = { delay_ms = 50 } })
    preview.show(win, target("other.png"), { thumbnails = { delay_ms = 50 } })
    local img = wait_drawn(1)
    vim.wait(100)
    assert.equals(1, #fake.created)
    assert.equals(thumb_of("other.png"), img.path)
  end)

  it("redraws at the new size when the window is resized", function()
    vim.cmd("vsplit")
    preview.show(win, target("pic.png"))
    local img = wait_drawn(1)
    vim.api.nvim_win_set_width(win, 20)
    -- Headless Neovim never redraws, so WinResized has to be fired by hand
    vim.api.nvim_exec_autocmds("WinResized", {})
    assert.is_true(h.wait(function()
      return img.renders[#img.renders].width == 20
    end))
    -- Smaller, it is cleared and the screen repainted before it's drawn again
    assert.is_true(img.cleared == false)
    assert.equals(
      1,
      repaints(function()
        vim.api.nvim_win_set_width(win, 10)
        vim.api.nvim_exec_autocmds("WinResized", {})
        h.wait(function()
          return img.renders[#img.renders].width == 10
        end)
      end)
    )
  end)

  ---The dimmed note on an image's preview ("Loading thumbnail...")
  ---@return nil|string
  local function status()
    local ns = vim.api.nvim_get_namespaces()["coil_preview_status"]
    local marks =
      vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(win), ns, 0, -1, { details = true })
    return marks[1] and marks[1][4].virt_text[1][1]
  end

  it("says the thumbnail is loading until the image is drawn", function()
    preview.show(win, target("pic.png"))
    assert.equals("Loading thumbnail...", status())
    wait_drawn(1)
    assert.is_nil(status())
    -- Also with the thumbnail cached, until the image is drawn after thumbnails.delay_ms
    preview.show(win, target("a.txt"))
    preview.show(win, target("pic.png"))
    assert.equals("Loading thumbnail...", status())
    wait_drawn(2)
    assert.is_nil(status())
  end)

  it("notes images that can't be read", function()
    h.write(dir .. "/broken.png", { "not an image" })
    preview.show(win, target("broken.png"))
    assert.is_true(h.wait(function()
      return (status() or ""):find("^No preview: ") ~= nil
    end, 10000))
    assert.equals(0, #fake.created)
  end)

  it("says when the window is too small for the image", function()
    vim.cmd("split")
    preview.show(win, target("pic.png"))
    local img = wait_drawn(1)
    assert.is_nil(status())
    -- The first line and two rows below it: too few for an image
    vim.api.nvim_win_set_height(win, 3)
    vim.api.nvim_exec_autocmds("WinResized", {})
    assert.is_true(h.wait(function()
      return status() == "Window too small for the thumbnail"
    end))
    assert.is_true(img.cleared)
    vim.api.nvim_win_set_height(win, 10)
    vim.api.nvim_exec_autocmds("WinResized", {})
    assert.is_true(h.wait(function()
      return status() == nil and not img.cleared
    end))
  end)

  it("gives image.nvim the original without ImageMagick", function()
    local path = vim.env.PATH
    vim.env.PATH = ""
    preview.show(win, target("pic.png"))
    local img = wait_drawn(1)
    vim.env.PATH = path
    assert.equals(dir .. "/pic.png", img.path)
  end)

  it("draws a frame of a video", function()
    local path = dir .. "/clip.mp4"
    vim.fn.system({
      "ffmpeg",
      "-v",
      "error",
      "-f",
      "lavfi",
      "-i",
      "testsrc=duration=1:rate=10:size=64x48",
      "-c:v",
      "mpeg4",
      path,
    })
    preview.show(win, target("clip.mp4"))
    assert.equals("Loading thumbnail...", status())
    local img = wait_drawn(1)
    assert.equals(thumb_of("clip.mp4"), img.path)
  end)

  it("says which tool to install when one is missing", function()
    h.write(dir .. "/doc.pdf", { "%PDF-1.4" })
    local executable = vim.fn.executable
    vim.fn.executable = function(name)
      return name ~= "pdftoppm" and executable(name) or 0
    end
    preview.show(win, target("doc.pdf"))
    vim.fn.executable = executable
    assert.same({ "Install pdftoppm to preview this file" }, h.win_lines(win))
    vim.wait(20)
    assert.equals(0, #fake.created)
  end)

  it("says so when images are off", function()
    preview.show(win, target("pic.png"), { thumbnails = { enabled = false } })
    assert.same({ "Thumbnails are off" }, h.win_lines(win))
    vim.wait(20)
    assert.equals(0, #fake.created)
  end)

  it("says so when image.nvim isn't set up", function()
    vim.api.nvim_del_user_command("ImageReport")
    preview.show(win, target("pic.png"))
    assert.same({ "Set up image.nvim to see a picture of this file" }, h.win_lines(win))
    vim.wait(20)
    assert.equals(0, #fake.created)
  end)

  it("works with the real image.nvim", function()
    local image_path = os.getenv("COIL_IMAGE_PATH")
    assert.truthy(image_path, "COIL_IMAGE_PATH is not set; run tests inside `nix develop`")
    package.loaded["image"] = nil
    vim.api.nvim_del_user_command("ImageReport")
    vim.opt.runtimepath:append(image_path)
    -- A 1x1 PNG
    h.write_bytes(
      dir .. "/real.png",
      vim.base64.decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
      )
    )
    local notify = vim.notify
    -- Without a terminal, image.nvim warns that it can't read the terminal size, and draws nothing
    vim.notify = function() end
    -- Inside tmux, image.nvim's kitty backend insists on tmux's allow-passthrough
    vim.env.TMUX = nil
    local api = require("image")
    api.setup({ backend = "kitty", integrations = {} })
    assert.is_true(require("coil.preview.image").available())

    local from_file = api.from_file
    local created = {}
    api.from_file = function(...)
      local img = from_file(...)
      table.insert(created, img)
      return img
    end
    preview.show(win, target("real.png"))
    assert.is_true(h.wait(function()
      return #created > 0
    end))
    api.from_file = from_file
    vim.notify = notify
    assert.equals(1, created[1].image_width)
    assert.equals(win, created[1].window)
    preview.show(win, target("a.txt"))
    assert.is_false(created[1].is_rendered)
  end)
end)
