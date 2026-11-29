local M = {}

local function selected_items(picker)
  return picker:selected({ fallback = true })
end

M.selected_paths = function(picker)
  local paths = {}

  for _, item in ipairs(selected_items(picker)) do
    local path = Snacks.picker.util.path(item)
    if path then
      table.insert(paths, path)
    end
  end

  if #paths == 0 then
    vim.notify("No path", vim.log.levels.WARN)
    return nil
  end
  return paths
end

local function entry_value(item)
  local path = Snacks.picker.util.path(item)
  if path then
    return (vim.fn.fnamemodify(path, ":."):gsub("\\", "/"))
  end

  if type(item.data) == "string" then
    return item.data
  end
  return item.text
end

local function yank(text, register)
  register = register or vim.v.register
  vim.fn.setreg(register, text)
  vim.notify('Yanked to "' .. register .. ":\n" .. text)
end

M.yank_entry = function(picker)
  local values = {}
  for _, item in ipairs(selected_items(picker)) do
    local value = entry_value(item)
    if value and value ~= "" then
      table.insert(values, value)
    end
  end

  if #values == 0 then
    vim.notify("No entry", vim.log.levels.WARN)
    return
  end
  yank(table.concat(values, "\n"))
end

local function to_slashes(path)
  return (path:gsub("\\", "/"))
end

local function relative_to(base_dir, path)
  local base_parts = vim.split(vim.fs.normalize(base_dir), "/", { trimempty = true })
  local path_parts = vim.split(vim.fs.normalize(path), "/", { trimempty = true })

  local function same(a, b)
    if OnWindows then
      return a:lower() == b:lower()
    end
    return a == b
  end

  local common = 0
  while
    common < #base_parts
    and common < #path_parts
    and same(base_parts[common + 1], path_parts[common + 1])
  do
    common = common + 1
  end

  if common == 0 then
    return to_slashes(path)
  end

  local parts = {}
  for _ = common + 1, #base_parts do
    table.insert(parts, "..")
  end
  vim.list_extend(parts, path_parts, common + 1)

  if #parts == 0 then
    return "."
  end
  return table.concat(parts, "/")
end

local function main_buffer_dir(picker)
  local buf = vim.api.nvim_win_get_buf(picker.main)
  local name = vim.api.nvim_buf_get_name(buf)
  if vim.bo[buf].buftype == "" and name ~= "" then
    return vim.fs.dirname(name)
  end

  vim.notify("Main window shows no file: path is relative to cwd", vim.log.levels.WARN)
  return vim.fn.getcwd()
end

local path_formats = {
  full = function(path)
    return to_slashes(path)
  end,

  cwd = function(path)
    return relative_to(vim.fn.getcwd(), path)
  end,

  git = function(path)
    local root = Snacks.git.get_root(path)
    if root == nil then
      return to_slashes(path)
    end
    return relative_to(root, path)
  end,

  buffer = function(path, _, picker)
    return relative_to(main_buffer_dir(picker), path)
  end,

  filename = function(path)
    return vim.fn.fnamemodify(path, ":t")
  end,

  line = function(path, item)
    local text = relative_to(vim.fn.getcwd(), path)
    if item.pos then
      return text .. ":" .. item.pos[1]
    end
    return text
  end,

  dir = function(path)
    return relative_to(vim.fn.getcwd(), vim.fs.dirname(path))
  end,
}

local function yank_paths(picker, format, no_ext, register)
  local texts = {}

  for _, item in ipairs(selected_items(picker)) do
    local path = Snacks.picker.util.path(item)
    if path then
      local text = path_formats[format](path, item, picker)

      if no_ext and vim.fn.isdirectory(path) == 0 then
        text = vim.fn.fnamemodify(text, ":r")
      end

      table.insert(texts, text)
    end
  end

  if #texts == 0 then
    vim.notify("No path", vim.log.levels.WARN)
    return
  end
  yank(table.concat(texts, "\n"), register)
end

-- NOTE: Keep each desc at 16 chars max. The snacks help window shows only 16 chars.
local path_yanks = {
  { key = "p", format = "full", desc = "full path", desc_no_ext = "full no-ext" },
  { key = "c", format = "cwd", desc = "rel cwd", desc_no_ext = "cwd no-ext" },
  { key = "g", format = "git", desc = "rel git", desc_no_ext = "git no-ext" },
  { key = "b", format = "buffer", desc = "rel buf", desc_no_ext = "buf no-ext" },
  { key = "f", format = "filename", desc = "fname", desc_no_ext = "fname noext" },
  { key = "l", format = "line", desc = "path:line" },
  { key = "d", format = "dir", desc = "parent dir" },
}

local path_yank_modes = {
  { action = "yank_path_", desc = "Yank ", lhs = "gy" },
  { action = "clip_path_", desc = "Clip ", lhs = "+", register = "+" },
}

M.path_yank = { actions = {}, keys = {} }
for _, mode in ipairs(path_yank_modes) do
  for _, spec in ipairs(path_yanks) do
    local name = mode.action .. spec.format
    local lhs = mode.lhs .. spec.key
    local lhs_no_ext = mode.lhs .. spec.key:upper()

    M.path_yank.actions[name] = function(picker)
      yank_paths(picker, spec.format, false, mode.register)
    end
    M.path_yank.keys[lhs] = { name, desc = mode.desc .. spec.desc }

    if spec.desc_no_ext then
      M.path_yank.actions[name .. "_no_ext"] = function(picker)
        yank_paths(picker, spec.format, true, mode.register)
      end
      M.path_yank.keys[lhs_no_ext] = { name .. "_no_ext", desc = mode.desc .. spec.desc_no_ext }
    end
  end
end

M.yank_branch = function(picker)
  local branches = {}

  for _, item in ipairs(selected_items(picker)) do
    local branch = item.branch or item.commit
    if branch then
      table.insert(branches, branch)
    end
  end

  if #branches == 0 then
    vim.notify("No branch", vim.log.levels.WARN)
    return
  end

  yank(table.concat(branches, "\n"))
end

return M
