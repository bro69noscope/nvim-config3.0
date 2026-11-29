vim.api.nvim_set_hl(0, "GrappleActive", { fg = "#ff6186", bold = true })
return {
  "cbochs/grapple.nvim",
  enabled = true,
  opts = function()
    return {
      scope = GrappleDefaultScope,
      scopes = {
        {
          name = GrappleReviewScope,
          desc = "Review tags (per git root)",
          -- The root comes from the cwd: only a cwd change can change it.
          cache = { event = "DirChanged" },
          resolver = function()
            local root = require("modules.grapple.review-scope").root()
            if not root then
              return
            end
            return root .. "#" .. GrappleReviewScope, root
          end,
        },
      },
      statusline = {
        active = "%%#GrappleActive#[%s]%%#StatusLine#",
        inactive = "%s",
        icon = "󰛢",
        include_icon = true,
      },
    }
  end,
  event = { "BufReadPost", "BufNewFile" },
  cmd = "Grapple",
  keys = {
    { "g<Space>", "<cmd>Grapple toggle<cr>", desc = "Grapple toggle tag" },
    {
      "gG",
      function()
        require("grapple").reset()
        require("grapple").tag()
      end,
      desc = "Grapple: wipe tags, add file",
    },
    {
      "g_",
      function()
        require("grapple").use_scope(GrappleReviewScope)
      end,
      desc = "Grapple use " .. GrappleReviewScope .. " scope",
    },
    {
      "g<m-u>",
      function()
        require("modules.grapple.review-scope").tag_unstaged()
      end,
      desc = "Grapple: review unstaged here",
    },
    {
      "g<m-s-u>",
      function()
        require("modules.grapple.review-scope").tag_unstaged(true)
      end,
      desc = "Grapple: review all unstaged",
    },
    {
      "g=",
      function()
        require("grapple").use_scope(GrappleDefaultScope)
      end,
      desc = "Grapple use default scope",
    },
    { "gL", "<cmd>Grapple toggle_tags<cr>", desc = "Grapple list tags" },
    { "gS", "<cmd>Grapple toggle_scopes<cr>", desc = "Grapple scopes" },
    { "g1", "<cmd>Grapple select index=1<cr>", desc = "Grapple select 1" },
    { "g2", "<cmd>Grapple select index=2<cr>", desc = "Grapple select 2" },
    { "g3", "<cmd>Grapple select index=3<cr>", desc = "Grapple select 3" },
    { "g4", "<cmd>Grapple select index=4<cr>", desc = "Grapple select 4" },
    { "g5", "<cmd>Grapple select index=5<cr>", desc = "Grapple select 5" },
    { "g6", "<cmd>Grapple select index=6<cr>", desc = "Grapple select 6" },
    { "g7", "<cmd>Grapple select index=7<cr>", desc = "Grapple select 7" },
    { "g8", "<cmd>Grapple select index=8<cr>", desc = "Grapple select 8" },
    { "g9", "<cmd>Grapple select index=9<cr>", desc = "Grapple select 9" },
    { "g0", "<cmd>Grapple select index=10<cr>", desc = "Grapple select 10" },
    { "<Right>", "<cmd>Grapple cycle forward<cr>", desc = "Grapple cycle forward" },
    { "<Left>", "<cmd>Grapple cycle backward<cr>", desc = "Grapple cycle backward" },
  },
}
