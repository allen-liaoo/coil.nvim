local tree = require("coil.preview.tree")

describe("preview.tree", function()
  it("draws paths as a tree, adding the directories that aren't listed", function()
    local lines, dirs = tree.lines({
      "./",
      "./src/",
      "./src/a/b.txt",
      "./src/c.txt",
      "top.txt",
      "/abs/x",
    })
    assert.same({
      "src/",
      "  a/",
      "    b.txt",
      "  c.txt",
      "top.txt",
      "abs/",
      "  x",
    }, lines)
    assert.same({ 1, 2, 6 }, dirs)
  end)
end)
