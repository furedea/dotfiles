---
name: nix-dotfiles
description: >
    Use when deciding where or how to change and apply Nix-managed packages, program settings,
    dotfile links, or macOS preferences on this Apple Silicon nix-darwin/home-manager system.
---

# Nix Configuration — Dotfiles Reference

Platform: `aarch64-darwin` (Apple Silicon). Read the owning Nix file below for current values,
release channels, and package lists before editing.

## Scope & Architecture

Edit declared macOS preferences and shortcuts through `system.defaults` or the owning activation
script in `nix/darwin/default.nix`. Application dotfiles (`ghostty/config`,
`karabiner/karabiner.json`, `starship/starship.toml`, `nvim/`) need this skill only when Nix
ownership or rebuild requirements are relevant.

- `flake.nix` / `flake.lock` — inputs (`unstable` = `nixpkgs-unstable`, `llm-agents` for Claude
    Code/Codex, `agent-config` + `agent-harness`), pinned revisions, `homeSpecialArgs`
    (`extraSpecialArgs` wiring for third-party packages), `darwinConfigurations` (`mba` / `mbp`), and
    standalone `homeConfigurations."kaito@<host>"`.
- `nix/darwin/default.nix` — system layer (`system.defaults.*`, `homebrew.*`, `nix-homebrew`,
    root `system.activationScripts`).
- `nix/home/default.nix` — user layer (`home.packages`, `programs.*` including `agent-harness`,
    `home.file.*` / `xdg.configFile.*`, `home.activation`).

## Rebuild Commands

| Change scope                                                               | Command                                                                              | Notes                                             |
| -------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ | ------------------------------------------------- |
| `nix/darwin/default.nix`, `flake.nix`, or both layers                      | `sudo darwin-rebuild switch --flake "$HOME/ghq/github.com/furedea/dotfiles/#<host>"` | Rebuilds darwin + home-manager; needs `sudo`      |
| `nix/home/default.nix` only, or `agent-config` input revision bump         | `home-manager switch --flake "$HOME/ghq/github.com/furedea/dotfiles/#kaito@<host>"`  | User layer only, no `sudo`, faster iteration      |
| Files linked via `mkOutOfStoreSymlink` (`starship/starship.toml`, `nvim/`) | No rebuild needed                                                                    | Points to working tree; changes apply immediately |

- `<host>` is `mba` or `mbp`; preserve host-specific service flags in `flake.nix` (enforced by
    `standalone-home-services-match-host`). Without an output name, Home Manager selects
    `kaito@$(hostname -s)`.
- **Managed agent source**: edit `agents/` in `furedea/agent-config`
    (`~/ghq/github.com/furedea/agent-config`), merge, run `nix flake update agent-config`, then
    rebuild/activate (`packages.default` snapshots it into the Nix store before
    `programs.agent-harness` deploys). `~/.claude/` and `~/.codex/` are generated outputs, not source
    (see `docs/adr/0027_let_nix_own_python_entry_points.md`). Inspect `nix/home/default.nix` before
    changing agent packages or wrappers.

## Where to Add a Package

| What                              | Where                                                   | Example                                     |
| --------------------------------- | ------------------------------------------------------- | ------------------------------------------- |
| CLI tool in nixpkgs stable        | `nix/home/default.nix` → `home.packages`                | `bat`, `ripgrep`                            |
| CLI tool only in unstable         | `nix/home/default.nix` → `home.packages`                | `unstable.atuin`, `unstable.oxfmt`          |
| Tool from a flake input           | `nix/home/default.nix` → `home.packages`                | `llm-agents.packages.${system}.claude-code` |
| Global fallback language runtime  | `nix/home/default.nix` → `home.packages`                | `python315`, `rustc`, `nodejs_24`           |
| GUI app (macOS .app)              | `nix/darwin/default.nix` → `homebrew.casks`             | `"obsidian"`, `"arc"`                       |
| Mac App Store app                 | `nix/darwin/default.nix` → `homebrew.masApps`           | `LINE = 539883307`                          |
| Homebrew formula (not in nixpkgs) | `nix/darwin/default.nix` → `homebrew.brews`             | `"winebarrel/kasa/kasa"`                    |
| Homebrew tap                      | `nix/darwin/default.nix` → `homebrew.taps`              | `"winebarrel/kasa"`                         |
| System-wide tool (before login)   | `nix/darwin/default.nix` → `environment.systemPackages` | `pkgs.vim`                                  |

Follow the category comments in `home.packages`. For unfree packages, find `pname` from the target
package source and add it to `allowUnfreePredicate` in `flake.nix`.

## Layer Conventions

- **Programs & Zsh**: `zsh/zshrc` is copied into the Nix store (needs rebuild). Keep each tool's
    shell integration in one place — existing direnv and Atuin modules disable generated Zsh
    integration for this reason.
- **Dotfile symlinks**: use the `link` helper (`mkOutOfStoreSymlink`) for frequently edited files;
    use generated `.text` only when content depends on Nix store paths.
- **Home activation (`home.activation`)**: use only for inherently mutable state (e.g., interactive
    SSH identity checks). Never download language runtimes here; reference store binaries as
    `${pkgs.xxx}/bin/xxx`; use `|| true` only for explicitly non-fatal steps; place hooks consuming
    linked files under `entryAfter [ "linkGeneration" ]`.
- **macOS defaults & system activation**: for keys outside native nix-darwin options, use
    `system.defaults.CustomUserPreferences."com.bundle.id"`. Preserve root vs primary-user execution
    boundaries in `system.activationScripts`.
- **Homebrew**: `onActivation.cleanup = "uninstall"` removes unlisted casks/brews on the next
    `darwin-rebuild switch`, so uninstall by deleting the entry.
