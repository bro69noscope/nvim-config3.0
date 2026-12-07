-- Utilies for opening main file explorer
local M = {}

M.open_main_explorer = function()
  if MainFileExplorer == "neo-tree" then
    vim.cmd("Neotree show")
  elseif MainFileExplorer == "snacks" then
    local current_win = vim.api.nvim_get_current_win()
    require("modules.snacks.picker.explorer.open-with-flags").toggle()
    vim.defer_fn(function()
      if not vim.api.nvim_win_is_valid(current_win) then
        return
      end
      vim.api.nvim_set_current_win(current_win)
    end, 0)
  end
end

return M
