--- Program paths shared with the dotfiles parent repo.
local M = {}

local notyfi = Notyfi.bind()
local paths_rel = "windows/shared/paths/paths.ini"

---@param section string
---@return { key: string, value: string }[]? entries
---@return string? file
local function read(section)
  local file = require("config.dotfiles.find").find(paths_rel)
  if not file then
    notyfi(paths_rel .. " not found", vim.log.levels.WARN)
    return nil
  end

  return require("config.dotfiles.ini").read_section(file, section), file
end

---@param key string [paths] key
---@return string? nil and a warning when missing
function M.path(key)
  local entries, file = read("paths")
  if not entries then
    return nil
  end

  for _, e in ipairs(entries) do
    if e.key == key then
      return e.value
    end
  end

  notyfi(("%s not found in %s"):format(key, file), vim.log.levels.WARN)
end

---@param section string
---@return string[] values in file order; empty and a warning when missing
function M.paths(section)
  local entries, file = read(section)
  if not entries then
    return {}
  end

  if #entries == 0 then
    notyfi(("[%s] not found or empty in %s"):format(section, file), vim.log.levels.WARN)
  end

  return vim.tbl_map(function(e)
    return e.value
  end, entries)
end

return M
