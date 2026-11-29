--- Lookups in the dotfiles/ parent repo that holds this config.
local M = {}

local notyfi = Notyfi.bind()
local paths_rel = "windows/shared/paths/paths.ini"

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

---@param key string paths.ini key
---@return string? nil and a warning when missing
function M.shared_path(key)
  local file = M.find(paths_rel)
  if not file then
    notyfi(paths_rel .. " not found", vim.log.levels.WARN)
    return nil
  end

  local paths = {}
  for _, line in ipairs(vim.fn.readfile(file)) do
    local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
    if k then
      paths[k] = v
    end
  end

  if paths[key] == nil then
    notyfi(("%s not found in %s"):format(key, file), vim.log.levels.WARN)
  end

  return paths[key]
end

return M
