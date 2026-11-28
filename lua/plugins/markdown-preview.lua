return {
  -- "iamcco/markdown-preview.nvim",
  "sammaji/markdown-preview.nvim", -- maintained fork
  cmd = { "MarkdownPreviewToggle", "MarkdownPreview", "MarkdownPreviewStop" },
  opts = {},
  ft = "markdown",
  keys = {
    {
      "<leader>mp",
      "<cmd>MarkdownPreviewToggle<cr>",
      ft = "markdown",
      desc = "MD preview in browser",
    },
  },
}
