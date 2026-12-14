-- Reflect external file changes in real time, and on :w load the version on disk
-- instead of overwriting it when it changed since the buffer was read.
local M = {}

local CHECK_INTERVAL_MS = 1000
local ABORT_MESSAGE = '外部の変更を取り込んだため保存を中止しました（手元の変更は u で戻せます）'
local timer

-- checktime is invalid in the cmdline window and would disturb an open cmdline or prompt
local function checktime()
  local mode = vim.api.nvim_get_mode()
  if mode.blocking or mode.mode:match('^[cr]') or vim.fn.getcmdwintype() ~= '' then
    return
  end
  vim.cmd.checktime()
end

local function on_file_changed(ev)
  local reason = vim.v.fcs_reason
  local name = vim.fn.fnamemodify(ev.file, ':~:.')
  if reason == 'conflict' then
    -- Neovim updates its own mtime once it reports a change, so remember the conflict
    -- for the next :w (see M.guard_write). The unsaved edits are kept until then.
    vim.b[ev.buf].external_conflict = true
    vim.notify(name .. ' が外部で変更されました。:w で外部の内容を取り込みます（:w! で上書き）', vim.log.levels.WARN)
  elseif reason == 'changed' then
    vim.v.fcs_choice = 'reload'
  elseif reason == 'deleted' then
    vim.notify(name .. ' が外部で削除されました', vim.log.levels.WARN)
  end
end

-- Returns true when the write must be aborted; the buffer is then reloaded from disk.
-- Called from a Vimscript BufWritePre autocmd because only an uncaught Vimscript
-- exception aborts a write: a Lua error is reported but the file is still written.
function M.guard_write(buf, afile, force)
  if force == 1 or vim.fn.fnamemodify(afile, ':p') ~= vim.api.nvim_buf_get_name(buf) then
    return false
  end
  -- Catch a change that the periodic check has not seen yet
  vim.cmd.checktime(tostring(buf))
  if not vim.b[buf].external_conflict or vim.fn.filereadable(afile) == 0 then
    return false
  end
  vim.api.nvim_buf_call(buf, function()
    vim.cmd('silent edit!')
  end)
  return true
end

-- :noautocmd write (skips formatting) that still prefers the external version
function M.write_noautocmd()
  local buf = vim.api.nvim_get_current_buf()
  if M.guard_write(buf, vim.api.nvim_buf_get_name(buf), 0) then
    vim.notify(ABORT_MESSAGE, vim.log.levels.WARN)
    return
  end
  local ok, err = pcall(vim.cmd, 'noautocmd write')
  if not ok then
    vim.notify(err, vim.log.levels.ERROR)
  end
end

function M.setup()
  vim.o.autoread = true
  local group = vim.api.nvim_create_augroup('external-change', { clear = true })

  vim.api.nvim_create_autocmd({ 'FocusGained', 'BufEnter', 'TermLeave' }, {
    group = group,
    nested = true,
    callback = checktime,
  })
  vim.api.nvim_create_autocmd('FileChangedShell', {
    group = group,
    callback = on_file_changed,
  })
  vim.api.nvim_create_autocmd({ 'BufReadPost', 'BufWritePost' }, {
    group = group,
    callback = function(ev)
      vim.b[ev.buf].external_conflict = nil
    end,
  })
  vim.api.nvim_create_autocmd('BufWritePre', {
    group = group,
    nested = true,
    command = [[if v:lua.require'external_change'.guard_write(str2nr(expand('<abuf>')), expand('<afile>'), v:cmdbang) | throw ']]
      .. ABORT_MESSAGE
      .. [[' | endif]],
  })

  -- Also check while Neovim is idle or unfocused, e.g. when another pane edits the file
  timer = timer or vim.uv.new_timer()
  timer:start(CHECK_INTERVAL_MS, CHECK_INTERVAL_MS, vim.schedule_wrap(checktime))
end

return M
