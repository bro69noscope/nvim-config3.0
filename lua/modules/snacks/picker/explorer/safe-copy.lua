local M = {}

--- Given a target path, returns the same path if free, otherwise
--- name_1.ext, name_2.ext, ... (suffix inserted before the last extension)
local function next_available_path(path)
  local uv = vim.uv or vim.loop
  if not uv.fs_stat(path) then
    return path
  end

  local dir = vim.fs.dirname(path)
  local base = vim.fs.basename(path)
  local name, ext = base:match("^(.*)%.([^.]+)$")
  if not name then
    name, ext = base, nil
  end

  local count = 1
  local candidate
  repeat
    local suffix = "_" .. count
    local candidate_base = ext and (name .. suffix .. "." .. ext) or (name .. suffix)
    candidate = vim.fs.normalize(dir .. "/" .. candidate_base)
    count = count + 1
  until not uv.fs_stat(candidate)

  return candidate
end

--- Same as snacks' `explorer_paste`, but keep directories in the register: snacks filters the
--- entries with `filereadable()`, which returns 0 for a directory.
---@param picker snacks.Picker
local function explorer_paste(picker)
  local Actions = require("snacks.explorer.actions")
  local Tree = require("snacks.explorer.tree")

  local reg = vim.v.register or "+"
  local files = vim.split(vim.fn.getreg(reg) or "", "\n", { plain = true })
  files = vim.tbl_filter(function(file)
    return file ~= "" and vim.uv.fs_stat(file) ~= nil
  end, files)

  if #files == 0 then
    return Snacks.notify.warn(("The `%s` register does not contain any files"):format(reg))
  end
  local dir = picker:dir()
  Snacks.picker.util.copy(files, dir)
  Tree:refresh(dir)
  Tree:open(dir)
  Actions.update(picker, { target = dir })
end

function M.setup()
  local util = require("snacks.picker.util")
  local orig_copy_path = util.copy_path
  util.copy_path = function(from, to)
    return orig_copy_path(from, next_available_path(to))
  end

  require("snacks.explorer.actions").actions.explorer_paste = explorer_paste
end

return M
