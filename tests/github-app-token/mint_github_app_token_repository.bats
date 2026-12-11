#!/usr/bin/env bats
# Executable specifications for limiting the token to one named repository.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  setup_minting
}

# ============================================================
# --repository: a token for one repository only
# ============================================================

function data_of_request() {
  sed -n '/^--data$/{n;p;}' "$FAKE_LOG_DIR/argv.$1"
}

@test "repository requests the token for exactly the named repository" {
  "$SCRIPT" --repository dotfiles 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$(data_of_request 2 | jq -c .)" = '{"permissions":{"contents":"write","issues":"write"},"repositories":["dotfiles"]}' ]
}

@test "repository with raw format writes the scoped token to the token file" {
  "$SCRIPT" --format raw --repository dotfiles 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$(cat "$CONFIG_DIR/token")" = "fake-installation-token" ]
}

@test "repository needs no listing token, so only the installation and token requests are made" {
  "$SCRIPT" --repository dotfiles 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ ! -e "$FAKE_LOG_DIR/argv.3" ]
}

@test "a repository name that is not a plain name fails with usage before any request" {
  local _name
  for _name in "owner/dotfiles" "../dotfiles" 'a b' '"quoted"' ""; do
    run --separate-stderr "$SCRIPT" --repository "$_name" 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

    [ "$status" -eq 1 ]
    [[ "$stderr" == *"Usage:"* ]]
    [ ! -e "$FAKE_LOG_DIR/argv.1" ]
  done
}

@test "a repository option without a value fails with usage before any request" {
  run --separate-stderr "$SCRIPT" --repository

  [ "$status" -eq 1 ]
  [[ "$stderr" == *"Usage:"* ]]
  [ ! -e "$FAKE_LOG_DIR/argv.1" ]
}

@test "repository together with public-only fails with usage before any request" {
  run --separate-stderr "$SCRIPT" --public-only --repository dotfiles 12345 "$KEY" "$CONFIG_DIR" "${PERMISSIONS[@]}"

  [ "$status" -eq 1 ]
  [[ "$stderr" == *"Usage:"* ]]
  [ ! -e "$FAKE_LOG_DIR/argv.1" ]
}
