#!/usr/bin/env bats
# Executable specifications for the wrapper that stamps a scheduled launchd job's last success.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  SCRIPT="$REPO_ROOT/scripts/harness-doctor/record_success.sh"
  STAMP="$STATE_DIR/jobs/token.last-success"
}

@test "a successful job records the current time as its last success" {
  local -r before=$(date +%s)

  run "$SCRIPT" "$STAMP" true

  [ "$status" -eq 0 ]
  [ "$(cat "$STAMP")" -ge "$before" ]
  [ "$(cat "$STAMP")" -le "$(date +%s)" ]
}

@test "the job's output and arguments pass through unchanged" {
  run "$SCRIPT" "$STAMP" printf '%s|' "a b" '$HOME'

  [ "$output" = 'a b|$HOME|' ]
}

@test "a failed job keeps the previous stamp and its own exit status" {
  mkdir -p "$(dirname "$STAMP")"
  printf '100\n' >"$STAMP"

  run "$SCRIPT" "$STAMP" bash -c 'exit 3'

  [ "$status" -eq 3 ]
  [ "$(cat "$STAMP")" = "100" ]
}
