#!/usr/bin/env bats
# Executable specifications for plugins pruned in favour of built-in Neovim features.

bats_require_minimum_version 1.5.0

@test "pruned plugins are not configured and the kept plugins remain" {
  local repo_root
  repo_root="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  run env DOTFILES_ROOT="$repo_root" nvim --headless -u NONE -i NONE -l /dev/stdin <<'LUA'
local root = vim.env.DOTFILES_ROOT
local configured = {}
local function collect_dependencies(value)
  if type(value) == "string" then
    configured[value] = true
  elseif type(value) == "table" then
    for _, item in ipairs(value) do
      collect_dependencies(item)
    end
  end
end
for _, file in ipairs(vim.fn.glob(root .. "/nvim/lua/plugins/*.lua", false, true)) do
  for _, spec in ipairs(dofile(file)) do
    if type(spec[1]) == "string" then
      configured[spec[1]] = true
    end
    collect_dependencies(spec.dependencies)
  end
end
for _, plugin in ipairs({
  "L3MON4D3/LuaSnip",
  "numToStr/Comment.nvim",
  "nvimdev/lspsaga.nvim",
  "bennypowers/nvim-regexplainer",
  "noir4y/comment-translate.nvim",
  "akinsho/git-conflict.nvim",
  "folke/persistence.nvim",
  "romgrk/barbar.nvim",
}) do
  assert(not configured[plugin], plugin .. " must not be configured")
end
for _, plugin in ipairs({
  "folke/noice.nvim",
  "folke/trouble.nvim",
  "nvim-neotest/neotest",
  "uga-rosa/ccc.nvim",
  "smjonas/inc-rename.nvim",
  "windwp/nvim-ts-autotag",
  "lervag/vimtex",
  "nvim-telescope/telescope.nvim",
  "stevearc/oil.nvim",
}) do
  assert(configured[plugin], plugin .. " must remain configured")
end
local init_source = table.concat(vim.fn.readfile(root .. "/nvim/init.lua"), "\n")
assert(not init_source:find("persistence", 1, true), "init.lua must not restore sessions via persistence.nvim")
LUA

  [ "$status" -eq 0 ]
}

@test "blink.cmp uses the built-in snippet preset without LuaSnip" {
  local repo_root
  repo_root="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  run env DOTFILES_ROOT="$repo_root" nvim --headless -u NONE -i NONE -l /dev/stdin <<'LUA'
local root = vim.env.DOTFILES_ROOT
local spec
for _, plugin in ipairs(dofile(root .. "/nvim/lua/plugins/completion.lua")) do
  if plugin[1] == "saghen/blink.cmp" then spec = plugin end
end
assert(spec, "blink.cmp spec is missing")
assert(spec.opts.snippets.preset == "default", "snippets must use the built-in preset")
for _, dependency in ipairs(spec.dependencies or {}) do
  assert(dependency ~= "L3MON4D3/LuaSnip", "LuaSnip must not be a blink.cmp dependency")
end
LUA

  [ "$status" -eq 0 ]
}

@test "LspAttach maps gd to definition and gr to Telescope references" {
  local repo_root
  repo_root="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  run env DOTFILES_ROOT="$repo_root" nvim --headless -u NONE -i NONE -l /dev/stdin <<'LUA'
local root = vim.env.DOTFILES_ROOT
dofile(root .. "/nvim/lua/plugins/lsp.lua")[1].config()
local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_set_current_buf(buf)
vim.api.nvim_exec_autocmds("LspAttach", { buffer = buf, data = { client_id = 1 } })
local gd = vim.fn.maparg("gd", "n", false, true)
assert(gd.callback == vim.lsp.buf.definition, "gd must jump to the definition")
local gr = vim.fn.maparg("gr", "n", false, true)
assert(gr.rhs == "<cmd>Telescope lsp_references<cr>", "gr must open Telescope LSP references")
LUA

  [ "$status" -eq 0 ]
}

@test "which-key drops the buffer and comment-translate entries but keeps the code group" {
  local repo_root
  repo_root="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  run env DOTFILES_ROOT="$repo_root" nvim --headless -u NONE -i NONE -l /dev/stdin <<'LUA'
local root = vim.env.DOTFILES_ROOT
local spec
for _, plugin in ipairs(dofile(root .. "/nvim/lua/plugins/other.lua")) do
  if plugin[1] == "folke/which-key.nvim" then spec = plugin end
end
assert(spec, "which-key.nvim spec is missing")
local lhs = {}
for _, entry in ipairs(spec.opts.spec) do
  lhs[entry[1]] = true
end
assert(not lhs["<leader>b"], "<leader>b must not be registered without barbar.nvim")
assert(not lhs["<leader>cc"], "<leader>cc must not be registered without comment-translate.nvim")
assert(lhs["<leader>c"], "<leader>c must stay for <leader>ca")
LUA

  [ "$status" -eq 0 ]
}
