# nvim-share

A shared buffer across Neovim instances on your LAN — either a scratch pad or a
file you already have open. You type, your friends see it appear in their
editor, and they can type back.

No relay server, no external dependencies. Everything is built on Neovim's own
`vim.uv` TCP stack, `nvim_buf_attach`, and `vim.fn.sha256()`.

Requires Neovim 0.10+ (for `vim.uv`). Tested on 0.11.4.

## How it works

One person hosts; everyone else joins. The host owns the listening socket and
relays each peer's edits to all the others, so the host is the single ordering
authority — every participant applies edits in the same order.

```
        FRIEND A ──┐
                   ├──► YOU (host) ──► relays to everyone else
        FRIEND B ──┘
```

There are two modes:

- **Scratch** (`:ShareHost` / `:ShareJoin`) — syncs a buffer called
  `share://buffer` that isn't backed by a file. Nothing on anyone's disk is
  touched. You don't need the same project, or any files at all, in common.
- **File** (`:ShareHostBuf` / `:ShareJoinBuf`) — syncs the buffer you're
  currently editing. See [the section below](#syncing-a-real-file-instead-of-the-scratch-buffer)
  before using it on real code.

## Install

**lazy.nvim / LazyVim** — drop this in `~/.config/nvim/lua/plugins/share.lua`:

```lua
return {
  {
    dir = "~/.config/nvim-plugins/nvim-share", -- or a git URL once you push it
    cmd = {
      "ShareHost", "ShareJoin", "ShareHostBuf", "ShareJoinBuf",
      "ShareOpen", "ShareStatus", "ShareStop", "ShareResync",
    },
    opts = {
      secret = "pick-something-long-and-shared",
      port = 7777,
    },
  },
}
```

`opts` makes lazy.nvim call `setup()` for you. Listing `cmd` means the plugin
isn't loaded until you actually run one of those commands.

Everyone in the session must configure the **same secret**.

### Keeping the secret out of your dotfiles

`secret` accepts a function, so you can read it from anywhere:

```lua
opts = {
  secret = function()
    return vim.trim(vim.fn.system("pass show nvim-share"))
  end,
}
```

You can also set `$NVIM_SHARE_SECRET` in your shell. If no secret is configured
by any route, you're prompted for one with `inputsecret()` when the session
starts.

## Usage

**You (hosting):**

```vim
:ShareHost           " listen on the configured port
:ShareHost 9000      " ...or a specific one
```

Then tell your friends your LAN IP:

```sh
ip route get 1.1.1.1 | awk '{print $7; exit}'    # Linux
ipconfig getifaddr en0                            # macOS
```

**Your friends (joining):**

```vim
:ShareJoin 192.168.1.42
:ShareJoin 192.168.1.42:9000
```

The shared buffer opens in a split on both sides. Type in it and it propagates.

| Command | Action |
|---|---|
| `:ShareHost [port]` | Host a session on the scratch buffer |
| `:ShareJoin <host>[:port]` | Join, into the scratch buffer |
| `:ShareHostBuf [port]` | Host a session on **the file you're editing** |
| `:ShareJoinBuf <host>[:port]` | Join, syncing into **the buffer you're in** |
| `:ShareOpen` | Reopen the synced buffer in a window |
| `:ShareStatus` | What's being synced, and who's connected |
| `:ShareResync` | Force a full buffer resync (see below) |
| `:ShareStop` | Leave / shut down |

If the host's port is blocked, open it: `sudo ufw allow 7777/tcp`.

## Syncing a real file instead of the scratch buffer

Open the file, then host it:

```vim
:e src/main.go
:ShareHostBuf
```

Your friends open **their** copy and join into it:

```vim
:e src/main.go
:ShareJoinBuf 192.168.1.42
```

Things to know before you use this on real code:

- **Joining overwrites your buffer** with the host's copy. That's the point —
  everyone starts from the same text — but if the buffer has unsaved changes
  you get a confirmation prompt first. Remote edits land in your undo tree, so
  `u` gets you back.
- **Saving is not synced.** `:w` writes your own copy, locally. Everyone saves
  their own file. Nothing writes to anyone's disk without them typing `:w`.
- **The files don't have to match.** If you attach `main.go` and the host is
  sharing `server.go`, you'll get a warning and the sync proceeds anyway —
  it's your buffer, your call.
- **Special buffers are refused** — terminals, help, quickfix, and anything
  non-modifiable. You'll get an error rather than a broken session.
- The same last-write-wins caveat below applies, and matters more here, because
  two people navigating the same source file are far likelier to land on the
  same lines than two people sharing a scratch pad.

## Conflict behaviour — read this bit

Sync is **last-write-wins**. Edits on different lines merge cleanly. Edits to
the *same lines at the same moment* will clobber one another, and the two
buffers can drift apart.

When that happens, the host runs:

```vim
:ShareResync
```

which re-pushes the host's buffer to everyone, authoritatively. A client can
also run it to request a fresh copy for themselves.

Making simultaneous same-line edits actually converge requires a CRDT or
operational transform — a much larger piece of machinery. This plugin
deliberately doesn't attempt it. In practice, if you're not both hammering the
same line, you will not notice.

## Security

The handshake is a nonce challenge: the host sends a random 16-byte nonce, and
the joiner replies with `sha256(nonce .. ":" .. secret)`. **The secret is never
transmitted**, and the comparison is constant-time, so peers can't probe for a
valid proof by timing the host's response.

But be clear about what that does and doesn't buy you:

- ✅ Random machines on the network **cannot join** without the secret.
- ❌ Traffic is **not encrypted**. Anyone who can sniff the network sees
  everything typed in the shared buffer.

On a home or office LAN with people you trust, that's usually a fine trade. For
anything sensitive, or over the internet, don't invent crypto — tunnel it:

```sh
# On the joining machine:
ssh -L 7777:localhost:7777 you@host-machine
# then, in nvim:  :ShareJoin 127.0.0.1
```

and have the host bind to loopback only:

```lua
opts = { bind = "127.0.0.1" }
```

Tailscale or WireGuard work equally well and are less fiddly for a group.

Connections that don't complete the handshake within 10 seconds are dropped,
and a peer can't make you buffer more than 8 MiB of unframed data.

## Windows

Everything the plugin depends on is cross-platform — libuv TCP, `vim.uv.random()`
(BCryptGenRandom on Windows), `vim.fn.sha256()`, and the buffer API. A Windows
peer can host or join, mixed freely with Linux and macOS peers.

Three differences worth knowing:

**Config path.** The plugin spec goes in
`%LOCALAPPDATA%\nvim\lua\plugins\share.lua` — i.e. `~/AppData/Local/nvim/`,
not `~/.config/nvim/`. In PowerShell:

```powershell
mkdir -Force $env:LOCALAPPDATA\nvim\lua\plugins
nvim $env:LOCALAPPDATA\nvim\lua\plugins\share.lua
```

**Firewall.** Only matters if the Windows machine is the *host*. Joining needs
no inbound rule. To host, run once in an **Administrator** PowerShell:

```powershell
New-NetFirewallRule -DisplayName "nvim-share" -Direction Inbound `
  -Protocol TCP -LocalPort 7777 -Action Allow -Profile Private
```

`-Profile Private` keeps the rule off public/coffee-shop networks. Also check
the network is actually marked Private, or Windows blocks it regardless:

```powershell
Get-NetConnectionProfile
```

**WSL is a separate machine.** If Neovim runs inside WSL2, it has its own
virtual network — its IP is *not* the Windows host's LAN IP. Joining outward
from WSL2 works fine through NAT. *Hosting* from WSL2 does not: peers on the
LAN can't reach it without `netsh interface portproxy` forwarding. If your
Windows friend wants to host, the simplest fix is to use the native Windows
build of Neovim rather than the WSL one.

Line endings need no special handling — `nvim_buf_get_lines` returns lines
without their terminator, so CRLF and LF peers interoperate, and each side
writes its own `'fileformat'` on `:w`.

## Layout

```
nvim-share/
├── plugin/share.lua        -- command registration only
├── lua/share/
│   ├── init.lua             -- setup(), config, secret resolution
│   ├── protocol.lua         -- framing, nonce/proof, Conn wrapper
│   ├── buf.lua              -- target buffer, echo guard, cursor preservation
│   └── session.lua          -- host/join/relay lifecycle
└── tests/
    ├── run.sh               -- end-to-end suite
    ├── peer.lua             -- parameterised headless peer (scratch mode)
    └── filepeer.lua         -- parameterised headless peer (file mode)
```

## Tests

```sh
./tests/run.sh
```

This spawns real headless Neovim processes that talk to each other over
loopback and asserts that:

1. two peers' buffers converge, in both directions;
2. a wrong secret is rejected, without leaking the rejected peer's text into
   the host's buffer;
3. the host relays between two clients that never connect to each other;
4. file mode syncs the actual file buffer (not a scratch one) and warns when
   peers attached differently-named files;
5. special buffers — help, terminal, quickfix — are refused with an
   explanation.
