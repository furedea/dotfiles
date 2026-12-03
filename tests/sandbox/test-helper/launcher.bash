# Shared by the launcher specs: the fakes, the launcher runner, and the assertions on what it handed to srt.
# The caller loads test-helper/setup first.
# The specs that load this file read the variables it sets and the bats status variable.
# shellcheck disable=SC2034,SC2154

function setup_launcher() {
  # The suite may itself run inside an srt sandbox, which the launcher refuses to start from.
  unset SANDBOX_RUNTIME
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
