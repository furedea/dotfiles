# Keep Herdr as a terminal UI without agent integrations

## Context and Problem Statement

Herdr replaced tmux and also carried the coding agents: Home Manager installed its agent skill
(`herdr --skill`), composed the hooks that `herdr integration install` writes into Claude Code and
Codex, wrapped Codex to turn off its own notifications inside Herdr, installed `herdr-core`, and
built and linked the `persiyanov.reviewr` plugin through an activation script. Agent sessions and
approved lanes now run in T3 Code
([agent-config ADR-0035](https://github.com/furedea/agent-config/blob/main/docs/adr/0035_carry_lanes_only_on_t3_code_and_drop_herdr.md)),
so nothing uses those integrations, while each Herdr or plugin update still has to keep them
building. Herdr is still used as the terminal multiplexer, locally and through `herdr --remote`.

## Considered Options

- Keep the agent integrations so agents can still run in Herdr panes.
- Keep only the `reviewr` plugin. It was reconciled by Home Manager activation through the
    official `herdr plugin` CLI, chosen over immutable registry symlinks or a derivation per
    plugin because the registry is mutable and manual plugins had to survive; it was then built
    from its pinned commit with `buildRustPackage` and linked, instead of installed, because the
    upstream installer downloads a release binary that the pin does not bound. It is dropped here
    because its diff view served agent output, which is now reviewed in T3 Code and in pull
    requests, and it alone kept a Rust build, a plugin manifest rewrite, and the sync script.
- Remove Herdr entirely.
- Keep Herdr as a terminal UI and remove the agent skill, hooks, Codex wrapper, `herdr-core`, and
    every plugin.

## Decision Outcome

Chosen option: "Keep Herdr as a terminal UI and remove the agent skill, hooks, Codex wrapper,
`herdr-core`, and every plugin", because the multiplexer and remote sessions are still used and
cost only the package, its completion, and one linked config, while everything removed served
agents that no longer run there.

### Consequences

- Good, because a Herdr update no longer has to keep a hook bundle, a plugin build, or a sync
    script working, and agents receive no Herdr hooks or skill; the `herdr-terminal-ui-only`
    contract in [`nix/checks.nix`](../../nix/checks.nix) fails if any of them returns.
- Good, because Codex runs as the signed release without a wrapper, so it keeps its own
    notifications.
- Bad, because the Herdr sidebar no longer shows agent state, and the reviewr diff pane is gone.
- Cleaning a host is manual: `herdr plugin unlink persiyanov.reviewr`, since the plugin was
    linked rather than installed.
