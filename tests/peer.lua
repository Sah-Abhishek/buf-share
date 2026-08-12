-- Parameterised headless peer, driven entirely by environment variables so a
-- shell script can compose multi-peer scenarios. See tests/run.sh.
--
--   SHARE_ROLE        "host" | "client"
--   SHARE_LABEL       prefix used in the printed output
--   SHARE_START_AT    ms to wait before hosting/joining
--   SHARE_EDIT_AT     ms (absolute) at which to append SHARE_EDIT_TEXT
--   SHARE_EDIT_TEXT   line to append (omit for a passive peer)
--   SHARE_TOTAL       ms (absolute) at which to dump the buffer and exit

vim.opt.rtp:prepend(assert(vim.env.SHARE_PLUGIN_DIR, "set SHARE_PLUGIN_DIR"))

local share = require("share")
local sharebuf = require("share.buf")
local api = vim.api

local ROLE = vim.env.SHARE_ROLE or "client"
local LABEL = vim.env.SHARE_LABEL or ROLE:upper()
local PORT = tonumber(vim.env.SHARE_TEST_PORT) or 7787
local SECRET = vim.env.SHARE_TEST_SECRET or "s3cr3t"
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

pump_until(START_AT)

if ROLE == "host" then
  share.host({ port = PORT, secret = SECRET, bind = "127.0.0.1" })
else
  share.join("127.0.0.1:" .. PORT, { secret = SECRET })
end

local buf = sharebuf.ensure()

if EDIT_AT and EDIT_TEXT then
  pump_until(EDIT_AT)
  api.nvim_buf_set_lines(buf, -1, -1, false, { EDIT_TEXT })
end

pump_until(TOTAL)

print(LABEL .. "_BEGIN")
print(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
print(LABEL .. "_END")

share.stop()
