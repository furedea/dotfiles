REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
readonly REPO_ROOT
export REPO_ROOT
readonly DOCTOR="$REPO_ROOT/doctor/harness_doctor.py"
readonly STATE_DIR="$BATS_TEST_TMPDIR/state"
readonly CONFIG="$BATS_TEST_TMPDIR/config.json"
readonly BIN_DIR="$BATS_TEST_TMPDIR/bin"
mkdir -p "$BIN_DIR"

# Writes a doctor config whose only check is the JSON object given.
function write_config() {
  jq -n --arg state "$STATE_DIR" --arg notifier "$BIN_DIR/osascript" --argjson check "$1" \
    '{state_dir: $state, notifier: $notifier, timeout_secs: 60, checks: [$check]}' >|"$CONFIG"
}

# Writes an executable stub named $1 with the Bash body $2.
function stub() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >|"$BIN_DIR/$1"
  chmod +x "$BIN_DIR/$1"
}

function run_doctor() {
  run --separate-stderr python3 -I -B "$DOCTOR" --config "$CONFIG" "$@"
}

# Prints the recorded status of the named check.
function check_status() {
  jq -r --arg name "$1" '.checks[] | select(.name == $name) | .status' "$STATE_DIR/results.json"
}

# Prints the recorded summary of the named check.
function check_summary() {
  jq -r --arg name "$1" '.checks[] | select(.name == $name) | .summary' "$STATE_DIR/results.json"
}
