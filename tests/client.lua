-- Headless end-to-end test: the joining half.
-- Run alongside tests/host.lua. See tests/run.sh.

vim.opt.rtp:prepend(assert(vim.env.SHARE_PLUGIN_DIR, "set SHARE_PLUGIN_DIR"))

local share = require("share")
local sharebuf = require("share.buf")
local api = vim.api

local PORT = tonumber(vim.env.SHARE_TEST_PORT) or 7787
local SECRET = vim.env.SHARE_TEST_SECRET or "s3cr3t"

local function pump(ms)
  vim.wait(ms, function()
    return false
  end)
end

pump(500) -- let the host bind first

share.join("127.0.0.1:" .. PORT, { secret = SECRET })
local buf = sharebuf.ensure()

pump(2500) -- authenticate, receive the initial full sync and the host's edit

-- Append a line of our own; the host should receive it.
api.nvim_buf_set_lines(buf, -1, -1, false, { "line from CLIENT" })

pump(1500)

print("CLIENT_BUFFER_BEGIN")
print(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
print("CLIENT_BUFFER_END")

share.stop()
