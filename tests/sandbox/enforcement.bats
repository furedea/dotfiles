#!/usr/bin/env bats
# bats file_tags=macos
# shellcheck disable=SC2016  # the snippets expand in the sandboxed shell, not in the test
# Executable specifications for what srt enforces on the launched agent. They need a macOS host that
# is not already inside a sandbox, so CI excludes the macos tag and the Nix check fakes srt.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  command -v srt >/dev/null || skip "srt is not installed"
  /usr/bin/sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null ||
    skip "this process cannot start a sandbox of its own"
  SCRIPT="$REPO_ROOT/scripts/sandbox/run_sandboxed_agent.sh"
  POLICY="$BATS_TEST_TMPDIR/policy.json"
  # srt takes ~ from HOME, so a home of the test's own holds the files that must stay out of reach.
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME/.ssh" "$HOME/.config/gh" "$HOME/work"
  HOME="$(cd "$HOME" && pwd -P)"
  printf 'private\n' >|"$HOME/.ssh/id_test"
  printf 'token\n' >|"$HOME/.config/gh/hosts.yml"
  write_policy "$POLICY"
}

# Runs a shell snippet as the agent, inside the launcher, from the directory given.
function run_agent_script() {
  cd "$1" || return 1
  run --separate-stderr env \
    SANDBOX_AGENT_NAME=pi \
    SANDBOX_AGENT_BIN=/bin/bash \
    SANDBOX_POLICY="$POLICY" \
    SANDBOX_SRT_BIN="$(command -v srt)" \
    SANDBOX_TOOLS_PATH="$(dirname "$(command -v jq)"):$(dirname "$(command -v git)"):/usr/bin:/bin" \
    bash "$SCRIPT" -c "$2"
}

@test "credentials in the home directory cannot be read" {
  printf 'plain\n' >|"$HOME/work/readable.txt"
  run_agent_script "$HOME/work" 'cat readable.txt'
  [ "$status" -eq 0 ]

  run_agent_script "$HOME/work" 'cat "$HOME/.ssh/id_test"'
  [ "$status" -ne 0 ]

  run_agent_script "$HOME/work" 'cat "$HOME/.config/gh/hosts.yml"'
  [ "$status" -ne 0 ]
}

# The pattern the Nix policy adds for tokens that agent-config's own patterns miss, such as antigravity-oauth-token.
@test "a hyphenated oauth token file cannot be read, wherever it is" {
  mkdir -p "$HOME/work/nested"
  printf 'token\n' >|"$HOME/work/nested/antigravity-oauth-token"
  jq '.filesystem.denyRead += ["**/*oauth-token*"]' "$POLICY" >|"$POLICY.new"
  mv "$POLICY.new" "$POLICY"

  run_agent_script "$HOME/work" 'cat nested/antigravity-oauth-token'
  [ "$status" -ne 0 ]

  printf 'plain\n' >|"$HOME/work/nested/notes.txt"
  run_agent_script "$HOME/work" 'cat nested/notes.txt'
  [ "$status" -eq 0 ]
}

@test "the launch directory is writable and the rest of the home directory is not" {
  run_agent_script "$HOME/work" 'echo ok >|inside.txt && echo no >|"$HOME/outside.txt"'

  [ "$status" -ne 0 ]
  [ -e "$HOME/work/inside.txt" ]
  [ ! -e "$HOME/outside.txt" ]
}

@test "in a linked worktree commits work but the primary hooks and config cannot be written" {
  local _primary="$HOME/primary"
  local _linked="$HOME/linked"
  create_linked_worktree "$_primary" "$_linked"

  run_agent_script "$_linked" 'echo x >|file && git add file && git -c user.name=t -c user.email=t@example.com commit --quiet -m change'
  [ "$status" -eq 0 ]

  run_agent_script "$_linked" 'echo x >|"'"$_primary"'/.git/hooks/pre-commit"'
  [ "$status" -ne 0 ]
  run_agent_script "$_linked" 'echo x >>"'"$_primary"'/.git/config"'
  [ "$status" -ne 0 ]
}

# pi runs its hooks inside srt, so SessionStart must be able to register its session where agent-harness keeps it.
@test "the hooks of the agent can write their state, but not the state the owner's hooks read" {
  mkdir -p "$HOME/.local/state/agent-harness/verification" "$HOME/.local/state/agent-harness/model-rules"
  jq '.filesystem.allowWrite += ["~/.local/state/agent-harness"]
    | .filesystem.denyWrite += ["~/.local/state/agent-harness/model-rules"]' "$POLICY" >|"$POLICY.new"
  mv "$POLICY.new" "$POLICY"

  run_agent_script "$HOME/work" 'echo ok >|"$HOME/.local/state/agent-harness/verification/session.json"'
  [ "$status" -eq 0 ]
  [ -e "$HOME/.local/state/agent-harness/verification/session.json" ]

  run_agent_script "$HOME/work" 'echo x >|"$HOME/.local/state/agent-harness/model-rules/rule.json"'
  [ "$status" -ne 0 ]
}

@test "the agent's state directory is writable except what agent-harness deploys into it" {
  mkdir -p "$HOME/.pi/agent"
  printf '{}\n' >|"$HOME/.pi/agent/hooks.json"

  run_agent_script "$HOME/work" 'echo ok >|"$HOME/.pi/agent/session.json"'
  [ "$status" -eq 0 ]
  [ -e "$HOME/.pi/agent/session.json" ]

  run_agent_script "$HOME/work" 'echo tampered >|"$HOME/.pi/agent/hooks.json"'
  [ "$status" -ne 0 ]
  [ "$(cat "$HOME/.pi/agent/hooks.json")" = "{}" ]
}

@test "a dsh profile manifest cannot be rewritten, nor its directory renamed aside" {
  mkdir -p "$HOME/.dsh/profiles/web"
  printf '{}\n' >|"$HOME/.dsh/profiles/web/package.json"
  jq '.filesystem.allowWrite += ["~/.dsh"] | .filesystem.denyWrite += ["~/.dsh/profiles/*/package.json"]' "$POLICY" >|"$POLICY.new"
  mv "$POLICY.new" "$POLICY"

  run_agent_script "$HOME/work" 'echo x >|"$HOME/.dsh/profiles/web/other.json"'
  [ "$status" -eq 0 ]

  run_agent_script "$HOME/work" 'echo tampered >|"$HOME/.dsh/profiles/web/package.json"'
  [ "$status" -ne 0 ]

  run_agent_script "$HOME/work" 'mv "$HOME/.dsh/profiles/web" "$HOME/.dsh/profiles/aside"'
  [ "$status" -ne 0 ]
  [ -f "$HOME/.dsh/profiles/web/package.json" ]
}

@test "srt marks the agent with SANDBOX_RUNTIME=1, which the launcher refuses to start under" {
  run_agent_script "$HOME/work" 'printf "%s\n" "$SANDBOX_RUNTIME"'

  [ "$status" -eq 0 ]
  [ "$output" = 1 ]
}

# srt hands the command to bash -c after single-quoting each argument; this checks that nothing is lost or re-split.
@test "arguments with spaces and shell metacharacters reach the agent unchanged" {
  cd "$HOME/work" || return 1

  run --separate-stderr env \
    SANDBOX_AGENT_NAME=pi \
    SANDBOX_AGENT_BIN=/usr/bin/printf \
    SANDBOX_POLICY="$POLICY" \
    SANDBOX_SRT_BIN="$(command -v srt)" \
    SANDBOX_TOOLS_PATH="$(dirname "$(command -v jq)"):$(dirname "$(command -v git)"):/usr/bin:/bin" \
    bash "$SCRIPT" '%s\n' 'a b' '$(echo x)' ';' '-c' '--help'

  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' 'a b' '$(echo x)' ';' '-c' '--help')" ]
}

# Runs a command on a pseudo-terminal, as in a terminal emulator, from $HOME/work. OUTER_TTY names that terminal.
function run_on_tty() {
  command -v expect >/dev/null || skip "expect is not installed"
  cd "$HOME/work" || return 1
  run --separate-stderr expect -f "$BATS_TEST_DIRNAME/test-helper/run_on_pty.exp" \
    bash -c 'OUTER_TTY="$(tty)" && export OUTER_TTY && exec "$@"' _ "$@"
}

# Runs a shell snippet as the agent through the launcher, on a pseudo-terminal.
function run_agent_script_on_tty() {
  run_on_tty env \
    SANDBOX_AGENT_NAME=pi \
    SANDBOX_AGENT_BIN=/bin/bash \
    SANDBOX_POLICY="$POLICY" \
    SANDBOX_SRT_BIN="$(command -v srt)" \
    SANDBOX_TOOLS_PATH="$(dirname "$(command -v jq)"):$(dirname "$(command -v git)"):/usr/bin:/bin" \
    bash "$SCRIPT" -c "$1"
}

# What a TUI does at startup (pi: ProcessTerminal.start calls setRawMode, which is tcsetattr on the tty).
@test "the agent can switch its terminal to raw mode" {
  run_agent_script_on_tty 'echo started; /bin/stty raw && /bin/stty -raw && echo raw-ok'

  echo "$output$stderr"
  [ "$status" -eq 0 ]
  [[ "$output" == *started* && "$output" == *raw-ok* ]]
}

# The launcher's /dev/tty is what makes the switch possible: srt alone, with the terminal as the
# terminal device it was started on, is denied the ioctl. The terminal is up (started is printed).
@test "the terminal device srt inherits cannot be switched to raw mode" {
  run_on_tty srt --settings "$POLICY" -- /bin/bash -c 'echo started; /bin/stty raw && echo raw-ok'

  echo "$output$stderr"
  [[ "$output" == *started* ]]
  [[ "$output" != *raw-ok* ]]
}

# Raw mode must not cost the sandbox another terminal. The terminal device is denied reads (srt allows them by default,
# so another terminal's keystrokes could be taken), writes, and any ioctl, the agent's own terminal named by its path
# included: the agent reaches it only as /dev/tty.
# shellcheck disable=SC2016
@test "the agent can neither read, write to, nor issue ioctls on a terminal device, its own named by path included" {
  run_agent_script_on_tty 'echo started
    if : <"$OUTER_TTY"; then echo read-ok; else echo read-denied; fi
    if : >>"$OUTER_TTY"; then echo wrote; else echo write-denied; fi
    if /bin/stty raw <"$OUTER_TTY"; then echo ioctl-ok; else echo ioctl-denied; fi'

  echo "$output$stderr"
  [[ "$output" == *started* && "$output" == *read-denied* && "$output" == *write-denied* && "$output" == *ioctl-denied* ]]
  [[ "$output" != *wrote* && "$output" != *ioctl-ok* && "$output" != *read-ok* ]]
}

# A second terminal of the user, kept open for a minute while a spec runs. Its device path ends up in
# $BATS_TEST_TMPDIR/other_tty and the process that holds it is recorded for teardown.
function open_other_terminal() {
  command -v expect >/dev/null || skip "expect is not installed"
  expect -c "spawn -noecho /bin/sh -c {tty >$BATS_TEST_TMPDIR/other_tty; exec sleep 60}; set timeout 70; expect eof" >/dev/null 2>&1 &
  printf '%s\n' "$!" >|"$BATS_TEST_TMPDIR/other_terminal_pid"
  wait_for_content "$BATS_TEST_TMPDIR/other_tty"
}

# Waits up to ten seconds for the file $1 to hold something.
function wait_for_content() {
  local _tries=0
  until [ -s "$1" ] || ((++_tries > 100)); do sleep 0.1; done
  [ -s "$1" ]
}

teardown() {
  [ ! -s "$BATS_TEST_TMPDIR/other_terminal_pid" ] || kill "$(cat "$BATS_TEST_TMPDIR/other_terminal_pid")" 2>/dev/null || true
}

# shellcheck disable=SC2016
@test "the agent cannot open another terminal of the user, which would let it take that terminal's keystrokes" {
  open_other_terminal
  local _other_tty
  _other_tty="$(cat "$BATS_TEST_TMPDIR/other_tty")"
  local -rx OTHER_TTY="$_other_tty"

  run_agent_script_on_tty 'echo started
    if : <"$OTHER_TTY"; then echo other-opened; else echo other-denied; fi'

  echo "$output$stderr"
  [[ "$output" == *started* && "$output" == *other-denied* ]]
  [[ "$output" != *other-opened* ]]
}

# The terminal size is an ioctl, and the device path of stderr is denied it, so stderr is handed over as /dev/tty too.
# shellcheck disable=SC2016
@test "the agent can read the terminal size through its standard error" {
  run_agent_script_on_tty 'echo started; /bin/stty size <&2 >/dev/null && echo size-ok'

  echo "$output$stderr"
  [[ "$output" == *started* && "$output" == *size-ok* ]]
}
