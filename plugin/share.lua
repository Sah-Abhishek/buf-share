if vim.g.loaded_share then
  return
end
vim.g.loaded_share = true

-- Registration only. The require() calls live inside the callbacks so that
-- nothing under lua/share/ is read from disk until a command is actually run.

vim.api.nvim_create_user_command("ShareHost", function(o)
  require("share").host({ port = tonumber(o.args) })
end, {
  nargs = "?",
  desc = "Host a shared-buffer session. Optional argument: port.",
})

vim.api.nvim_create_user_command("ShareJoin", function(o)
  require("share").join(o.args)
end, {
  nargs = 1,
  desc = "Join a shared-buffer session: :ShareJoin <host>[:port]",
})

vim.api.nvim_create_user_command("ShareHostBuf", function(o)
  require("share").host({ port = tonumber(o.args), buf = vim.api.nvim_get_current_buf() })
end, {
  nargs = "?",
  desc = "Host a session syncing THIS file buffer. Optional argument: port.",
})

vim.api.nvim_create_user_command("ShareJoinBuf", function(o)
  require("share").join(o.args, { buf = vim.api.nvim_get_current_buf() })
end, {
  nargs = 1,
  desc = "Join a session, syncing into THIS buffer: :ShareJoinBuf <host>[:port]",
})

vim.api.nvim_create_user_command("ShareStop", function()
  require("share").stop()
end, { desc = "Leave or shut down the current share session." })

vim.api.nvim_create_user_command("ShareResync", function()
  require("share").resync()
end, { desc = "Force a full buffer resync from the host." })

vim.api.nvim_create_user_command("ShareStatus", function()
  require("share").status()
end, { desc = "Show the current share session status." })

vim.api.nvim_create_user_command("ShareOpen", function()
  require("share").open()
end, { desc = "Open the shared buffer in a window." })
