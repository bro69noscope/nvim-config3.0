-- Swap each "/" with "\" and each "\" with "/" in the picker input text
---@param picker snacks.Picker
return function(picker)
  local text = picker.input:get()
  local swapped = text:gsub("[/\\]", { ["/"] = "\\", ["\\"] = "/" })
  if swapped == text then
    return
  end

  local win = picker.input.win.win
  local cursor = vim.api.nvim_win_get_cursor(win)
  vim.api.nvim_buf_set_lines(picker.input.win.buf, 0, -1, false, { swapped })
  vim.api.nvim_win_set_cursor(win, cursor)
end
