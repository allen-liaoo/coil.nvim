local builtin = require("coil.preview.builtin")
local h = require("tests.helpers")
local thumbnail = require("coil.preview.thumbnail_cache")
local thumbnail_type = require("coil.preview.types.thumbnail")
local uv = vim.uv or vim.loop

describe("thumbnails", function()
  local dir, cache, spawned, system

  before_each(function()
    dir = h.tmpdir()
    cache = h.tmpdir()
    h.thumbnail_cache(cache)
    -- Count ImageMagick runs
    spawned = 0
    system = vim.system
    vim.system = function(...)
      spawned = spawned + 1
      return system(...)
    end
  end)

  after_each(function()
    vim.system = system
    h.wait(function()
      return thumbnail.pending() == 0
    end)
  end)

  ---Make an image with ImageMagick
  ---@param name string
  ---@param size string e.g. "1200x1800"
  ---@return string path
  local function image(name, size)
    local path = dir .. "/" .. name
    vim.fn.system({ "magick", "-size", size, "xc:red", path })
    assert.equals(0, vim.v.shell_error)
    return path
  end

  ---@param path string
  ---@return string "WxH"
  local function dimensions(path)
    return vim.trim(vim.fn.system({ "magick", "identify", "-format", "%wx%h", path }))
  end

  ---Get a thumbnail and wait for it
  ---@param path string
  ---@param fit? coil.ThumbnailFit
  ---@return string|nil thumb
  ---@return string|nil err
  local function get(path, fit)
    local done, thumb, err = false, nil, nil
    thumbnail.get(path, assert(uv.fs_stat(path)), h.own_thumbnailer(path), function(t, e)
      done, thumb, err = true, t, e
    end, fit)
    assert.is_true(h.wait(function()
      return done
    end, 10000))
    return thumb, err
  end

  it("shrinks an image to fit 600x900, as a PNG in the cache", function()
    local thumb = assert(get(image("big.jpg", "1200x1800")))
    assert.equals(cache, vim.fs.dirname(thumb))
    assert.equals("600x900", dimensions(thumb))
    assert.truthy(vim.fn.system({ "magick", "identify", "-format", "%m", thumb }):match("PNG"))
  end)

  it("keeps a small image's size", function()
    assert.equals("10x20", dimensions(assert(get(image("small.png", "10x20")))))
    -- JPEGs are read with a size hint, which must not enlarge them
    assert.equals("50x60", dimensions(assert(get(image("small.jpg", "50x60")))))
  end)

  it("uses the first frame of an animation", function()
    local path = dir .. "/anim.gif"
    vim.fn.system({ "magick", "-size", "20x10", "xc:red", "xc:blue", path })
    assert.equals("20x10", dimensions(assert(get(path))))
  end)

  it("reuses a thumbnail without running ImageMagick again", function()
    local path = image("a.jpg", "100x100")
    local first = get(path)
    assert.equals(1, spawned)
    local hit
    thumbnail.get(path, assert(uv.fs_stat(path)), h.own_thumbnailer(path), function(t)
      hit = t
    end)
    -- A cache hit answers straight away
    assert.equals(first, hit)
    assert.equals(1, spawned)
    assert.equals(first, thumbnail.cached(path, assert(uv.fs_stat(path)), h.own_thumbnailer(path)))
  end)

  it("makes a new thumbnail when the file changes", function()
    local path = image("a.jpg", "100x100")
    local first = get(path)
    image("a.jpg", "50x60")
    local second = assert(get(path))
    assert.are_not.equal(first, second)
    assert.equals("50x60", dimensions(second))
  end)

  it("runs ImageMagick once for requests that arrive together", function()
    local path = image("a.jpg", "100x100")
    local results = {}
    for _ = 1, 2 do
      thumbnail.get(path, assert(uv.fs_stat(path)), h.own_thumbnailer(path), function(t)
        table.insert(results, t)
      end)
    end
    assert.is_true(h.wait(function()
      return #results == 2
    end, 10000))
    assert.equals(1, spawned)
    assert.equals(results[1], results[2])
  end)

  it("reports files ImageMagick can't read", function()
    local path = dir .. "/broken.jpg"
    h.write(path, { "not an image" })
    local thumb, err = get(path)
    assert.is_nil(thumb)
    assert.truthy(err)
    -- No temporary file is left behind
    assert.same({}, vim.fn.readdir(cache))
  end)

  it("makes prefetched thumbnails, dropping ones replaced before they start", function()
    h.thumbnail_cache(cache, { max_jobs = 1 })
    local a, b, c, d =
      image("a.png", "10x10"),
      image("b.png", "10x10"),
      image("c.png", "10x10"),
      image("d.png", "10x10")
    local function files(...)
      return vim.tbl_map(function(path)
        return {
          path = path,
          stat = assert(uv.fs_stat(path)),
          thumbnailer = h.own_thumbnailer(path),
        }
      end, { ... })
    end
    thumbnail.prefetch(files(a, b, c))
    -- `a` has started; b and c are still waiting, and are dropped
    thumbnail.prefetch(files(d))
    assert.is_true(h.wait(function()
      return thumbnail.pending() == 0
    end, 10000))
    local function cached(path)
      return thumbnail.cached(path, assert(uv.fs_stat(path)), h.own_thumbnailer(path)) ~= nil
    end
    assert.is_true(cached(a))
    assert.is_false(cached(b))
    assert.is_false(cached(c))
    assert.is_true(cached(d))
  end)

  it("puts a requested thumbnail ahead of prefetched ones", function()
    h.thumbnail_cache(cache, { max_jobs = 1 })
    local a, b, c = image("a.png", "10x10"), image("b.png", "10x10"), image("c.png", "10x10")
    thumbnail.prefetch({
      { path = a, stat = assert(uv.fs_stat(a)), thumbnailer = h.own_thumbnailer(a) },
      { path = b, stat = assert(uv.fs_stat(b)), thumbnailer = h.own_thumbnailer(b) },
    })
    local order = {}
    thumbnail.get(c, assert(uv.fs_stat(c)), h.own_thumbnailer(c), function()
      table.insert(order, "c")
      table.insert(
        order,
        thumbnail.cached(b, assert(uv.fs_stat(b)), h.own_thumbnailer(b)) and "b done"
          or "b not done"
      )
    end)
    assert.is_true(h.wait(function()
      return #order == 2
    end, 10000))
    assert.same({ "c", "b not done" }, order)
  end)

  it("makes a copy at exactly the size the drawer asks for", function()
    local path = image("a.jpg", "1200x1800")
    local seen
    local thumb = assert(get(path, function(w, h)
      seen = { w, h }
      return 333, 444
    end))
    -- The fit is given the thumbnail's size
    assert.same({ 600, 900 }, seen)
    assert.truthy(thumb:match("%-333x444%.png$"))
    assert.equals("333x444", dimensions(thumb))
    -- Asking again reuses the copy
    spawned = 0
    assert.equals(
      thumb,
      get(path, function()
        return 333, 444
      end)
    )
    assert.equals(0, spawned)
  end)

  it("uses the thumbnail itself when no other size is needed", function()
    local path = image("a.jpg", "100x100")
    local plain = assert(get(path))
    assert.equals(
      plain,
      get(path, function()
        return nil
      end)
    )
    assert.equals(
      plain,
      get(path, function(w, h)
        return w, h
      end)
    )
  end)

  it("makes prefetched copies at the given size", function()
    local path = image("a.png", "40x40")
    thumbnail.prefetch(
      { { path = path, stat = assert(uv.fs_stat(path)), thumbnailer = h.own_thumbnailer(path) } },
      function()
        return 20, 10
      end
    )
    assert.is_true(h.wait(function()
      return thumbnail.pending() == 0
    end, 10000))
    local thumb = assert(thumbnail.cached(path, assert(uv.fs_stat(path)), h.own_thumbnailer(path)))
    local copy = thumb:gsub("%.png$", "-20x10.png")
    assert.equals("20x10", dimensions(copy))
  end)

  ---Make a short test video with ffmpeg
  ---@param name string
  ---@param size string e.g. "1280x720"
  ---@return string path
  local function video(name, size)
    local path = dir .. "/" .. name
    vim.fn.system({
      "ffmpeg",
      "-v",
      "error",
      "-f",
      "lavfi",
      "-i",
      "testsrc=duration=2:rate=10:size=" .. size,
      "-c:v",
      "mpeg4",
      path,
    })
    assert.equals(0, vim.v.shell_error)
    return path
  end

  ---A one-page PDF of `width` x `height` points, written by hand
  ---@param name string
  ---@param width integer
  ---@param height integer
  ---@return string path
  local function pdf(name, width, height)
    local objects = {
      "<< /Type /Catalog /Pages 2 0 R >>",
      "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
      string.format("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] >>", width, height),
    }
    local out, offsets = { "%PDF-1.4\n" }, {}
    local length = #out[1]
    for i, body in ipairs(objects) do
      local obj = string.format("%d 0 obj\n%s\nendobj\n", i, body)
      offsets[i] = length
      table.insert(out, obj)
      length = length + #obj
    end
    table.insert(out, string.format("xref\n0 %d\n0000000000 65535 f \n", #objects + 1))
    for _, offset in ipairs(offsets) do
      table.insert(out, string.format("%010d 00000 n \n", offset))
    end
    table.insert(
      out,
      string.format(
        "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n",
        #objects + 1,
        length
      )
    )
    local path = dir .. "/" .. name
    h.write_bytes(path, table.concat(out))
    return path
  end

  it("makes a video's thumbnail from one of its frames", function()
    local thumb = assert(get(video("big.mp4", "1280x720")))
    local w, h = dimensions(thumb):match("(%d+)x(%d+)")
    assert.equals("600", w)
    assert.is_true(math.abs(tonumber(h) - 338) <= 1)
    -- Small videos keep their size
    assert.equals("320x240", dimensions(assert(get(video("small.mp4", "320x240")))))
  end)

  it("makes a PDF's thumbnail from its first page", function()
    -- 200x100 points, 600 pixels wide
    assert.equals("600x300", dimensions(assert(get(pdf("doc.pdf", 200, 100)))))
  end)

  it("reports videos and PDFs that can't be read, leaving nothing behind", function()
    h.write(dir .. "/broken.mp4", { "not a video" })
    h.write(dir .. "/broken.pdf", { "not a pdf" })
    for _, name in ipairs({ "broken.mp4", "broken.pdf" }) do
      local thumb, err = get(dir .. "/" .. name)
      assert.is_nil(thumb)
      assert.truthy(err)
    end
    assert.same({}, vim.fn.readdir(cache))
  end)

  ---Get a thumbnail made by `previewer`'s action and wait for it
  ---@param path string
  ---@param previewer table
  ---@return string|nil thumb
  ---@return string|nil err
  local function get_with(path, previewer)
    previewer.type = "thumbnail"
    local done, thumb, err = false, nil, nil
    thumbnail.get(
      path,
      assert(uv.fs_stat(path)),
      assert(thumbnail_type.thumbnailer(previewer)),
      function(t, e)
        done, thumb, err = true, t, e
      end
    )
    assert.is_true(h.wait(function()
      return done
    end, 10000))
    return thumb, err
  end

  it("runs a previewer's command with {src}, {out}, {w} and {h}", function()
    local path = image("big.png", "1200x1800")
    local thumb = assert(get_with(path, {
      action = { "magick", "{src}", "-resize", "{w}x{h}", "-negate", "png:{out}" },
    }))
    assert.equals("600x900", dimensions(thumb))
    -- Another action makes another thumbnail of the same file
    assert.are_not.equal(thumb, get(path))
    assert.equals(
      thumb,
      thumbnail.cached(
        path,
        assert(uv.fs_stat(path)),
        thumbnail_type.thumbnailer({
          type = "thumbnail",
          action = { "magick", "{src}", "-resize", "{w}x{h}", "-negate", "png:{out}" },
        })
      )
    )
  end)

  it("reports a command that fails or writes nothing, leaving nothing behind", function()
    local path = image("a.png", "10x10")
    local thumb, err = get_with(path, { action = { "sh", "-c", "echo nope >&2; exit 1" } })
    assert.same({ nil, "nope" }, { thumb, err })
    thumb, err = get_with(path, { action = { "true" } })
    assert.same({ nil, "no thumbnail written" }, { thumb, err })
    assert.same({}, vim.fn.readdir(cache))
  end)

  it("runs a previewer's Lua function", function()
    local path = image("a.png", "10x10")
    local args
    local thumb = assert(get_with(path, {
      action = function(src, out, w, h, cb)
        args = { src, w, h }
        vim.fn.system({ "magick", src, "png:" .. out })
        cb(out)
      end,
    }))
    assert.same({ path, 600, 900 }, args)
    assert.equals("10x10", dimensions(thumb))
    local _, err = get_with(image("b.png", "10x10"), {
      action = function()
        error("broken", 0)
      end,
    })
    assert.equals("broken", err)
  end)

  it("names Lua functions the same way each time, and different functions differently", function()
    local a = thumbnail_type.thumbnailer({ type = "thumbnail", action = builtin.makers.video })
    local b = thumbnail_type.thumbnailer({ type = "thumbnail", action = builtin.makers.video })
    local c = thumbnail_type.thumbnailer({ type = "thumbnail", action = builtin.makers.pdf })
    assert.equals(assert(a).key, assert(b).key)
    assert.are_not.equal(a.key, assert(c).key)
    assert.is_nil(thumbnail_type.thumbnailer({ type = "thumbnail" }))
  end)
end)
