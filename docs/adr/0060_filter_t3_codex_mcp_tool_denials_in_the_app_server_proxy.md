# Filter T3 Codex MCP tool denials in the app-server proxy

## Context and Problem Statement

agent-config's `agents/t3_tools.json` classifies T3 Code's MCP tools, and its denied list keeps
write, secret, scheduling, device, preview, and agent-control tools away from agent lanes
(furedea/agent-config#456, [ADR-0036](0036_review_only_commands_that_reach_past_the_sandbox.md)).
Terminal Codex receives the deny list from `~/.codex/config.toml`, but T3 Code starts Codex over
`codex app-server` JSON-RPC and sends runtime MCP configuration in `thread/start`,
`thread/resume`, and `thread/fork` requests. In T3 Code 0.1.16 those requests carry
`params.config["mcp_servers.t3-code"].disabled_tools` and
`params.config["mcp_servers.t3-code-direct"].enabled_tools`, which replace the file's tool
filtering and expose the denied tools to both worker and orchestrator Codex threads. In
addition, T3 Code's `tool_call` MCP tool is a server-side proxy that calls any T3 MCP tool by
name; Codex's client-side `disabled_tools` never reaches through it. Where should the deny list
be enforced without changing terminal Codex or the sandbox boundary?

## Considered Options

- Put the deny list only in `~/.codex/config.toml`. T3 Code's per-thread runtime `config`
    overrides it on every `thread/start`, `thread/resume`, and `thread/fork`, so the gap stays
    open.
- Patch or fork the T3 Code server bundle to merge agent-config's denials. Upstream would have to
    carry this personal policy, and every T3 Code bump would need a patch to maintain.
- Disable Codex in T3 Code again (the #599 decision). That closes the exposure by removing the
    Codex lane, not by enforcing the shared tool classification.
- Interpose a stdio JSON-RPC line filter on T3 Code's `codex app-server` invocation. The filter
    reads the denied list baked into the launcher from the pinned agent-config input at Nix build
    time, merges every denied name (plus the `tool_call` proxy) into `disabled_tools`, and removes
    them from `enabled_tools` in every T3 Code MCP server config entry. Non-app-server invocations
    and terminal Codex stay unchanged.

## Decision Outcome

Chosen option: "Interpose a stdio JSON-RPC line filter on T3 Code's `codex app-server` invocation",
because it enforces the single source of truth at the boundary T3 Code actually rewrites, while
keeping terminal Codex and the T3 bundle untouched.

- `nix/sandboxed_agent.nix` flattens all arrays under `.denied` in
    `${agent-config}/agents/t3_tools.json`, adds `tool_call`, and bakes the JSON array into the
    T3-only Codex launcher as `SANDBOX_CODEX_DENIED_TOOLS`. The launcher and filter are Nix-store
    files, so Codex cannot change the policy.
- `scripts/sandbox/run_sandboxed_agent.sh` runs the filter inside the same `srt` boundary as
    Codex when the launcher is invoked with `app-server` as its first argument. The filter
    (`scripts/codex/filter_app_server.py`) rewrites each incoming JSON-RPC line, merges denials
    into `disabled_tools`, strips them from `enabled_tools`, flushes every line, forwards signals
    to Codex, and preserves Codex's stdout, stderr, and exit status. Other invocations, including
    the `--version` probe, keep the existing path, and terminal `codex` remains the unwrapped
    signed release ([ADR-0059](0059_run_t3_code_codex_inside_srt.md)).
- The filter fails closed when the deny list is missing or malformed. Unrelated or malformed
    JSON-RPC lines pass through unchanged; only `params.config` entries for `mcp_servers.t3-code*`
    are rewritten.
- `nix/checks.nix` requires the T3 Codex launcher to embed the denied list from agent-config and
    the filter path, other sandboxed launchers not to carry it, and the home `codex` to stay the
    raw signed release. Unit and process tests cover the rewrite, `tool_call` proxy denial, exit
    code, streaming, and malformed input; the launcher Bats suite covers app-server interposition.

### Consequences

- Good, because T3 Code's worker and orchestrator Codex threads now enforce the same denied T3
    tool set as the other agent lanes, including across T3 Code's runtime config overrides and the
    server-side `tool_call` proxy.
- Good, because the deny list stays in agent-config and updates with the flake input; no T3 Code
    bundle patch or duplicated tool list is needed.
- Bad, because the filter adds one Python process between `srt` and Codex for app-server sessions
    and must track T3 Code's JSON-RPC config shape if it changes.
- Bad, because the filter trusts T3 Code's `params.config` shape; an upstream protocol change
    that moves the MCP server config out of `params.config` would need a matching filter update
    and test.
