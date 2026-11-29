_G.OnWindows = vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
_G.Logger = require("config.custom-logging")
_G.Notyfi = require("config.notyfi")
_G.RepeatablePairs = require("config.repeatable-pairs")
_G.OnNeovide = require("config.neovide")

Logger.init()
Logger.set_level("DEBUG")
RepeatablePairs.setup()

require("config.globals")
require("config.os-config")
require("config.options")
require("config.lazy")
vim.cmd([[colorscheme tokyonight-storm]])
require("config.keymaps")
require("config.autocmds")

-- complicated autocmds
require("config.complex-autocmds.horizontal-diff-separator")
require("config.complex-autocmds.better-cmdline-window")

-- advanced configuration
require("config.highlight-groups")
require("config.lsp-settings")
require("config.custom-logging")
require("config.treesitter")

-- scripts
require("scripts.edit.flip-flop-comments")
require("scripts.edit.swap-true-false-keywords")
require("scripts.edit.edit-path-separators")
require("scripts.utils.clipboard-functions")
require("scripts.utils.various-utils")
require("scripts.ux.delete-mark")
require("scripts.ux.lazygit-terminal")
require("scripts.ux.diagnose-multiple-buffers")
require("scripts.ux.better-tabclose")
require("scripts.ux.find-next-brackets")
require("scripts.ux.change-file-extension").setup()
require("scripts.ui.claude-qf-notes.navigate").setup()
require("scripts.ui.claude-qf-notes.sync-lines").setup()
require("scripts.ui.whichkey-desc-lint").setup()

-- misc
require("modules.snacks.picker.explorer.toggle-without-focus")
require("modules.claudecode.toggle-without-focus")
require("inter-process.scratch-buffer")
