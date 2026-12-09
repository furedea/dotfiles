#!/usr/bin/env bats
# Each harness-doctor check reports NG when what it checks is broken, and OK once it is restored.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  stub osascript ':'
}

# ============================================================
# agent-harness verify
# ============================================================

function write_verify_config() {
  write_config "$(jq -n --arg bin "$BIN_DIR/agent-harness" \
    '{name: "agent-harness-verify", kind: "command", argv: [$bin, "verify"]}')"
}

@test "verify is NG with its error when agent-harness verify fails" {
  stub agent-harness 'echo "Error: missing or invalid harness file: /home/x/.config/devin/mcp_config.json" >&2; exit 1'
  write_verify_config

  run_doctor run

  [ "$status" -eq 1 ]
  [ "$(check_status agent-harness-verify)" = "NG" ]
  [[ "$(check_summary agent-harness-verify)" == *"devin/mcp_config.json"* ]]
}

@test "verify is OK when agent-harness verify passes" {
  stub agent-harness 'echo "verified"'
  write_verify_config

  run_doctor run

  [ "$status" -eq 0 ]
  [ "$(check_status agent-harness-verify)" = "OK" ]
}

# ============================================================
# macos-tagged Bats
# ============================================================

function write_bats_suite() {
  mkdir -p "$BATS_TEST_TMPDIR/suite/tests"
  printf '%s\n' '#!/usr/bin/env bats' "$1" "@test \"boundary holds\" { $2; }" \
    >|"$BATS_TEST_TMPDIR/suite/tests/boundary.bats"
  write_config "$(jq -n --arg bats "$(command -v bats)" --arg suite "$BATS_TEST_TMPDIR/suite" \
    '{name: "macos-bats", kind: "bats", cwd: $suite,
      argv: [$bats, "--recursive", "--filter-tags", "macos", "--formatter", "tap", "tests"]}')"
}

@test "macos bats is NG naming the failed test when a macos-tagged test fails" {
  write_bats_suite '# bats file_tags=macos' 'false'

  run_doctor run

  [ "$(check_status macos-bats)" = "NG" ]
  [[ "$(check_summary macos-bats)" == *"not ok 1 boundary holds"* ]]
}

@test "macos bats is NG when a macos-tagged test is skipped, since nothing was verified" {
  write_bats_suite '# bats file_tags=macos' 'skip "cannot start a sandbox"'

  run_doctor run

  [ "$(check_status macos-bats)" = "NG" ]
  [[ "$(check_summary macos-bats)" == *"cannot start a sandbox"* ]]
}

@test "macos bats is NG when no macos-tagged test runs" {
  write_bats_suite '' 'true'

  run_doctor run

  [ "$(check_status macos-bats)" = "NG" ]
}

@test "macos bats is OK when every macos-tagged test passes" {
  write_bats_suite '# bats file_tags=macos' 'true'

  run_doctor run

  [ "$(check_status macos-bats)" = "OK" ]
}

# ============================================================
# launchd jobs
# ============================================================

# Writes a launchd check for one scheduled job stamped $1 seconds ago (none when empty)
# and one resident job whose launchctl state is $2.
function write_launchd_case() {
  local _stamp="$STATE_DIR/jobs/token.last-success"
  if [ -n "$1" ]; then
    mkdir -p "$STATE_DIR/jobs"
    echo $(($(date +%s) - $1)) >|"$_stamp"
  fi
  stub launchctl "[ \"\$1 \$2\" = \"print gui/\$(id -u)/org.example.gateway\" ] || exit 113
printf 'gui/501/org.example.gateway = {\n\tactive count = 1\n\tstate = %s\n}\n' '$2'"
  write_config "$(jq -n --arg stamp "$_stamp" --arg launchctl "$BIN_DIR/launchctl" --argjson grace "${GRACE_SECS:-0}" \
    '{name: "launchd-jobs", kind: "launchd", launchctl: $launchctl, stale_grace_secs: $grace,
      scheduled: [{name: "token", success_file: $stamp, max_age_secs: 3600, log: "/logs/token.log"}],
      resident: [{name: "gateway", label: "org.example.gateway", log: "/logs/gateway.log"}]}')"
}

@test "launchd jobs is NG when a scheduled job has not succeeded within its maximum age" {
  write_launchd_case 3700 running

  run_doctor run

  [ "$(check_status launchd-jobs)" = "NG" ]
  [[ "$(check_summary launchd-jobs)" == *"token"* ]]
}

@test "launchd jobs is NG when a scheduled job has never recorded a success" {
  write_launchd_case '' running

  run_doctor run

  [ "$(check_status launchd-jobs)" = "NG" ]
  [[ "$(check_summary launchd-jobs)" == *"token"* ]]
}

@test "launchd jobs is NG when a resident job is not running" {
  write_launchd_case 60 'not running'

  run_doctor run

  [ "$(check_status launchd-jobs)" = "NG" ]
  [[ "$(check_summary launchd-jobs)" == *"gateway"* ]]
}

@test "launchd jobs is OK when scheduled jobs succeeded recently and resident jobs run" {
  write_launchd_case 60 running

  run_doctor run

  [ "$(check_status launchd-jobs)" = "OK" ]
}

@test "launchd jobs is NG with launchctl's reason when a resident job cannot be read" {
  write_launchd_case 60 running
  stub launchctl 'echo "Could not find service \"org.example.gateway\" in domain for user gui: 501" >&2; exit 113'

  run_doctor run

  [ "$(check_status launchd-jobs)" = "NG" ]
  [[ "$(check_summary launchd-jobs)" == *"gateway: launchctl print failed: Could not find service"* ]]
}

@test "launchd jobs is OK when a stale scheduled job succeeds within the grace period" {
  GRACE_SECS=3 write_launchd_case 3700 running
  (sleep 1 && date +%s >|"$STATE_DIR/jobs/token.last-success") &

  run_doctor run

  [ "$(check_status launchd-jobs)" = "OK" ]
}
