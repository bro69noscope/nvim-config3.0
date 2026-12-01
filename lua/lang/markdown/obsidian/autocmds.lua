-- Settings for files in an Obsidian vault (a folder tree with a ".obsidian" folder at its root).

vim.api.nvim_create_autocmd("BufWinEnter", {
  group = vim.api.nvim_create_augroup("ObsidianVault", { clear = true }),
  callback = function(args)
    if vim.bo[args.buf].buftype ~= "" or not vim.fs.root(args.buf, ".obsidian") then
      return
    end

    vim.o.conceallevel = 2

    -- Obsidian renders hard-wrapped lines as ragged lines, so use soft wrap only.
    -- With textwidth 0, gq/gw would wrap at the window width.
    vim.bo[args.buf].textwidth = 999999
    vim.wo.wrap = true
    vim.wo.linebreak = true
  end,
})
