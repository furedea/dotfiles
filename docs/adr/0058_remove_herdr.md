# Remove Herdr

## Context and Problem Statement

Herdr was kept as a terminal multiplexer after its agent integrations were dropped, because agent
sessions and approved lanes run in T3 Code
([agent-config ADR-0035](https://github.com/furedea/agent-config/blob/main/docs/adr/0035_carry_lanes_only_on_t3_code_and_drop_herdr.md)).
The owner has since moved to Rex (the Dock slot and the Option+K hotkey now point at it), so Herdr is
no longer used. It still costs a package from `llm-agents.nix`, a generated zsh completion, a linked
config, a merge popup script with its tests, and a config-reload activation hook that must keep
working on every update. Its `hl` and `hr` Zsh abbreviations were already removed when the Zsh
configuration moved into the Nix store.

## Considered Options

- Keep Herdr as a terminal UI, as the earlier decision did.
- Remove Herdr and everything that only served it.

## Decision Outcome

Chosen option: "Remove Herdr and everything that only served it", because an unused multiplexer
keeps a package, a completion build, a script, and an activation hook alive for no user.

### Consequences

- Good, because `llm-agents.nix` now supplies only the agent CLIs, and the `herdr-removed` contract in
    [`nix/checks.nix`](../../nix/checks.nix) fails if the package, config link, or reload hook returns.
- Bad, because remote terminal sessions through `herdr --remote` are gone; a host that still runs a
    Herdr server must stop it by hand.
