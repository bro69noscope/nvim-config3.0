local notyfi = Notyfi.bind()
local shared_paths = require("config.dotfiles.shared-paths")

return {
  -- "iamcco/markdown-preview.nvim",
  "sammaji/markdown-preview.nvim", -- maintained fork
  enabled = true,
  cmd = { "MarkdownPreviewToggle", "MarkdownPreview", "MarkdownPreviewStop" },
  opts = function()
    -- nil falls back to the default browser
    local browser = shared_paths.path("opera_browser")
    return { browser = browser and { browser } or nil }
  end,
  ft = "markdown",
  keys = {
    {
      "<leader>mp",
      -- The server sets g:mkdp_clients_active when the page connects or closes.
      function()
        if vim.g.mkdp_clients_active == 1 then
          vim.cmd("MarkdownPreviewStop")
          notyfi("Markdown preview closed")
        else
          vim.cmd("MarkdownPreview")
        end
      end,
      ft = "markdown",
      desc = "MD preview in browser",
    },
  },
}
