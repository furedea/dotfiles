#!/usr/bin/env bats
# Executable specifications for the launcher that runs pi and dsh, with every child process, inside srt.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  SCRIPT="$REPO_ROOT/scripts/sandbox/run_sandboxed_agent.sh"
  AGENT_STUB="$BATS_TEST_TMPDIR/agent"
  SRT_STUB="$BATS_TEST_TMPDIR/srt"
  POLICY="$BATS_TEST_TMPDIR/policy.json"
  # The launcher resolves symbolic links in its launch directory, so the tests build paths from the resolved temp dir.
  PHYSICAL_TMPDIR="$(physical_path "$BATS_TEST_TMPDIR")"
  WORK="$BATS_TEST_TMPDIR/work"
  export FAKE_LOG_DIR="$BATS_TEST_TMPDIR/log"
  mkdir -p "$WORK" "$FAKE_LOG_DIR"
  WORK="$(cd "$WORK" && pwd -P)"
  create_fakes
  write_policy "$POLICY"
  # A home directory of its own keeps the tests independent of where the suite runs.
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  CALLER_PATH="$PATH"
}

function run_launcher() {
  run --separate-stderr env \
    SANDBOX_AGENT_NAME=pi \
    SANDBOX_AGENT_BIN="$AGENT_STUB" \
    SANDBOX_POLICY="$POLICY" \
    SANDBOX_SRT_BIN="$SRT_STUB" \
    SANDBOX_TOOLS_PATH="${EXTRA_TOOLS_DIR:+$EXTRA_TOOLS_DIR:}${SANDBOX_TEST_TOOLS_PATH:-$(dirname "$(command -v jq)"):$(dirname "$(command -v git)"):/usr/bin:/bin}" \
    bash "$SCRIPT" "$@"
}

function run_launcher_in() {
  cd "$1" || return 1
  shift
  run_launcher "$@"
}

function settings() {
  jq -r "$1" "$FAKE_LOG_DIR/settings.json"
}

function assert_not_started() {
  [ "$status" -ne 0 ]
  [ ! -e "$FAKE_LOG_DIR/settings.json" ]
  [[ "$stderr" == *"sandbox not started"* ]]
}

@test "the agent runs under srt with the arguments it was given" {
  run_launcher_in "$WORK" -c --help "two words" -- -d

  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' -c --help "two words" -- -d)" ]
  [ -e "$FAKE_LOG_DIR/settings.json" ]
}

@test "the exit status of the agent is the exit status of the launcher" {
  printf '#!/usr/bin/env bash\nexit 7\n' >|"$AGENT_STUB"

  run_launcher_in "$WORK"

  [ "$status" -eq 7 ]
}

@test "srt reads the settings through a descriptor and no settings file is left behind" {
  mkdir "$BATS_TEST_TMPDIR/tmp"
  export TMPDIR="$BATS_TEST_TMPDIR/tmp"

  run_launcher_in "$WORK"

  [ "$status" -eq 0 ]
  [[ "$(cat "$FAKE_LOG_DIR/settings_path")" == /dev/fd/* ]]
  [ -z "$(ls "$BATS_TEST_TMPDIR/tmp")" ]
}

# The snippets expand in the shell that runs them, not in the test.
# shellcheck disable=SC2016
@test "the launcher is replaced by srt, so a signal to its PID reaches srt" {
  printf '#!%s\nprintf "%%s\\n" "$$" >|"$FAKE_LOG_DIR/srt_pid"\n' "$BASH" >|"$SRT_STUB"
  chmod 0700 "$SRT_STUB"
  export FAKE_LOG_DIR
  cd "$WORK" || return 1

  run --separate-stderr env SANDBOX_AGENT_NAME=pi SANDBOX_AGENT_BIN="$AGENT_STUB" SANDBOX_POLICY="$POLICY" \
    SANDBOX_SRT_BIN="$SRT_STUB" SANDBOX_TOOLS_PATH="${SANDBOX_TEST_TOOLS_PATH:-$PATH}" \
    bash -c 'echo "$$" >|"$FAKE_LOG_DIR/launcher_pid"; exec bash "$0"' "$SCRIPT"

  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_LOG_DIR/srt_pid")" = "$(cat "$FAKE_LOG_DIR/launcher_pid")" ]
}

@test "repositories below a launch directory that is no repository keep their submodule denies" {
  run_launcher_in "$WORK"

  [ "$(settings '.filesystem.denyWrite | index("'"$WORK"'/**/.git/modules/**/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$WORK"'/**/.git/worktrees/*/commondir") != null')" = true ]
}

@test "the agent sees the PATH of the caller, not the launcher tools" {
  run_launcher_in "$WORK"

  [ "$(cat "$FAKE_LOG_DIR/agent_path")" = "$CALLER_PATH" ]
}

@test "the launch directory is writable and the declared lists are kept" {
  run_launcher_in "$WORK"

  [ "$(settings '.filesystem.allowWrite | index("'"$WORK"'") != null')" = true ]
  [ "$(settings '.filesystem.allowWrite | index("~/.pi") != null')" = true ]
  [ "$(settings '.filesystem.denyRead | index("~/.ssh") != null')" = true ]
  [ "$(settings '.network.allowedDomains | index("api.openai.com") != null')" = true ]
}

@test "outside a repository no Git directory is added" {
  run_launcher_in "$WORK"

  [ "$(settings '.filesystem.allowWrite | map(select(endswith(".git"))) | length')" = 0 ]
}

@test "in a linked worktree the primary .git is writable but its hooks and config are not" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _linked="$PHYSICAL_TMPDIR/linked"
  create_linked_worktree "$_primary" "$_linked"

  run_launcher_in "$_linked"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.allowWrite | index("'"$_linked"'") != null')" = true ]
  [ "$(settings '.filesystem.allowWrite | index("'"$_primary"'/.git") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/config.worktree") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/commondir") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/gitdir") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_linked"'/.git") != null')" = true ]
  # srt does not protect a directory a * matched from being renamed, so the existing one is named exactly.
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/linked/commondir") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/linked/config.worktree") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/config.worktree") != null')" = true ]
}

@test "a repository with a .git directory has no .git file to protect" {
  git init --quiet "$PHYSICAL_TMPDIR/plain"

  run_launcher_in "$PHYSICAL_TMPDIR/plain"

  [ "$(settings '.filesystem.denyWrite | map(select(endswith("/plain/.git"))) | length')" = 0 ]
}

@test "from a subdirectory of a repository the .git of the repository is writable" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _linked="$PHYSICAL_TMPDIR/linked"
  create_linked_worktree "$_primary" "$_linked"
  mkdir "$_primary/sub"

  run_launcher_in "$_primary/sub"

  [ "$(settings '.filesystem.allowWrite | index("'"$_primary"'/sub") != null')" = true ]
  [ "$(settings '.filesystem.allowWrite | index("'"$_primary"'/.git") != null')" = true ]
}

@test "the hooks and config of submodules under the .git are not writable either" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _module="$PHYSICAL_TMPDIR/module"
  create_linked_worktree "$_primary" "$PHYSICAL_TMPDIR/linked"
  git init --quiet "$_module"
  git -C "$_module" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_module" sub

  run_launcher_in "$_primary"

  [ "$status" -eq 0 ]
  [ -d "$_primary/.git/modules/sub" ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/sub/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/sub/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/sub/.git") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/**/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/**/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/**/config.worktree") != null')" = true ]
}

@test "the submodules of a linked worktree keep their hooks and config unwritable" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _linked="$PHYSICAL_TMPDIR/linked"
  local -r _module="$PHYSICAL_TMPDIR/module"
  git init --quiet "$_module"
  git -C "$_module" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git init --quiet "$_primary"
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_module" sub
  git -C "$_primary" -c user.name=t -c user.email=t@example.com commit --quiet -m submodule
  git -C "$_primary" worktree add --quiet "$_linked"
  git -C "$_linked" -c protocol.file.allow=always submodule update --quiet --init

  run_launcher_in "$_linked"

  [ "$status" -eq 0 ]
  [ -d "$_primary/.git/worktrees/linked/modules/sub/hooks" ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/linked/modules/sub/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/linked/modules/sub/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/modules/**/hooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/modules/**/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/worktrees/*/modules/**/config.worktree") != null')" = true ]
}

@test "a single-star write deny names the directories that exist, so none can be replaced" {
  local -r _home="$(physical_path "$HOME")"
  mkdir -p "$HOME/.dsh/profiles/web" "$HOME/.dsh/profiles/work"
  jq '.filesystem.denyWrite += ["~/.dsh/profiles/*/package.json"]' "$POLICY" >|"$POLICY.new"
  mv "$POLICY.new" "$POLICY"

  run_launcher_in "$WORK"

  [ "$status" -eq 0 ]
  # compgen only lists existing paths, so a profile without a manifest is not named.
  [ "$(settings '.filesystem.denyWrite | map(select(contains("/.dsh/profiles/"))) | length')" = 1 ]
  touch "$HOME/.dsh/profiles/web/package.json" "$HOME/.dsh/profiles/work/package.json"

  run_launcher_in "$WORK"

  [ "$(settings '.filesystem.denyWrite | index("'"$_home"'/.dsh/profiles/web/package.json") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_home"'/.dsh/profiles/work/package.json") != null')" = true ]
}

@test "an unreadable index stops the launch instead of leaving submodule .git files writable" {
  git init --quiet "$PHYSICAL_TMPDIR/broken"
  git -C "$PHYSICAL_TMPDIR/broken" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  printf 'not an index' >|"$PHYSICAL_TMPDIR/broken/.git/index"

  run_launcher_in "$PHYSICAL_TMPDIR/broken"

  assert_not_started
  [[ "$stderr" == *"could not list the submodules"* ]]
}

@test "the .git files of nested submodules are not writable either" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _outer="$PHYSICAL_TMPDIR/outer"
  local -r _inner="$PHYSICAL_TMPDIR/inner"
  git init --quiet "$_inner"
  git -C "$_inner" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git init --quiet "$_outer"
  git -C "$_outer" -c protocol.file.allow=always submodule add --quiet "$_inner" nested
  git -C "$_outer" -c user.name=t -c user.email=t@example.com commit --quiet -m nested
  git init --quiet "$_primary"
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_outer" sub
  git -C "$_primary" -c protocol.file.allow=always submodule update --quiet --init --recursive
  [ -f "$_primary/sub/nested/.git" ]

  run_launcher_in "$_primary"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/sub/.git") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/sub/nested/.git") != null')" = true ]
}

@test "a submodule named like a git internal directory still gets its exact denies" {
  local -r _primary="$PHYSICAL_TMPDIR/primary"
  local -r _module="$PHYSICAL_TMPDIR/module"
  git init --quiet "$_module"
  git -C "$_module" -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m init
  git init --quiet "$_primary"
  git -C "$_primary" -c protocol.file.allow=always submodule add --quiet "$_module" objects

  run_launcher_in "$_primary"

  [ "$status" -eq 0 ]
  [ -d "$_primary/.git/modules/objects" ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/objects/config") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_primary"'/.git/modules/objects/hooks") != null')" = true ]
}

@test "a hooks directory and an fsmonitor command that the repository configures are denied by path" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$_repo/.githooks"
  : >|"$_repo/.githooks/pre-commit"
  : >|"$_repo/.fsmonitor"
  : >|"$_repo/pager.sh"
  git -C "$_repo" config core.hooksPath .githooks
  git -C "$_repo" config core.fsmonitor ./.fsmonitor
  git -C "$_repo" config core.pager "./pager.sh --flag"
  git -C "$_repo" config core.editor vi
  git -C "$_repo" config core.excludesFile /nonexistent/ignore

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/.githooks") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/.fsmonitor") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | index("'"$_repo"'/pager.sh") != null')" = true ]
  [ "$(settings '.filesystem.denyWrite | map(select(contains("vi") or contains("nonexistent"))) | length')" = 0 ]
}

@test "a configured path outside the launch directory is not denied" {
  local -r _repo="$PHYSICAL_TMPDIR/configured"
  git init --quiet "$_repo"
  mkdir "$PHYSICAL_TMPDIR/shared-hooks"
  git -C "$_repo" config core.hooksPath "$PHYSICAL_TMPDIR/shared-hooks"

  run_launcher_in "$_repo"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.denyWrite | map(select(contains("shared-hooks"))) | length')" = 0 ]
}

@test "a git failure other than not being in a repository stops the launch" {
  local -r EXTRA_TOOLS_DIR="$BATS_TEST_TMPDIR/fakebin"
  mkdir "$EXTRA_TOOLS_DIR"
  printf '#!%s\necho "fatal: detected dubious ownership in repository at /x" >&2\nexit 128\n' "$BASH" \
    >|"$EXTRA_TOOLS_DIR/git"
  chmod 0700 "$EXTRA_TOOLS_DIR/git"

  run_launcher_in "$WORK"

  assert_not_started
  [[ "$stderr" == *"dubious ownership"* ]]
}

@test "malformed JSON in the policy stops the launch" {
  printf '{"filesystem": ' >|"$POLICY"

  run_launcher_in "$WORK"

  assert_not_started
}

@test "a missing policy file stops the launch" {
  rm "$POLICY"

  run_launcher_in "$WORK"

  assert_not_started
}

@test "a policy without a required read deny stops the launch" {
  jq 'del(.filesystem.denyRead[] | select(. == "~/.config/gh"))' "$POLICY" >|"$POLICY.new"
  mv "$POLICY.new" "$POLICY"

  run_launcher_in "$WORK"

  assert_not_started
}

@test "a policy without the Git hook write deny stops the launch" {
  jq 'del(.filesystem.denyWrite[] | select(. == "~/**/.git/hooks"))' "$POLICY" >|"$POLICY.new"
  mv "$POLICY.new" "$POLICY"

  run_launcher_in "$WORK"

  assert_not_started
}

@test "a policy that disables filesystem enforcement stops the launch" {
  jq '.filesystem.disabled = true' "$POLICY" >|"$POLICY.new"
  mv "$POLICY.new" "$POLICY"

  run_launcher_in "$WORK"

  assert_not_started
}

@test "a policy without denied domains stops the launch" {
  jq 'del(.network.deniedDomains)' "$POLICY" >|"$POLICY.new"
  mv "$POLICY.new" "$POLICY"

  run_launcher_in "$WORK"

  assert_not_started
}

@test "a policy without allowed domains stops the launch" {
  jq '.network.allowedDomains = []' "$POLICY" >|"$POLICY.new"
  mv "$POLICY.new" "$POLICY"

  run_launcher_in "$WORK"

  assert_not_started
}

@test "a write root covering the home directory stops the launch" {
  # srt expands the literal tilde itself.
  # shellcheck disable=SC2088
  for root in "~" "~/" "~/." / "$HOME" "$HOME/" "$HOME/." "$HOME/sub/.." "$HOME/*" "$(dirname "$HOME")" "$(dirname "$HOME")/" "$(dirname "$HOME")/*" "$HOME/../home" "$(dirname "$HOME")/ho*"; do
    jq --arg root "$root" '.filesystem.allowWrite += [$root]' "$POLICY" >|"$POLICY.new"
    mv "$POLICY.new" "$POLICY"

    run_launcher_in "$WORK"

    assert_not_started
    write_policy "$POLICY"
  done
}

@test "write roots beside or below the home directory are accepted" {
  jq --arg root "$HOME/other/" '.filesystem.allowWrite += [$root, "~/.cache/*", "/tmp/claude"]' "$POLICY" >|"$POLICY.new"
  mv "$POLICY.new" "$POLICY"

  run_launcher_in "$WORK"

  [ "$status" -eq 0 ]
}

@test "launching from the home directory or from a directory above it stops the launch" {
  run_launcher_in "$HOME"
  assert_not_started

  run_launcher_in "$(dirname "$HOME")"
  assert_not_started

  run_launcher_in /
  assert_not_started
}

@test "a launch directory that is, holds, or lies inside a protected path stops the launch" {
  local _dir
  for _dir in .ssh .config .config/gh .config/gh/nested .config/git .local/state .local/state/agent-harness/audit Library/LaunchAgents; do
    mkdir -p "$HOME/$_dir"

    run_launcher_in "$HOME/$_dir"

    assert_not_started
    [[ "$stderr" == *"protected path"* ]]
  done
}

@test "a launch directory beside the protected paths is accepted" {
  mkdir -p "$HOME/.config/other" "$HOME/.local/share"

  run_launcher_in "$HOME/.config/other"
  [ "$status" -eq 0 ]

  run_launcher_in "$HOME/.local/share"
  [ "$status" -eq 0 ]
}

@test "a launch directory whose name holds a glob character stops the launch" {
  mkdir "$WORK/[wip]"

  run_launcher_in "$WORK/[wip]"

  assert_not_started
}

@test "a missing srt stops the launch and the agent never runs" {
  rm "$SRT_STUB"

  run_launcher_in "$WORK"

  assert_not_started
  [ -z "$output" ]
}

@test "a missing agent stops the launch" {
  rm "$AGENT_STUB"

  run_launcher_in "$WORK"

  assert_not_started
}

@test "the launcher refuses to run without its configuration" {
  run --separate-stderr env -u SANDBOX_POLICY SANDBOX_AGENT_NAME=pi SANDBOX_AGENT_BIN="$AGENT_STUB" \
    SANDBOX_SRT_BIN="$SRT_STUB" SANDBOX_TOOLS_PATH="$PATH" bash "$SCRIPT"

  [ "$status" -ne 0 ]
  [[ "$stderr" == *"SANDBOX_POLICY is required"* ]]
}

# The policy the Nix module declares, as the check passes it in; unset outside that check.
@test "the declared policies are accepted" {
  [[ -n "${DECLARED_POLICY_PI:-}" ]] || skip "no declared policy was given"
  for declared in "$DECLARED_POLICY_PI" "$DECLARED_POLICY_DSH"; do
    POLICY="$declared"
    rm -f "$FAKE_LOG_DIR/settings.json"

    run_launcher_in "$WORK"

    [ "$status" -eq 0 ]
    [ -e "$FAKE_LOG_DIR/settings.json" ]
  done
}
