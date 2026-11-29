--- Locates files in the dotfiles/ parent repo that holds this config.
local M = {}

---@param rel string relative to a dotfiles/ ancestor
---@return string? nearest match
function M.find(rel)
  local src = debug.getinfo(1, "S").source:sub(2)
  src = vim.uv.fs_realpath(src) or src

  for dir in vim.fs.parents(src) do
    local p = dir .. "/" .. rel
    if vim.uv.fs_stat(p) then
      return p
    end
  end
end

return M
