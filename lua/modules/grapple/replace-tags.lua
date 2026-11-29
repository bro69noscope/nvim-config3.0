local M = {}

local notyfi = Notyfi.bind()

---@param path string
---@param extra string[] diff options, e.g. { "--cached" }
---@return integer?
local function first_hunk_line(path, extra)
  local cmd = vim.list_extend(
    { "git", "-C", vim.fn.fnamemodify(path, ":h"), "diff", "-U0", "--no-color" },
    extra
  )
  local out = vim.fn.systemlist(vim.list_extend(cmd, { "--", path }))

  if vim.v.shell_error ~= 0 then
    return nil
  end

  for _, line in ipairs(out) do
    local start = line:match("^@@ %-%d+,?%d* %+(%d+)")
    if start then
      return math.max(tonumber(start), 1)
    end
  end

  return nil
end

---@param path string
---@return integer?
local function first_changed_line(path)
  return first_hunk_line(path, {}) or first_hunk_line(path, { "--cached" })
end

---@param scope? string
function M.load(scope)
  local ok, grapple = pcall(require, "grapple")
  if not ok then
    notyfi("Grapple not available", vim.log.levels.WARN)
    return nil
  end

  if scope and not grapple.app().scope_manager:exists(scope) then
    notyfi(("Unknown scope '%s'"):format(scope), vim.log.levels.WARN)
    return nil
  end

  return grapple
end

-- Delete the tags of `scope`, then tag `paths` in it.
---@param grapple table the grapple module
---@param paths string[] absolute file paths to tag, in tag order
---@param scope? string scope name to replace; nil: the active scope
---@param switch? boolean also make `scope` the active scope afterwards
---@param at_first_change? boolean put each tag's cursor on its file's first change
function M.replace(grapple, paths, scope, switch, at_first_change)
  grapple.reset({ scope = scope })
  for _, path in ipairs(paths) do
    local line = at_first_change and first_changed_line(path) or nil
    grapple.tag({ path = path, scope = scope, cursor = line and { line, 0 } or nil })
  end

  if switch and scope then
    grapple.use_scope(scope, { notify = false })
  end

  notyfi(("Tagged %d file(s)"):format(#paths))
end

return M
