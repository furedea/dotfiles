#!/usr/bin/env bats
# Executable specifications for the filetypes Neovim assigns to this repository's files under nvim/init.lua.

bats_require_minimum_version 1.5.0

@test "the dotless zsh startup files open as zsh" {
  local repo_root
  repo_root="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  run env DOTFILES_ROOT="$repo_root" nvim --headless -u NONE -i NONE -l /dev/stdin <<'LUA'
local root = vim.env.DOTFILES_ROOT
local function stub()
  return { setup = function() end, load = function() end }
end
package.preload.esa = stub
package.preload.lazy = stub
package.preload.persistence = stub
dofile(root .. "/nvim/init.lua")
vim.cmd.filetype("on")
for _, path in ipairs({ "zsh/zshrc", "zsh/zshenv" }) do
  vim.cmd.edit(root .. "/" .. path)
  assert(vim.bo.filetype == "zsh", path .. " opened as '" .. vim.bo.filetype .. "'")
end
LUA

  [ "$status" -eq 0 ]
}
