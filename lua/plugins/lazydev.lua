return {
  "folke/lazydev.nvim",
  enabled = true,
  ft = "lua", -- only load on lua files
  opts = {
    library = {
      -- See the configuration section for more details
      -- Load luvit types when the `vim.uv` word is found
      { path = "${3rd}/luv/library", words = { "vim%.uv" } },
      -- Always load these plugins. lazydev adds a library only when an open buffer requires it
      -- (`require` or `---@module`). Workspace diagnostics check files that are not open, so these
      -- types are otherwise undefined there. Keep this list small: a big library makes lua_ls slow.
      "lazy.nvim",
      "snacks.nvim",
      "oil.nvim",
      "quicker.nvim",
      "csvview.nvim",
      "yazi.nvim",
    },
  },
  config = function(_, opts)
    require("lazydev").setup(opts)

    local Util = require("lazydev.util")
    local Workspace = require("lazydev.workspace")
    local add, has = Workspace.add, Workspace.has
    local config = Util.norm(vim.uv.fs_realpath(vim.fn.stdpath("config")))
    -- NOTE: ai fixes to avoid scanning claude wts

    local function config_checkout(path)
      local root = vim.fs.root(path, ".git")
      root = root and Util.norm(vim.uv.fs_realpath(root) or root)
      if not root then
        return nil
      elseif root == config then
        return root
      end

      local f = io.open(root .. "/.git")
      local line = f and f:read("*l")
      if f then
        f:close()
      end

      local gitdir = line and line:match("^gitdir: (.+)$")
      if gitdir and vim.startswith(Util.norm(gitdir), config .. "/.git/worktrees/") then
        return root
      end
    end

    local function own_checkout(ws)
      return not Workspace.is_special(ws.root) and config_checkout(ws.root) or nil
    end

    function Workspace:has(path, opts)
      local own = own_checkout(self)
      local checkout = own and config_checkout(path)
      if checkout and checkout ~= own then
        return false
      end
      return has(self, path, opts)
    end

    function Workspace:add(path)
      local own = own_checkout(self)
      local real = own and type(path) == "string" and vim.uv.fs_realpath(path)
      local checkout = real and config_checkout(Util.norm(real))
      if checkout and checkout ~= own then
        path = own
      end
      return add(self, path)
    end
  end,
}
