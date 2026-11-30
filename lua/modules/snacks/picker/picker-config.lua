local M = {}

M.path_inserts = require("modules.snacks.picker.actions.insert-paths")
M.yank_entries = require("modules.snacks.picker.actions.yank-entries")
M.setup_picker_keys = require("modules.snacks.picker.keys.setup-picker-keys")
M.case_aware_grep = require("modules.snacks.picker.finders.case-aware-grep")
M.patched_jumps = require("modules.snacks.picker.finders.patched-jumps")
M.filter_builtins = require("modules.snacks.picker.filters.filter-builtins")
M.explorer_config = require("modules.snacks.picker.explorer.explorer-config")
M.setup_flash = require("modules.snacks.picker.setup-flash")
M.input_grep_globs = require("modules.snacks.picker.actions.input-grep-globs")
M.toggle_and_search = require("modules.snacks.picker.actions.toggle-grep-and-search")
M.toggle_smartcase = require("modules.snacks.picker.actions.toggle-smartcase").toggle_case
M.append_to_qflist = require("modules.snacks.picker.actions.append-to-qflist").qflist_append
M.grapple_replace = require("modules.snacks.picker.actions.grapple-tag").grapple_replace
M.persist_flags = require("modules.snacks.picker.persist-flags")
M.grep_actions = require("modules.snacks.picker.actions.grep-actions")
M.git_status_all = require("modules.snacks.picker.sources.git-status-all")
M.rescope_picker = require("modules.snacks.picker.actions.rescope-picker").rescope
M.open_image = require("modules.snacks.picker.actions.open-image")
M.swap_path_separators = require("modules.snacks.picker.actions.swap-path-separators")

local shared_deps = {
  case_aware_grep = M.case_aware_grep,
  setup_picker_keys = M.setup_picker_keys,
  input_grep_globs = M.input_grep_globs,
  toggle_and_search = M.toggle_and_search,
  toggle_smartcase = M.toggle_smartcase,
}

M.shared_configs = require("modules.snacks.picker.shared-configs")

local config = {
  formatters = { file = { truncate = 80, filename_first = true } },
  layouts = require("modules.snacks.picker.layouts.custom-layouts"),
  previewers = {
    diff = {
      builtin = false,
      cmd = { "delta" },
    },
    git = {
      builtin = false,
    },
  },
  sources = {
    files = {
      matcher = { frecency = true },
    },
    git_status_all = M.git_status_all,
    git_branches = {
      win = {
        input = { keys = { ["gy"] = { "yank_branch" } } },
        list = { keys = { ["gy"] = { "yank_branch" } } },
      },
    },
    lsp_definitions = {
      jump = { reuse_win = false }, -- Prevent using a different window for gd, etc.
    },
    lsp_declarations = {
      jump = { reuse_win = false },
    },
    lsp_implementations = {
      jump = { reuse_win = false },
    },
    lsp_references = {
      jump = { reuse_win = false },
    },
    lsp_type_definitions = {
      jump = { reuse_win = false },
    },
    qflist = {
      layout = "grep_vertical",
    },
    grep_buffers = {
      layout = "grep_vertical",
    },
    grep_word = M.shared_configs.make_grep_source("grep_word", shared_deps),
    jumps = {
      layout = "grep_vertical",
      finder = M.patched_jumps.patched_jumps_finder,
      format = "file",
      main = { current = true },
    },
    todo_comments = {
      layout = "grep_vertical",
    },
    command_history = {
      layout = "midscreen_dropdown",
    },
    search_history = {
      layout = "midscreen_dropdown",
    },
    marks = {
      layout = "grep_vertical",
    },
    recent = {
      filter = M.filter_builtins.filter_recent,
    },
    explorer = M.explorer_config,
    grep = M.shared_configs.make_grep_source("grep", shared_deps),
  },
  actions = {
    scope_to_git = function(picker)
      M.rescope_picker(picker, "git root")
    end,
    scope_to_cwd = function(picker)
      M.rescope_picker(picker, "cwd")
    end,
    scope_to_all = function(picker)
      M.rescope_picker(picker, "all")
    end,
    grep_filename = function(picker, item)
      M.grep_actions.grep_for_filename(picker, item)
    end,
    grep_full_filename = function(picker, item)
      M.grep_actions.grep_for_filename_with_ext(picker, item)
    end,
    insert_absolute_path = function(picker)
      M.path_inserts.insert_absolute_path(picker)
    end,
    insert_relative_path = function(picker)
      M.path_inserts.insert_relative_path(picker)
    end,
    yank_entry = function(picker)
      M.yank_entries.yank_entry(picker)
    end,
    yank_branch = function(picker)
      M.yank_entries.yank_branch(picker)
    end,
    qflist_append = function(picker)
      M.append_to_qflist(picker)
    end,
    grapple_default = function(picker)
      M.grapple_replace(picker, GrappleDefaultScope, true)
    end,
    grapple_review = function(picker)
      M.grapple_replace(picker, GrappleReviewScope, true, true)
    end,
    flash = M.setup_flash,
    swap_path_separators = M.swap_path_separators,
    confirm = function(picker, item, action)
      if M.open_image.try_open(item) then
        return
      end
      Snacks.picker.actions.confirm(picker, item, action)
    end,
    custom_toggle_hidden = function(picker)
      if not picker or not picker.opts then
        return
      end
      picker.opts.hidden = not picker.opts.hidden
      M.persist_flags.set("explorer", "hidden", picker.opts.hidden)
      picker:find()
    end,
    custom_toggle_ignored = function(picker)
      if not picker or not picker.opts then
        return
      end
      picker.opts.ignored = not picker.opts.ignored
      M.persist_flags.set("explorer", "ignored", picker.opts.ignored)
      picker:find()
    end,
  },

  -- NOTE: Keep each desc at 16 chars max. The snacks help window shows only 16 chars.
  win = {
    input = {
      keys = {
        -- Path inserts and yanks
        ["-"] = { "insert_relative_path", desc = "Insert rel path" },
        ["="] = { "insert_absolute_path", desc = "Insert abs path" },
        ["gf"] = { "grep_filename", desc = "Grep fname" },
        ["gF"] = { "grep_full_filename", desc = "Grep fname+.ext" },
        ["O"] = { { "pick_win", "jump" }, desc = "Pick win + jump" },

        ["<c-u>"] = { "preview_scroll_up", mode = { "i", "n" }, desc = "Preview up" },
        ["<c-d>"] = { "preview_scroll_down", mode = { "i", "n" }, desc = "Preview down" },

        ["<a-g>"] = { "grapple_default", mode = { "n", "i" }, desc = "Grapple default" },
        ["<a-s-g>"] = { "grapple_review", mode = { "n", "i" }, desc = "Grapple review" },
        ["<a-h>"] = { "custom_toggle_hidden", mode = { "n", "i" }, desc = "Toggle hidden" },
        ["<a-i>"] = { "custom_toggle_ignored", mode = { "n", "i" }, desc = "Toggle ignored" },
        ["<a-q>"] = { "qflist_append", mode = { "n", "i" }, desc = "Append to qf" },
        ["<a-s>"] = { "flash", mode = { "n", "i" }, desc = "Flash" },
        ["<a-y>"] = { "yank_entry", mode = { "n", "i" }, desc = "Yank entry" },

        ["<F4>"] = { "scope_to_git", mode = { "n", "i" }, desc = "Scope: git root" },
        ["<F5>"] = { "scope_to_cwd", mode = { "n", "i" }, desc = "Scope: cwd" },
        ["<F6>"] = { "scope_to_all", mode = { "n", "i" }, desc = "Scope: all" },
        ["<F7>"] = { "swap_path_separators", mode = { "n", "i" }, desc = "Swap / and \\" },

        [RightWindowBind] = { "focus_preview", mode = { "i", "n" }, desc = "Focus preview" },
        [LeftWindowBind] = { "focus_list", mode = { "i", "n" }, desc = "Focus list" },
      },
    },
    list = {
      keys = {
        ["gf"] = { "grep_filename", desc = "Grep fname" },
        ["gF"] = { "grep_full_filename", desc = "Grep fname+.ext" },
        ["O"] = { { "pick_win", "jump" }, desc = "Pick win + jump" },

        ["<a-g>"] = { "grapple_default", mode = { "n", "i" }, desc = "Grapple default" },
        ["<a-s-g>"] = { "grapple_review", mode = { "n", "i" }, desc = "Grapple review" },
        ["<a-h>"] = { "custom_toggle_hidden", mode = { "n", "i" }, desc = "Toggle hidden" },
        ["<a-i>"] = { "custom_toggle_ignored", mode = { "n", "i" }, desc = "Toggle ignored" },
        ["<a-q>"] = { "qflist_append", mode = { "n", "i" }, desc = "Append to qf" },
        ["<a-y>"] = { "yank_entry", mode = { "n", "i" }, desc = "Yank entry" },

        [RightWindowBind] = { "focus_preview", mode = { "i", "n" }, desc = "Focus preview" },
        [LeftWindowBind] = { "focus_list", mode = { "i", "n" }, desc = "Focus list" },
      },
    },
    preview = {
      keys = {
        [LeftWindowBind] = { "focus_list", mode = { "i", "n" }, desc = "Focus list" },
      },
    },
  },
}

-- Path yank and clip variants (gyp, gyP, +p, +P, ...), in the input and list windows
local branch_keys = config.sources.git_branches.win
for name, action in pairs(M.yank_entries.path_yank.actions) do
  config.actions[name] = action
end
for lhs, key in pairs(M.yank_entries.path_yank.keys) do
  config.win.input.keys[lhs] = key
  config.win.list.keys[lhs] = key
  branch_keys.input.keys[lhs] = false
  branch_keys.list.keys[lhs] = false
end

vim.api.nvim_create_autocmd("FileType", {
  group = vim.api.nvim_create_augroup("snacks_picker_path_yank_groups", { clear = true }),
  pattern = { "snacks_picker_input", "snacks_picker_list" },
  callback = function(args)
    vim.schedule(function()
      if not vim.api.nvim_buf_is_valid(args.buf) then
        return
      end

      local has_variants = vim.api.nvim_buf_call(args.buf, function()
        return vim.fn.maparg("gyp", "n", false, true).buffer == 1
      end)

      if not has_variants then
        return
      end

      require("which-key").add({
        { "gy", group = "Yank path", buffer = args.buf, icon = "" },
        { "+", group = "Clip path", buffer = args.buf, icon = "📋" },
      }, { notify = false })
    end)
  end,
})

return config
