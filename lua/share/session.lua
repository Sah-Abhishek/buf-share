-- Session lifecycle: hosting, joining, relaying.
--
-- Topology is a star. The host owns the listening socket and relays every
-- authenticated peer's edits to all the others, which makes the host the
-- single ordering authority — every client observes edits in the same order.
--
-- Conflict handling is last-write-wins: two peers editing the same lines at
-- the same moment will clobber one another. :ShareResync re-pushes the host's
-- buffer to everyone to recover.

local protocol = require("share.protocol")
local sharebuf = require("share.buf")

local uv = vim.uv or vim.loop

local M = {}

local AUTH_TIMEOUT_MS = 10000
local PROTOCOL_VERSION = 1

---@class share.State
local S = {
  role = nil, ---@type "host"|"client"|nil
  server = nil, ---@type userdata|nil
  peers = {}, ---@type share.Conn[] host only
  conn = nil, ---@type share.Conn|nil client only
  secret = nil, ---@type string|nil
  host_addr = nil, ---@type string|nil
  port = nil, ---@type number|nil
  name = nil, ---@type string|nil
}
M.state = S

local function notify(msg, level)
  vim.notify("[share] " .. msg, level or vim.log.levels.INFO)
end

local function local_name()
  if S.name then
    return S.name
  end
  local ok, host = pcall(uv.os_gethostname)
  -- $USER is unset on Windows, where the equivalent is $USERNAME.
  S.name = (ok and host) or vim.env.USER or vim.env.USERNAME or "peer"
  return S.name
end

--------------------------------------------------------------------- broadcast

---@param msg table
---@param except share.Conn|nil
local function broadcast(msg, except)
  for _, p in ipairs(S.peers) do
    if p ~= except and p.authed and not p.closed then
      p:send(msg)
    end
  end
end

--- Forward a locally-typed change to whoever needs it.
---@param msg table
local function on_local_change(msg)
  if S.role == "host" then
    broadcast(msg, nil)
  elseif S.role == "client" and S.conn and S.conn.authed then
    S.conn:send(msg)
  end
end

-------------------------------------------------------------------------- host

---@param c share.Conn
local function drop_peer(c)
  if c.timer then
    pcall(function()
      c.timer:stop()
      c.timer:close()
    end)
    c.timer = nil
  end
  c:close()
  for i, p in ipairs(S.peers) do
    if p == c then
      table.remove(S.peers, i)
      break
    end
  end
end

---@param c share.Conn
---@param msg table
local function on_peer_msg(c, msg)
  if not c.authed then
    if msg.t ~= "auth" then
      return
    end
    local expected = protocol.proof(c.nonce, S.secret)
    if not protocol.secure_eq(tostring(msg.proof or ""), expected) then
      c:send({ t = "err", reason = "bad secret" })
      drop_peer(c)
      notify("rejected a connection: wrong secret", vim.log.levels.WARN)
      return
    end

    c.authed = true
    c.name = tostring(msg.name or "peer")
    if c.timer then
      pcall(function()
        c.timer:stop()
        c.timer:close()
      end)
      c.timer = nil
    end
    table.insert(S.peers, c)
    c:send({ t = "ok", name = local_name() })
    c:send({ t = "full", lines = sharebuf.lines(), label = sharebuf.label() })
    notify(c.name .. " joined (" .. #S.peers .. " connected)")
    return
  end

  if msg.t == "edit" then
    sharebuf.apply_edit(msg)
    broadcast(msg, c) -- relay to the other peers
  elseif msg.t == "resync" then
    c:send({ t = "full", lines = sharebuf.lines(), label = sharebuf.label() })
  elseif msg.t == "bye" then
    local name = c.name
    drop_peer(c)
    notify((name or "a peer") .. " left (" .. #S.peers .. " connected)")
  end
end

---@param c share.Conn
local function on_peer_close(c)
  local name = c.name
  drop_peer(c)
  if name then
    notify(name .. " left (" .. #S.peers .. " connected)")
  end
end

---@param sock userdata
local function accept_peer(sock)
  local c = protocol.Conn.new(sock)
  c.nonce = protocol.random_hex(16)

  -- Close connections that never complete the handshake.
  c.timer = uv.new_timer()
  c.timer:start(AUTH_TIMEOUT_MS, 0, function()
    vim.schedule(function()
      if not c.authed and not c.closed then
        c:send({ t = "err", reason = "auth timeout" })
        drop_peer(c)
      end
    end)
  end)

  c:start(on_peer_msg, on_peer_close)
  c:send({ t = "hello", v = PROTOCOL_VERSION, nonce = c.nonce })
end

--- Start hosting a session.
---@param port number
---@param secret string
---@param bind_addr string "0.0.0.0" for LAN, "127.0.0.1" for loopback only
---@param target number|nil existing buffer to sync (nil = scratch buffer)
---@return boolean ok
function M.host(port, secret, bind_addr, target)
  if S.role then
    notify("already in a session (:ShareStop first)", vim.log.levels.WARN)
    return false
  end

  local server = uv.new_tcp()
  local ok, err = pcall(function()
    assert(server:bind(bind_addr, port))
    assert(server:listen(64, function(lerr)
      if lerr then
        return
      end
      local sock = uv.new_tcp()
      local accepted = pcall(function()
        server:accept(sock)
      end)
      if not accepted then
        pcall(function()
          sock:close()
        end)
        return
      end
      vim.schedule(function()
        accept_peer(sock)
      end)
    end))
  end)

  if not ok then
    pcall(function()
      server:close()
    end)
    notify("could not listen on " .. bind_addr .. ":" .. port .. " — " .. tostring(err), vim.log.levels.ERROR)
    return false
  end

  S.role = "host"
  S.server = server
  S.secret = secret
  S.port = port
  S.host_addr = bind_addr
  S.peers = {}

  if target then
    sharebuf.set_target(target)
  end
  sharebuf.attach(on_local_change)
  sharebuf.open()
  notify(
    string.format(
      "hosting %s on %s:%d — friends run :ShareJoin%s <your-ip>",
      sharebuf.label(),
      bind_addr,
      port,
      target and "Buf" or ""
    )
  )
  return true
end

------------------------------------------------------------------------ client

---@param c share.Conn
---@param msg table
local function on_host_msg(c, msg)
  if msg.t == "hello" then
    c:send({
      t = "auth",
      v = PROTOCOL_VERSION,
      proof = protocol.proof(tostring(msg.nonce or ""), S.secret),
      name = local_name(),
    })
  elseif msg.t == "ok" then
    c.authed = true
    notify("connected to " .. tostring(msg.name or S.host_addr))
  elseif msg.t == "full" then
    local mine, theirs = sharebuf.label(), msg.label
    if theirs and theirs ~= mine then
      notify(
        string.format("host is sharing %s but you attached %s — syncing anyway", theirs, mine),
        vim.log.levels.WARN
      )
    end
    sharebuf.apply_full(msg.lines)
  elseif msg.t == "edit" then
    sharebuf.apply_edit(msg)
  elseif msg.t == "err" then
    notify("rejected by host: " .. tostring(msg.reason), vim.log.levels.ERROR)
    M.stop(true)
  end
end

local function on_host_close()
  if S.role == "client" then
    notify("disconnected from host", vim.log.levels.WARN)
    M.stop(true)
  end
end

---@param ip string already-resolved address
---@param port number
local function connect_resolved(ip, port)
  local sock = uv.new_tcp()
  sock:connect(ip, port, function(err)
    vim.schedule(function()
      if err then
        pcall(function()
          sock:close()
        end)
        S.role = nil
        notify("could not connect to " .. ip .. ":" .. port .. " — " .. tostring(err), vim.log.levels.ERROR)
        return
      end
      local c = protocol.Conn.new(sock)
      S.conn = c
      c:start(on_host_msg, on_host_close)
      -- The host speaks first with its challenge; nothing to send yet.
    end)
  end)
end

--- Join a session hosted elsewhere.
---@param addr string hostname or IP
---@param port number
---@param secret string
---@param target number|nil existing buffer to sync into (nil = scratch buffer)
---@return boolean ok
function M.join(addr, port, secret, target)
  if S.role then
    notify("already in a session (:ShareStop first)", vim.log.levels.WARN)
    return false
  end

  S.role = "client"
  S.secret = secret
  S.host_addr = addr
  S.port = port

  if target then
    sharebuf.set_target(target)
  end
  sharebuf.attach(on_local_change)
  sharebuf.open()

  uv.getaddrinfo(addr, nil, { family = "inet", socktype = "stream" }, function(err, res)
    vim.schedule(function()
      if err or not res or not res[1] then
        S.role = nil
        notify("could not resolve " .. addr, vim.log.levels.ERROR)
        return
      end
      connect_resolved(res[1].addr, port)
    end)
  end)

  return true
end

------------------------------------------------------------------------ control

--- Leave or shut down the current session.
---@param quiet boolean|nil suppress the confirmation message
function M.stop(quiet)
  if not S.role then
    if not quiet then
      notify("not in a session")
    end
    return
  end

  if S.role == "host" then
    -- Iterate a copy: closing a peer can mutate S.peers via its close handler.
    local peers = vim.list_slice(S.peers, 1, #S.peers)
    S.peers = {}
    for _, p in ipairs(peers) do
      p:send({ t = "bye" })
      p:close()
    end
    if S.server then
      pcall(function()
        S.server:close()
      end)
      S.server = nil
    end
  else
    if S.conn then
      S.conn:send({ t = "bye" })
      S.conn:close()
      S.conn = nil
    end
  end

  sharebuf.detach()
  S.role = nil
  S.secret = nil
  if not quiet then
    notify("session ended")
  end
end

--- Re-push the authoritative buffer to recover from a divergence.
function M.resync()
  if S.role == "host" then
    broadcast({ t = "full", lines = sharebuf.lines() }, nil)
    notify("pushed full buffer to " .. #S.peers .. " peer(s)")
  elseif S.role == "client" and S.conn and S.conn.authed then
    S.conn:send({ t = "resync" })
    notify("requested a full resync from the host")
  else
    notify("not in a session")
  end
end

--- Human-readable session summary.
---@return string
function M.status()
  if S.role == "host" then
    local names = {}
    for _, p in ipairs(S.peers) do
      names[#names + 1] = p.name or "?"
    end
    return string.format(
      "hosting %s on %s:%d — %d peer(s)%s",
      sharebuf.label(),
      S.host_addr,
      S.port,
      #S.peers,
      #names > 0 and (": " .. table.concat(names, ", ")) or ""
    )
  elseif S.role == "client" then
    local connected = S.conn and S.conn.authed
    return string.format(
      "syncing %s from %s:%d — %s",
      sharebuf.label(),
      S.host_addr,
      S.port,
      connected and "connected" or "connecting..."
    )
  end
  return "not in a session"
end

return M
