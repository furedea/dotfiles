#!/usr/bin/env bats
# Executable specifications for the launcher that runs pi, dsh, and Freehand, with every child process, inside srt.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  load test-helper/launcher
  setup_launcher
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

@test "an app-server invocation runs through the configured stdio filter inside srt" {
  local -r _filter="$BATS_TEST_TMPDIR/filter"
  printf '#!/usr/bin/env bash\nprintf "filter\\n"\nprintf "%%s\\n" "$@"\n' >|"$_filter"
  chmod 0700 "$_filter"

  SANDBOX_APP_SERVER_FILTER="$_filter" run_launcher_in "$WORK" app-server -c thread_unload_delay_secs=0

  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' filter "$AGENT_STUB" app-server -c thread_unload_delay_secs=0)" ]
}

@test "invocations other than app-server keep the agent binary directly" {
  local -r _filter="$BATS_TEST_TMPDIR/filter"
  printf '#!/usr/bin/env bash\nprintf "filter\\n"\n' >|"$_filter"
  chmod 0700 "$_filter"

  SANDBOX_APP_SERVER_FILTER="$_filter" run_launcher_in "$WORK" --help

  [ "$status" -eq 0 ]
  [ "$output" = "--help" ]
}

@test "a missing app-server filter stops the launch" {
  SANDBOX_APP_SERVER_FILTER="$BATS_TEST_TMPDIR/missing-filter" run_launcher_in "$WORK" app-server

  assert_not_started
  [[ "$stderr" == *"the app-server filter is not executable"* ]]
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

@test "every terminal device but the controlling one is read-denied, whatever the policy says" {
  run_launcher_in "$WORK"

  [ "$(settings '.filesystem.denyRead | index("/dev/ttys*") != null')" = true ]
  [ "$(settings '.filesystem.denyRead | index("/dev/tty") == null')" = true ]
}

# An RPC mode talks to the agent over pipes: nothing there may be replaced by the terminal.
@test "standard input that is not a terminal reaches the agent unchanged" {
  printf '#!/usr/bin/env bash\ncat\n' >|"$AGENT_STUB"

  run_launcher_in "$WORK" <<<"from a pipe"

  [ "$status" -eq 0 ]
  [ "$output" = "from a pipe" ]
}

@test "outside a repository no Git directory is added" {
  run_launcher_in "$WORK"

  [ "$(settings '.filesystem.allowWrite | map(select(endswith(".git"))) | length')" = 0 ]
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

@test "a configured home fallback runs from its directory instead of refusing the home directory" {
  local -r _fallback="$BATS_TEST_TMPDIR/codex-home"

  SANDBOX_HOME_FALLBACK_DIR="$_fallback" run_launcher_in "$HOME"

  [ "$status" -eq 0 ]
  [ "$(settings '.filesystem.allowWrite | index("'"$(physical_path "$_fallback")"'") != null')" = true ]
  [ "$(settings '.filesystem.allowWrite | index("'"$(physical_path "$HOME")"'") == null')" = true ]
}

# T3 Code probes pi with "--version" from the home directory its server was started in.
# The stub expands its variables when it runs, not here.
# shellcheck disable=SC2016
@test "a version query runs the agent as it is, from any directory, without srt" {
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" "$PATH"\nexit 3\n' >|"$AGENT_STUB"

  SANDBOX_VERSION_QUERY_UNWRAPPED=1 run_launcher_in "$HOME" --version

  [ "$status" -eq 3 ]
  [ "$output" = "$(printf '%s\n' --version "$CALLER_PATH")" ]
  [ ! -e "$FAKE_LOG_DIR/settings.json" ]
}

@test "a launcher that has not opted in refuses a version query from the home directory like any other" {
  run_launcher_in "$HOME" --version
  assert_not_started

  SANDBOX_VERSION_QUERY_UNWRAPPED=0 run_launcher_in "$HOME" --version
  assert_not_started
}

@test "only the lone argument --version skips the launch checks" {
  local _args
  for _args in "--version --help" "--help" "-v" "--version=1" ""; do
    # The word splitting builds the argument list.
    # shellcheck disable=SC2086
    SANDBOX_VERSION_QUERY_UNWRAPPED=1 run_launcher_in "$HOME" $_args
    assert_not_started
  done
}

@test "a version query of a missing agent stops with a message" {
  rm "$AGENT_STUB"

  SANDBOX_VERSION_QUERY_UNWRAPPED=1 run_launcher_in "$HOME" --version

  [ "$status" -ne 0 ]
  [[ "$stderr" == *"the agent is not executable"* ]]
}

@test "a launch directory that is, holds, or lies inside a protected path stops the launch" {
  local _dir
  for _dir in .ssh .config .config/gh .config/gh/nested .config/git .local/state .local/state/agent-harness/model-rules Library/LaunchAgents; do
    mkdir -p "$HOME/$_dir"

    run_launcher_in "$HOME/$_dir"

    assert_not_started
    [[ "$stderr" == *"protected path"* ]]
  done
}

@test "a launch directory that the policy itself read-denies stops the launch" {
  mkdir -p "$HOME/.aws/sub"
  jq '.filesystem.denyRead += ["~/.aws"]' "$POLICY" >|"$POLICY.new"
  mv "$POLICY.new" "$POLICY"

  run_launcher_in "$HOME/.aws"
  assert_not_started
  [[ "$stderr" == *"protected path"* ]]

  run_launcher_in "$HOME/.aws/sub"
  assert_not_started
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

@test "a launch from inside an srt sandbox stops with a clear message" {
  export SANDBOX_RUNTIME=1

  run_launcher_in "$WORK"

  assert_not_started
  [[ "$stderr" == *"already inside an srt sandbox"* ]]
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
  for declared in "$DECLARED_POLICY_PI" "$DECLARED_POLICY_DSH" "$DECLARED_POLICY_FREEHAND" "$DECLARED_POLICY_CODEX"; do
    POLICY="$declared"
    rm -f "$FAKE_LOG_DIR/settings.json"

    run_launcher_in "$WORK"

    [ "$status" -eq 0 ]
    [ -e "$FAKE_LOG_DIR/settings.json" ]
  done
}
