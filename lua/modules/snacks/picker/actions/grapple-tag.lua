local M = {}

local tags = require("modules.grapple.replace-tags")

---@param switch? boolean also make `scope` the active scope afterwards
---@param at_first_change? boolean put each tag's cursor on its file's first change
M.grapple_replace = function(picker, scope, switch, at_first_change)
  local sel = picker:selected({ fallback = true })
  local paths = {}

  for _, item in ipairs(sel) do
    local path = item.file and Snacks.picker.util.path(item)
    if path and not vim.tbl_contains(paths, path) then
      paths[#paths + 1] = path
    end
  end

  if #paths == 0 then
    return
  end

  local grapple = tags.load(scope)
  if not grapple then
    return
  end

  picker:close()
  tags.replace(grapple, paths, scope, switch, at_first_change)
end

return M
