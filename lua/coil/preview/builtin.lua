-- coil's own previewers, tried after the user's: pictures of images, videos and PDFs, made by the
-- thumbnail makers below; the paths in archives, as a tree; single compressed files decompressed;
-- no preview for audio, whatever its content; the text of any other file, if it is text. They are
-- ordinary previewers (see previewers.lua): the user's can turn them off or replace them.
local util = require("coil.util")
local uv = vim.uv or vim.loop
local M = {}

---coil's thumbnail makers, the actions of its `thumbnail` previewers
---@type table<string, coil.ThumbnailMaker>
M.makers = {
  -- With ImageMagick (`magick`, or `convert` for version 6)
  image = function(src, tmp, w, h, cb)
    local input
    if src:lower():match("%.jpe?g$") then
      -- Read at up to twice the thumbnail's size, which lets the JPEG decoder skip detail the
      -- thumbnail can't show (much faster for photos). Unlike `-define jpeg:size`, it never
      -- enlarges small images.
      input = string.format("%s[%dx%d>]", src, w * 2, h * 2)
    else
      -- The first frame of an animation or the first page of a TIFF; otherwise every frame
      -- would be written as a separate file
      input = src .. "[0]"
    end
    util.spawn({
      assert(util.magick()),
      input,
      -- Phone photos store their rotation separately
      "-auto-orient",
      -- Shrink to fit, never enlarge
      "-thumbnail",
      string.format("%dx%d>", w, h),
      "png:" .. tmp,
    }, function(result)
      if result.code == 0 then
        cb(tmp)
      else
        cb(nil, util.first_error_line(result))
      end
    end)
  end,

  -- A frame 10% of the way in, which skips black intros and title fades
  video = function(src, tmp, w, h, cb)
    util.spawn({
      "ffprobe",
      "-v",
      "error",
      "-show_entries",
      "format=duration",
      "-of",
      "default=noprint_wrappers=1:nokey=1",
      src,
    }, function(probe)
      local duration = tonumber(vim.trim(probe.stdout or ""))
      util.spawn({
        "ffmpeg",
        "-nostdin",
        "-v",
        "error",
        -- Before -i: seek in the file instead of decoding up to that point
        "-ss",
        string.format("%.3f", duration and duration * 0.1 or 0),
        "-i",
        src,
        "-frames:v",
        "1",
        -- Shrink to fit, never enlarge
        "-vf",
        string.format("scale='min(%d,iw)':'min(%d,ih)':force_original_aspect_ratio=decrease", w, h),
        "-f",
        "image2",
        "-c:v",
        "png",
        "-y",
        tmp,
      }, function(result)
        if result.code == 0 and uv.fs_stat(tmp) then
          cb(tmp)
        else
          cb(nil, result.code == 0 and "no video frame" or util.first_error_line(result))
        end
      end)
    end)
  end,

  -- The first page, `w` pixels wide
  pdf = function(src, tmp, w, _, cb)
    -- pdftoppm adds the extension
    local base = tmp:gsub("%.png$", "")
    util.spawn({
      "pdftoppm",
      "-png",
      "-f",
      "1",
      "-l",
      "1",
      "-singlefile",
      "-scale-to-x",
      tostring(w),
      "-scale-to-y",
      "-1",
      src,
      base,
    }, function(result)
      if result.code == 0 then
        cb(tmp)
      else
        uv.fs_unlink(tmp)
        cb(nil, util.first_error_line(result))
      end
    end)
  end,
}

-- Tarballs, which GNU tar decompresses by itself
local TARBALLS = {
  "tar",
  "tar.gz",
  "tgz",
  "tar.bz2",
  "tbz",
  "tbz2",
  "tar.xz",
  "txz",
  "tar.zst",
  "tzst",
  "tar.lz",
  "tar.lzma",
  "tlz",
  "tar.lz4",
  "tar.Z",
  "taz",
}

local ZIPS = { "zip", "jar", "war" }

-- What libarchive's bsdtar lists
local ARCHIVES = vim.list_extend(
  vim.list_extend({
    "7z",
    "rar",
    "iso",
    "cpio",
    "deb",
    "rpm",
    "cab",
    "xar",
    "lha",
    "lzh",
  }, TARBALLS),
  ZIPS
)

local IMAGES = {
  "png",
  "jpg",
  "jpeg",
  "gif",
  "webp",
  "bmp",
  "tif",
  "tiff",
  "ico",
  "avif",
  "heic",
  "svg",
}

---@type coil.Previewer[]
M.previewers = {
  -- ImageMagick 7, or 6 (`convert`); without either, image.nvim gets the image itself
  { type = "thumbnail", exts = IMAGES, action = M.makers.image, requires = { "magick" } },
  { type = "thumbnail", exts = IMAGES, action = M.makers.image, requires = { "convert" } },
  { type = "thumbnail", exts = IMAGES },
  {
    type = "thumbnail",
    exts = { "mp4", "mkv", "webm", "mov", "avi", "m4v", "flv", "wmv" },
    action = M.makers.video,
    requires = { "ffmpeg", "ffprobe" },
  },
  {
    type = "thumbnail",
    exts = { "pdf" },
    action = M.makers.pdf,
    requires = { "pdftoppm" },
  },
  {
    type = "none",
    exts = { "mp3", "flac", "wav", "ogg", "opus", "m4a", "aac" },
  },
  -- libarchive's bsdtar reads nearly every format and detects compression itself; tar and
  -- unzip are installed where it often isn't
  { type = "output", exts = ARCHIVES, action = { "bsdtar", "-tf", "{src}" }, tree = true },
  { type = "output", exts = TARBALLS, action = { "tar", "-tf", "{src}" }, tree = true },
  { type = "output", exts = ZIPS, action = { "unzip", "-Z1", "{src}" }, tree = true },
  -- A single compressed file, decompressed; after the tarballs, which end the same way
  { type = "output", exts = { "gz", "z" }, action = { "gzip", "-dc", "{src}" } },
  { type = "output", exts = { "bz2" }, action = { "bzip2", "-dc", "{src}" } },
  { type = "output", exts = { "xz", "lzma" }, action = { "xz", "-dc", "{src}" } },
  { type = "output", exts = { "zst" }, action = { "zstd", "-dc", "{src}" } },
  { type = "output", exts = { "lz" }, action = { "lzip", "-dc", "{src}" } },
  { type = "output", exts = { "lz4" }, action = { "lz4", "-dc", "{src}" } },
  { type = "text" },
}

return M
