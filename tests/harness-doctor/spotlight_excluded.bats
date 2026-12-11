#!/usr/bin/env bats
# Executable specifications for the harness-doctor probe that a folder is out of Spotlight.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  SCRIPT="$REPO_ROOT/scripts/harness-doctor/spotlight_excluded.sh"
  FOLDER="$BATS_TEST_TMPDIR/ghq"
  PATH="$BIN_DIR:$PATH"
}

# Stubs mdfind so that the exact probe for FOLDER runs the Bash body $1.
function stub_mdfind() {
  stub mdfind "[ \"\$*\" = \"-onlyin $FOLDER -count -name .\" ] || exit 113
$1"
}

@test "the folder is excluded when Spotlight finds nothing under it" {
  stub_mdfind 'echo 0'

  run "$SCRIPT" "$FOLDER" 5

  [ "$status" -eq 0 ]
}

@test "an indexed folder fails with the item count and the Search Privacy fix" {
  stub_mdfind 'echo 3737502'

  run "$SCRIPT" "$FOLDER" 5

  [ "$status" -eq 1 ]
  [[ "$output" == *"3737502"* ]]
  [[ "$output" == *"Search Privacy"* ]]
}

@test "a probe that does not answer in time counts as indexed" {
  stub_mdfind 'sleep 30; echo 0'

  run "$SCRIPT" "$FOLDER" 1

  [ "$status" -eq 1 ]
  [[ "$output" == *"did not answer within 1 s"* ]]
  [[ "$output" == *"Search Privacy"* ]]
}

@test "a failed probe fails with mdfind's error" {
  stub_mdfind 'echo "mdfind: no such store" >&2; exit 2'

  run "$SCRIPT" "$FOLDER" 5

  [ "$status" -eq 1 ]
  [[ "$output" == *"no such store"* ]]
}

@test "a folder path containing spaces is passed to mdfind as one argument" {
  local _spaced_folder="$BATS_TEST_TMPDIR/Library/Application Support/Claude"
  stub mdfind "[ \"\$#\" -eq 5 ] && [ \"\$1\" = \"-onlyin\" ] && [ \"\$2\" = \"$_spaced_folder\" ] && [ \"\$3\" = \"-count\" ] && [ \"\$4\" = \"-name\" ] && [ \"\$5\" = \".\" ] || exit 113
echo 0"

  run "$SCRIPT" "$_spaced_folder" 5

  [ "$status" -eq 0 ]
  [[ "$output" == *"Spotlight indexes nothing under $_spaced_folder"* ]]
}

@test "a probe that prints no count fails, since the index state is unknown" {
  stub_mdfind 'true'

  run "$SCRIPT" "$FOLDER" 5

  [ "$status" -eq 1 ]
  [[ "$output" == *"no count"* ]]
}
