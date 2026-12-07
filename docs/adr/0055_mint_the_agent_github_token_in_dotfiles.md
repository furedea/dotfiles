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
- Each token asks for an explicit permission list (today `actions`, `contents`, `issues`,
    `metadata`, and `pull_requests`, all read), so a permission later added to the App does not
    reach agents until dotfiles lists it. The token covers only the installation's public
    repositories (`--public-only`): agents write to GitHub and read private repositories only
    through the GitHub Gateway (furedea/agent-config#291), whose own token the same script mints.
- Each run keeps the `hosts.yml` it replaces as `hosts.previous.yml` (mode 0600, same directory,
    replaced atomically). After the new `hosts.yml` is in place, the token `hosts.previous.yml`
    held, minted two runs ago, is revoked with itself (`DELETE /installation/token`), so at most two
    agent tokens are live per Mac; a 401 means it already expired, and other failures are logged
    without failing the run.
- The config dir stays `~/.config/agent-harness/gh`, so the agents' `GH_CONFIG_DIR`, which dotfiles sets, and the
    sandbox rules that keep the key unreadable apply unchanged. `nix/checks.nix` requires every
    provider that agent-harness renders to deny reading the key.

### Consequences

- Good, because agent-harness carries no credential code, and the token flow is visible in one
    script with its own Bats specification.
- Good, because every run is a full mint; the only state is the previous `hosts.yml`, kept next
    to the current one.
- Good, because a `gh` process keeps the token it read at start, and that token stays valid
    through the next run, so a `gh run watch` that began just before a run keeps working for at
    least 15 more minutes.
- Bad, because two tokens are live at once, and a leaked token stays useful for up to 30 minutes
    until the second run after it revokes it, instead of 15; the owner chose that overlap over
    cutting off long `gh` processes.
- Bad, because GitHub sees four mint and four revoke requests an hour per Mac instead of about
    one mint.
- Bad, because a run whose public repository listing fails, or finds none, mints nothing rather
    than a token for every repository, so the agents' `gh` stops working within the hour unless a later
    run succeeds; only `~/Library/Logs/agent-github-token.log` says why.
- Bad, because the gh config dir keeps the `agent-harness` name, which no longer owns it; renaming
    it needs a coordinated change with agent-config.
