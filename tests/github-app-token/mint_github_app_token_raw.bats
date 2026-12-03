#!/usr/bin/env bats
# Executable specifications for minting the token into a plain token file with --format raw.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  setup_minting
}

# ============================================================
# --format raw: a plain token file
# ============================================================

function run_raw_minting_token() {
  FAKE_TOKEN_RESPONSE="{\"token\":\"$1\"}" "$SCRIPT" --format raw 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"
}

@test "raw format writes only the token and a newline to a private token file in a private directory" {
  "$SCRIPT" --format raw 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$(od -An -c "$CONFIG_DIR/token" | tr -d ' ')" = "$(printf 'fake-installation-token\n' | od -An -c | tr -d ' ')" ]
  [ "$(file_mode "$CONFIG_DIR/token")" = "600" ]
  [ "$(file_mode "$CONFIG_DIR")" = "700" ]
}

@test "raw format writes no gh config" {
  "$SCRIPT" --format raw 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ ! -e "$CONFIG_DIR/hosts.yml" ]
  [ ! -e "$CONFIG_DIR/config.yml" ]
}

@test "raw format keeps the token it replaces in a private token.previous" {
  write_two_runs_of_raw_tokens

  "$SCRIPT" --format raw 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$(cat "$CONFIG_DIR/token.previous")" = "previous-token" ]
  [ "$(file_mode "$CONFIG_DIR/token.previous")" = "600" ]
  [ -z "$(find "$CONFIG_DIR" -name 'token*.*' ! -name token.previous)" ]
}

@test "raw format revokes the token from two runs ago after the new token is in place" {
  run_raw_minting_token token-1
  run_raw_minting_token token-2
  [ -z "$(revoke_requests)" ]

  export FAKE_HOSTS_SNAPSHOT="$BATS_TEST_TMPDIR/token-at-revoke"
  export FAKE_SNAPSHOT_SOURCE="$CONFIG_DIR/token"
  run_raw_minting_token token-3

  [ "$(revoke_requests)" = "$FAKE_LOG_DIR/argv.7" ]
  grep -qxF "Authorization: Bearer token-1" "$FAKE_LOG_DIR/stdin.7"
  [ "$(cat "$FAKE_HOSTS_SNAPSHOT")" = "token-3" ]
}

@test "raw format logs a failed revoke and keeps the new token" {
  write_two_runs_of_raw_tokens

  run --separate-stderr env FAKE_REVOKE_STATUS=500 "$SCRIPT" --format raw 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  [[ "$stderr" == *"revoke"*"500"* ]]
  [ "$(cat "$CONFIG_DIR/token")" = "fake-installation-token" ]
}

@test "raw format prints no token" {
  write_two_runs_of_raw_tokens

  run --separate-stderr "$SCRIPT" --format raw 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 0 ]
  [[ "$output$stderr" != *-token* ]]
}

@test "raw format keeps both token files and revokes nothing when minting fails" {
  write_two_runs_of_raw_tokens
  export FAKE_FAIL_MINT=1

  run --separate-stderr "$SCRIPT" --format raw 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -ne 0 ]
  [ "$(cat "$CONFIG_DIR/token")" = "previous-token" ]
  [ "$(cat "$CONFIG_DIR/token.previous")" = "oldest-token" ]
  [ -z "$(revoke_requests)" ]
}
