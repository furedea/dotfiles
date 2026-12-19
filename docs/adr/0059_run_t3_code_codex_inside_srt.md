# ADR-0059: Run T3 Code's Codex inside srt and keep terminal codex unwrapped

## Context and Problem Statement

T3 Code starts a thread in full-access by default (`defaultRuntimeMode = "full-access"`), which
maps to Codex's `danger-full-access` mode and turns off Codex's built-in Seatbelt sandbox. Codex
was therefore disabled in T3 Code (`providerInstances.codex.enabled = false`, issue #599) because
the full-access default would otherwise run T3 Code's Codex with no OS boundary at all. The terminal
`codex` still had to keep its own Seatbelt available for standalone commands such as
`codex exec -s read-only` (used by the `git cc` alias), so wrapping every `codex` on the user's PATH
in srt would introduce a nested Seatbelt conflict inside those commands. Where should the outer
sandbox sit for T3 Code's Codex while leaving terminal `codex` alone?

## Considered Options

- Keep Codex disabled in T3 Code (the #599 decision). It avoids the unsandboxed full-access run,
    but T3 Code loses Codex entirely and terminal `codex` still has no outer srt boundary.
- Wrap every `codex` on PATH in srt. One launcher would cover both T3 Code and the terminal, but
    `codex exec -s read-only` and other terminal invocations that enable Codex's own Seatbelt would
    start Seatbelt inside srt, which macOS does not support, and would take away Codex's own
    per-command sandbox modes.
- Run only T3 Code's Codex through an srt-wrapped launcher injected into T3 Code's provider
    packages, and leave the terminal `codex` as the unwrapped signed release. T3 Code's full-access
    then turns off only Codex's inner Seatbelt; the outer srt policy supplies the boundary, while
    standalone terminal invocations keep Codex's built-in Seatbelt and its modes intact.

## Decision Outcome

Chosen option: "Run only T3 Code's Codex through an srt-wrapped launcher injected into T3 Code's
provider packages", because T3 Code always starts its Codex in a mode that drops Codex's own
sandbox, while terminal Codex invocations depend on that sandbox.

- `nix/sandboxed_agent.nix` declares a `codex` agent profile with `stateDir = "~/.codex"`, sharing
    the Claude settings-derived read/write denies, `git_exact_denies.sh`, the model API hosts, and
    the agent-harness hook-state allowance with pi and dsh. Files agent-harness deploys under
    `~/.codex` (`AGENTS.md`, `config.toml`, `hooks`, `hooks.json`, `rules`, and `skills`) are
    write-denied, so T3 Code's Codex cannot unregister the hooks that guard it or change its rules
    and configuration.
- `nix/home/default.nix` gives T3 Code `providerPackages` (and therefore its server PATH) the
    srt-wrapped `codex` launcher instead of the raw signed binary. The signed release stays the
    target the launcher execs, so the vendor signature and Keychain ACL of [ADR-0041](0041_package_codex_from_the_signed_release.md)
    are preserved. The user's normal `codex` package stays the unwrapped signed release, so terminal
    invocations keep their own Seatbelt sandbox.
- T3 Code probes local Codex from its server working directory, the home directory, with
    `codex --version`, `codex app-server --help`, and `codex app-server` for provider status. The
    codex launcher opts in to running the lone `--version` unwrapped (it prints the version and
    exits) and uses a dedicated `~/.cache/sandboxed-agent/codex` fallback directory when started
    from the home directory; the home directory itself never becomes an srt write root. Sessions
    T3 Code starts in a project worktree use that worktree as the launch directory, as pi does.
- `nix/home/t3_settings.nix` sets `providerInstances.codex.enabled = true`; T3 Code's full-access
    default remains safe because Codex's process now runs inside the outer srt policy.
- T3 Code rewrites Codex's MCP tool filtering in its app-server requests, so the launcher also
    filters those requests to enforce agent-config's denied T3 tools
    ([ADR-0060](0060_filter_t3_codex_mcp_tool_denials_in_the_app_server_proxy.md)).
- `nix/checks.nix` and `tests/sandbox/run_sandboxed_agent.bats` check that T3 Code's provider path
    carries the srt-wrapped Codex (not the raw binary), that the home `codex` stays the unwrapped
    release, that Codex's profile denies writes to the managed `~/.codex` paths, and that the home
    fallback is accepted without making the home directory writable.

### Consequences

- Good, because T3 Code's Codex is re-enabled under one OS boundary that covers its tools, hooks,
    and child processes, without nested Seatbelt conflicts.
- Good, because terminal `codex exec -s read-only` and other standalone invocations keep Codex's own
    sandbox modes and the signed release's Keychain identity.
- Bad, because T3 Code's provider status and other app-server probes started from its home working
    directory run from the dedicated empty cache directory rather than the home directory; a T3
    Code thread started with no project directory also lands there and cannot write home files.
- Bad, because terminal `codex` remains without an outer srt boundary and trusts Codex's built-in
    Seatbelt policy instead of dotfiles' shared agent policy.
