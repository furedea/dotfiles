"""CI App contracts for repo app register; gh and op are isolated process fakes."""

import json
from pathlib import Path

import pytest
from tests.github.app_support import (
    AGENT_ITEM,
    AUTO_MERGE_ITEM,
    AUTO_MERGE_KEY,
    AUTO_MERGE_WORKFLOW,
    BOTH_WORKFLOW,
    KEY,
    OP_STUB,
    PLAIN_WORKFLOW,
    RELEASE_ITEM,
    RELEASING_WORKFLOW,
    SCRIPT,
    assert_key_never_exposed,
    calls,
    gh_calls,
    register,
    with_stored_document,
    with_stored_key,
    with_workflow,
)
from tests.runtime import CliRunner, StubWriter

pytestmark = pytest.mark.stateful

RELEASE_WRITES = [
    ("furedea/alpha", "RELEASE_APP_PRIVATE_KEY", KEY),
    ("furedea/gamma", "RELEASE_APP_PRIVATE_KEY", KEY),
]
AUTO_MERGE_WRITES = [
    ("furedea/beta", "AUTO_MERGE_APP_PRIVATE_KEY", AUTO_MERGE_KEY),
    ("furedea/gamma", "AUTO_MERGE_APP_PRIVATE_KEY", AUTO_MERGE_KEY),
]


def test_register_includes_owned_repositories_excluded_only_from_review_tokens(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_workflow(apps, "beta", PLAIN_WORKFLOW)
    for name in ("obsidian", "fork", "archive"):
        with_workflow(apps, name, RELEASING_WORKFLOW)
    with_stored_key(apps, executable)
    result = register(run_cli, "release")
    assert result.returncode == 0, result.stderr
    assert [row["args"][-1] for row in gh_calls(apps, "secret", "set")] == ["furedea/alpha", "furedea/obsidian"]
    assert gh_calls(apps, "secret", "set")[0]["stdin"] == KEY
    assert "[summary release] registered=2 skipped=2 failed=0" in result.stdout
    assert not gh_calls(apps, "variable")
    assert_key_never_exposed(apps, result)


def test_register_continues_past_failures_and_reports_counts(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    for name in ("alpha", "beta"):
        with_workflow(apps, name, RELEASING_WORKFLOW)
    with_stored_key(apps, executable)
    result = register(run_cli, "release", env={"GH_SECRET_FAILURES": "alpha"})
    assert result.returncode == 1
    assert "Failed to register RELEASE_APP_PRIVATE_KEY on furedea/alpha" in result.stderr
    assert "registered=1 skipped=2 failed=1" in result.stdout
    assert_key_never_exposed(apps, result)


def test_register_reads_a_key_stored_as_a_document(run_cli: CliRunner, apps: Path, executable: StubWriter) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_stored_document(apps, executable)
    result = register(run_cli, "release")
    assert result.returncode == 0, result.stderr
    assert gh_calls(apps, "secret", "set")[0]["stdin"] == KEY
    assert_key_never_exposed(apps, result)


def test_register_fails_without_a_stored_key(run_cli: CliRunner, apps: Path, executable: StubWriter) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    executable("op", OP_STUB)
    result = register(run_cli, "release")
    assert result.returncode == 1
    assert "Release app private key" in result.stderr
    assert not gh_calls(apps, "secret")


@pytest.mark.parametrize(
    "arguments",
    [
        (),
        ("rotate",),
        ("--help",),
        ("-h",),
        ("register", "--help"),
        ("register", "-h"),
        ("register", "agent"),
        ("register", "release", "auto-merge"),
    ],
)
def test_app_usage_rejects_invalid_arguments_before_any_external_call(
    run_cli: CliRunner, apps: Path, arguments: tuple[str, ...]
) -> None:
    result = run_cli(SCRIPT, "app", *arguments)
    assert result.returncode == 1
    assert "repo app register [release|auto-merge]" in result.stderr
    assert not calls(apps)


@pytest.mark.parametrize("command", ["configure", "app"])
def test_usage_says_that_the_workflow_must_be_merged_first(run_cli: CliRunner, apps: Path, command: str) -> None:
    result = run_cli(SCRIPT, command)
    assert "default-branch" in result.stderr and "merge" in result.stderr
    assert "installed on all of the owner's repositories" in result.stderr
    assert not calls(apps)


def test_usage_lists_the_app_command(run_cli: CliRunner, apps: Path) -> None:
    result = run_cli(SCRIPT)
    assert "app" in result.stderr.replace(",", " ").split()
    assert not calls(apps)


@pytest.mark.parametrize(
    ("kinds", "expected_items", "expected_writes"),
    [
        ((), [RELEASE_ITEM, AUTO_MERGE_ITEM], RELEASE_WRITES + AUTO_MERGE_WRITES),
        (("release",), [RELEASE_ITEM], RELEASE_WRITES),
        (("auto-merge",), [AUTO_MERGE_ITEM], AUTO_MERGE_WRITES),
    ],
    ids=["both", "release", "auto-merge"],
)
def test_register_limits_both_item_reads_and_writes_to_selected_apps_and_their_workflows(
    run_cli: CliRunner,
    apps: Path,
    executable: StubWriter,
    kinds: tuple[str, ...],
    expected_items: list[str],
    expected_writes: list[tuple[str, str, str]],
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_workflow(apps, "beta", AUTO_MERGE_WORKFLOW)
    with_workflow(apps, "gamma", BOTH_WORKFLOW)
    with_workflow(apps, "obsidian", "# ${{ secrets.AUTO_MERGE_APP_PRIVATE_KEY }}")
    with_stored_key(apps, executable)
    with_stored_document(apps, executable, AUTO_MERGE_KEY, AUTO_MERGE_ITEM)
    result = register(run_cli, *kinds)
    assert result.returncode == 0, result.stderr
    items = [row["args"][2] for row in calls(apps, "op") if row["args"][:2] == ["item", "get"]]
    assert sorted(items) == sorted(expected_items)
    writes = [(row["args"][-1], row["args"][2], row["stdin"]) for row in gh_calls(apps, "secret", "set")]
    assert sorted(writes) == sorted(expected_writes)
    assert_key_never_exposed(apps, result)


def test_register_continues_with_the_other_app_after_a_missing_key(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", BOTH_WORKFLOW)
    with_stored_document(apps, executable, AUTO_MERGE_KEY, AUTO_MERGE_ITEM)
    result = register(run_cli)
    assert result.returncode == 1
    assert RELEASE_ITEM in result.stderr
    [secret] = gh_calls(apps, "secret", "set")
    assert secret["args"][2] == "AUTO_MERGE_APP_PRIVATE_KEY" and secret["stdin"] == AUTO_MERGE_KEY
    assert_key_never_exposed(apps, result)


@pytest.mark.parametrize(
    "invalid",
    [
        {"title": AGENT_ITEM, "fields": [{"value": KEY}]},
        {"title": AUTO_MERGE_ITEM, "fields": None},
        {"title": AUTO_MERGE_ITEM, "fields": [{"value": KEY.rsplit("-----END", 1)[0]}]},
        {"title": AUTO_MERGE_ITEM, "fields": [{"value": KEY + "unrelated data"}]},
    ],
)
def test_register_rejects_wrong_item_malformed_fields_and_incomplete_or_mixed_pem(
    run_cli: CliRunner, apps: Path, executable: StubWriter, invalid: dict
) -> None:
    with_workflow(apps, "alpha", AUTO_MERGE_WORKFLOW)
    executable("op", OP_STUB)
    (apps / f"{AUTO_MERGE_ITEM}.json").write_text(json.dumps(invalid))
    result = register(run_cli, "auto-merge")
    assert result.returncode == 1
    assert AUTO_MERGE_ITEM in result.stderr and "Traceback" not in result.stderr
    assert not gh_calls(apps, "secret")
    assert_key_never_exposed(apps, result)


def test_bulk_registration_skips_non_workflow_files_and_directories_without_reading_keys(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", AUTO_MERGE_WORKFLOW, "example.yaml.disabled")
    (apps / "workflows/alpha/backup.yml").mkdir()
    with_stored_document(apps, executable, AUTO_MERGE_KEY, AUTO_MERGE_ITEM)
    result = register(run_cli)
    assert result.returncode == 0, result.stderr
    assert not calls(apps, "op") and not gh_calls(apps, "secret")


@pytest.mark.parametrize("failure", ["forbidden", "invalid-encoding"])
def test_register_does_not_write_after_an_incomplete_scan_and_continues_elsewhere(
    run_cli: CliRunner, apps: Path, executable: StubWriter, failure: str
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_workflow(apps, "beta", RELEASING_WORKFLOW)
    with_stored_key(apps, executable)
    env = {}
    if failure == "forbidden":
        env["GH_WORKFLOW_FAILURE"] = "alpha"
    else:
        (apps / "workflows/alpha/ci.yml").write_bytes(b"\xff")
    result = register(run_cli, "release", env=env)
    assert result.returncode == 1
    assert "furedea/alpha" in result.stderr
    [secret] = gh_calls(apps, "secret", "set")
    assert secret["args"][-1] == "furedea/beta"
    assert_key_never_exposed(apps, result)
