-- Headless peer that opens a real file and syncs THAT buffer (:ShareHostBuf /
-- :ShareJoinBuf), rather than the scratch buffer. See tests/run.sh scenario 4.
--
--   SHARE_FILE   path to open before joining/hosting
-- plus the same knobs as tests/peer.lua

vim.opt.rtp:prepend(assert(vim.env.SHARE_PLUGIN_DIR, "set SHARE_PLUGIN_DIR"))

local share = require("share")
local api = vim.api

local ROLE = vim.env.SHARE_ROLE or "client"
local LABEL = vim.env.SHARE_LABEL or ROLE:upper()
local PORT = tonumber(vim.env.SHARE_TEST_PORT) or 7787
local SECRET = vim.env.SHARE_TEST_SECRET or "s3cr3t"
local FILE = assert(vim.env.SHARE_FILE, "set SHARE_FILE")
local START_AT = tonumber(vim.env.SHARE_START_AT) or 0
local EDIT_AT = tonumber(vim.env.SHARE_EDIT_AT)
local EDIT_TEXT = vim.env.SHARE_EDIT_TEXT
local TOTAL = tonumber(vim.env.SHARE_TOTAL) or 5000

local elapsed = 0
local function pump_until(t)
  local delta = t - elapsed
  if delta > 0 then
    vim.wait(delta, function()
      return false
    end)
    elapsed = t
  end
end

-- Open the real file, exactly as a user would.
vim.cmd.edit(vim.fn.fnameescape(FILE))
local buf = api.nvim_get_current_buf()
print(LABEL .. "_FILE: " .. api.nvim_buf_get_name(buf))

pump_until(START_AT)

if ROLE == "host" then
  share.host({ port = PORT, secret = SECRET, bind = "127.0.0.1", buf = buf })
else
  share.join("127.0.0.1:" .. PORT, { secret = SECRET, buf = buf })
end

if EDIT_AT and EDIT_TEXT then
  pump_until(EDIT_AT)
  api.nvim_buf_set_lines(buf, -1, -1, false, { EDIT_TEXT })
end

pump_until(TOTAL)

-- Confirm we synced the real file buffer, not a scratch one.
print(LABEL .. "_BUFNAME: " .. vim.fn.fnamemodify(api.nvim_buf_get_name(buf), ":t"))
print(LABEL .. "_BEGIN")
print(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
print(LABEL .. "_END")

share.stop()
