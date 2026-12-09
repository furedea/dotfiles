# Formatting and dependency-free lint for this repository, built from furedea/treefmt-config's
# modules with the caller's nixpkgs, so treefmt, the commit gate, CI, and the editor's dprint
# config all come from one definition pinned by flake.lock.
{
  lib,
  pkgs,
  treefmt-config,
}:
let
  configuration = pkgs.treefmt.evalConfig [
    treefmt-config.modules.base
    treefmt-config.modules.docs
    treefmt-config.modules.shell
    treefmt-config.modules.python
    treefmt-config.modules.lua
    {
      # vulture parses with its own interpreter, and nixpkgs' python3 (3.13) rejects the
      # unparenthesized `except A, B:` this repository's Python 3.15 code uses. Python 3.14 parses
      # it and, unlike python315Packages, comes from the binary cache.
      settings.formatter.vulture.command = lib.mkForce (lib.getExe pkgs.python314Packages.vulture);

      # selene reads only the tree root's selene.toml, and this repository's Lua is the Neovim
      # config, whose selene.toml and `vim` standard library live in nvim/.
      settings.formatter.selene.options = [
        "--config"
        "nvim/selene.toml"
      ];
    }
  ];

  dprintConfigOption = "--config=";
  dprintConfigPath = lib.removePrefix dprintConfigOption (
    lib.findFirst (lib.hasPrefix dprintConfigOption)
      (throw "treefmt-config's dprint formatter no longer passes ${dprintConfigOption}")
      configuration.config.settings.formatter.dprint.options
  );
in
{
  treefmt = configuration.config.result;

  # The dprint config the docs module hands treefmt, so the editor formats Markdown, JSON, and
  # TOML exactly as the commit gate checks them. A derivation of its own lets `nix build` fetch it.
  dprintConfig = pkgs.runCommandLocal "dprint.json" { } ''
    cp ${dprintConfigPath} "$out"
  '';
}
