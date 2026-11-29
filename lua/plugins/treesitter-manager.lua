return {
  "romus204/tree-sitter-manager.nvim",
  dependencies = {}, -- tree-sitter CLI must be installed system-wide
  config = function()
    require("tree-sitter-manager").setup({
      languages = {
        autohotkey = {
          install_info = {
            url = "https://github.com/holy-tao/tree-sitter-autohotkey",
            files = { "src/parser.c" },
            branch = "main",
          },
        },
      },
      nohighlight = { "autohotkey" }, -- lsp is better
    })
  end,
}
