# ADR-0056: Run pi, dsh, and Freehand whole inside srt

## Context and Problem Statement

pi, dsh, and Freehand bring no OS sandbox of their own; Freehand has no approval prompt either.
Started as they were, they could read `~/.ssh` (the
GitHub App key included), the owner's `gh` login, and the agent token, and could rewrite
`.git/hooks` and `.git/config`. The earlier design wrapped only the Bash tool in srt and guarded
file tools separately with hooks (furedea/agent-harness#221). Path checks in hooks never ran out
of bypasses, and delegating file I/O was large, so agent-harness#263 removed it. Where should the
OS boundary sit for agents that have no sandbox of their own?

## Considered Options

- Wrap only the agent's shell tool in srt, and guard file tools with hooks (the design that
    agent-harness#221 built and #263 removed). It leaves the agent's own process, extensions, and
    hooks outside any OS boundary, and every file tool needs its own path check.
- Wrap the whole agent process, with every tool, hook, and child, in srt. One boundary and one
    policy format shared with Claude's sandbox section; the cost is that the agent's own state
    directory has to be writable, so what agent-harness deploys there needs explicit denies.
- Wrap the whole agent process in a hand-written `sandbox-exec` profile. The same boundary
    without srt's network proxy, mandatory denies, and glob handling, all of which would be
    rewritten and maintained here; the policy would also stop sharing srt's settings format.

## Decision Outcome

Chosen option: "Wrap the whole agent process in srt", because one boundary then covers tools,
hooks, and children alike, which the shell-tool-only design cannot, and srt already generates the
Seatbelt rules, the network proxy, and the mandatory `.git/hooks` and `.git/config` denies. dsh
has little internal documentation, so wrapping it whole is the only method used for it.

- `pi`, `dsh`, and `freehand` on PATH are launchers (`nix/sandboxed_agent.nix`,
    `scripts/sandbox/run_sandboxed_agent.sh`, and the Git protections in
    `scripts/sandbox/git_exact_denies.sh`) that run the real binary under the pinned nixpkgs
    srt, which is 0.0.83. nixpkgs' 0.0.52 cannot protect the contents of a directory with
    `denyWrite` (agent-harness#221).
- The read-denied, writable, write-denied, and reachable sets come from the `sandbox` section of
    agent-config's Claude settings at Nix evaluation time, the source Claude, Codex, and
    Antigravity are built from. The launchers add what only they need: `~/.config/gh` and
    `~/.config/agent-harness/gh` are unreadable, each agent's own state directory (`~/.pi`,
    `~/.dsh`, `~/.freehand`) is writable except what agent-harness deploys there (hook manifest, hook
    bridge, instructions, skills, the dsh profile `package.json` that registers the bridge), and the
    model APIs are reachable. agent-harness has no Freehand provider, so nothing under `~/.freehand`
    is write-denied; `nix/checks.nix` requires deployed paths exactly for the agents agent-harness
    has a provider for.
- At launch the script adds the launch directory and the Git common directory to the write roots.
    In a linked worktree the common directory is the primary checkout's `.git`, which holds the
    commits. Its `hooks`, `config`, `config.worktree`, and `worktrees/*/config.worktree` stay
    write-denied, and so do the `hooks`, `config`, and `config.worktree` of the submodules under
    `modules/` and `worktrees/*/modules/`. The files that redirect Git to another directory are
    write-denied too, so a hostile directory cannot stand in for the real one: `commondir` and
    `gitdir` of each worktree, the `.git` file of a linked worktree, and the `.git` file of each
    submodule under the launch directory that an index lists, nested ones included. A submodule of
    the old layout, with its git directory inside the work tree, gets exact denies for the `hooks` and
    `config` of that directory. Creating a worktree from inside the
    sandbox therefore fails. srt protects the leaf a deny names, but not a directory that a `*` or
    `**` matched, so an agent could rename `worktrees/<id>` or a profile directory aside and move
    a planted copy into its place. At launch the script therefore also denies, by exact path,
    those files in every worktree and submodule git directory that exists, and the paths that a
    single-`*` write deny (the dsh profile manifests) matches. A repository cloned, or a worktree added, under the launch directory
    outside the index keeps a writable `.git` file, and the exact denies above are computed only for
    the repository the launch directory sits in; repositories below a launch directory that is
    no repository keep the pattern denies (srt's own `.git/hooks` and `.git/config`, plus the
    submodule and worktree files under `<launch dir>/**/.git`) but not the exact ones. Both are
    accepted as residual risk. The exact denies are a snapshot of what exists at launch: a
    worktree, submodule, or profile created during the session gets only the glob denies, which do
    not stop a directory from being renamed aside. A repository the agent plants during the session
    in a new subdirectory (a directory shaped like a bare repository, or a `.git` file with
    `gitdir: ./planted`) is not matched by any deny either; the owner running an unsandboxed `git`
    there would run the agent's hooks, and `safe.bareRepository=explicit` closes the bare-repository
    form. This is accepted residual risk.
- Files the repository's own Git configuration makes git run sit inside the write roots, so the
    script also denies them by exact path when they lie inside the launch directory or the common
    Git directory. The `core.hooksPath` directory, the `core.fsmonitor` command, and the files of
    `include.path` (resolved against the configuration file that names them) are denied even
    before they exist, so the agent cannot create them. For the words of a command-valued setting
    (a filter, a pager, an editor, a helper, a driver, a `!`-alias, or any value that starts like
    a path), a word that spells a path (`./x`, `../x`, `/x`, `~/x`, or any word with a slash in a command) is
    denied even before it exists,
    and any other word after the first only when it is a file, since most words of an ordinary
    command are not files and the first is a program that the shell finds on PATH. A link is denied as written and with its target.
    Commands that environment variables select (`GIT_EXTERNAL_DIFF`, `GIT_SSH_COMMAND`, `GIT_ASKPASS`,
    `GIT_PAGER`, `GIT_EDITOR`, `VISUAL`, `EDITOR`, `PAGER`, and the like) in the launching shell are read the same way, and `GIT_EXEC_PATH` is denied as a directory. A `.git`
    that git cannot use (a pointer to a missing git directory) refuses the launch.
    Command-valued settings are read as words, not as a shell would run them: a command that builds
    its script path with a shell expansion (`sh -c '$PWD/payload'`) is not resolved, and stays
    accepted residual risk. A configuration file the agent cannot edit is the premise throughout.
    The configuration of the repository and of each checked-out submodule is read, starting from the
    top of the work tree, and a configuration file that lies inside a write root (one selected by
    `GIT_CONFIG_GLOBAL`, an included file) is denied itself. A script or
    hook that the project itself tracks and the owner runs, such as a Makefile or a package
    script, stays writable: that is ordinary work in the repository, and the owner sees it in the
    diff.
- Before srt starts, the script checks the composed settings and refuses to launch, with a
    non-zero exit, when the policy is not valid JSON, a list is missing, filesystem enforcement is
    disabled, the credential read-denies or the Git and hook-state write-denies are absent, a write
    root covers the home directory or `/`, or the launch directory is or holds the home directory.
    It also refuses a launch directory that is, holds, or lies inside a protected path (every
    required deny, plus `~/.config/git` and `~/Library/LaunchAgents`), because the launch
    directory becomes a write root: `~/.ssh` would take `authorized_keys`, and `~/.config` the
    `gh` login. srt 0.0.83 already refuses a malformed settings file instead of running with its
    defaults; the script's check also rejects a well-formed policy that dropped a protection.
- Starting a sandboxed agent from inside an srt sandbox (a subagent that runs the binary by name) is
    refused with a message, because a second srt cannot be applied there on macOS.
- The launcher execs srt after opening the settings through a descriptor and removing the file, so
    it adds no process between the caller and the agent: signals reach srt directly and nothing is
    left in the temp directory.
- The agent's own hooks run inside srt. Claude's and the terminal Codex's hooks run outside their
    sandbox; T3 Code's Codex also runs whole inside srt ([ADR-0059](0059_run_t3_code_codex_inside_srt.md)).
    agent-config denies Claude and terminal Codex writes to the state its hooks keep (`verification`,
    `audit`, `test-first` under `~/.local/state/agent-harness`), but a pi session whose `SessionStart`
    hook cannot write there fails every tool call with "Verification unresolved". The policy of pi, dsh,
    Freehand, and T3 Code's Codex therefore leaves these three paths writable (`hookStatePaths` in
    `nix/sandboxed_agent.nix`), and the launcher no longer requires their denies.
    `model-rules` and `trusted-owners`, which the hooks only read, stay denied. Residual risk, accepted by the
    owner: a sandboxed agent can forge its own verification record and edit its audit log.
- A host that probes the agent runs `pi --version` from the directory it was started in, and T3 Code's server
    (a launchd agent with the home directory as its working directory) does so to show whether pi is installed, so
    the launch directory check would refuse the probe. The pi launcher therefore opts in
    (`unwrappedVersionQuery` in `nix/sandboxed_agent.nix`) to running the agent without srt when its only argument
    is exactly `--version`: pi prints its version and exits before it reads a session, an extension, or a project
    file. dsh and Freehand do not opt in, because only pi's `--version` has been checked. Every other argument list, `--help` included, takes the full path and keeps the
    refusal of the home directory. T3 Code's other pi launches use a directory of their own: the status
    discovery runs in `pi-status-probe` under its cache directory, and text generation and sessions in the
    project's directory (T3 Code 0.1.15, `packages/provider-pi`). A session that T3 Code starts with no project
    directory would fall back to the home directory and be refused, as intended.
- pi, dsh, and Freehand are TUIs that put the terminal they inherit in raw mode (`tcsetattr`), which Seatbelt
    denies on the `/dev/ttysNNN` the caller's terminal is named by (`setRawMode EPERM`). srt's `allowPty` would
    allow it, but it opens read, write, and `ioctl` on every `/dev/ttys*`, and the terminals of the same user
    are owner-writable: the agent could open another terminal and feed it keystrokes (`TIOCSTI`), which an
    unsandboxed shell would run. The policy therefore does not set it (`nix/checks.nix` requires that). srt's
    profile already allows `ioctl` on `/dev/tty`, which names only the controlling terminal of the process, so
    the launcher hands over a terminal on stdin, stdout, or stderr as `/dev/tty` and leaves any other stdio (an RPC
    mode's pipes) as it is. srt reads every path by default, so the launcher also adds `/dev/ttys*` to the read
    denies of the composed policy: the agent can neither open another terminal of the user to take its keystrokes
    nor name its own by path, and a terminal on stderr is handed over too because the ioctl that reads the terminal
    size is denied on its device path. No `/dev/ttys*` can be read, written to, or given an `ioctl`
    (`tests/sandbox/enforcement.bats` checks this). Residual risk: the agent holds the ioctl on its own
    controlling terminal, so it can still inject input there (`TIOCSTI`), which the shell that started it reads
    after the agent exits. That is what srt allows every command it runs, and it is the least a TUI needs. Running
    srt under a throwaway pseudo-terminal allocated outside the sandbox would close it, but macOS `script(1)`
    cannot do that: it imports no `signal`, `sigaction`, or `kill`, so a resize (`SIGWINCH`) never reaches the
    inner terminal and signals are not forwarded. A broker that forwards both is a separate change.
- Model credentials such as `~/.pi/agent/auth.json` and `~/.freehand/auth.json` stay readable: the agent itself reads them.

### Consequences

- Good, because the agent, its tools, its hooks, and their children share one boundary, and no
    hook path check stands between a file tool and the disk.
- Good, because the lists have one source, and `nix/checks.nix` fails when a sandboxed agent drifts from
    it or loses a required protection.
- Bad, because the gh login that agents use for pushes lives in the denied directory, so a push
    over HTTPS from inside a sandboxed agent has no token until the GitHub gateway (furedea/agent-config#291)
    takes that role; SSH remotes are blocked by the `~/.ssh` read-deny.
- Bad, because enforcement is verified only on a macOS host outside any other sandbox; the Nix
    checks run the launcher against a fake srt.
- Bad, because the model API hosts are a list kept in dotfiles, and a provider added to a sandboxed agent
    needs its host added there.
- Bad, because the boundary exists only when a sandboxed agent starts through the launcher on PATH. A tool
    that runs the store binary by its absolute path, as an app that spawns agents might, runs
    unsandboxed, and the agent's own extensions, settings, and hooks under `~/.pi` and `~/.freehand`
    stay writable, so anything an agent persists there is loaded by such a run.
- Bad, because each launch inspects the repository (the index, the Git directory with `find`, and
    the configuration) before srt starts, which costs time in a very large repository.
