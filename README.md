# dotfiles

Personal macOS configuration for an Apple Silicon Mac. Nix flakes compose
nix-darwin, Home Manager, Homebrew, editable dotfile symlinks, and the local AI
agent environment.

## Architecture

| Layer                  | Authority                                          | Responsibility                                                     |
| ---------------------- | -------------------------------------------------- | ------------------------------------------------------------------ |
| Flake composition      | [`flake.nix`](flake.nix)                           | Inputs, supported outputs, username, platform, and shared packages |
| macOS system           | [`nix/darwin/default.nix`](nix/darwin/default.nix) | System defaults, Homebrew, Nix settings, and privileged activation |
| User environment       | [`nix/home/default.nix`](nix/home/default.nix)     | CLI packages, Home Manager programs, symlinks, and user activation |
| Local Nix packages     | [`nix/packages/`](nix/packages/)                   | Local derivations and narrowly scoped package overrides            |
| Editable configuration | Top-level application directories                  | Files linked from this checkout into `$HOME`                       |

The primary outputs are:

- `darwinConfigurations.mbp`: the complete MacBook Pro configuration
- `darwinConfigurations.mba`: the complete MacBook Air configuration
- `homeConfigurations."kaito@mbp"` and `homeConfigurations."kaito@mba"`: each
    host's user environment for faster iteration
- `formatter.<system>`: treefmt with this repository's formatters and linters
- `packages.<system>.dprint-config`: the dprint config installed as `~/dprint.json`
- `devShells.<system>.default`: treefmt, prek, commitlint, and the test tools for
    repository work

The repository currently assumes:

- `aarch64-darwin`
- macOS user `kaito`
- checkout path `~/ghq/github.com/furedea/dotfiles`

The username and checkout path are defined together in [`flake.nix`](flake.nix).
Change them there before applying the configuration for another user or path.

## Bootstrap a New Mac

1. Install upstream Nix with flakes enabled:

    ```sh
    curl -sSfL https://artifacts.nixos.org/nix-installer | sh -s -- install --enable-flakes
    ```

2. Open a new shell and clone this repository at the configured path:

    ```sh
    git clone https://github.com/furedea/dotfiles \
      "$HOME/ghq/github.com/furedea/dotfiles"
    cd "$HOME/ghq/github.com/furedea/dotfiles"
    ```

3. Bootstrap nix-darwin with the output for the current Mac:

    ```sh
    # Use .#mba on the MacBook Air.
    sudo nix run \
      github:nix-darwin/nix-darwin/nix-darwin-26.05#darwin-rebuild \
      -- switch --flake .#mbp
    ```

The first switch installs the `darwin-rebuild` and `home-manager` commands used
for later updates.

### Bootstrap a Linux Server without Nix

Servers without Nix or root access use the bootstrap script in
[furedea/agent-config](https://github.com/furedea/agent-config#bootstrap-a-linux-server-without-nix).

## Apply Changes

Use the full switch to converge the actual Mac, including both nix-darwin and
its integrated Home Manager profile:

```sh
# Use #mba on the MacBook Air.
sudo darwin-rebuild switch --flake \
  "$HOME/ghq/github.com/furedea/dotfiles/#mbp"
```

For changes limited to [`nix/home/default.nix`](nix/home/default.nix), the
standalone Home Manager output provides a faster, unprivileged feedback loop:

```sh
home-manager switch --flake \
  "$HOME/ghq/github.com/furedea/dotfiles/#kaito@mbp"
```

Each `kaito@<host>` output enables the same host-specific services as the
matching `darwinConfigurations` host. Use `kaito@mba` on the MacBook Air.

Run `:Lazy update` in Neovim to update editor plugins and commit the resulting
`nvim/lazy-lock.json` change.

The standalone and nix-darwin-integrated Home Manager outputs use different
profiles. A package removed with only `home-manager switch` may remain visible
from `/etc/profiles/per-user/kaito` until the next full `darwin-rebuild switch`.

Files managed with `mkOutOfStoreSymlink` update immediately when their source in
this checkout changes. Nix-generated files and Home Manager program settings
still require a switch.

### Rust Language Server

Start Neovim from each project's direnv-enabled shell. Rust connections use
[lspmux](https://codeberg.org/p2502/lspmux); other language servers start directly.
Home Manager manages its LaunchAgent and native macOS configuration under
`~/Library/Application Support/lspmux/`. Inspect the service with `lspmux config`,
`lspmux status --json`, or `~/Library/Logs/lspmux.log`.

The global analyzer is independent of rustup. Keep `rust-analyzer` out of project
dev shells; provide the project's compiler, Cargo, Clippy, and Rust sources there.
The environment allowlist in [`nix/home/default.nix`](nix/home/default.nix) forwards
toolchain and native build settings from Neovim. Add project-specific build
variables there when needed; arbitrary environment variables are not forwarded.
Changing directories inside an existing Neovim does not run the shell's direnv
hook. Open another Neovim from the other project's shell when toolchains differ.

The daemon reuses an analyzer when its workspace, executable, arguments, and
forwarded environment match. After the last client disconnects, the analyzer
remains until the configured idle timeout and the next garbage collection check.
The daemon itself remains available. Restart Neovim from a refreshed shell after
changing a toolchain or build environment. LSP multi-folder workspaces are not
supported by lspmux 0.3.0; Cargo workspace members can share their Cargo root.
If only configuration files change and the forwarded environment stays identical,
wait for the old instance to expire or restart the service before reconnecting.

## What Is Managed

### macOS and Homebrew

[`nix/darwin/default.nix`](nix/darwin/default.nix) manages:

- Nix flakes, weekly garbage collection, and Touch ID authentication for `sudo`
- keyboard, text input, Finder, Dock, trackpad, screenshots, lock screen, menu
    clock, Spotlight, and other macOS defaults
- Dock applications: Tinycast, Ghostty, Dia, Obsidian, OrbStack, Slack,
    System Settings, and Nani
- display sleep disabled on both battery and charger
- Homebrew through nix-homebrew, with unlisted packages removed on activation

The current cask set is:

```text
chatgpt                deepl                  discord
font-jetbrains-mono    ghostty                google-chrome
homerow                karabiner-elements     mactex
microsoft-excel        microsoft-powerpoint   microsoft-word
nani                   obsidian               orbstack
skim                   slack                  steam
tailscale-app          thebrowsercompany-dia  tinycast
vimr
```

The cask list in `nix/darwin/default.nix` is authoritative.

### User Environment

[`nix/home/default.nix`](nix/home/default.nix) installs and configures:

- shell and navigation tools including Zsh plugins, Starship, Atuin, direnv,
    zoxide, ghq, roots, git-wt, fzf, eza, bat, fd, ripgrep, and Yazi
- Git, Delta, GitHub CLI, Lazygit, Neovim, Tree-sitter, and Vim configuration
- Nix, Bash, Python, Rust, TypeScript, Lua, LaTeX, formatting, and linting tools
- Claude Code, Codex, pi, and Freehand
- `programs.git`, `programs.delta`, `programs.gh`, `programs.lazygit`,
    `programs.direnv`, `programs.atuin`, `programs.agent-harness`, and
    `programs.yazi`

Default-on telemetry and update checks are disabled for GitHub CLI, gh-stack,
Homebrew, dsh, Codex, Atuin, and Lazygit; the environment opt-outs are exported
from `zsh/zshenv` and from the Claude Code and Codex environments. lspmux listens
on a Unix socket under `~/Library/Application Support/lspmux/` instead of TCP.

Activation rebuilds the Zsh completion cache, reports how to export the SSH public key
from 1Password when it is missing.

### AI Agent Environment

The [agent-config](https://github.com/furedea/agent-config) repository owns the personal
cross-provider agent source: instructions, policies, hooks, skills, and provider settings for Claude Code,
Codex, and pi. The
[agent-harness](https://github.com/furedea/agent-harness) flake renders and deploys
that source for each provider.

Agents run `gh` as a GitHub App, not as the owner. The `agent-github-token` launchd
agent mints a one-hour installation token with a fixed read-only permission list for the App's public
repositories every 15 minutes, revoking the one from two runs ago, into
`~/.config/agent-harness/gh`, the directory dotfiles sets as `GH_CONFIG_DIR` for Claude Code and Codex
([ADR-0055](docs/adr/0055_mint_the_agent_github_token_in_dotfiles.md)); its log is
`~/Library/Logs/agent-github-token.log`.

Every GitHub write and private repository read goes through the GitHub Gateway of
[agent-platform](https://github.com/furedea/agent-platform)
([furedea/agent-config#291](https://github.com/furedea/agent-config/issues/291)).
The `github-gateway` launchd agent serves it on `~/.local/state/agent-platform/run/github-gateway.sock`,
which `GITHUB_GATEWAY_SOCKET` names for `gh-gw` in shells, Claude Code, Codex, and the T3 server. The
`github-gateway-token` launchd agent mints the Gateway's own write token, the only one on the machine,
into `~/.local/state/agent-platform/gateway/token` every 15 minutes. Their logs are
`~/Library/Logs/github-gateway.log` and `~/Library/Logs/github-gateway-token.log`.

Home Manager generates `~/.config/agent-platform/github_gateway.json` and installs
`github-gateway`, `gh-gw`, and `gh-auto-merge`. Validate the installed configuration with
`gh-gw config validate --config ~/.config/agent-platform/github_gateway.json`.
Local auto-merge stays disabled. CI reads its policy from `reusable-workflows/config/auto_merge.json`.

For a push that changes `.github/workflows/`, the Gateway prompts the owner inline.
After confirmation it mints a token with `workflows=write` for that repository, pushes once,
and revokes the token. The GitHub App needs the Workflows permission for this step.
Create issues without `agent:run`. Adding the label through `gh-gw issue edit` also prompts the owner.

On the MacBook Pro, the launchd T3 server enables Workflows, loads the packaged
`issue_to_pr.ts` through `T3CODE_WORKFLOWS`, and passes the managed `T3_ISSUE_TO_PR`
policy (`nix/home/t3_issue_to_pr.nix`) so issues explicitly labeled `agent:run` by
`@furedea` or `@furedea-agent[bot]` are dispatched to isolated worker worktrees.

#### Harness Doctor

`harness-doctor` checks that the harness still works on this Mac, where CI cannot look
([#580](https://github.com/furedea/dotfiles/issues/580)). It only reports; it never changes the machine.

| Check                    | NG when                                                                                                                                                                                                    |
| ------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `agent-harness-verify`   | `agent-harness verify` rejects the deployed files against the pinned agent-config source                                                                                                                   |
| `macos-bats`             | a `macos`-tagged Bats test in this checkout fails or is skipped, or none runs                                                                                                                              |
| `t3-tools`               | agent-config's `tests/test_t3_tools.py`, from the pinned source, fails or skips against the installed `t3`                                                                                                 |
| `spotlight-skips-ghq`    | Spotlight still indexes `~/ghq`: `mdfind -onlyin ~/ghq -count -name .` is not 0, fails, or runs over two minutes (fix: Search Privacy)                                                                     |
| `spotlight-skips-go`     | Spotlight still indexes `~/go`: `mdfind -onlyin ~/go -count -name .` is not 0, fails, or runs over two minutes (fix: Search Privacy)                                                                       |
| `spotlight-skips-pnpm`   | Spotlight still indexes `~/Library/pnpm`: `mdfind -onlyin ~/Library/pnpm -count -name .` is not 0, fails, or runs over two minutes (fix: Search Privacy)                                                   |
| `spotlight-skips-claude` | Spotlight still indexes `~/Library/Application Support/Claude`: `mdfind -onlyin "$HOME/Library/Application Support/Claude" -count -name .` is not 0, fails, or runs over two minutes (fix: Search Privacy) |
| `spotlight-skips-codex`  | Spotlight still indexes `~/Library/Application Support/Codex`: `mdfind -onlyin "$HOME/Library/Application Support/Codex" -count -name .` is not 0, fails, or runs over two minutes (fix: Search Privacy)   |
| `launchd-jobs`           | `agent-github-token` or `github-gateway-token` has not succeeded within the token's one-hour lifetime, or `github-gateway` or (on the MacBook Pro) `t3-server` is not running                              |

The `harness-doctor` launchd agent runs it every Monday at 10:00, or at the next wake when the Mac slept
through it, and activation starts it through launchd after every switch, so a check never delays or fails a
switch. `harness-doctor run` runs it by hand; inside an agent sandbox, the sandbox tests skip and launchctl is
refused, so those checks report NG. Each run writes every check's status, time, and log path to
`~/.local/state/harness-doctor/results.json` and its output to `logs/` there, with GitHub tokens and private keys
redacted. A macOS notification appears only when a check turns NG, on its first run too, or returns to OK; a
check that stays NG stays quiet. `harness-doctor status` prints the latest results, the NG details, and the log
paths. The token jobs run through `scripts/harness-doctor/record_success.sh`, which stamps each success in
`jobs/` there. A stale stamp gets two minutes to refresh before it counts, since launchd starts the
runs missed in sleep beside the doctor. The doctor's own output goes to `~/Library/Logs/harness-doctor.log`.

pi, dsh, and Freehand have no sandbox of their own, so the `pi`, `dsh`, and `freehand` on PATH are
launchers that run the whole agent, with its tools, hooks, and child processes, inside srt. The policy comes from the
`sandbox` section of agent-config's Claude settings, plus unreadable `gh` logins, a Gateway state
directory they can neither read nor write, a socket directory they can only connect into, each agent's own
state directory, and the model APIs; a policy that lacks a required protection stops the launch
([ADR-0056](docs/adr/0056_run_pi_and_dsh_whole_inside_srt.md)).

Home Manager enables pi's built-in `codemode` tool by merging `defaultTools: ["+codemode"]` and
`codemode.mode: "on"` into `~/.pi/agent/settings.json` at activation, alongside the Command Code default
model. Codemode scripts run in a QuickJS worker inside the same srt sandbox, and each tool a script calls
goes through the same `tool_call`/`tool_result` hooks as a direct call, so no guard is bypassed.

Servers without Nix use the bootstrap script in agent-config instead of the Home
Manager module; it still reads host-specific settings from `~/.config/dotfiles/`.
Verification state, hook decisions, and the other behavior of the source are
documented in agent-config's README and
[ADRs](https://github.com/furedea/agent-config/tree/main/docs/adr), such as
[ADR-0012](https://github.com/furedea/agent-config/blob/main/docs/adr/0012_keep_the_personal_agent_source_in_its_own_repository.md).

#### Development Cycle

The development cycle, its constraints, and where to open a session are documented
in agent-config's [DESIGN](https://github.com/furedea/agent-config/blob/main/docs/DESIGN.md)
and [CONTRIBUTING](https://github.com/furedea/agent-config/blob/main/CONTRIBUTING.md).
After merging dotfiles changes, run `darwin-rebuild switch` on `main`.

### Editable Symlinks

The following repository sources are linked directly into the home directory:

| Source                     | Target                               |
| -------------------------- | ------------------------------------ |
| `zsh/.zprofile`            | `~/.zprofile`                        |
| `bash/.bashrc`             | `~/.bashrc`                          |
| `git/ignore`               | `~/.config/git/ignore`               |
| `nvim/`                    | `~/.config/nvim`                     |
| `vim/.vimrc`               | `~/.vimrc`                           |
| `starship/starship.toml`   | `~/.config/starship.toml`            |
| `ghostty/config`           | `~/.config/ghostty/config`           |
| `zed/settings.json`        | `~/.config/zed/settings.json`        |
| `karabiner/karabiner.json` | `~/.config/karabiner/karabiner.json` |
| `.editorconfig`            | `~/.editorconfig`                    |

`zsh/zshrc` and `zsh/zshenv` are copied into the Nix store and linked to `~/.zshrc` and
`~/.zshenv`, so edits to them take effect only after activation. `~/dprint.json`
is generated from treefmt-config's `docs` module, so editors format JSON, TOML,
and Markdown as the commit gate checks them.

Git, GitHub CLI, Lazygit, Atuin, Yazi, Zsh plugin paths, and rendered agent files
are generated from Home Manager modules rather than linked from similarly named
reference files.

## Repository Map

```text
.
├── flake.nix                  # Flake inputs and outputs
├── nix/                       # nix-darwin, Home Manager, and local packages
├── docs/adr/                  # Durable architecture decisions
├── zsh/ and bash/             # Interactive shell configuration
├── nvim/ and vim/             # Editor configuration
├── scripts/                   # Shell scripts that Nix packages
├── doctor/                    # harness-doctor, the report-only check of this Mac
├── .agents/                   # Repository rules for the agent harness hooks
├── ghostty/                   # Terminal configuration
├── zed/                       # Zed editor settings
├── karabiner/                 # Keyboard remapping
├── starship/                  # Shell prompt
├── github/                    # Repository creation and policy scripts
└── tests/                     # Python contracts and Bats integration by domain
```

## Shell Behavior

The Zsh configuration:

- replaces common commands with modern equivalents such as `eza`, `bat`, `rg`,
    `fd`, and `dust`
- initializes zoxide, Starship, direnv, Atuin, and Nix-provided Zsh plugins
- provides `y` for Yazi directory changes and `gr` for the Git root
- binds `ctrl+g` to fuzzy repository and monorepo navigation through ghq, roots,
    and fzf
- provides editor-based esa helpers backed by the official esa CLI, with
    incremental WIP saves from Neovim

The Bash configuration provides the same core aliases and initializes zoxide,
Starship, and Atuin.

## Repository Automation

Create and clone a repository into the ghq root, then apply the standard
repository policy:

```sh
repo create <name-or-owner/name> (--public|--private|--internal) [options]
```

`--lang <python|typescript|rust|go|tex|minimal>` selects the standard template
for that language and behaves as the equivalent `--template`; the two options
are mutually exclusive. Common creation options include `--template`, `--description`, `--homepage`,
`--add-readme`, `--gitignore`, `--license`, `--disable-issues`,
`--disable-wiki`, and `--team`. Options that conflict with the managed ghq
clone destination (`--clone`, `--source`, `--push`, and `--remote`) are
rejected. Run `repo create --help` for details.

`repo create` applies the ruleset automatically. Choose a template that reports
both `all-green` and `review-gate / review-gate`. A missing required check blocks
ordinary merges.

For an existing repository, merge `review-gate.yml` into its default branch and
verify that it reports `review-gate / review-gate`. Then run `repo configure` to
apply the standard repository settings, vulnerability alerts, and ruleset.

```sh
repo configure <name-or-owner/name>
```

The ruleset requires an up-to-date pull request with both `all-green` and
`review-gate / review-gate` passing. The gate accepts either approval by
`@furedea` on the current head commit or a change that meets the low-risk policy.
GitHub's required approval count is zero. A new push dismisses stale approvals.
Resolve every review thread before squash merging. Only repository admins
may bypass the ruleset, and only through a pull request.

`repo configure` also enables immutable releases, so tags and assets of releases
published from then on cannot change; releases published earlier stay mutable.
A refused request only warns.

`repo configure` checks each CI App independently. Merge the workflow into the
default branch first. For each private key referenced by a workflow, the command
sets both the client ID variable and the private key secret in GitHub Actions.
It skips Apps without a matching reference. Both Apps are already installed on
all of the owner's repositories.

| GitHub App           | Actions variable           | Actions secret               | 1Password item               |
| -------------------- | -------------------------- | ---------------------------- | ---------------------------- |
| `furedea-release`    | `RELEASE_APP_CLIENT_ID`    | `RELEASE_APP_PRIVATE_KEY`    | `Release app private key`    |
| `furedea-auto-merge` | `AUTO_MERGE_APP_CLIENT_ID` | `AUTO_MERGE_APP_PRIVATE_KEY` | `Auto merge app private key` |

Both `secrets.RELEASE_APP_PRIVATE_KEY` and `secrets['AUTO_MERGE_APP_PRIVATE_KEY']`
illustrate supported reference styles for either App. Comments are ignored.
Store the PEM in a field or as a 1Password Document. Attachments to other
item types are unsupported. If 1Password is missing or an item has no readable
PEM key, `configure` warns and continues. Keys go to `gh secret set` on stdin
only. The agents' local token App and its key are never used.

After rotating a key in 1Password, update the corresponding Actions secret
on every owned, non-archived, non-fork repository with a matching default-branch
workflow. Omit the App name to update both keys. This leaves client IDs unchanged.

```sh
repo app register [release|auto-merge]
```

A name without an owner defaults to the authenticated GitHub user. Run
`repo --help` or `repo -h` for the command overview. The commands are covered
by Python unit and CLI integration tests under `tests/github/`.

## Formatting and Validation

Automation logic uses Python's standard library, without runtime pip packages.
The project environment supplies development tools such as pytest, Ruff, and ty.
Nix pins the interpreter in deployed hook and statusline shebangs; the server
bootstrap in agent-config pins them to its uv-managed interpreter. The `repo`
launcher uses Nix's fixed Python with editable source files. Python entry points use isolated mode to ignore project import paths.
For development or CI, run a source command with `python3 -I -B path/to/command.py`.
The Zsh esa helper still uses `$XDG_CONFIG_HOME/dotfiles/bin/python3` (`~/.config`
when unset), because it updates parent-shell state. See
[ADR-0027](docs/adr/0027_let_nix_own_python_entry_points.md) for the deployment rationale.

Python tests cover policy decisions, test selection, structured output, CLI and
provider payloads, subprocess failures, disposable Git state, and configuration
contracts. Bats checks shell, editor, and Nix-managed launcher integration.
Declarative Home Manager and host contracts also have native flake checks in
`nix/checks.nix`.

Tests are grouped by the feature they verify, not by implementation language.
Python and Bats tests live together under directories such as `tests/github/`
and `tests/nix/`. Agent hook and skill tests live with their source in
[furedea/agent-config](https://github.com/furedea/agent-config). `tests/nix/` bridges the
repository-wide native configuration checks, including the Home Manager rendering of the
agent source and the repository's related-test mapping.
Shared pytest fixtures live in `tests/conftest.py` and importable test support in
`tests/runtime.py`.

The verification hook is documented in agent-config's
[DESIGN](https://github.com/furedea/agent-config/blob/main/docs/DESIGN.md#verification).
pytest spreads tests across pytest-xdist workers by default; shells and agents
set `PYTEST_XDIST_AUTO_NUM_WORKERS` ([`nix/pytest_workers.nix`](nix/pytest_workers.nix))
so that parallel agent lanes stay within the cores. Pass `-n 0` when a debugging
option such as `-s` or `--pdb` needs a single process.

The dev shell installs the [prek](https://github.com/j178/prek) hooks in
[`prek.toml`](prek.toml). The pre-commit hook checks every file with
`treefmt --fail-on-change`, then runs ty and deptry through uv; the commit-msg
hook runs commitlint. Run the hooks or the formatter by hand with:

```sh
prek run --all-files
nix fmt
```

Run the executable specifications directly with:

```sh
bats --recursive tests
uv run --frozen pytest
nix flake check
```

Bats files that need a macOS host or builder, such as ones that build the
aarch64-darwin Home Manager configuration, carry `# bats file_tags=macos` and a
comment stating why. Put such tests in their own file (for example
`<name>_macos.bats`) so the tag applies to the whole file. CI runs
`bats --recursive --filter-tags '!macos' tests`, so an untagged file must pass on
Linux, while `bats --recursive tests` on a Mac runs everything.

Formatting and the linters that need no installed dependencies come from the
`base`, `docs`, `shell`, `python`, and `lua` modules of
[furedea/treefmt-config](https://github.com/furedea/treefmt-config), assembled in
[`nix/lint_tools.nix`](nix/lint_tools.nix). `nix flake check` fails when a
tracked file is not formatted or a linter reports it. CI runs that check, the
Bats and pytest suites, ty, deptry, and zizmor's online audits.

dprint owns JSON, TOML, and Markdown. Markdown uses `listIndentKind:
pythonMarkdown` so nested lists are indented by four spaces, matching the
preferred Obsidian style.

## Manual Setup

The repository cannot automate credentials or settings protected by macOS TCC.
After the first switch, configure as needed:

- sign in to GUI applications and iCloud
- import the SSH key into 1Password, enable its SSH agent, and export the public key
    to `~/.ssh/id_ed25519.pub` as the Home Manager activation message describes
- run `gh auth login`
- run `esa auth login --scopes "read:post write:post"`
- configure Atuin synchronization credentials if history sync is wanted

- configure Night Shift, True Tone, display resolution, and Accessibility
    display options in System Settings
- add `~/ghq`, `~/go` (the Go module cache), `~/Library/pnpm`,
    `~/Library/Application Support/Claude`, and `~/Library/Application Support/Codex` to
    System Settings > Spotlight > Search Privacy; the list is SIP-protected, so Nix
    cannot write it, and `harness-doctor` reports NG while Spotlight still indexes any
    of those folders

## Update Dependencies

Update every flake input, then apply the complete configuration:

```sh
nix flake update
# Use #mba on the MacBook Air.
sudo darwin-rebuild switch --flake \
  "$HOME/ghq/github.com/furedea/dotfiles/#mbp"
```

Update a single input when only one tool needs to move:

```sh
nix flake update llm-agents
# Use #kaito@mba on the MacBook Air.
home-manager switch --flake \
  "$HOME/ghq/github.com/furedea/dotfiles/#kaito@mbp"
```
