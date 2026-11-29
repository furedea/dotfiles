---
status: accepted
date: 2026-11-29
---

# ADR-0055: Mint the agent GitHub token in dotfiles

## Context and Problem Statement

Coding agents run `gh` with a one-hour GitHub App installation token instead of the owner's login.
agent-harness used to mint and refresh it (`programs.agent-harness.github.agentToken` and its
launchd job). furedea/agent-harness#262 narrowed agent-harness to rendering a neutral agent source
into each harness's native files, so credentials moved out (furedea/agent-harness#264). Something
on the owner's machines still has to mint the token and write the gh config that the agents'
`GH_CONFIG_DIR` points at.

## Considered Options

- Keep a pinned agent-harness release that still mints the token.
- Mint it with a dotfiles script using `openssl` and `curl` under launchd.
- Use a GitHub App token tool from nixpkgs or a third party.

## Decision Outcome

Chosen option: "Mint it with a dotfiles script", because dotfiles already owns the machine-level
services and the App key's location, and the GitHub REST flow (an RS256 JWT, then
`POST /app/installations/{id}/access_tokens`) fits a short script built from tools the
configuration already ships, without a new dependency or a frozen agent-harness.

- `scripts/github-app-token/mint_github_app_token.sh` mints for the App's only installation and
    replaces `hosts.yml` atomically with mode 0600, keeping the current one on any failure.
- A launchd agent on both Macs runs it at load and every 15 minutes, minting a fresh token each
    time instead of tracking expiry, so a missed or failed run still leaves a valid token.
- Each token asks for an explicit permission list (today the App's five: `actions:read`,
    `contents:write`, `issues:write`, `metadata:read`, `pull_requests:write`), so a permission
    later added to the App does not reach agents until dotfiles lists it. Repositories are not
    narrowed: the installation covers all of the owner's repositories and agents work across them.
- After the new `hosts.yml` is in place, the previous token is revoked with itself
    (`DELETE /installation/token`), so at most one agent token is live per Mac; a 401 means it
    already expired, and other failures are logged without failing the run.
- The config dir stays `~/.config/agent-harness/gh`, so the agents' `GH_CONFIG_DIR`, which dotfiles sets, and the
    sandbox rules that keep the key unreadable apply unchanged. `nix/checks.nix` requires every
    provider that agent-harness renders to deny reading the key.

### Consequences

- Good, because agent-harness carries no credential code, and the token flow is visible in one
    script with its own Bats specification.
- Good, because no state file is needed: every run is a full mint.
- Good, because a leaked token is useful for at most the 15 minutes until the next run revokes it.
- Bad, because a `gh` process keeps the token it read at start, so one that outlives the next
    run (a `gh run watch` that began just before it) gets 401 and must be restarted; the owner
    chose at most one live token over that overlap.
- Bad, because GitHub sees four mint and four revoke requests an hour per Mac instead of about
    one mint.
- Bad, because the gh config dir keeps the `agent-harness` name, which no longer owns it; renaming
    it needs a coordinated change with agent-config.
