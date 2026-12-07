local M = {}

local TITLE = "LlmWorktreeMerge"
local CTX = "llm-worktreemerge"
local notify = require("config.notifylog").bind({ title = TITLE, ctx = CTX })

local UNTRACKED_LIMIT = 2000
local BACKUP_KEEP = 20
local PULLED = "refs/wt-pulled/"
local BACKUP_PREFIX = "refs/wt-backup/"
local BACKUP_NAME = "^" .. vim.pesc(BACKUP_PREFIX) .. "%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d%-%d%d%d$"
local LLM_BRANCH_PREFIX = "llm/"

---@class Worktree
---@field path string
---@field branch string? nil when the worktree has a detached HEAD
---@field is_main_wt boolean? true for the main worktree (first in `git worktree list`)

--- sha of a tree object: a snapshot of files, with no history
---@alias TreeSha string
--- sha of a tree of the index (write-tree): committed + staged files, no unstaged edits
---@alias StagedTree TreeSha
--- sha of a tree of all files on disk (working_tree): staged, unstaged and untracked
---@alias FilesTree TreeSha
--- sha of a commit object: a tree, its parents and a message
---@alias CommitSha string

--- One pull of llm into target
---@class Pull
---@field target Worktree the worktree that receives the pull (the cwd's worktree)
---@field llm Worktree the LLM worktree that the pull comes from
---@field llm_sha CommitSha? snapshot of llm's files, nil = no uncommitted changes (use its HEAD)
---@field staged StagedTree? target's staging before the pull, nil = nothing was staged
---@field hint string added to messages: how to get the staging back by hand
---@field review boolean? review pull: only the pulled code is unstaged after the pull

local in_flight = 0

---@param args string[]
---@param cwd string
---@param cb fun(r: vim.SystemCompleted)
---@param env? table<string, string> extra environment variables for this git call
---@param stdin? string written to git's standard input
local function git(args, cwd, cb, env, stdin)
  in_flight = in_flight + 1

  ---@param r vim.SystemCompleted
  local function on_exit(r)
    local cb_ok, cb_err = pcall(cb, r)
    in_flight = in_flight - 1
    if not cb_ok then
      error(cb_err, 0)
    end
  end

  local ok, err = pcall(
    vim.system,
    vim.list_extend({ "git" }, args),
    { cwd = cwd, text = true, env = env, stdin = stdin },
    vim.schedule_wrap(on_exit)
  )

  if not ok then
    in_flight = in_flight - 1
    error(err, 0)
  end
end

---@return boolean
local function busy()
  if in_flight == 0 then
    return false
  end
  notify(
    "Another LLM worktree command is still running, try again in a moment",
    vim.log.levels.WARN
  )
  return true
end

--- Snacks.picker.select that keeps busy() true while the picker is open
---@generic T
---@param items T[]
---@param opts table
---@param cb fun(choice: T?)
local function select(items, opts, cb)
  in_flight = in_flight + 1
  -- Snacks directly, not vim.ui.select: dressing.nvim replaces vim.ui.select, and it does not
  -- draw the highlight chunks of format_item
  local ok, err = pcall(Snacks.picker.select, items, opts, function(choice)
    -- cb starts its own git calls first, so the counter stays above 0 across the hand-over
    local cb_ok, cb_err = pcall(cb, choice)
    in_flight = in_flight - 1
    if not cb_ok then
      error(cb_err, 0)
    end
  end)
  if not ok then
    in_flight = in_flight - 1
    error(err, 0)
  end
end

---@param args string[]
---@param cwd string
---@param what string what the call was for, used in the error message
---@param cb fun(out: string)
local function must(args, cwd, what, cb)
  git(args, cwd, function(r)
    if r.code ~= 0 then
      return notify(("%s failed:\n%s"):format(what, vim.trim(r.stderr or "")), vim.log.levels.ERROR)
    end

    cb(vim.trim(r.stdout or ""))
  end)
end

---@param target Worktree
---@return string
local function target_key(target)
  -- All worktrees share the same refs, so a pull ref names the worktree that receives the pull. A
  -- linked worktree uses its branch name. The main worktree always uses "-main", whichever branch
  -- it has checked out. The "-" prevents a clash: a linked worktree can check out a branch named
  -- "main", and "main" would then point both at the same refs. A branch name cannot start with "-",
  -- so "-main" is safe.
  return target.is_main_wt and "-main" or assert(target.branch, "linked worktree has no branch")
end

--- What the last pull of llm into target brought in, the base of the next pull.
---@param target Worktree
---@param llm Worktree
---@return string
local function pulled_ref(target, llm)
  return PULLED .. llm.branch .. "@" .. target_key(target)
end

--- The undo point of target's last pull ("pull"), or the blob listing the files that pull left
--- conflicted, NUL-separated ("conflicts"), or the staging that stage_review removed, as a
--- commit whose parent is HEAD at that time ("staging"). One slot per target.
---
--- the pull ref is written by `save_undo`
--- the conflicts ref is written by `record_conflicts`
--- the staging ref is written by `stage_review`
---@param target Worktree
---@param type "pull"|"conflicts"|"staging"
---@return string
local function undo_ref(target, type)
  return "refs/wt-undo/@" .. target_key(target) .. "/" .. type
end

---@param cwd string
local function prune_backups(cwd)
  local list = { "for-each-ref", "--sort=-refname", "--format=%(refname)", BACKUP_PREFIX }
  git(list, cwd, function(r)
    if r.code ~= 0 then
      return Logger.warn("could not list old backups: " .. vim.trim(r.stderr or ""), CTX)
    end

    local refs = vim.tbl_filter(function(ref)
      return ref:match(BACKUP_NAME) ~= nil
    end, vim.split(r.stdout or "", "\n", { plain = true, trimempty = true }))

    if #refs > BACKUP_KEEP then
      local n = #refs - BACKUP_KEEP
      Logger.debug(("pruning %d old backups (keeping %d)"):format(n, BACKUP_KEEP), CTX)
    end

    for i = BACKUP_KEEP + 1, #refs do
      local old = vim.trim(refs[i])
      git({ "update-ref", "-d", old }, cwd, function(d)
        if d.code ~= 0 then
          local why = vim.trim(d.stderr or "")
          Logger.warn(("could not delete old backup %s: %s"):format(old, why), CTX)
        end
      end)
    end
  end)
end

---@return string
local function backup_ref()
  local sec, usec = vim.uv.gettimeofday()
  return BACKUP_PREFIX .. os.date("%Y%m%d-%H%M%S", sec) .. ("-%03d"):format(math.floor(usec / 1000))
end

---@param cwd string
---@param cb fun(tree: FilesTree?, err: string?) tree = all files on disk, untracked too
local function working_tree(cwd, cb)
  local idx = vim.fn.tempname()
  local env = { GIT_INDEX_FILE = idx }

  local function done(tree, err)
    os.remove(idx)
    cb(tree, err)
  end

  local function fail(r)
    done(nil, vim.trim(r.stderr or ""))
  end

  git({ "read-tree", "HEAD" }, cwd, function(a)
    if a.code ~= 0 then
      return fail(a)
    end

    git({ "add", "-A" }, cwd, function(b)
      if b.code ~= 0 then
        return fail(b)
      end

      git({ "write-tree" }, cwd, function(c)
        if c.code ~= 0 then
          return fail(c)
        end

        done(vim.trim(c.stdout))
      end, env)
    end, env)
  end, env)
end

--- snapshot without the untracked files check, see snapshot
---@param cwd string
---@param cb fun(sha: CommitSha?, err: string?, tree: FilesTree?)
local function take_snapshot(cwd, cb)
  working_tree(cwd, function(tree, err)
    if err then
      return cb(nil, err)
    end

    git({ "rev-parse", "HEAD^{tree}" }, cwd, function(d)
      if d.code ~= 0 then
        return cb(nil, vim.trim(d.stderr or ""))
      end

      if vim.trim(d.stdout) == tree then
        return cb(nil, nil, tree)
      end

      git({ "commit-tree", tree, "-p", "HEAD", "-m", "worktreemerge snapshot" }, cwd, function(e)
        if e.code ~= 0 then
          return cb(nil, vim.trim(e.stderr or ""))
        end

        cb(vim.trim(e.stdout), nil, tree)
      end)
    end)
  end)
end

--- Snapshot of all files on disk: staged, unstaged and untracked (not ignored). Fails when there
--- are too many untracked files.
--- - tree: those files as a tree. Same as HEAD's tree when nothing changed.
--- - sha: a commit of that tree, with HEAD as parent. nil when nothing changed.
---@param cwd string
---@param cb fun(sha: CommitSha?, err: string?, tree: FilesTree?)
local function snapshot(cwd, cb)
  git({ "ls-files", "--others", "--exclude-standard", "-z" }, cwd, function(u)
    local paths = u.code == 0 and vim.split(u.stdout, "\0", { plain = true, trimempty = true })
      or {}

    if #paths <= UNTRACKED_LIMIT then
      return take_snapshot(cwd, cb)
    end

    local per_dir = {}
    for _, p in ipairs(paths) do
      local top = p:match("^([^/]+)/") or "(top level)"
      per_dir[top] = (per_dir[top] or 0) + 1
    end

    local dirs = vim.tbl_keys(per_dir)
    table.sort(dirs, function(a, b)
      return per_dir[a] > per_dir[b]
    end)

    local top3 = vim.tbl_map(function(d)
      return ("%s (%d)"):format(d, per_dir[d])
    end, vim.list_slice(dirs, 1, 3))

    cb(
      nil,
      (
        "%d untracked files in %s (limit %d). Gitignore them, e.g. in .git/info/exclude, "
        .. "then retry. Biggest: %s"
      ):format(#paths, cwd, UNTRACKED_LIMIT, table.concat(top3, ", "))
    )
  end)
end

---@param cwd string
---@param cb fun(tree: StagedTree?, err: string?) tree nil + err nil = nothing staged
local function staged_tree(cwd, cb)
  git({ "write-tree" }, cwd, function(a)
    if a.code ~= 0 then
      return cb(nil, vim.trim(a.stderr or ""))
    end

    local tree = vim.trim(a.stdout)

    git({ "rev-parse", "HEAD^{tree}" }, cwd, function(b)
      if b.code ~= 0 then
        return cb(nil, vim.trim(b.stderr or ""))
      end

      if vim.trim(b.stdout) == tree then
        return cb(nil)
      end

      cb(tree)
    end)
  end)
end

--- Parse `git worktree list --porcelain`; the first entry is always the main checkout.
---@param out string
---@return Worktree[]
local function parse(out)
  local list, cur = {}, nil

  for line in out:gmatch("[^\r\n]+") do
    local p = line:match("^worktree (.+)$")

    if p then
      cur = { path = p }
      table.insert(list, cur)
    elseif cur then
      local b = line:match("^branch refs/heads/(.+)$")
      if b then
        cur.branch = b
      end
    end
  end

  if list[1] then
    list[1].is_main_wt = true
  end

  return list
end

---@param p string
---@return string
local function norm_path(p)
  p = vim.fs.normalize(p)
  return vim.fn.has("win32") == 1 and p:lower() or p
end

--- The worktree the cwd is in: the longest matching path, since LLM worktrees sit inside main
---@param list Worktree[]
---@param dir string
---@return Worktree?
local function worktree_at(list, dir)
  local d, found = norm_path(dir), nil

  for _, wt in ipairs(list) do
    local p = norm_path(wt.path)
    if (d == p or vim.startswith(d, p .. "/")) and (not found or #wt.path > #found.path) then
      found = wt
    end
  end

  return found
end

---@param cb fun(list: Worktree[], target: Worktree)
local function with_target(cb)
  local dir = vim.uv.cwd()
  if not dir then
    return notify("No working directory", vim.log.levels.ERROR)
  end

  git({ "worktree", "list", "--porcelain" }, dir, function(w)
    if w.code ~= 0 then
      return notify("Not a git repo: " .. dir, vim.log.levels.ERROR)
    end

    local list = parse(w.stdout)
    local target = worktree_at(list, dir)
    if not target then
      return notify("The cwd is in no worktree of this repo: " .. dir, vim.log.levels.ERROR)
    end

    if not target.is_main_wt and not target.branch then
      return notify(
        target.path .. " has a detached HEAD, check out a branch first",
        vim.log.levels.ERROR
      )
    end

    cb(list, target)
  end)
end

---@param target Worktree
---@return string
local function label(target)
  return target.is_main_wt and "main" or target_key(target)
end

---@param wt Worktree
---@param main Worktree
local function is_llm_path(wt, main)
  return wt ~= main and wt.path:find("/.claude/worktrees/", 1, true) ~= nil
end

---@param list Worktree[]
---@param main Worktree
---@return Worktree[]
local function llm_worktrees(list, main)
  return vim.tbl_filter(function(wt)
    return wt.branch and is_llm_path(wt, main)
  end, list)
end

---@param llm Worktree
---@param target Worktree
---@return boolean
local function is_for_target(llm, target)
  local branch = (llm.branch or ""):gsub("^" .. LLM_BRANCH_PREFIX, "")
  return target.branch ~= nil and vim.startswith(branch, target.branch)
end

---@type table<string, string>
local last_picked = {}

local LAST_ICON = "● "
local LAST_KEY = "<m-l>"
local backdrop = require("scripts.ui.create-backdrop-window")

---@param llm_wts Worktree[]
---@param target Worktree
---@param prompt string
---@param cb fun(llm: Worktree)
local function select_llm(llm_wts, target, prompt, cb)
  local last = vim.iter(llm_wts):find(function(llm)
    return llm.path == last_picked[target.path]
  end)

  local function done(llm)
    last_picked[target.path] = llm.path
    cb(llm)
  end

  local opts = {
    prompt = prompt .. " (" .. LAST_KEY .. " to pick " .. LAST_ICON .. "last)",
    format_item = function(llm, supports_chunks)
      local text = llm.branch .. "  (" .. llm.path .. ")"

      if not supports_chunks then
        return text
      end

      local icon = llm == last and LAST_ICON or (" "):rep(vim.fn.strdisplaywidth(LAST_ICON))
      local hl = not is_for_target(llm, target) and "Comment" or nil

      return { { icon, "SnacksPickerSpecial" }, { text, hl } }
    end,
  }

  local picked_last = false
  if last then
    opts.snacks = {
      actions = {
        pick_last = function(picker)
          -- the picker cannot confirm an item from here: close it, and the flag makes the
          -- callback use last instead of the nil choice that a close gives
          picked_last = true
          picker:close()
        end,
      },
      win = { input = { keys = { [LAST_KEY] = { "pick_last", mode = { "i", "n" } } } } },
    }
  end

  local bd = backdrop.open({ blend = 60 })

  select(llm_wts, opts, function(choice)
    choice = choice or (picked_last and last or nil)
    backdrop.close(bd)

    if choice then
      done(choice)
    end
  end)
end

-- LLM worktrees with a detached HEAD (checkout <sha>, mid-rebase, bisect...) have no branch
---@param list Worktree[]
---@param main Worktree
local function warn_detached(list, main)
  for _, wt in ipairs(list) do
    if not wt.branch and is_llm_path(wt, main) then
      notify(
        "Skipping " .. wt.path .. ": detached HEAD (mid-rebase, or checked out a commit/tag)",
        vim.log.levels.WARN
      )
    end
  end
end

---@param prompt string picker prompt, %s = the target's label
---@param cb fun(target: Worktree, llm: Worktree)
local function pick_llm_worktree(prompt, cb)
  with_target(function(list, target)
    local main = list[1]
    warn_detached(list, main)

    -- a target that is itself an LLM worktree can't pair with itself
    local llm_wts = vim.tbl_filter(function(llm)
      return llm ~= target
    end, llm_worktrees(list, main))

    if #llm_wts == 0 then
      return notify("No other LLM worktrees", vim.log.levels.WARN)
    end

    if #llm_wts == 1 then
      return cb(target, llm_wts[1])
    end

    select_llm(llm_wts, target, prompt:format(label(target)), function(choice)
      cb(target, choice)
    end)
  end)
end

---@param path string
---@return string?
local function read_file(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end

  local s = f:read("*a")
  f:close()

  return s
end

---@param path string
---@param s string
local function write_file(path, s)
  local f = assert(io.open(path, "wb"))
  f:write(s)
  f:close()
end

---@class DiffHunk
---@field head string the "@@ -a,b +c,d @@" line, newline included
---@field body string[] the hunk's lines, newlines included
---@field stage? boolean set when the hunk is missing from the other worktree

---@class DiffFile
---@field header string "diff --git" line up to the first hunk
---@field hunks DiffHunk[]

---@param text string
---@return DiffFile[]
local function parse_diff(text)
  local files, file, hunk = {}, nil, nil

  for line in text:gmatch("[^\n]*\n") do
    if line:find("^diff %-%-git ") then
      file = { header = line, hunks = {} }
      hunk = nil
      table.insert(files, file)
    elseif file and line:find("^@@ ") then
      hunk = { head = line, body = {} }
      table.insert(file.hunks, hunk)
    elseif hunk then
      table.insert(hunk.body, line)
    elseif file then
      file.header = file.header .. line
    end
  end

  return files
end

--- Rewrite a hunk header's new-side start. This way, it will fit a patch where some earlier hunks
--- of the same file were left out.
---@param head string hunk header, such as "@@ -20,5 +17,1 @@ name\n"
---@param delta integer the number of lines that the hunks kept before this one add to the file
---@return string head the header with the new start changed: "@@ -20,5 +16,1 @@ name\n"
---@return integer delta the delta for the next kept hunk: this delta + the lines this hunk adds
local function renumber(head, delta)
  local a, b, _, d, rest = head:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@(.*)$")

  a = tonumber(a)
  b = b == "" and 1 or tonumber(b)
  d = d == "" and 1 or tonumber(d)

  -- git counts the new start from the line before when a side is empty
  local adj = (b == 0 and 1) or (d == 0 and -1) or 0
  local new_start = a + adj + delta
  return ("@@ -%d,%d +%d,%d @@%s"):format(a, b, new_start, d, rest), delta + d - b
end

---@param header string
---@return string?
local function diff_path(header)
  local a, b = header:match("^diff %-%-git a/([^\n]+) b/([^\n]+)\n")
  if a and a == b then
    return a
  end
end

---@param hunk DiffHunk
---@return number lo
---@return number hi
local function changed_span(hunk)
  local c, d = hunk.head:match("^@@ %-%d+,?%d* %+(%d+),?(%d*) @@")
  local n = tonumber(c)

  if d == "0" then
    n = n + 1 -- pure deletion: git gives the line before the gap, we want the line after
  end

  local lo, hi = math.huge, -math.huge

  for _, line in ipairs(hunk.body) do
    local kind = line:sub(1, 1)
    if kind == " " then
      n = n + 1
    elseif kind == "+" then
      lo, hi = math.min(lo, n - 0.5), math.max(hi, n + 0.5)
      n = n + 1
    elseif kind == "-" then
      lo, hi = math.min(lo, n - 0.5), math.max(hi, n - 0.5)
    end
  end

  return lo, hi
end

---@alias LineRegion [number, number] { lo, hi }: line span with bounds between lines (linenum.5)

---@param text string diff output: each "\n@@ -a,b" hunk header gives one old-side region
---@return LineRegion[] regions
local function diff_regions(text)
  local regions = {}

  for a_str, b_str in text:gmatch("\n@@ %-(%d+),?(%d*) ") do
    local a = tonumber(a_str)
    local b = b_str == "" and 1 or tonumber(b_str)

    if b > 0 then
      table.insert(regions, { a - 0.5, a + b - 0.5 })
    else
      -- b == 0: lines were inserted after old line a
      table.insert(regions, { a + 0.5, a + 0.5 })
    end
  end

  return regions
end

-- true when the two LineRegions share a part. The order does not matter, and neither region must
-- be inside the other: { 7.5, 10.5 } overlaps { 4.5, 8.5 }. Two empty regions (insertion
-- points, lo == hi) overlap only at the same point.
---@return boolean
local function overlaps(lo1, hi1, lo2, hi2)
  if lo1 == hi1 and lo2 == hi2 then
    return lo1 == lo2
  end
  return lo1 < hi2 and lo2 < hi1
end

---@param target Worktree
---@param staged TreeSha? the index to set, nil = HEAD (nothing staged)
---@param cb fun(r: vim.SystemCompleted)
local function restore_staging(target, staged, cb)
  local reset = staged and { "read-tree", staged } or { "reset", "-q" }
  git(reset, target.path, cb)
end

---@class UndoMessage
---@field branch string branch of the LLM worktree that was pulled
---@field pulled CommitSha|"none" pulled mark before the pull, "none" = there was none
---@field review TreeSha? review pull only: pre-pull files + pulled code, + conflict markers if any
---@field prev CommitSha? review pull only: the undo point of the review pull before, on the same
--- HEAD. The review pulls linked this way are a chain. nil = this pull starts the chain

local UNDO_SUBJECT = "worktreemerge undo point"
local UNDO_KEYS = { "branch", "pulled", "review", "prev" }

---@param m UndoMessage
---@return string
local function undo_message(m)
  local lines = { UNDO_SUBJECT, "" }

  for _, key in ipairs(UNDO_KEYS) do
    if m[key] then
      table.insert(lines, key .. " " .. m[key])
    end
  end

  return table.concat(lines, "\n")
end

--- Parse the commit message created by `save_undo`
---@param text string
---@return UndoMessage? nil when text is not an undo point message
local function parse_undo_message(text)
  if text:match("^[^\n]*") ~= UNDO_SUBJECT then
    return nil
  end

  local m = {}
  for _, key in ipairs(UNDO_KEYS) do
    m[key] = text:match("\n" .. key .. " (%S+)")
  end

  if not (m.branch and m.pulled) then
    return nil
  end

  return m
end

---@class UndoPoint: UndoMessage
---@field ref string ref of the undo point commit, its tree is the target files before the pull
---@field sha CommitSha the undo point commit
---@field parents CommitSha[] HEAD at the pull, then the staging commit if any

---@param ref string the undo point's ref, or its sha for an earlier point of a chain
---@param out string the commit's "<sha>\n<parents>\n<message>"
---@return UndoPoint? point
---@return string? err
local function parse_point(ref, out)
  local sha, parent_line, contents = out:match("^([^\n]*)\n([^\n]*)\n(.*)$")
  local parents = vim.split(parent_line or "", " ", { plain = true, trimempty = true })
  local m = parse_undo_message(contents or "")

  if not m then
    local subject = (contents or ""):match("^[^\n]*")
    return nil, ("%s does not point to an undo point (commit message: %q)"):format(ref, subject)
  end

  -- `m.prev` is the last parent ONLY so that git gc keeps the chain. (added by `save_undo`)
  -- Remove it from the parents table, so that it is { HEAD, staging? } as the readers expect.
  if m.prev and parents[#parents] == m.prev then
    table.remove(parents)
  end

  ---@type UndoPoint
  return {
    ref = ref,
    sha = sha,
    parents = parents,
    branch = m.branch,
    pulled = m.pulled,
    review = m.review,
    prev = m.prev,
  }
end

---@param target Worktree
---@param cb fun(point: UndoPoint?, err: string?) point nil and err nil: there is no undo point
local function read_point(target, cb)
  local undo = undo_ref(target, "pull")
  local fmt = "--format=%(objectname)%0a%(parent)%0a%(contents)"
  git({ "for-each-ref", fmt, undo }, target.path, function(l)
    if l.code ~= 0 then
      return cb(nil, "Could not read " .. undo .. ": " .. vim.trim(l.stderr or ""))
    end

    if l.stdout == "" then
      return cb(nil)
    end

    cb(parse_point(undo, l.stdout))
  end)
end

---@param target Worktree
---@param point UndoPoint with a prev
---@param cb fun(prev: UndoPoint?, err: string?)
local function read_prev_point(target, point, cb)
  local sha = assert(point.prev)
  git({ "log", "-1", "--format=%H%n%P%n%B", sha }, target.path, function(l)
    if l.code ~= 0 then
      return cb(nil, "Could not read " .. sha .. ": " .. vim.trim(l.stderr or ""))
    end

    cb(parse_point(sha, l.stdout))
  end)
end

---@param target Worktree
---@param point UndoPoint
---@param cb fun(points: UndoPoint[]?, err: string?)
local function read_chain(target, point, cb)
  local points = { point }

  local function walk(p)
    if not p.prev then
      return cb(vim.iter(points):rev():totable())
    end

    read_prev_point(target, p, function(prev, err)
      if not prev then
        return cb(nil, err)
      end

      table.insert(points, prev)
      walk(prev)
    end)
  end

  walk(point)
end

---@param target Worktree
---@param point UndoPoint
---@param tree FilesTree target's files on disk now
---@param cb fun(undone: boolean)
local function pull_undone(target, point, tree, cb)
  local before = point.sha .. "^{tree}"

  ---@param rev string
  ---@param next fun(paths: string[])
  local function changed(rev, next)
    git({ "diff", "--name-only", "-z", before, rev }, target.path, function(d)
      if d.code ~= 0 then
        notify(
          "Could not check if a review pull was undone, the chain goes on:\n"
            .. vim.trim(d.stderr or ""),
          vim.log.levels.WARN
        )
        return cb(false)
      end

      next(vim.split(d.stdout, "\0", { plain = true, trimempty = true }))
    end)
  end

  changed(assert(point.review), function(c)
    if #c == 0 then
      return cb(false)
    end

    changed(tree, function(now)
      local pulled = {}
      for _, path in ipairs(c) do
        pulled[path] = true
      end

      for _, path in ipairs(now) do
        if pulled[path] then
          return cb(false)
        end
      end

      cb(true)
    end)
  end)
end

---@param p Pull
---@param tree FilesTree target's files on disk before the pull, from working_tree
---@param review TreeSha? review pull only: the merged tree, what send_review diffs the tweaks from
---@param cb fun()
local function save_undo(p, tree, review, cb)
  local target, llm, staged = p.target, p.llm, p.staged
  local what = "Saving the undo point (nothing changed yet)"

  ---@param next fun(prev: CommitSha?) the undo point of the pull before in the chain
  local function chain(next)
    if not review then
      return next(nil)
    end

    read_point(target, function(prev, err)
      if err then
        notify("The review pull starts a new chain, got err:\n" .. err, vim.log.levels.WARN)
      end

      if not (prev and prev.review) then
        return next(nil)
      end

      must({ "rev-parse", "HEAD" }, target.path, what, function(head)
        if head ~= prev.parents[1] then
          return next(nil)
        end

        local skipped = 0

        ---@param point UndoPoint
        local function link(point)
          pull_undone(target, point, tree, function(undone)
            if not undone then
              if skipped > 0 then
                notify(("%d undone review pull(s) left out of the chain"):format(skipped))
              end

              return next(point.sha)
              -- limitation: only undone pulls at the end of the chain are left out: the walk stops
              -- at the first pull still on disk, so an undone pull before that one stays in the
              -- chain, and its code will be staged.
            end

            skipped = skipped + 1

            if not point.prev then
              notify("The review pulls were undone: this review pull starts a new chain")
              return next(nil)
            end

            read_prev_point(target, point, function(before, rerr)
              if not before then
                local msg = "The review pull starts a new chain"
                  .. (rerr and "\ngot err: " .. rerr or "")
                notify(msg, vim.log.levels.WARN)
                return next(nil)
              end

              link(before)
            end)
          end)
        end

        link(prev)
      end)
    end)
  end

  chain(function(prev)
    git({ "rev-parse", "--verify", "-q", pulled_ref(target, llm) }, target.path, function(pr)
      local msg = undo_message({
        branch = llm.branch,
        pulled = pr.code == 0 and vim.trim(pr.stdout) or "none",
        review = review,
        prev = prev,
      })

      local function save(parents)
        local args = vim.list_extend({ "commit-tree", tree, "-p", "HEAD" }, parents)
        if prev then
          -- this parent is only here so that git gc keeps the chain
          vim.list_extend(args, { "-p", prev })
        end
        vim.list_extend(args, { "-m", msg })

        must(args, target.path, what, function(point)
          must({ "update-ref", undo_ref(target, "pull"), point }, target.path, what, function()
            local del = { "update-ref", "-d", undo_ref(target, "conflicts") }
            must(del, target.path, what, function()
              cb()
            end)
          end)
        end)
      end

      if not staged then
        return save({})
      end

      local wrap = { "commit-tree", staged, "-p", "HEAD", "-m", "worktreemerge staging" }
      must(wrap, target.path, what, function(s)
        save({ "-p", s })
      end)
    end)
  end)
end

---@param p Pull
local function record_pulled(p)
  local target, llm, llm_sha = p.target, p.llm, p.llm_sha

  local function save(commit)
    git({ "update-ref", pulled_ref(target, llm), commit }, target.path, function(r)
      if r.code ~= 0 then
        notify(
          "Could not record the pulled state:\n" .. vim.trim(r.stderr or ""),
          vim.log.levels.WARN
        )
      end
    end)
  end

  if llm_sha then
    return save(llm_sha)
  end

  git({ "rev-parse", llm.branch }, target.path, function(r)
    if r.code ~= 0 then
      return notify(
        "Could not record the pulled state:\n" .. vim.trim(r.stderr or ""),
        vim.log.levels.WARN
      )
    end
    save(vim.trim(r.stdout))
  end)
end

---@param p Pull
---@param base CommitSha what the previous pull brought in, or the common commit
local function pull_from_base(p, base)
  local target, llm, llm_sha = p.target, p.llm, p.llm_sha
  local staged, hint, review = p.staged, p.hint, p.review

  snapshot(target.path, function(target_sha, target_err, target_tree)
    if target_err then
      return notify(
        ("Could not snapshot %s, nothing changed:\n"):format(label(target)) .. target_err,
        vim.log.levels.ERROR
      )
    end

    local function merge()
      local args = {
        "merge-tree",
        "--write-tree",
        "-z",
        "--merge-base=" .. base,
        target_sha or "HEAD",
        llm_sha or llm.branch,
      }
      git(args, target.path, function(m)
        if m.code > 1 then -- 1 means conflicts
          return notify(
            "git merge-tree failed, nothing changed:\n" .. vim.trim(m.stderr or ""),
            vim.log.levels.ERROR
          )
        end

        -- NUL-separated: the merged tree, then one "<mode> <oid> <stage>\t<path>" entry per side
        -- of each conflicted file, up to an empty field (git's messages follow)
        local fields = vim.split(m.stdout or "", "\0", { plain = true })
        local result, stages, conflicts, seen = vim.trim(fields[1]), {}, {}, {}
        for i = 2, #fields do
          if fields[i] == "" then
            break
          end

          table.insert(stages, fields[i])
          local path = fields[i]:match("\t(.*)$")

          if path and not seen[path] then
            seen[path] = true
            table.insert(conflicts, path)
          end
        end

        --- Make git recognize the conflicts, so they can be resolved with git tooling. Without
        --- this, the files only hold the markers as text and git sees a normal edit (" M").
        ---@param cb fun(r: vim.SystemCompleted)
        local function mark_conflicts(cb)
          local info = {}

          for _, path in ipairs(conflicts) do
            -- mode 0 drops the path's normal entry
            table.insert(info, "0 " .. ("0"):rep(#result) .. "\t" .. path .. "\0")
          end

          for _, entry in ipairs(stages) do
            table.insert(info, entry .. "\0")
          end

          git({ "update-index", "-z", "--index-info" }, target.path, cb, nil, table.concat(info))
        end

        local function record_conflicts()
          local list = table.concat(conflicts, "\0")

          git({ "hash-object", "-w", "--stdin" }, target.path, function(h)
            if h.code ~= 0 then
              return Logger.warn("could not save the conflict list: " .. vim.trim(h.stderr), CTX)
            end

            local ref = undo_ref(target, "conflicts")
            git({ "update-ref", ref, vim.trim(h.stdout) }, target.path, function(u)
              if u.code ~= 0 then
                Logger.warn("could not save the conflict list: " .. vim.trim(u.stderr), CTX)
              end
            end)
          end, nil, list)
        end

        -- the worktree brought nothing target lacks, e.g. it undid the last pull: a merge keeps
        -- that undo, only a re-pull applies those changes again
        if result == target_tree then
          notify(
            ("Nothing new from %s since the last pull, %s unchanged"):format(
              llm.branch,
              label(target)
            )
          )
          record_pulled(p)
          return prune_backups(target.path)
        end

        local steps = {
          { "read-tree", "--reset", target_tree },
          -- --reset blanks the size/mtime of changed entries (a bare read-tree blanks every entry,
          -- so the refresh would rehash every file); step 3 compares those to the files to rule out
          -- unsaved edits, so without fresh values it refuses ("not uptodate")
          { "update-index", "-q", "--refresh" },
          { "read-tree", "-m", "-u", target_tree, result },
        }
        local index = review and target_tree or staged

        local function step(i)
          local s = steps[i]
          if not s then
            return restore_staging(target, index, function(z)
              local function done()
                record_pulled(p)
                prune_backups(target.path)
                vim.cmd("checktime")
              end

              if z.code ~= 0 then
                local err = vim.trim(z.stderr or "")
                notify(
                  "Merged, but restoring your staging failed:\n" .. err .. hint,
                  vim.log.levels.WARN
                )
                return done()
              end

              if #conflicts == 0 then
                if review then
                  local msg = "Review pull of %s: the unstaged changes are the pulled code."
                    .. " Tweak it, then `send_review` sends it back and reverts %s"
                  notify(msg:format(llm.branch, label(target)))
                  return done()
                end

                notify(
                  ("Merged %s into %s as unstaged changes%s"):format(
                    llm.branch,
                    label(target),
                    staged and ", your staged changes kept" or ""
                  )
                )
                return done()
              end

              mark_conflicts(function(c)
                local list = table.concat(conflicts, "\n")
                if c.code ~= 0 then
                  notify(
                    "Merged with conflicts, the files hold the markers but git does not list them"
                      .. " as conflicts:\n"
                      .. list
                      .. "\n"
                      .. vim.trim(c.stderr or "")
                      .. hint,
                    vim.log.levels.WARN
                  )
                else
                  record_conflicts()
                  notify(
                    "Merged with conflicts (resolvable with git tooling)\n" .. list .. hint,
                    vim.log.levels.WARN
                  )
                end
                done()
              end)
            end)
          end

          git(s, target.path, function(r)
            if r.code ~= 0 then
              return restore_staging(target, staged, function()
                local msg = "Could not apply the merge to %s, nothing changed (git %s):\n%s"
                notify(
                  msg:format(label(target), table.concat(s, " "), vim.trim(r.stderr or "")) .. hint,
                  vim.log.levels.ERROR
                )
                vim.cmd("checktime")
              end)
            end

            step(i + 1)
          end)
        end

        save_undo(p, target_tree, review and result or nil, function()
          step(1)
        end)
      end)
    end

    if not target_sha then
      return merge()
    end

    local backup = backup_ref()
    local what = "backing up " .. label(target)
    must({ "update-ref", backup, target_sha }, target.path, what, function()
      Logger.info(label(target) .. " backed up as " .. backup, CTX)
      merge()
    end)
  end)
end

---@class PullOpts
---@field again? boolean ignore the last pull and merge from the common commit
---@field review? boolean only the pulled code is unstaged, for send_review to send with our tweaks

---@param opts? PullOpts
function M.pull_from_llm_worktree(opts)
  opts = opts or {}
  if busy() then
    return
  end

  with_target(function(list, target)
    local main = list[1]
    warn_detached(list, main)

    local llm_wts = vim.tbl_filter(function(llm)
      return llm ~= target
    end, llm_worktrees(list, main))

    if #llm_wts == 0 then
      return notify("No LLM worktrees to pull from", vim.log.levels.WARN)
    end

    local function run(llm)
      staged_tree(target.path, function(staged, serr)
        if serr then
          return notify(
            ("Could not read %s's staging, nothing changed:\n"):format(label(target)) .. serr,
            vim.log.levels.ERROR
          )
        end

        local hint = ""
        if staged then
          hint = "\nYour staging from before the pull: git read-tree " .. staged
          Logger.info(label(target) .. "'s staged state saved as tree " .. staged, CTX)
        end

        snapshot(llm.path, function(llm_sha, llm_err)
          if llm_err then
            local msg = "Snapshot failed, merging committed work only:\n"
            notify(msg .. llm_err, vim.log.levels.WARN)
          end

          local ref = llm_sha or llm.branch

          ---@type Pull
          local p = {
            target = target,
            llm = llm,
            llm_sha = llm_sha,
            staged = staged,
            hint = hint,
            review = opts.review,
          }

          local function from_merge_base()
            git({ "merge-base", "HEAD", ref }, target.path, function(c)
              if c.code ~= 0 then
                local why = c.code == 1 and "no common commit" or vim.trim(c.stderr or "")
                return notify(
                  ("Could not find where %s started, nothing changed:\n%s"):format(llm.branch, why),
                  vim.log.levels.ERROR
                )
              end

              pull_from_base(p, vim.trim(c.stdout))
            end)
          end

          if opts.again then
            return from_merge_base()
          end

          git({ "rev-parse", "--verify", "-q", pulled_ref(target, llm) }, target.path, function(b)
            if b.code == 0 then
              return pull_from_base(p, vim.trim(b.stdout))
            end

            if opts.review then
              return from_merge_base()
            end

            -- first pull of this worktree: nothing recorded, let git find the common base
            local extra = llm_sha and " + uncommitted" or ""
            local into = label(target)
            Logger.info(("Squash-merging %s%s into %s..."):format(llm.branch, extra, into), CTX)

            working_tree(target.path, function(target_tree, target_err)
              if target_err then
                return notify(
                  ("Could not snapshot %s, nothing changed:\n"):format(into) .. target_err,
                  vim.log.levels.ERROR
                )
              end

              save_undo(p, target_tree, nil, function()
                git({ "merge", "--squash", "--autostash", ref }, target.path, function(r)
                  local out = vim.trim((r.stdout or "") .. "\n" .. (r.stderr or ""))

                  if r.code == 0 then
                    -- clean merge, but the autostash reapply can conflict
                    git({ "diff", "--name-only", "--diff-filter=U" }, target.path, function(u)
                      local unmerged = vim.trim(u.stdout or "")

                      if unmerged ~= "" then
                        record_pulled(p)
                        notify(
                          "Merged, but conflicts remain (resolve with git tooling, then"
                            .. " `git reset`):\n"
                            .. unmerged
                            .. hint,
                          vim.log.levels.WARN
                        )
                        return vim.cmd("checktime")
                      end

                      restore_staging(target, staged, function(z)
                        Logger.info("git merge output:\n" .. out, CTX)
                        record_pulled(p)

                        if z.code ~= 0 then
                          notify(
                            "Merged, but restoring your staging failed:\n"
                              .. vim.trim(z.stderr or "")
                              .. hint,
                            vim.log.levels.WARN
                          )
                        else
                          notify(
                            ("Merged %s into %s as unstaged changes%s"):format(
                              llm.branch,
                              label(target),
                              staged and ", your staged changes kept" or ""
                            )
                          )
                        end

                        vim.cmd("checktime")
                      end)
                    end)
                  else
                    -- merge failed: unmerged files = conflict, none = never ran
                    git({ "diff", "--name-only", "--diff-filter=U" }, target.path, function(u)
                      local unmerged = vim.trim(u.stdout or "")

                      if unmerged ~= "" then
                        record_pulled(p)
                        notify(
                          "Conflicts (resolve with git tooling, then `git reset`):\n"
                            .. unmerged
                            .. hint,
                          vim.log.levels.WARN
                        )
                      else
                        notify("Merge not applied:\n" .. out, vim.log.levels.ERROR)
                      end

                      vim.cmd("checktime")
                    end)
                  end
                end)
              end)
            end)
          end)
        end)
      end)
    end

    if #llm_wts == 1 then
      return run(llm_wts[1])
    end

    select_llm(llm_wts, target, ("Merge worktree into %s (unstaged)"):format(label(target)), run)
  end)
end

---@param target Worktree
---@param cb fun(point: UndoPoint, head: CommitSha) head: target's HEAD now
local function load_undo(target, cb)
  read_point(target, function(point, err)
    if err then
      return notify(err, vim.log.levels.ERROR)
    end

    if not point then
      return notify("No pull to undo", vim.log.levels.WARN)
    end

    local what = "rev-parse HEAD in " .. label(target)
    must({ "rev-parse", "HEAD" }, target.path, what, function(h)
      cb(point, h)
    end)
  end)
end

---@param target Worktree
---@param cb fun(point: UndoPoint)
local function read_undo(target, cb)
  load_undo(target, function(point, head)
    if head ~= point.parents[1] then
      local msg = "HEAD moved since the pull, not undoing. catch_up_pull moves the pull onto HEAD."
        .. " Files before the pull: git checkout %s -- ."
      return notify(msg:format(point.ref), vim.log.levels.WARN)
    end

    cb(point)
  end)
end

---@param target Worktree
---@param base CommitSha
---@param head CommitSha
---@param tree string tree-ish
---@param x? "ours" resolve conflicts with the side of head
---@param cb fun(tree: TreeSha?, err: string?)
local function rebase_tree(target, base, head, tree, x, cb)
  local args = { "merge-tree", "--write-tree", "--name-only" }
  if x then
    vim.list_extend(args, { "-X", x })
  end

  vim.list_extend(args, { "--merge-base=" .. base .. "^{tree}", head .. "^{tree}", tree })

  git(args, target.path, function(m)
    local lines = vim.split(m.stdout or "", "\n", { plain = true })

    if m.code == 0 then
      return cb(lines[1])
    end

    if m.code ~= 1 then
      return cb(nil, vim.trim(m.stderr or ""))
    end

    local files = {}
    for i = 2, #lines do
      if lines[i] == "" then
        break
      end
      table.insert(files, lines[i])
    end

    cb(nil, "conflicts with HEAD in:\n" .. table.concat(files, "\n"))
  end)
end

--- After commits on top of the HEAD of the last pull: move its undo point onto the new HEAD, so
--- undo_pull, send_review, stage_review and confirm_review work again.
function M.catch_up_pull()
  if busy() then
    return
  end

  with_target(function(_, target)
    load_undo(target, function(point, head)
      local old = point.parents[1]
      if head == old then
        return notify("The last pull is already on HEAD")
      end

      local what = "Moving the pull onto HEAD"

      local function rebase(name, tree, x, next)
        if not tree then
          return next(nil)
        end

        rebase_tree(target, old, head, tree, x, function(t, err)
          if not t then
            local msg = "Could not move %s onto HEAD, nothing changed: %s"
            return notify(msg:format(name, err), vim.log.levels.ERROR)
          end

          next(t)
        end)
      end

      local staging = point.parents[2] and point.parents[2] .. "^{tree}"

      rebase("the files before the pull", point.ref .. "^{tree}", nil, function(files_tree)
        rebase("the review result", point.review, nil, function(review)
          rebase("the staging before the pull", staging, "ours", function(staged)
            -- no `prev`: the earlier pulls of the chain stay on the old HEAD
            local msg = undo_message({
              branch = point.branch,
              pulled = point.pulled,
              review = review,
            })

            local function save(parents)
              local args = vim.list_extend({ "commit-tree", files_tree, "-p", head }, parents)
              vim.list_extend(args, { "-m", msg })

              must(args, target.path, what, function(new)
                must({ "update-ref", point.ref, new }, target.path, what, function()
                  notify("Moved the last pull of " .. point.branch .. " onto HEAD")
                end)
              end)
            end

            if not staged then
              return save({})
            end

            local wrap = { "commit-tree", staged, "-p", head, "-m", "worktreemerge staging" }
            must(wrap, target.path, what, function(s)
              save({ "-p", s })
            end)
          end)
        end)
      end)
    end)
  end)
end

---@param target Worktree
---@param point UndoPoint
---@param pulled? CommitSha|"none" pulled mark after the undo. Default: the mark before the pull
local function apply_undo(target, point, pulled)
  local name = label(target)
  local pulled_mark = pulled_ref(target, { path = "", branch = point.branch })
  pulled = pulled or point.pulled

  snapshot(target.path, function(msha, merr)
    if merr then
      return notify(
        ("Could not back up %s, nothing changed:\n"):format(name) .. merr,
        vim.log.levels.ERROR
      )
    end

    local backup = msha and backup_ref()
    local saved = backup and ("\nWhat %s had since the pull is saved as %s"):format(name, backup)
      or ""

    local steps = {
      { "add", "-A" },
      { "read-tree", "-u", "--reset", point.ref },
      point.parents[2] and { "read-tree", point.parents[2] } or { "reset", "-q" },
      pulled == "none" and { "update-ref", "-d", pulled_mark }
        or { "update-ref", pulled_mark, pulled },
      { "update-ref", "-d", point.ref },
      { "update-ref", "-d", undo_ref(target, "conflicts") },
    }

    local function step(i)
      local s = steps[i]
      if not s then
        notify(("%s is back to right before the pull of %s%s"):format(name, point.branch, saved))
        prune_backups(target.path)
        return vim.cmd("checktime")
      end

      git(s, target.path, function(r)
        if r.code ~= 0 then
          notify(
            ("Undo stopped at git %s:\n%s%s"):format(
              table.concat(s, " "),
              vim.trim(r.stderr or ""),
              saved
            ),
            vim.log.levels.ERROR
          )
          return vim.cmd("checktime")
        end

        step(i + 1)
      end)
    end

    if not backup then
      return step(1)
    end

    local what = ("Backing up %s (nothing changed)"):format(name)
    must({ "update-ref", backup, msha }, target.path, what, function()
      step(1)
    end)
  end)
end

--- Put the cwd's worktree back to right before its last pull: files on disk (untracked ones too),
--- staging, and the pulled worktree's pulled mark, so the next pull offers those changes again.
function M.undo_pull()
  if busy() then
    return
  end

  with_target(function(_, target)
    read_undo(target, function(point)
      local ask = "Undo the pull of %s into %s? Edits made since are discarded (backed up first)"
      if vim.fn.confirm(ask:format(point.branch, label(target)), "&Yes\n&No", 2) ~= 1 then
        return
      end
      apply_undo(target, point)
    end)
  end)
end

--- Put the index entry of each conflicted file back to what it was before the pull (unstaged if it
--- was not staged).
function M.restore_resolved_staging()
  if busy() then
    return
  end

  with_target(function(_, target)
    git({ "cat-file", "blob", undo_ref(target, "conflicts") }, target.path, function(c)
      if c.code ~= 0 then
        return notify("No conflicted pull to restore the staging of", vim.log.levels.WARN)
      end
      local paths = vim.split(c.stdout, "\0", { plain = true, trimempty = true })

      git({ "diff", "--name-only", "--diff-filter=U" }, target.path, function(u)
        local unmerged = vim.trim(u.stdout or "")

        if unmerged ~= "" then
          return notify("Resolve these first:\n" .. unmerged, vim.log.levels.WARN)
        end

        read_point(target, function(point, err)
          if not point then
            return notify(
              "Could not read the pull, nothing changed:\n" .. (err or "no undo point"),
              vim.log.levels.ERROR
            )
          end

          -- parent 2 = the staging before the pull, none = nothing was staged (parent 1 = HEAD)
          local source = point.parents[2] or point.parents[1]
          local restore = {
            "--literal-pathspecs",
            "restore",
            "--source=" .. source,
            "--staged",
            "--pathspec-from-file=-",
            "--pathspec-file-nul",
          }

          git(restore, target.path, function(r)
            if r.code ~= 0 then
              return notify(
                "Could not restore the staging:\n" .. vim.trim(r.stderr or ""),
                vim.log.levels.ERROR
              )
            end
            notify("Staging from before the pull restored for:\n" .. table.concat(paths, "\n"))
          end, nil, c.stdout)
        end)
      end)
    end)
  end)
end

---@param target Worktree
---@param llm Worktree
---@param on_done? fun() called once llm mirrors target and the pulled mark is written
local function sync_into(target, llm, on_done)
  if not target.branch then
    return notify(label(target) .. " has a detached HEAD", vim.log.levels.ERROR)
  end

  ---@param backup boolean false: llm loses nothing, so no backup ref is made
  local function mirror(llm_sha, llm_head, target_sha, target_head, backup)
    local ref = backup and backup_ref() or (llm_sha or llm_head)

    local save = backup and { "update-ref", ref, llm_sha or llm_head }
      or { "rev-parse", "--verify", "-q", ref }

    must(save, llm.path, "backing up the worktree", function()
      if backup then
        Logger.info("worktree backed up as " .. ref, CTX)
      end

      local steps = { { "reset", "--hard", target_sha or target_head }, { "clean", "-fd" } }
      if target_sha then
        table.insert(steps, { "reset", "-q", target_head })
      end

      local undo = { { "reset", "--hard", ref } }
      if llm_sha then
        table.insert(undo, { "reset", "-q", llm_head })
      end

      local function rollback(why)
        local function undo_step(i)
          local u = undo[i]
          if not u then
            return notify(
              why .. "\nThe worktree was restored from " .. ref .. ".",
              vim.log.levels.ERROR
            )
          end

          git(u, llm.path, function(r)
            if r.code ~= 0 then
              local msg = "%s\nRestoring failed too (git %s):\n%s\nRestore by hand: %s"
              return notify(
                msg:format(
                  why,
                  table.concat(u, " "),
                  vim.trim(r.stderr or ""),
                  "git reset --hard " .. ref
                ),
                vim.log.levels.ERROR
              )
            end

            undo_step(i + 1)
          end)
        end

        undo_step(1)
      end

      local function step(i)
        local s = steps[i]
        if not s then
          if backup then
            notify(
              (
                "%s now mirrors %s.\n"
                .. "What it had is saved as %s (restore files: git checkout %s -- .)"
              ):format(llm.branch, target.branch, ref, ref)
            )
            prune_backups(llm.path)
          else
            notify(
              ("%s was already mirroring %s. No backup was made"):format(llm.branch, target.branch)
            )
          end
          local mark = { "update-ref", pulled_ref(target, llm), target_sha or target_head }

          return git(mark, llm.path, function(u)
            if u.code ~= 0 then
              Logger.warn("could not record the mirrored state: " .. vim.trim(u.stderr), CTX)
            end

            if on_done then
              on_done()
            end
          end)
        end

        git(s, llm.path, function(r)
          if r.code ~= 0 then
            return rollback(
              ("git %s failed:\n%s"):format(table.concat(s, " "), vim.trim(r.stderr or ""))
            )
          end

          step(i + 1)
        end)
      end

      step(1)
    end)
  end

  local function do_merge()
    Logger.info(("Mirroring %s onto %s..."):format(target.branch, llm.branch), CTX)

    snapshot(llm.path, function(llm_sha, llm_err, llm_tree)
      if llm_err then
        return notify(
          "Could not snapshot the worktree, nothing changed:\n" .. llm_err,
          vim.log.levels.ERROR
        )
      end

      must({ "rev-parse", "HEAD" }, llm.path, "rev-parse HEAD in the worktree", function(llm_head)
        local what = "rev-parse HEAD in " .. label(target)

        must({ "rev-parse", "HEAD" }, target.path, what, function(target_head)
          snapshot(target.path, function(target_sha, target_err, target_tree)
            if target_err then
              return notify(
                ("Could not snapshot %s, nothing changed:\n"):format(label(target)) .. target_err,
                vim.log.levels.ERROR
              )
            end

            working_tree(llm.path, function(llm_tree_now, now_err)
              if now_err then
                return notify(
                  "Could not re-check the worktree, nothing changed:\n" .. now_err,
                  vim.log.levels.ERROR
                )
              end

              if llm_tree_now ~= llm_tree then
                return notify(
                  "The worktree changed while preparing, nothing was changed."
                    .. " Try to run again.",
                  vim.log.levels.WARN
                )
              end

              if llm_tree ~= target_tree then
                return mirror(llm_sha, llm_head, target_sha, target_head, true)
              end

              -- same files: back up only new commits that are not "review: ..."
              local log = { "log", "--format=%s", target_head .. ".." .. llm_head }
              git(log, llm.path, function(l)
                local subjects = vim.split(l.stdout or "", "\n", { trimempty = true })

                local own = vim.iter(subjects):any(function(s)
                  return not vim.startswith(s, "review: ")
                end)

                mirror(llm_sha, llm_head, target_sha, target_head, l.code ~= 0 or own)
              end)
            end)
          end)
        end)
      end)
    end)
  end

  if vim.uv.fs_stat(llm.path .. "/.git") then
    return do_merge()
  end

  Logger.warn("Worktree dir missing, recreating " .. llm.path, CTX)
  git({ "worktree", "prune" }, target.path, function()
    git({ "worktree", "add", llm.path, llm.branch }, target.path, function(a)
      if a.code ~= 0 then
        return notify(vim.trim(a.stderr), vim.log.levels.ERROR)
      end
      do_merge()
    end)
  end)
end

---@param target Worktree
---@param llm Worktree
---@param cb fun(unpulled: boolean?, err: string?)
local function has_unpulled(target, llm, cb)
  working_tree(llm.path, function(tree, err)
    if err then
      return cb(nil, err)
    end

    local function differs(rev)
      git({ "rev-parse", "--verify", "-q", rev .. "^{tree}" }, target.path, function(r)
        cb(r.code ~= 0 or vim.trim(r.stdout) ~= tree)
      end)
    end

    git({ "rev-parse", "--verify", "-q", pulled_ref(target, llm) }, target.path, function(m)
      if m.code == 0 then
        return differs(vim.trim(m.stdout))
      end

      git({ "merge-base", "HEAD", llm.branch }, target.path, function(b)
        if b.code ~= 0 then
          return cb(true)
        end

        differs(vim.trim(b.stdout))
      end)
    end)
  end)
end

function M.overwrite_llm_worktree()
  if busy() then
    return
  end

  pick_llm_worktree("Sync %s into:", function(target, llm)
    has_unpulled(target, llm, function(unpulled, err)
      if err then
        return notify(
          ("Could not read %s, nothing changed:\n%s"):format(llm.branch, err),
          vim.log.levels.ERROR
        )
      end

      if unpulled then
        local ask = "%s has changes that you did not pull into %s. Sync anyway? "
          .. "They are backed up first"
        if vim.fn.confirm(ask:format(llm.branch, label(target)), "&Yes\n&No", 2) ~= 1 then
          return
        end
      end

      sync_into(target, llm)
    end)
  end)
end

---@class SendReviewOpts
---@field copy_prompt? boolean also copies the LLM prompt to the clipboard

--- For use after a review pull. Sends all files of target to the LLM worktree that the review
--- pull came from: your edits, the pulled code and your tweaks. Then reverts target to before
--- the review pull.
---
--- The LLM worktree gets two commits on top of target's HEAD:
---   "review: before user tweaks": the files after the review pull (point.review)
---   "review: user tweaks": the files now. `git show HEAD` shows only your tweaks.
---@param opts? SendReviewOpts
function M.send_review(opts)
  opts = opts or {}
  if busy() then
    return
  end

  with_target(function(list, target)
    read_undo(target, function(point)
      if not point.review then
        return notify("The last pull was not a 'review' pull", vim.log.levels.WARN)
      end

      local llm
      for _, wt in ipairs(list) do
        if wt.branch == point.branch then
          llm = wt
        end
      end

      if not llm then
        return notify("No worktree has " .. point.branch .. " checked out", vim.log.levels.ERROR)
      end

      local ask = "Send %s to %s, then revert %s to before the review pull?"
      local name = label(target)
      if vim.fn.confirm(ask:format(name, llm.branch, name), "&Yes\n&No", 2) ~= 1 then
        return
      end

      working_tree(target.path, function(now, err)
        if err then
          return notify(
            ("Could not read %s, nothing changed:\n%s"):format(name, err),
            vim.log.levels.ERROR
          )
        end

        local function undo_review()
          apply_undo(target, point, point.ref)
        end

        sync_into(target, llm, function()
          if now == point.review then
            notify(("No tweaks: %s now mirrors %s"):format(llm.branch, name))
            return undo_review()
          end

          local what = "Committing the tweaks in " .. llm.branch
          local a =
            { "commit-tree", point.review, "-p", "HEAD", "-m", "review: before user tweaks" }

          must(a, llm.path, what, function(before)
            local b = { "commit-tree", now, "-p", before, "-m", "review: user tweaks" }

            must(b, llm.path, what, function(t)
              must({ "reset", "-q", t }, llm.path, what, function()
                local msg = ("Tweaks are %s's HEAD commit"):format(llm.branch)
                if opts.copy_prompt then
                  vim.fn.setreg(
                    "+",
                    "I reviewed the code."
                      .. " Run `git show HEAD` to see changes."
                      .. " Adjust the rest of the code to match them."
                      .. " Changes may also contain comments as instructions."
                  )
                  msg = msg .. ".\nLLM prompt copied"
                end
                notify(msg)
                undo_review()
              end)
            end)
          end)
        end)
      end)
    end)
  end)
end

---@class StageReviewOpts
---@field with_staged? boolean stage the pulled code on top of the pre-pull staging, not on HEAD
---@field all? boolean stage the code of all the review pulls of the chain, not only the last one

--- The line regions of the conflict blocks (<<<<<<< to >>>>>>>)
---@param text string
---@return LineRegion[]regions
local function marker_blocks(text)
  local blocks, start, n = {}, nil, 0

  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    n = n + 1
    if line:find("^<<<<<<<%s") or line == "<<<<<<<" then
      start = n
    elseif start and (line:find("^>>>>>>>%s") or line == ">>>>>>>") then
      table.insert(blocks, { start - 0.5, n + 0.5 })
      start = nil
    end
  end

  return blocks
end

local MARKER_RE = "^(<<<<<<<|=======|>>>>>>>)([[:space:]]|$)"

--- The merged tree of a review pull, with our resolution of each conflict block
---@param target Worktree
---@param point UndoPoint
---@param after string? tree-ish with the resolution: the files before the next pull of the chain.
--- nil = point is the last pull, the resolution is on disk
---@param cb fun(tree: TreeSha?, err: string?, note: string?)
local function review_result(target, point, after, cb)
  local review = assert(point.review)

  ---@param paths string[] the files that the pull left conflicted
  local function resolve(paths)
    local list = table.concat(paths, "\n")
    local idx = vim.fn.tempname()
    local env = { GIT_INDEX_FILE = idx }

    local function done(tree, err, note)
      os.remove(idx)
      cb(tree, err, note)
    end

    local function step(args, next, stdin)
      git(args, target.path, function(r)
        if r.code ~= 0 then
          return done(nil, vim.trim(r.stderr or ""))
        end

        next(r.stdout or "")
      end, env, stdin)
    end

    local blocks, whole = {}, {}

    local function scan(i, next)
      local path = paths[i]
      if not path then
        return next()
      end

      git({ "cat-file", "blob", review .. ":" .. path }, target.path, function(b)
        local found = b.code == 0 and marker_blocks(b.stdout) or {}
        if #found > 0 then
          blocks[path] = found
        else
          table.insert(whole, path)
        end

        scan(i + 1, next)
      end)
    end

    local function add_whole(next)
      if #whole == 0 then
        return next()
      end

      local add = after and { "--literal-pathspecs", "restore", "--source=" .. after, "--staged" }
        or { "--literal-pathspecs", "add", "-A" }
      vim.list_extend(add, { "--pathspec-from-file=-", "--pathspec-file-nul" })
      step(add, next, table.concat(whole, "\0"))
    end

    local skipped = 0

    local function add_resolutions(next)
      local block_paths = vim.tbl_keys(blocks)

      if #block_paths == 0 then
        return next()
      end

      local diff = { "--literal-pathspecs", "diff", "--no-color", "--no-ext-diff" }
      vim.list_extend(diff, { "--no-textconv", "--unified=0" })
      if after then
        -- the index is review: diff the trees. -R --cached would swap a/ and b/ in the headers.
        vim.list_extend(diff, { review, after })
      end
      table.insert(diff, "--")

      step(vim.list_extend(diff, block_paths), function(d)
        local parts = {}

        for _, f in ipairs(parse_diff(d)) do
          local regions = blocks[diff_path(f.header) or ""]
          local delta, kept = 0, {}

          for _, h in ipairs(f.hunks) do
            local r = diff_regions("\n" .. h.head)[1]
            -- no regions: the header path is not a key of blocks (not parsed, or quoted
            -- by git, such as "t\303\251.txt"). Keep all hunks: the whole file is staged.
            local touches = not regions
              or vim.iter(regions):any(function(b)
                return overlaps(r[1], r[2], b[1], b[2])
              end)

            if touches then
              local head
              head, delta = renumber(h.head, delta)
              table.insert(kept, head .. table.concat(h.body))
            else
              skipped = skipped + 1
            end
          end

          if #kept > 0 then
            table.insert(parts, f.header .. table.concat(kept))
          end
        end

        if #parts == 0 then
          return next()
        end

        local patch = vim.fn.tempname()
        write_file(patch, table.concat(parts))

        step({ "apply", "--cached", "--unidiff-zero", patch }, function()
          os.remove(patch)
          next()
        end)
      end)
    end

    step({ "read-tree", review }, function()
      scan(1, function()
        add_whole(function()
          add_resolutions(function()
            step({ "write-tree" }, function(tree)
              local from = after and "the next pull of the chain" or "disk"
              Logger.info(("staging the resolution from %s for:\n%s"):format(from, list), CTX)
              local fmt = "%d edit(s) made after the pull in conflicted files stay unstaged"
              local note = skipped > 0 and fmt:format(skipped) or nil
              done(vim.trim(tree), nil, note)
            end)
          end)
        end)
      end)
    end)
  end

  ---@param rev string? tree-ish to search, nil = the files on disk
  ---@param paths string[]
  ---@param cb2 fun(hits: string[]?, err: string?) the paths with conflict markers
  local function grep_markers(rev, paths, cb2)
    local grep = rev and { "--literal-pathspecs", "grep", "-lzE", MARKER_RE, rev, "--" }
      or { "--literal-pathspecs", "grep", "--untracked", "-lzE", MARKER_RE, "--" }

    git(vim.list_extend(grep, paths), target.path, function(g)
      if g.code == 1 then
        return cb2({})
      elseif g.code ~= 0 then
        return cb2(nil, vim.trim(g.stderr or ""))
      end

      local hits = vim.split(g.stdout, "\0", { plain = true, trimempty = true })
      cb2(vim.tbl_map(function(hit)
        -- a tree-ish prefixes each path with "<tree-ish>:"
        return rev and hit:sub(#rev + 2) or hit
      end, hits))
    end)
  end

  if after then
    local names = { "diff", "--name-only", "-z", point.sha .. "^{tree}", review }
    return git(names, target.path, function(n)
      if n.code ~= 0 then
        return cb(nil, vim.trim(n.stderr or ""))
      end

      local changed = vim.split(n.stdout, "\0", { plain = true, trimempty = true })
      if #changed == 0 then
        return cb(review)
      end

      grep_markers(review, changed, function(paths, err)
        if not paths then
          return cb(nil, err)
        end

        if #paths == 0 then
          return cb(review)
        end

        grep_markers(after, paths, function(left, lerr)
          if not left then
            return cb(nil, lerr)
          end

          if #left > 0 then
            local msg = "Before the next pull, the pull of %s still had conflict markers in:\n%s"
            return cb(nil, msg:format(point.branch, table.concat(left, "\n")))
          end

          resolve(paths)
        end)
      end)
    end)
  end

  git({ "cat-file", "blob", undo_ref(target, "conflicts") }, target.path, function(conflicts)
    if conflicts.code ~= 0 then
      return cb(review)
    end

    local paths = vim.split(conflicts.stdout, "\0", { plain = true, trimempty = true })

    git({ "diff", "--name-only", "--diff-filter=U" }, target.path, function(u)
      local unmerged = vim.trim(u.stdout or "")

      if unmerged ~= "" then
        return cb(nil, "Resolve these first:\n" .. unmerged)
      end

      grep_markers(nil, paths, function(left, err)
        if not left then
          return cb(nil, err)
        end

        if #left > 0 then
          return cb(nil, "These files still have conflict markers:\n" .. table.concat(left, "\n"))
        end

        resolve(paths)
      end)
    end)
  end)
end

--- After a review pull: stage the pulled code. The files on disk do not change. When a pulled hunk
--- conflicts with what it is staged on, the pulled side wins. -> A current limitation is that this
--- hunk can then also stage some unstaged lines next to it.
---
--- If the review pull had conflicts, your resolution of each conflict block is staged from disk.
--- Other changes that you made to these files after the pull stay unstaged, except on lines next
--- to a block.
---
--- opts:
--- - `default`: the index is HEAD + the pulled code. Staging from before the pull is saved, so
--- restore_staging_after_review puts it back after you commit.
---
--- - `all`: the review pulls on the same HEAD are a chain. Stage the code of each of them, one pull
--- after the other. A pull whose code you undid by hand is left out of the chain.
---@param opts? StageReviewOpts
function M.stage_review(opts)
  opts = opts or {}
  if busy() then
    return
  end

  with_target(function(_, target)
    read_undo(target, function(point)
      if not point.review then
        return notify("The last pull was not a review pull", vim.log.levels.WARN)
      end

      local function fail(err)
        notify("Could not stage the pulled code, nothing changed:\n" .. err, vim.log.levels.ERROR)
      end

      ---@param next fun(points: UndoPoint[]) the pulls to stage, the first pull first
      local function with_points(next)
        if not opts.all then
          return next({ point })
        end

        return read_chain(target, point, function(points, err)
          if not points then
            return fail(err)
          end

          next(points)
        end)
      end

      with_points(function(points)
        local staging = points[1].parents[2]
        local ours = opts.with_staged and staging and staging .. "^{tree}" or "HEAD^{tree}"
        local notes = {}

        ---@param i integer
        ---@param tree string tree-ish
        ---@param next fun(tree: string)
        local function add_pull(i, tree, next)
          local p = points[i]
          if not p then
            return next(tree)
          end

          local after = points[i + 1] and points[i + 1].sha .. "^{tree}"

          review_result(target, p, after, function(theirs, err, note)
            if not theirs then
              return fail(err)
            end

            table.insert(notes, note)

            -- the pulled code: what the pull changed from the files right before it
            local args = {
              "merge-tree",
              "--write-tree",
              "--name-only",
              "-X",
              "theirs",
              "--merge-base=" .. p.sha .. "^{tree}",
              tree,
              theirs,
            }

            git(args, target.path, function(m)
              local lines = vim.split(m.stdout or "", "\n", { plain = true })

              if m.code ~= 0 then
                -- Current limitation: code 1: conflicts that -X theirs can't resolve. -X theirs
                -- only picks between lines, not files. For example, the pull changed a new file
                -- that we did not stage: the file is in base and theirs but not in ours, so it is
                -- modify/delete. TODO: prio4: find workaround (prompt to stage ?)
                local files = {}

                for j = 2, #lines do
                  if lines[j] == "" then
                    break
                  end
                  table.insert(files, lines[j])
                end

                local unresolved = "-X theirs could not resolve these conflicts:\n"
                  .. table.concat(files, "\n")
                return fail(m.code == 1 and unresolved or vim.trim(m.stderr or ""))
              end

              add_pull(i + 1, lines[1], next)
            end)
          end)
        end

        add_pull(1, ours, function(tree)
          local name = label(target)
          local what = "Staging the pulled code in " .. name
          local code = #points == 1 and "the pulled code"
            or ("the code of the %d review pulls on HEAD"):format(#points)
          local note = #notes > 0 and table.concat(notes, "\n") or nil

          local function stage()
            restore_staging(target, tree, function(r)
              if r.code ~= 0 then
                return notify(
                  what .. " failed:\n" .. vim.trim(r.stderr or ""),
                  vim.log.levels.ERROR
                )
              end

              local msg = opts.with_staged
                  and ("Staged %s on top of your pre-pull staging"):format(code)
                or ("Staged only %s. After you commit, `restore_staging_after_review`"):format(
                    code
                  )
                  .. " puts your staging from before the pull back"

              notify(msg .. ". Check git diff --cached" .. (note and "\n" .. note or ""))
            end)
          end

          local saved = undo_ref(target, "staging")
          if opts.with_staged or not staging then
            return must({ "update-ref", "-d", saved }, target.path, what, stage)
          end
          must({ "update-ref", saved, staging }, target.path, what, stage)
        end)
      end)
    end)
  end)
end

--- After we commit what stage_review staged: put our staging from before the review pull back on
--- top of the current index. Where it touches the same lines as the index, the index wins, so
--- nothing staged is lost. Can run again: the saved staging stays until the next stage_review.
---@class RestoreStagingOpts
---@field only_saved? boolean unstage everything first: the index becomes HEAD + the saved staging
---@param opts? RestoreStagingOpts
function M.restore_staging_after_review(opts)
  opts = opts or {}
  if busy() then
    return
  end

  with_target(function(_, target)
    local saved = undo_ref(target, "staging")
    git({ "rev-parse", "--verify", "-q", saved }, target.path, function(s)
      if s.code ~= 0 then
        return notify(
          "No staging saved. After a review pull, run stage_review and commit, then run this",
          vim.log.levels.WARN
        )
      end

      local staging = vim.trim(s.stdout)
      local what = "Restoring the staging"

      must({ "write-tree" }, target.path, what, function(index)
        local args = {
          "merge-tree",
          "--write-tree",
          "-X",
          "ours",
          "--merge-base=" .. staging .. "^",
          opts.only_saved and "HEAD" or index,
          staging,
        }

        must(args, target.path, what, function(out)
          local tree = out:match("^[^\n]*")

          restore_staging(target, tree, function(r)
            if r.code ~= 0 then
              return notify(what .. " failed:\n" .. vim.trim(r.stderr or ""), vim.log.levels.ERROR)
            end

            local msg = "Added your staging from before the review pull to what is staged now"
            if opts.only_saved then
              msg = table.concat({
                "Unstaged everything, then staged only your staging from before the review pull",
                "To get the replaced staging back: git read-tree " .. index,
              }, "\n")
            end

            notify(msg)
          end)
        end)
      end)
    end)
  end)
end

--- After a review pull: accept and keep the pulled code unstaged.
function M.confirm_review()
  if busy() then
    return
  end

  with_target(function(_, target)
    read_undo(target, function(point)
      if not point.review then
        return notify("The last pull was not a review pull", vim.log.levels.WARN)
      end

      local what = "Confirming the review"

      must({ "write-tree" }, target.path, what, function(index)
        restore_staging(target, point.parents[2], function(r)
          if r.code ~= 0 then
            return notify(what .. " failed:\n" .. vim.trim(r.stderr or ""), vim.log.levels.ERROR)
          end

          notify(table.concat({
            "Kept the pulled code unstaged, and put the staging from before the pull back",
            "To get the replaced staging, right from before the confirm, back:",
            "git read-tree " .. index,
          }, "\n"))
        end)
      end)
    end)
  end)
end

-- Stage every unstaged changes in current worktree that the LLM worktree does not have.
function M.stage_unshared_hunks()
  if busy() then
    return
  end

  pick_llm_worktree("Stage hunks of %s missing from:", function(target, llm)
    if not vim.uv.fs_stat(llm.path .. "/.git") then
      return notify("Worktree dir missing: " .. llm.path, vim.log.levels.ERROR)
    end

    local index_before, index_err, index_read
    staged_tree(target.path, function(tree, err)
      index_before, index_err, index_read = tree, err, true
    end)

    local diff_file = vim.fn.tempname()
    git(
      {
        "diff",
        "--no-color",
        "--no-ext-diff",
        "--no-textconv",
        "--unified=0",
        "--output=" .. diff_file,
      },
      target.path,
      function(d)
        local text = read_file(diff_file) or ""
        os.remove(diff_file)

        if d.code ~= 0 then
          return notify("git diff failed:\n" .. vim.trim(d.stderr), vim.log.levels.ERROR)
        end

        local files = parse_diff(text)

        ---@type { file: DiffFile, hunk: DiffHunk }[]
        local tasks = {}
        for _, f in ipairs(files) do
          for _, h in ipairs(f.hunks) do
            table.insert(tasks, { file = f, hunk = h })
          end
        end

        if #tasks == 0 then
          return notify("No unstaged hunks in " .. label(target))
        end

        local skipped = {}
        local function warn_skipped()
          if #skipped == 0 then
            return
          end

          local msg = "%d file(s) NOT compared (renamed, special path or unreadable),"
            .. " hunks left unstaged:\n  %s"
          notify(msg:format(#skipped, table.concat(skipped, "\n  ")), vim.log.levels.WARN)
        end

        local function stage()
          warn_skipped()
          local parts, staged, nfiles, shared, uncompared = {}, 0, 0, 0, 0

          for _, f in ipairs(files) do
            for _, h in ipairs(f.hunks) do
              if h.stage == false then
                shared = shared + 1
              elseif h.stage == nil then
                uncompared = uncompared + 1
              end
            end
          end

          local uncompared_note = uncompared > 0 and (", %d not compared"):format(uncompared) or ""

          for _, f in ipairs(files) do
            local delta, kept = 0, {}

            for _, h in ipairs(f.hunks) do
              if h.stage then
                local head
                head, delta = renumber(h.head, delta)
                table.insert(kept, head .. table.concat(h.body))
                staged = staged + 1
              end
            end

            if #kept > 0 then
              nfiles = nfiles + 1
              table.insert(parts, f.header .. table.concat(kept))
            end
          end

          if staged == 0 then
            return notify(
              ("Nothing to stage: %d of %d unstaged hunk(s) are already in %s%s"):format(
                shared,
                #tasks,
                llm.branch,
                uncompared_note
              )
            )
          end

          if not vim.wait(2000, function()
            return index_read
          end, 10) then
            return notify(
              "Could not read the index (timed out), nothing staged.",
              vim.log.levels.ERROR
            )
          end

          if index_err then
            return notify(
              "Could not read the index, nothing staged:\n" .. index_err,
              vim.log.levels.ERROR
            )
          end

          staged_tree(target.path, function(index_now, now_err)
            if now_err then
              return notify(
                "Could not read the index, nothing staged:\n" .. now_err,
                vim.log.levels.ERROR
              )
            end

            if index_now ~= index_before then
              return notify(
                "The index changed while checking hunks, nothing staged. Run it again.",
                vim.log.levels.WARN
              )
            end

            local patch = vim.fn.tempname()
            write_file(patch, table.concat(parts))

            git({ "apply", "--cached", "--unidiff-zero", patch }, target.path, function(r)
              os.remove(patch)

              if r.code ~= 0 then
                return notify(
                  "git apply --cached failed, nothing staged:\n" .. vim.trim(r.stderr),
                  vim.log.levels.ERROR
                )
              end

              notify(
                ("Staged %d of %d hunk(s) in %d file(s); %d already in %s stay unstaged%s"):format(
                  staged,
                  #tasks,
                  nfiles,
                  shared,
                  llm.branch,
                  uncompared_note
                )
              )
            end)
          end)
        end

        local progress_id

        ---@param done integer files checked so far
        ---@param status "running"|"success"|"failed"
        local function progress(done, status)
          local msg = ("checked %d/%d files"):format(done, #files)

          progress_id = vim.api.nvim_echo({ { msg } }, false, {
            id = progress_id,
            kind = "progress",
            source = CTX,
            title = TITLE,
            status = status,
            percent = math.floor(done / #files * 100),
          })
        end

        local function check_file(i)
          local f = files[i]
          progress(i - 1, f and "running" or "success")

          if not f then
            return stage()
          end

          local path = diff_path(f.header)
          if not path then
            table.insert(skipped, vim.trim(f.header:match("^[^\n]*")))
            return check_file(i + 1)
          end

          ---@param is_shared fun(h: DiffHunk): boolean
          local function finish(is_shared)
            for _, h in ipairs(f.hunks) do
              h.stage = not is_shared(h)
              Logger.debug(
                ("%s %s: %s"):format(
                  path,
                  vim.trim(h.head),
                  h.stage and "missing from worktree, will stage"
                    or "already in worktree, stays unstaged"
                ),
                CTX
              )
            end

            check_file(i + 1)
          end

          local target_file, llm_file = target.path .. "/" .. path, llm.path .. "/" .. path
          local mtext, wtext = read_file(target_file), read_file(llm_file)

          if f.header:find("\ndeleted file mode", 1, true) then
            return finish(function()
              return wtext == nil
            end)
          elseif mtext == nil then
            table.insert(skipped, path)
            return check_file(i + 1)
          elseif wtext == nil then
            return finish(function()
              return false
            end)
          elseif mtext == wtext then
            return finish(function()
              return true
            end)
          end

          git(
            {
              "diff",
              "--no-index",
              "--no-color",
              "--no-ext-diff",
              "--no-textconv",
              "--unified=0",
              "--ignore-space-at-eol",
              "--",
              target_file,
              llm_file,
            },
            target.path,
            function(r)
              -- 0 = same, 1 = they differ; anything else says nothing about the worktree
              if r.code ~= 0 and r.code ~= 1 then
                progress(i - 1, "failed")
                return notify(
                  ("git diff --no-index failed (exit %d), nothing staged:\n%s"):format(
                    r.code,
                    vim.trim(r.stderr or "")
                  ),
                  vim.log.levels.ERROR
                )
              end

              local regions = diff_regions(r.stdout or "")

              finish(function(h)
                local lo, hi = changed_span(h)
                for _, g in ipairs(regions) do
                  if overlaps(lo, hi, g[1], g[2]) then
                    return false
                  end
                end

                return true
              end)
            end
          )
        end

        check_file(1)
      end
    )
  end)
end

return M
