--- Reads flat .ini files: `[section]` headers, `key = value` lines, `;` comments.
local M = {}

---@param file string
---@param section string
---@return { key: string, value: string }[] entries in file order; empty when the section is missing
function M.read_section(file, section)
  local entries, current = {}, nil
  for _, line in ipairs(vim.fn.readfile(file)) do
    local name = line:match("^%s*%[(.-)%]%s*$")
    if name then
      current = name
    elseif current == section then
      local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
      if k then
        table.insert(entries, { key = k, value = v })
      end
    end
  end

  return entries
end

return M
