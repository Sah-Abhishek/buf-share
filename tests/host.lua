-- Headless end-to-end test: the host half.
-- Run alongside tests/client.lua. See tests/run.sh.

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

share.host({ port = PORT, secret = SECRET, bind = "127.0.0.1" })
local buf = sharebuf.ensure()

pump(1500) -- let the client connect and authenticate

api.nvim_buf_set_lines(buf, 0, -1, false, { "line from HOST 1", "line from HOST 2" })

pump(3500) -- let our edit land, and the client's reply come back

print("HOST_STATUS: " .. require("share.session").status())
print("HOST_BUFFER_BEGIN")
print(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
print("HOST_BUFFER_END")

share.stop()
