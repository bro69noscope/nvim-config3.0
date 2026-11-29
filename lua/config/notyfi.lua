--- The config's own notify: its title is the path of the config file that sends it, so a popup is
--- not mistaken for plugin output.
local M = {}

---@class NotyfiOpts
---@field log? boolean also write the message to the Logger file

---@param opts? NotyfiOpts
---@return fun(msg: string, level?: integer)
function M.bind(opts)
  opts = opts or {}
  local file = debug.getinfo(2, "S").source:gsub("^@", "")
  local title = "["
    .. vim.fs.basename(vim.fs.dirname(file))
    .. "/"
    .. vim.fn.fnamemodify(file, ":t:r")
    .. "]"

  if opts.log then
    return require("config.notifylog").bind({ title = title, ctx = title })
  end

  return function(msg, level)
    vim.notify(msg, level, { title = title })
  end
end

return M
