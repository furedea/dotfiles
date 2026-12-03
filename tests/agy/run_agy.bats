#!/usr/bin/env bats
# Executable specifications for the agy wrapper that disables telemetry and restores the user's
# permissions and hooks in the profile T3 Code hands to agy acp.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  SCRIPT="$REPO_ROOT/scripts/agy/run_agy.sh"
  AGY_STUB="$BATS_TEST_TMPDIR/agy"
  FAKE_HOME="$BATS_TEST_TMPDIR/home"
  PROFILE="$BATS_TEST_TMPDIR/profile"
  mkdir -p "$FAKE_HOME" "$PROFILE"
  create_agy_stub
}

run_wrapper() {
  run --separate-stderr env HOME="$FAKE_HOME" AGY_BIN="$AGY_STUB" /bin/bash "$SCRIPT" "$@"
}

assert_passed_through() {
  run_wrapper "$@"

  [ "$status" -eq 0 ]
  [ "$output" = "$(if (($# > 0)); then printf '%s\n' "$@"; fi)" ]
}

profile_settings() {
  jq -cS . "$PROFILE/antigravity-acp/settings.json"
}

# ============================================================
# Telemetry
# ============================================================

@test "acp receives --disable_telemetry right after the subcommand" {
  run_wrapper acp --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' acp --disable_telemetry --gemini-dir "$PROFILE" --app-data-dir antigravity-acp)" ]
}

@test "acp without further arguments still disables telemetry" {
  run_wrapper acp

  [ "$status" -eq 0 ]
  [ "$output" = "$(printf '%s\n' acp --disable_telemetry)" ]
}

# agy rejects --disable_telemetry outside acp, so every other call must reach it unchanged.
@test "commands other than acp pass their arguments through unchanged" {
  assert_passed_through
  assert_passed_through -p hello
  assert_passed_through help
  assert_passed_through models
  assert_passed_through --version
  assert_passed_through --help
  assert_passed_through mcp list
  assert_passed_through -p acp
}

# ============================================================
# Permissions in the acp profile
# ============================================================

@test "acp merges the user's permissions while keeping the profile's auth" {
  create_user_settings '{"permissions":{"deny":["mcp(t3-code/*)"]},"theme":"dark"}'
  create_profile_settings '{"auth":{"token":"secret"},"permissions":{"allow":["stale"]}}'

  run_wrapper acp --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ "$(profile_settings)" = '{"auth":{"token":"secret"},"permissions":{"deny":["mcp(t3-code/*)"]}}' ]
}

@test "acp keeps the profile settings readable only by the user" {
  create_user_settings '{"permissions":{"deny":["x"]}}'
  create_profile_settings '{"auth":{"token":"secret"}}'

  run_wrapper acp --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ -n "$(find "$PROFILE/antigravity-acp/settings.json" -perm 0600)" ]
  [ -z "$(find "$PROFILE/antigravity-acp" -name 'settings.json.*')" ]
}

@test "acp accepts every spelling of the profile flags" {
  create_user_settings '{"permissions":{"deny":["x"]}}'

  for args in \
    "--gemini-dir $PROFILE --app-data-dir antigravity-acp" \
    "--gemini-dir=$PROFILE --app-data-dir=antigravity-acp" \
    "--gemini_dir $PROFILE --app_data_dir antigravity-acp" \
    "--gemini_dir=$PROFILE --app_data_dir=antigravity-acp"; do
    create_profile_settings '{"auth":{"token":"secret"}}'
    # shellcheck disable=SC2086 # Each spelling is split into its words on purpose.
    run_wrapper acp $args

    [ "$status" -eq 0 ]
    [ "$(profile_settings)" = '{"auth":{"token":"secret"},"permissions":{"deny":["x"]}}' ] || {
      echo "Not merged for: $args"
      return 1
    }
  done
}

@test "acp without --app-data-dir merges into agy's default app data directory" {
  create_user_settings '{"permissions":{"deny":["x"]}}'
  mkdir -p "$PROFILE/antigravity-cli"
  printf '%s\n' '{"auth":{"token":"secret"}}' >|"$PROFILE/antigravity-cli/settings.json"

  run_wrapper acp --gemini-dir "$PROFILE"

  [ "$status" -eq 0 ]
  [ "$(jq -cS . "$PROFILE/antigravity-cli/settings.json")" = '{"auth":{"token":"secret"},"permissions":{"deny":["x"]}}' ]
}

@test "acp creates the profile settings when T3 Code has not written them yet" {
  create_user_settings '{"permissions":{"deny":["x"]},"theme":"dark"}'

  run_wrapper acp --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ "$(profile_settings)" = '{"permissions":{"deny":["x"]}}' ]
}

@test "acp leaves the profile settings alone when the user has no permissions" {
  create_user_settings '{"theme":"dark"}'
  create_profile_settings '{"auth":{"token":"secret"}}'

  run_wrapper acp --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ "$(profile_settings)" = '{"auth":{"token":"secret"}}' ]
}

@test "acp still starts agy when the profile settings are not valid JSON" {
  create_user_settings '{"permissions":{"deny":["x"]}}'
  create_profile_settings 'not json'

  run_wrapper acp --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ "${lines[0]}" = acp ]
  [ "$(cat "$PROFILE/antigravity-acp/settings.json")" = 'not json' ]
  [ -z "$(find "$PROFILE/antigravity-acp" -name 'settings.json.*')" ]
}

# ============================================================
# Hooks in the acp profile
# ============================================================

@test "acp links the user's hooks into the profile" {
  create_user_hooks

  run_wrapper acp --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ "$(readlink "$PROFILE/config/hooks.json")" = "$FAKE_HOME/.gemini/config/hooks.json" ]
}

@test "acp replaces a broken hooks link in the profile" {
  create_user_hooks
  mkdir -p "$PROFILE/config"
  ln -s "$BATS_TEST_TMPDIR/missing.json" "$PROFILE/config/hooks.json"

  run_wrapper acp --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ "$(readlink "$PROFILE/config/hooks.json")" = "$FAKE_HOME/.gemini/config/hooks.json" ]
}

@test "acp keeps a hooks file already in the profile" {
  create_user_hooks
  mkdir -p "$PROFILE/config"
  printf '%s\n' '{"hooks":{}}' >|"$PROFILE/config/hooks.json"

  run_wrapper acp --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ ! -L "$PROFILE/config/hooks.json" ]
  [ "$(cat "$PROFILE/config/hooks.json")" = '{"hooks":{}}' ]
}

@test "acp keeps a working hooks link already in the profile" {
  create_user_hooks
  mkdir -p "$PROFILE/config"
  printf '%s\n' '{"hooks":{}}' >|"$BATS_TEST_TMPDIR/own_hooks.json"
  ln -s "$BATS_TEST_TMPDIR/own_hooks.json" "$PROFILE/config/hooks.json"

  run_wrapper acp --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ "$(readlink "$PROFILE/config/hooks.json")" = "$BATS_TEST_TMPDIR/own_hooks.json" ]
}

# ============================================================
# Nothing to restore
# ============================================================

@test "acp changes nothing in the profile when the user has neither settings nor hooks" {
  create_profile_settings '{"auth":{"token":"secret"}}'

  run_wrapper acp --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ "$(profile_settings)" = '{"auth":{"token":"secret"}}' ]
  [ ! -e "$PROFILE/config" ]
}

@test "acp without --gemini-dir or with a missing one touches no profile" {
  create_user_settings '{"permissions":{"deny":["x"]}}'
  create_user_hooks

  run_wrapper acp --app-data-dir antigravity-acp
  [ "$status" -eq 0 ]
  run_wrapper acp --gemini-dir "$BATS_TEST_TMPDIR/missing" --app-data-dir antigravity-acp
  [ "$status" -eq 0 ]
  run_wrapper acp --gemini-dir

  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/missing" ]
  [ -z "$(find "$PROFILE" -mindepth 1)" ]
}

@test "commands other than acp touch no profile" {
  create_user_settings '{"permissions":{"deny":["x"]}}'
  create_user_hooks

  run_wrapper mcp list --gemini-dir "$PROFILE" --app-data-dir antigravity-acp

  [ "$status" -eq 0 ]
  [ -z "$(find "$PROFILE" -mindepth 1)" ]
}

@test "wrapper refuses to run without the real agy path" {
  run --separate-stderr env -u AGY_BIN /bin/bash "$SCRIPT" acp

  [ "$status" -ne 0 ]
  [[ "$stderr" == *"AGY_BIN is required"* ]]
}
