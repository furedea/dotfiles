#!/usr/bin/env bats
# The T3 tool classification check runs agent-config's pytest file; a failed or skipped test is NG.

bats_require_minimum_version 1.5.0

setup() {
  load test-helper/setup
  # CI runs Bats through `uv run`, whose Python has pytest; a bare Nix Python does not.
  python3 -c 'import pytest' 2>/dev/null || skip "pytest is not importable; run Bats through uv run"
  stub osascript ':'
}

function write_pytest_suite() {
  mkdir -p "$BATS_TEST_TMPDIR/source/tests"
  printf '%s\n' 'import pytest' '' '' 'def test_every_installed_tool_is_classified() -> None:' "    $1" \
    >|"$BATS_TEST_TMPDIR/source/tests/test_t3_tools.py"
  write_config "$(jq -n --arg python "$(command -v python3)" --arg source "$BATS_TEST_TMPDIR/source" \
    '{name: "t3-tools", kind: "pytest", cwd: $source,
      argv: [$python, "-B", "-m", "pytest", "-p", "no:cacheprovider", "-o", "addopts=", "-q", "-rfEs",
             "tests/test_t3_tools.py"]}')"
}

@test "t3 tools is NG naming the failed test when a T3 tool is unclassified" {
  write_pytest_suite 'assert {"new_tool"} == set(), "unclassified"'

  run_doctor run

  [ "$(check_status t3-tools)" = "NG" ]
  [[ "$(check_summary t3-tools)" == *"test_every_installed_tool_is_classified"* ]]
}

@test "t3 tools is NG when the installed-T3 test is skipped" {
  write_pytest_suite 'pytest.skip("T3 Code is not installed here")'

  run_doctor run

  [ "$(check_status t3-tools)" = "NG" ]
  [[ "$(check_summary t3-tools)" == *"not installed"* ]]
}

@test "t3 tools is OK when every installed T3 tool is classified" {
  write_pytest_suite 'assert set() == set()'

  run_doctor run

  [ "$(check_status t3-tools)" = "OK" ]
}
