local coil = require("coil")
local h = require("tests.helpers")

describe("the preview pane, entered", function()
  local proj, path

  before_each(function()
    pcall(coil.close)
    h.reset_tab()
    h.setup_oil()
    coil.setup({ preview = { max_lines = 10 } })
    proj = h.tmpdir()
    path = proj .. "/a.lua"
    local lines = {}
    for i = 1, 50 do
      table.insert(lines, "local x" .. i .. " = " .. i)
    end
    h.write(path, lines)
    h.write(proj .. "/b.txt", { "bee" })
    h.write_bytes(proj .. "/bin.dat", "\0\1")
  end)

  after_each(function()
    coil.setup()
  end)

  ---Put the middle pane's cursor on `name` and wait for the preview pane to show `first_line`
  ---@param view coil.View
  ---@param name string
  ---@param first_line string
  local function preview_entry(view, name, first_line)
    vim.api.nvim_set_current_win(view.panes.current)
    h.cursor_to(view.panes.current, name)
    vim.api.nvim_exec_autocmds("CursorMoved", {})
    assert.is_true(h.wait(function()
      return h.win_lines(view.panes.preview)[1] == first_line
    end))
  end

  ---@param view coil.View
  ---@return integer
  local function preview_buf(view)
    return vim.api.nvim_win_get_buf(view.panes.preview)
  end

  it("reads the rest of a text file, keeping the cursor and the read-only preview", function()
    local view = h.open_view(proj)
    preview_entry(view, "a.lua", "local x1 = 1")
    assert.equals(10, #h.win_lines(view.panes.preview))
    vim.api.nvim_win_set_cursor(view.panes.preview, { 5, 6 })

    vim.api.nvim_set_current_win(view.panes.preview)
    local bufnr = preview_buf(view)
    assert.equals(50, #h.win_lines(view.panes.preview))
    assert.equals("local x50 = 50", h.win_lines(view.panes.preview)[50])
    assert.same({ 5, 6 }, vim.api.nvim_win_get_cursor(view.panes.preview))
    assert.is_true(vim.b[bufnr].coil_preview)
    assert.is_false(vim.bo[bufnr].modifiable)
    assert.is_true(vim.wo[view.panes.preview].winfixbuf)
  end)

  it("opens the file with oil's open key, at the line looked at", function()
    local origin = vim.api.nvim_get_current_win()
    local view = h.open_view(proj)
    preview_entry(view, "a.lua", "local x1 = 1")
    vim.api.nvim_set_current_win(view.panes.preview)
    vim.api.nvim_win_set_cursor(view.panes.preview, { 30, 6 })
    h.press("<CR>")
    assert.is_true(h.wait(function()
      return vim.api.nvim_get_current_win() == origin
    end))
    assert.equals(path, vim.api.nvim_buf_get_name(0))
    assert.same({ 30, 6 }, vim.api.nvim_win_get_cursor(0))
  end)

  it("opens files without their own text in the preview, at their start", function()
    local origin = vim.api.nvim_get_current_win()
    local view = h.open_view(proj)
    preview_entry(view, "bin.dat", "No preview for binary files")
    vim.api.nvim_set_current_win(view.panes.preview)
    h.press("<CR>")
    assert.is_true(h.wait(function()
      return vim.api.nvim_get_current_win() == origin
    end))
    assert.equals(proj .. "/bin.dat", vim.api.nvim_buf_get_name(0))
    assert.same({ 1, 0 }, vim.api.nvim_win_get_cursor(0))
  end)

  it("is an ordinary window, which gets its options back after a directory preview", function()
    h.write(proj .. "/sub/inner.txt", { "" })
    vim.o.number = true
    local signcolumn = vim.go.signcolumn
    local view = h.open_view(proj)
    preview_entry(view, "b.txt", "bee")
    assert.is_true(vim.wo[view.panes.preview].number)
    -- oil's window options (signcolumn = "no" by default) come with the directory's buffer
    preview_entry(view, "sub/", "inner.txt")
    preview_entry(view, "a.lua", "local x1 = 1")
    assert.equals(signcolumn, vim.wo[view.panes.preview].signcolumn)
    assert.is_true(vim.wo[view.panes.preview].number)
    vim.o.number = false
  end)
end)
