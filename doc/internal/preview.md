# Preview

`preview/` shows a target in any window and knows nothing about oil or panes. A file's preview is
what its previewer gives: its text, a program's output, or a picture of it (images, video frames,
PDF pages); any other file gets one dimmed line saying why. File details are oil's columns' job.

## Design rules

- **Newest preview wins.** Each window has a generation counter bumped by every `show`/`clear`;
  asynchronous work (thumbnails, downloads, previewer actions) checks it before touching the
  window.
- **Preview buffers are scratch and wiped when replaced**, entered or not (see
  [Entering the preview](#entering-the-preview)). They work in `winfixbuf` windows and never move
  focus, background tabs included (see [Neovim](neovim.md)).
- **Classification never runs external tools** (no `file(1)`): stat, then the previewers'
  extensions and `match` functions, then for plain text the size and a NUL byte in the first
  `sniff_bytes`. Fifos, sockets and devices are never opened (reading a fifo can hang).
  Extensions decide whatever the size, so a large video still gets a frame.
- **Text previews don't set `filetype`**, so no ftplugins run and no language servers attach.
  Highlighting comes from Tree-sitter when a parser exists, otherwise the filetype's regex syntax
  file (which covers nearly every language; Neovim ships few Tree-sitter parsers, and the
  standalone build dropped nvim-treesitter's grammars to save 40 MB).

## Previewers

The modules, from the bottom up:

- **Engines**, which know nothing about previewers: `action.lua` runs an action and previews its
  lines, `thumbnail_cache.lua` makes thumbnails in the background and keeps them on disk,
  `image.lua` draws with image.nvim, `remote.lua` downloads copies of remote files.
- **Previewers:** `previewers.lua` is the schema (what a previewer is, how one matches a file,
  validation), `builtin.lua` coil's own previewers with their thumbnail makers: every default in
  one file.
- **Types:** `types/<type>.lua`, one module per type, listed in `types/init.lua`. Everything the
  rest of the preview knows about a type is a field there: whether it takes an `action`, `show`,
  and optionally `blocked` (why it can't run besides a missing program: thumbnails off, no
  image.nvim), `max_bytes` (the file's own text), `accept` (text only if it has no NUL byte) and
  `prefetch` (thumbnails near the cursor). Adding a type is adding a module.
- **Deciding and showing:** `classify.lua` goes through the user's previewers, then coil's, asking
  the type at each; `init.lua` hands the one picked to its type's `show` with a slot for its one
  preview: `place` a buffer (dropped if the window has moved on), `current()`, and `on_stop` for
  work to stop when it does. The generations stay in `init.lua`, which also holds the options and
  their defaults, passed to the engines by `setup()`.

The user-facing rules are in the README.

- **Data, not code:** a previewer is `{ type, exts?, match?, action?, requires?, parse? }`.
  coil's own formats are previewers like the user's, at the end of the list, so a user's previewer
  for the same files wins, and `type = "none"` turns one off.
- **Can it run** is separate from **does it match**: `requires` (default: a command's program),
  and for pictures `thumbnails.enabled`, image.nvim and the thumbnail tool. One that can't run
  passes the file on, so a list can fall back from one program to another. Once a previewer for
  some files (`exts`/`match`) has matched, previewers for any file are skipped, and a `none`
  reached only past ones that can't run gives way to what to install: the message names the
  missing piece instead of showing a PDF's raw text or "no preview".
- **`preview.kind` ignores whether it can run**, so `open_external` treats a PDF as a picture
  whether or not poppler is installed.
- **Actions are bounded** (`preview/action.lua`): a command is stopped after `max_lines` lines
  of output, or 4 MiB (a decompressed binary may have no line breaks; line breaks are looked for
  only in new output, so one long line isn't rescanned per chunk), or when the window moves on
  (the window's run is stopped with its generation); Lua actions are cut to `max_lines`. Outputs
  are cached in memory by path, size, mtime, `max_lines` and action.
- **Only plain `text` previews have the file's lines.** Text from an action isn't the file's
  content, so entering the pane reads nothing more and the open keys don't place the cursor.

## Entering the preview

The preview stays coil's scratch buffer when the pane is entered: read-only, highlighted without
`FileType`, coil's keys in it, and the pane's `winfixbuf` on, so nothing else lands there.

- **The rest of the file:** while browsing, a text preview has only the first `max_lines` lines.
  Entering the pane (`WinEnter` in `view/keys.lua`) calls `preview.read_all`, which appends the
  rest, at most `max_bytes` (classification checked the size). Lines are only appended, so the
  cursor stays.
- **Opening at the line looked at:** oil's open keys in the pane (`<CR>`, its split and tab keys)
  open the entry as they do in the middle pane (the editing tab, or another program per
  `open_external` and `edit_here`). When the preview is the file's own text
  (`preview.shows_text`), the cursor goes to the preview's position.
- **Not the file's own buffer.** oil's preview turns into the file's buffer once entered (`:edit`
  in it), and the window is then the user's. coil's pane stays coil's, so the file's buffer would
  have to live by the pane's rules: jumps from it redirected out, plugins that split or map keys
  in it (zip.vim and tar.vim open entries with `:new`, and their `<LeftMouse>` mapping acts on
  whatever window a click lands in), buffers to track and wipe, changes to keep across refreshes.

## Pictures

`preview/image.lua` is the only module that talks to image.nvim. coil calls it directly instead
of embedding `![](path)` for image.nvim's markdown integration, so coil decides the size, when to
draw (after the cursor rests), and when to remove it.

- **image.nvim is optional.** "Set up?" is checked through `:ImageReport`, which its `setup()`
  defines; image.nvim has no public check, and `from_file` throws until setup has run. coil never
  calls image.nvim's `setup()`: it is global (markdown images too) and not meant to run twice. The
  Nix build and the nixvim module set it up.
- **Where it goes.** image.nvim draws an image *below* its anchor line, so a picture's buffer has
  one line (showing "Loading thumbnail..." until drawn) and the picture starts on the pane's second
  row. Starting on the first row would mean giving image.nvim screen coordinates instead of the
  window, so coil would have to clear images on leaving the tab, and image.nvim would stop hiding
  them under floating windows. The height is the rows *below* the anchor's screen row
  (`screenpos`, which counts wrapped lines and the winbar); counting the anchor made pictures one
  row too tall and image.nvim cropped them with ImageMagick while Neovim waited. Fewer than three
  rows: no image, and the line says the window is too small. image.nvim's
  `max_*_window_percentage` caps (half the height by default) are lifted per image.
- **Keeping it right.** image.nvim clears images when their tab is left and keeps the geometry it
  was given, so coil redraws on `TabEnter`, `WinResized`, `VimResized` and `WinScrolled`.

### kitty unicode placeholders

In tmux, image.nvim's default cursor-based kitty method puts images at the cursor: its cursor moves
go to tmux's own screen while the passthrough image command reaches kitty straight away, before
kitty's cursor moved (and positions are pane-relative). With `kitty_method =
"unicode-placeholders"` the image is drawn by ordinary characters, which tmux places itself. The
Nix build and nixvim module set it; the README tells everyone else.

Placeholders are characters image.nvim writes straight to the terminal (U+10EEEE plus two
diacritics per cell; the foreground colour is the image id), outside Neovim's screen model. What
follows from that, all of it image.nvim bugs; coil works around the third and fourth. None was
reported upstream as of 2026-11-18. The maintainer's nvimx patches the first two in its image.nvim
(`kitty/helpers.lua`'s `write_placeholder`), and `coil-standalone` fetches those patches from
nvimx, pinned to a commit (`nix/coil-standalone.nix`). coil's nixvim module doesn't: it uses
whatever image.nvim the user's nixvim has.

- **One column too far left.** image.nvim passes a 0-based column where the terminal wants
  1-based: its normal kitty path adds 1, `write_placeholder` doesn't. The picture covers the
  separator left of the preview. coil can't shift it (the anchor line is empty and `screenpos`
  clamps to its end).
- **Attributes leak in.** They take whatever attributes Neovim's last drawn cell left on, and
  kitty draws those over the image (vim-illuminate's underline on the word under the cursor became
  a line across every row). The fix resets attributes before the placeholders, in
  `write_placeholder` so that image.nvim's own redraws on scroll get it too.
- **They outlive the image.** Clearing deletes kitty's placement (`a=d,d=i`, which keeps the
  image's data), but Neovim only redraws cells whose contents it thinks changed, so placeholder
  cells stay wherever the next preview has no new text: without a repaint, the rest of the picture
  stays on screen below a short text preview. The nvimx patch draws placeholders on the window's
  background (NormalNC's when unfocused, else Normal's; none when the colour scheme has none), for
  whatever kitty shows there once the image is gone, but that isn't enough: the picture still
  shows there. coil repaints: clearing an image it drew, or drawing it again smaller or elsewhere,
  runs `:mode` (`image.lua`'s `hide`), which clears the terminal and has Neovim write every cell.
  `:redraw!` doesn't: Neovim's TUI keeps its own copy of the screen and writes only cells that
  differ from it, so it sends nothing at all. The repaint happens before anything new is drawn, so
  it can't erase the next picture.
- **`restore_cursor` without a save.** The placeholder path ends with `ESC[u` but never sent
  `ESC[s`, so the terminal's cursor isn't where Neovim's TUI left it, and the TUI's next relative
  moves land elsewhere: the "Loading thumbnail..." line, removed as the picture is drawn, would be
  erased off to the side and stay above the picture. coil flushes Neovim's pending updates
  (`:redraw`) right before image.nvim draws, so they go out while the TUI's idea of the cursor is
  still right.
- **Under tmux, image.nvim writes deletes to the current tmux pane's tty**, not stdout. A test or
  repro that inherits `$TMUX` sends them to whatever pane you're in.

These were found by running coil in a detached pane of a separate tmux server (`tmux -L <name>`,
`$TMUX` unset) and reading the pane's grid with `capture-pane`: tmux keeps placeholder characters
in its grid like any text, so leftovers can be counted without a graphics terminal. `script -f`
around Neovim records the bytes it and image.nvim send.

## Thumbnails

image.nvim on its own converts any non-PNG to a full-size PNG while Neovim waits (about 13 s,
frozen, for a 4000×3000 JPEG), then scales it, again while Neovim waits. So
`preview/thumbnail_cache.lua` makes a small PNG in the background and draws that. What makes it is
a `thumbnail` previewer's action (a command or a Lua function, see [Previewers](#previewers));
coil's own are the makers below, `builtin.makers`, used by its built-in previewers.
Measured on that JPEG: first view after 1.7 s, revisits 0.16 s (mostly `thumbnails.delay_ms`),
Neovim never stalled more than 34 ms.

- **600×900, `>` (only shrink)**, like yazi's default. JPEGs are read as `photo.jpg[1200x1800>]`
  so libjpeg skips detail (0.36 s instead of 0.6 s on 12 MP). `-define jpeg:size` would do the
  same but enlarges small JPEGs (a 50×60 came out 100×120). The size hint can't be combined with
  the `[0]` frame selector that other formats need (otherwise ImageMagick writes one file per
  frame), so only JPEGs get it.
- **Copies at the drawn size.** Even from a cached thumbnail, a new image took about 1 s: image.nvim
  scales any image whose width differs from what it will draw, synchronously, mostly PNG
  compression. coil predicts that size with image.nvim's own `image/utils/term` (cell size) and
  `image/utils/math` (`adjust_to_aspect_ratio`) and makes `<thumb>-WxH.png` in the background with
  light compression. These are internals, used through `pcall`; if they change or the prediction
  misses, image.nvim scales as before. Measured: a prefetched photo draws after 158 ms, 3 ms of it
  the draw (was 937 ms). With fractional cell sizes there is no prediction: image.nvim compares
  widths exactly and would scale anyway.
- **Video:** `ffprobe` for the duration, then one `ffmpeg` frame 10% in (seeking before `-i`; 0.12 s
  for both on a 20 s 1080p clip), which skips black intros. ffmpeg only, not ffmpegthumbnailer:
  anyone with video tools has ffmpeg. **PDF:** `pdftoppm`, first page 600 px wide (0.03 s). A
  missing tool is named on the preview line, only when image.nvim is set up. Images have three
  previewers: `magick`, `convert` (ImageMagick 6), then one without an action, which draws the
  original.
- **Cache:** `stdpath("cache")/coil/thumbnails/<sha256 of path, size, mtime, thumbnail size,
  action>.png`, so a changed file or action gets a new name and stale thumbnails are never shown.
  A command is named by its words; a Lua function by where it is defined (source and lines),
  which is the same in every Neovim. Not its bytecode: LuaJIT patches that as it compiles hot
  code, and `string.dump` then gave a different name once many thumbnails had been made.
  Written to `<name>.<pid>.tmp.png` (a `.png` name, for tools that pick the format from it) and
  renamed, because several Neovims share the cache. At most two jobs; the
  requested file jumps the queue, and a new prefetch drops the previous prefetch's unstarted files.
- **Size limit:** least recently used first, tracked by resetting the file's mtime when drawn
  (atime is useless under `noatime`/`relatime`). Cleanup lists the folder each time it runs, so
  several Neovims sharing the cache stay correct, and goes down to 80% so it doesn't run on every
  new file. Temporary files older than an hour are from killed jobs; younger ones may be another
  Neovim's.
- **Prefetch:** the view passes entries within `thumbnails.prefetch` lines of the cursor, nearest
  first, with copies sized from an estimate of the pane (`image.estimated_fitter`). Remote files
  are skipped: that would mean downloads.

## Archives

An archive's preview is an `output` previewer with `tree = true` (`preview/tree.lua`): coil's own
are ordinary previewers in `builtin.lua`, so the user's replace them and health checks them like
any other.

- **No parsing:** the listers print one path per line. `bsdtar -tf` (libarchive: nearly every
  format, and it detects compression itself) comes first; `tar -tf` for tarballs and `unzip -Z1`
  for zip follow, since they are installed where bsdtar often isn't. Without any of them the
  preview says to install bsdtar.
- **Bounded** like every action: stopped after `max_lines` paths, and when the window moves on. A
  tarball is still decompressed up to the last entry shown, so one huge member early on is slow,
  never endless.
- **Never prompts:** bsdtar, tar and unzip list names without asking for a password (an encrypted
  7z header is an error, shown as such).
- **Tree:** `.` and leading `/` are dropped, directories that aren't listed themselves are added,
  and entries keep the archive's order.
- **Single compressed files** (`.gz`, `.xz`, ...) are `output` previewers too, decompressing
  with their own program (`gzip -dc`, ...), after the tarball previewers, which end the same way.
  Output with a NUL byte (an image decompressed) shows the binary message, for every action.

## Remote files

A target without a local path (SSH, S3) is previewed from a downloaded copy (`preview/remote.lua`,
with the `fetch` the caller passes; for coil, `bridge.fetcher`).

- **Nothing is downloaded that couldn't be shown.** The previewer the file's name picks, and the
  size from oil's listing, rule out `none` files, previewers that can't run, and anything over the
  limits before any transfer (`remote.max_bytes` for pictures and actions, `max_bytes` for plain
  text).
- **Only where the cursor rests:** the download starts `remote.delay_ms` after the preview shows
  the file, a redraw of the same file joins the running download, and moving on stops it.
- **Never prompts:** `scp -C -o BatchMode=yes` (plus oil's `extra_scp_args`), `aws s3 cp` (plus
  `extra_s3_args`). Hosts need key or agent auth, or an open ControlMaster. Tested against a local
  sshd: text, names with spaces, binary detection, size limit, cached revisits, scp errors.
- **Copies keep the file's name** (filetype detection and thumbnails work as for local files), in
  Neovim's temporary folder, one per URL, size and mtime, so revisits are instant and changed files
  are fetched again.
