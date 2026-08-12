-- The synced buffer: target selection, local-change detection, and applying
-- remote changes without echoing them back out.
--
-- The target is either a scratch buffer we own (share://buffer) or an existing
-- buffer the user pointed us at with :ShareHostBuf / :ShareJoinBuf.

local api = vim.api

local M = {}

local BUFNAME = "share://buffer"

---@type number|nil
M.buf = nil

--- True when M.buf is the scratch buffer we created ourselves.
M.scratch = true

-- Set while we are writing remote data into the buffer. nvim_buf_set_lines
-- fires on_lines, so without this guard every applied remote edit would be
-- re-broadcast and the peers would ping-pong forever.
M.applying = false

-- Bumped on every attach. An on_lines callback whose captured generation no
-- longer matches detaches itself, so a previous session's buffer can never
-- leak edits into the current one.
M.gen = 0

--- Point the sync at an existing buffer.
---@param bufnr number
---@return number|nil bufnr
function M.set_target(bufnr)
  if not api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  M.buf = bufnr
  M.scratch = false
  return bufnr
end

--- Get the synced buffer, creating the scratch buffer if no target is set.
---@return number bufnr
function M.ensure()
  if M.buf and api.nvim_buf_is_valid(M.buf) then
    return M.buf
  end

  local buf = api.nvim_create_buf(true, true) -- listed, scratch
  pcall(api.nvim_buf_set_name, buf, BUFNAME)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  M.buf = buf
  M.scratch = true
  return buf
end

--- Short display name for the synced buffer, used to warn when peers have
--- attached to differently-named files.
---@return string
function M.label()
  local buf = M.ensure()
  if M.scratch then
    return "*scratch*"
  end
  local name = api.nvim_buf_get_name(buf)
  if name == "" then
    return "[No Name]"
  end
  return vim.fn.fnamemodify(name, ":t")
end

--- Show the synced buffer in a window, if it isn't already visible.
function M.open()
  local buf = M.ensure()
  if api.nvim_get_current_buf() == buf then
    return
  end
  local wins = vim.fn.win_findbuf(buf)
  if #wins > 0 then
    api.nvim_set_current_win(wins[1])
    return
  end
  vim.cmd("botright split")
  api.nvim_win_set_buf(0, buf)
end

--- Watch the synced buffer for local edits.
---
--- `on_change` receives an edit message and is called only for genuinely local
--- changes — never for changes we applied from the network.
---@param on_change fun(msg: table)
function M.attach(on_change)
  local buf = M.ensure()
  M.gen = M.gen + 1
  local gen = M.gen

  api.nvim_buf_attach(buf, false, {
    on_lines = function(_, bufnr, _, first, last, new_last)
      if gen ~= M.gen then
        return true -- a newer session took over: detach this callback
      end
      if M.applying then
        return
      end
      local ok, lines = pcall(api.nvim_buf_get_lines, bufnr, first, new_last, false)
      if not ok then
        return
      end
      on_change({ t = "edit", first = first, last = last, lines = lines })
    end,
  })
end

--- Stop watching, and forget a non-scratch target so the next session starts
--- from a clean slate.
function M.detach()
  M.gen = M.gen + 1
  if not M.scratch then
    M.buf = nil
    M.scratch = true
  end
end

---@private
--- Run `apply` with the echo guard held, preserving cursor positions in every
--- window showing the synced buffer.
---@param buf number
---@param first number 0-indexed line the change starts at
---@param apply fun(): number returns how many lines were added/removed
local function guarded(buf, first, apply)
  local wins = vim.fn.win_findbuf(buf)
  local saved = {}
  for _, w in ipairs(wins) do
    local ok, pos = pcall(api.nvim_win_get_cursor, w)
    if ok then
      saved[w] = pos
    end
  end

  M.applying = true
  local ok, delta = pcall(apply)
  M.applying = false
  if not ok then
    return false
  end

  local count = api.nvim_buf_line_count(buf)
  for w, pos in pairs(saved) do
    if api.nvim_win_is_valid(w) then
      local row = pos[1]
      -- Only shift the cursor when the edit landed strictly above it.
      if delta ~= 0 and first < row - 1 then
        row = math.max(1, row + delta)
      end
      row = math.min(row, count)
      pcall(api.nvim_win_set_cursor, w, { row, pos[2] })
    end
  end
  return true
end

--- Apply an incremental edit received from a peer.
---@param msg table { first, last, lines }
---@return boolean ok
function M.apply_edit(msg)
  local buf = M.ensure()
  if not api.nvim_buf_is_valid(buf) then
    return false
  end

  local first = tonumber(msg.first)
  local last = tonumber(msg.last)
  local lines = msg.lines
  if not first or not last or type(lines) ~= "table" then
    return false
  end

  return guarded(buf, first, function()
    -- strict_indexing = false so a diverged peer clamps instead of erroring.
    api.nvim_buf_set_lines(buf, first, last, false, lines)
    return #lines - (last - first)
  end)
end

--- Replace the entire buffer — used for the initial sync and for :ShareResync.
---@param lines string[]
---@return boolean ok
function M.apply_full(lines)
  local buf = M.ensure()
  if not api.nvim_buf_is_valid(buf) or type(lines) ~= "table" then
    return false
  end
  local before = api.nvim_buf_line_count(buf)
  return guarded(buf, 0, function()
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    return #lines - before
  end)
end

--- Current contents of the synced buffer.
---@return string[]
function M.lines()
  local buf = M.ensure()
  return api.nvim_buf_get_lines(buf, 0, -1, false)
end

return M
