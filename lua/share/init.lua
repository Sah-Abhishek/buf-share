local session = require("share.session")
local sharebuf = require("share.buf")

local M = {}

M.config = {
  --- Default TCP port for both hosting and joining.
  port = 7777,
  --- Shared secret. A string, or a function returning one (useful for
  --- pulling it out of a password manager). When nil, $NVIM_SHARE_SECRET is
  --- consulted, and failing that you are prompted.
  secret = nil,
  --- Address to listen on. "0.0.0.0" accepts LAN connections;
  --- "127.0.0.1" restricts to this machine (use with an SSH tunnel).
  bind = "0.0.0.0",
  --- Display name shown to other peers. Defaults to the hostname.
  name = nil,
}

---@param opts table|nil
function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  if M.config.name then
    session.state.name = M.config.name
  end
end

--- Work out the secret to use, prompting as a last resort.
---@param override string|nil
---@return string|nil
local function resolve_secret(override)
  if type(override) == "string" and #override > 0 then
    return override
  end

  local s = M.config.secret
  if type(s) == "function" then
    local ok, result = pcall(s)
    s = ok and result or nil
  end
  if type(s) == "string" and #s > 0 then
    return s
  end

  local env = vim.env.NVIM_SHARE_SECRET
  if env and #env > 0 then
    return env
  end

  local ok, input = pcall(vim.fn.inputsecret, "[share] secret: ")
  if ok and type(input) == "string" and #input > 0 then
    return input
  end
  return nil
end

--- Reject buffers that must never be synced, and make sure the user knows
--- when joining is about to overwrite unsaved work.
---@param bufnr number
---@param joining boolean joining replaces the buffer with the host's copy
---@return boolean ok
local function check_target(bufnr, joining)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    vim.notify("[share] not a valid buffer", vim.log.levels.ERROR)
    return false
  end

  local buftype = vim.bo[bufnr].buftype
  if buftype ~= "" and buftype ~= "acwrite" then
    vim.notify(
      "[share] refusing to sync a '" .. buftype .. "' buffer — open a normal file first",
      vim.log.levels.ERROR
    )
    return false
  end

  if not vim.bo[bufnr].modifiable then
    vim.notify("[share] this buffer is not modifiable", vim.log.levels.ERROR)
    return false
  end

  if joining and vim.bo[bufnr].modified then
    local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufnr), ":t")
    local answer = vim.fn.confirm(
      ("%s has unsaved changes.\nJoining replaces its contents with the host's copy.\nContinue?"):format(
        name ~= "" and name or "This buffer"
      ),
      "&Cancel\n&Replace my changes",
      1,
      "Warning"
    )
    if answer ~= 2 then
      vim.notify("[share] cancelled", vim.log.levels.INFO)
      return false
    end
  end

  return true
end

--- Start hosting.
---@param opts table|nil { port, secret, bind, buf }
function M.host(opts)
  opts = opts or {}
  local secret = resolve_secret(opts.secret)
  if not secret then
    vim.notify("[share] a secret is required", vim.log.levels.ERROR)
    return false
  end
  if opts.buf and not check_target(opts.buf, false) then
    return false
  end
  return session.host(opts.port or M.config.port, secret, opts.bind or M.config.bind, opts.buf)
end

--- Join a session. `addr` may be "192.168.1.42" or "192.168.1.42:7777".
---@param addr string
---@param opts table|nil { port, secret, buf }
function M.join(addr, opts)
  opts = opts or {}
  if type(addr) ~= "string" or #addr == 0 then
    vim.notify("[share] usage: :ShareJoin <host>[:port]", vim.log.levels.ERROR)
    return false
  end
  if opts.buf and not check_target(opts.buf, true) then
    return false
  end

  local port = opts.port or M.config.port
  local host, suffix = addr:match("^(.-):(%d+)$")
  if host then
    addr, port = host, tonumber(suffix)
  end

  local secret = resolve_secret(opts.secret)
  if not secret then
    vim.notify("[share] a secret is required", vim.log.levels.ERROR)
    return false
  end
  return session.join(addr, port, secret, opts.buf)
end

function M.stop()
  session.stop()
end

function M.resync()
  session.resync()
end

function M.status()
  local text = session.status()
  vim.notify("[share] " .. text)
  return text
end

function M.open()
  sharebuf.open()
end

return M
