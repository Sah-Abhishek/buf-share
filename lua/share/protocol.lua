-- Wire protocol: framing, authentication primitives, and a small connection
-- wrapper around a libuv TCP handle.
--
-- Framing is newline-delimited JSON. This is safe because vim.json.encode
-- never emits a literal newline inside its output (control characters are
-- escaped), so "\n" is an unambiguous record separator.

local uv = vim.uv or vim.loop
local bit = require("bit")

local M = {}

-- Refuse to buffer an unbounded amount of data from a peer that never sends a
-- newline. 8 MiB is far above any plausible buffer sync.
local MAX_FRAME = 8 * 1024 * 1024

--------------------------------------------------------------------------- auth

---@param bytes string
---@return string
local function to_hex(bytes)
  return (bytes:gsub(".", function(c)
    return string.format("%02x", c:byte())
  end))
end

--- Random hex string of `nbytes` bytes.
---
--- uv.random() is libuv's cross-platform CSPRNG — getrandom(2) on Linux,
--- BCryptGenRandom on Windows, arc4random on BSD/macOS — so this is equally
--- sound on every platform Neovim runs on. The /dev/urandom and math.random
--- paths below only exist for ancient libuv builds; math.random in particular
--- is NOT cryptographically secure and merely degrades replay resistance of
--- the handshake nonce. It never affects the secrecy of the shared secret.
---@param nbytes number
---@return string
function M.random_hex(nbytes)
  local ok, data = pcall(uv.random, nbytes)
  if ok and type(data) == "string" and #data == nbytes then
    return to_hex(data)
  end

  local fd = uv.fs_open("/dev/urandom", "r", 438)
  if fd then
    local read_ok, bytes = pcall(uv.fs_read, fd, nbytes, -1)
    pcall(uv.fs_close, fd)
    if read_ok and type(bytes) == "string" and #bytes == nbytes then
      return to_hex(bytes)
    end
  end

  math.randomseed(os.time() + math.floor(os.clock() * 1e6))
  local out = {}
  for i = 1, nbytes do
    out[i] = string.format("%02x", math.random(0, 255))
  end
  return table.concat(out)
end

--- Proof of knowledge of `secret` for a given challenge `nonce`.
--- The secret itself is never transmitted.
---@param nonce string
---@param secret string
---@return string
function M.proof(nonce, secret)
  return vim.fn.sha256(nonce .. ":" .. secret)
end

--- Comparison whose running time does not depend on where the first
--- differing byte is, so a peer cannot probe for the correct proof
--- byte-by-byte by timing our reply.
---@param a string
---@param b string
---@return boolean
function M.secure_eq(a, b)
  if type(a) ~= "string" or type(b) ~= "string" then
    return false
  end
  if #a ~= #b then
    return false
  end
  local diff = 0
  for i = 1, #a do
    diff = bit.bor(diff, bit.bxor(a:byte(i), b:byte(i)))
  end
  return diff == 0
end

--------------------------------------------------------------------- connection

---@class share.Conn
---@field sock userdata libuv tcp handle
---@field rx string unparsed receive buffer
---@field closed boolean
---@field authed boolean
---@field name string|nil peer-supplied display name
local Conn = {}
Conn.__index = Conn
M.Conn = Conn

---@param sock userdata
---@return share.Conn
function Conn.new(sock)
  return setmetatable({
    sock = sock,
    rx = "",
    closed = false,
    authed = false,
    name = nil,
  }, Conn)
end

--- Encode and write a single message. Never raises.
---@param msg table
function Conn:send(msg)
  if self.closed then
    return
  end
  local ok, encoded = pcall(vim.json.encode, msg)
  if not ok then
    return
  end
  pcall(function()
    self.sock:write(encoded .. "\n")
  end)
end

--- Begin reading frames.
---
--- Both callbacks are invoked on the main loop via vim.schedule(), so they may
--- freely call the Neovim API. Doing this inside the raw libuv callback would
--- be a fast-event context violation (E5560).
---@param on_msg fun(conn: share.Conn, msg: table)
---@param on_close fun(conn: share.Conn, err: string|nil)|nil
function Conn:start(on_msg, on_close)
  self.sock:read_start(function(err, chunk)
    if err or not chunk then
      vim.schedule(function()
        self:_die(on_close, err)
      end)
      return
    end

    -- Pure Lua string work only: legal inside a fast event.
    self.rx = self.rx .. chunk
    if #self.rx > MAX_FRAME then
      vim.schedule(function()
        self:_die(on_close, "frame too large")
      end)
      return
    end

    local msgs = {}
    while true do
      local nl = self.rx:find("\n", 1, true)
      if not nl then
        break
      end
      local line = self.rx:sub(1, nl - 1)
      self.rx = self.rx:sub(nl + 1)
      if #line > 0 then
        local decoded_ok, msg = pcall(vim.json.decode, line)
        if decoded_ok and type(msg) == "table" then
          msgs[#msgs + 1] = msg
        end
      end
    end

    if #msgs > 0 then
      vim.schedule(function()
        for _, msg in ipairs(msgs) do
          if self.closed then
            return
          end
          on_msg(self, msg)
        end
      end)
    end
  end)
end

---@private
function Conn:_die(on_close, err)
  if self.closed then
    return
  end
  self:close()
  if on_close then
    on_close(self, err)
  end
end

function Conn:close()
  if self.closed then
    return
  end
  self.closed = true
  pcall(function()
    self.sock:read_stop()
  end)
  pcall(function()
    if not self.sock:is_closing() then
      self.sock:close()
    end
  end)
end

return M
