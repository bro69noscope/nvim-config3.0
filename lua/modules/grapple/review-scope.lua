local M = {}

local tags = require("modules.grapple.replace-tags")
local notyfi = Notyfi.bind()

---@return string?
function M.root()
  local git =
    vim.fs.find(".git", { path = vim.uv.cwd(), upward = true, stop = vim.uv.os_homedir() })[1]
  return git and vim.fs.dirname(git)
end

---@param cmd string[]
---@return string[]? fields NUL-separated stdout fields; nil: git failed
---@return string? err
local function git_z(cmd)
  local r = vim.system(cmd, { text = true }):wait()
  if r.code ~= 0 then
    return nil, vim.trim(r.stderr)
  end
  return vim.split(r.stdout, "\0", { trimempty = true })
end

-- Append the absolute paths of the files with unstaged changes in `repo` to `paths`.
---@param repo string
---@param paths string[]
---@param submodules boolean also recurse into the initialized submodules of `repo`
---@return string? err
local function collect_unstaged(repo, paths, submodules)
  -- --ignore-submodules: submodule is a directory, which would open in a "file browser" buffer
  local files, err = git_z({
    "git",
    "-C",
    repo,
    "diff",
    "--name-only",
    "--diff-filter=d",
    "--ignore-submodules",
    "-z",
  })
  if not files then
    return err
  end

  for _, rel in ipairs(files) do
    paths[#paths + 1] = vim.fs.joinpath(repo, rel)
  end

  if not submodules then
    return nil
  end

  -- Each entry: "<mode> <sha> <stage>\t<path>". Mode 160000 is a submodule (gitlink).
  local entries, ls_err = git_z({ "git", "-C", repo, "ls-files", "--stage", "-z" })
  if not entries then
    return ls_err
  end

  for _, entry in ipairs(entries) do
    local rel = entry:match("^160000 %x+ %d+\t(.+)$")
    local sub = rel and vim.fs.joinpath(repo, rel)
    -- A submodule that is not initialized is an empty folder (no .git). In it, git would find the
    -- parent repo and give the parent's paths, which `sub` would make wrong.
    if sub and vim.uv.fs_stat(vim.fs.joinpath(sub, ".git")) then
      err = collect_unstaged(sub, paths, true)
      if err then
        return err
      end
    end
  end
end

-- Replace the review tags with the files that have unstaged changes in the cwd's repository.
---@param submodules? boolean also tag the files with unstaged changes in its submodules (recursive)
function M.tag_unstaged(submodules)
  local root = M.root()
  if not root then
    return notyfi("Cwd is not in a git repository", vim.log.levels.WARN)
  end

  local paths = {}
  local err = collect_unstaged(root, paths, submodules == true)
  if err then
    return notyfi(err, vim.log.levels.ERROR)
  end

  if #paths == 0 then
    return notyfi("No unstaged changes")
  end

  local grapple = tags.load(GrappleReviewScope)
  if not grapple then
    return
  end

  tags.replace(grapple, paths, GrappleReviewScope, true, true)
end

return M
