"""CI App contracts for repo configure; gh and op are isolated process fakes."""

from pathlib import Path

import pytest
from tests.github.app_support import (
    AGENT_CLIENT_ID,
    AGENT_ITEM,
    AUTO_MERGE_CLIENT_ID,
    AUTO_MERGE_ITEM,
    AUTO_MERGE_KEY,
    AUTO_MERGE_WORKFLOW,
    BOTH_WORKFLOW,
    KEY,
    MENTIONING_WORKFLOW,
    OP_STUB,
    PLAIN_WORKFLOW,
    RELEASE_CLIENT_ID,
    RELEASE_ITEM,
    RELEASING_WORKFLOW,
    assert_key_never_exposed,
    calls,
    configure,
    gh_calls,
    release_document_reads,
    release_item_reads,
    with_stored_document,
    with_stored_key,
    with_workflow,
)
from tests.runtime import REPO_ROOT, CliRunner, StubWriter


@pytest.mark.stateful
def test_configure_registers_the_client_id_and_the_key_on_a_releasing_repository(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_stored_key(apps, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    [variable] = gh_calls(apps, "variable", "set")
    assert variable["args"] == [
        "variable",
        "set",
        "RELEASE_APP_CLIENT_ID",
        "--repo",
        "furedea/alpha",
        "--body",
        RELEASE_CLIENT_ID,
    ]
    [secret] = gh_calls(apps, "secret", "set")
    assert secret["args"] == ["secret", "set", "RELEASE_APP_PRIVATE_KEY", "--repo", "furedea/alpha"]
    assert secret["stdin"] == KEY
    assert_key_never_exposed(apps, result)


@pytest.mark.stateful
def test_configure_skips_a_repository_whose_workflows_do_not_reference_the_secret(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", PLAIN_WORKFLOW)
    with_stored_key(apps, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "Skipped release App setup on furedea/alpha" in result.stdout
    assert "Skipped auto-merge App setup on furedea/alpha" in result.stdout
    assert not gh_calls(apps, "variable") and not gh_calls(apps, "secret")
    assert not release_item_reads(apps)
    assert "Created ruleset on furedea/alpha" in result.stdout


@pytest.mark.stateful
def test_configure_skips_a_repository_that_only_mentions_the_secret_name(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", MENTIONING_WORKFLOW)
    with_stored_key(apps, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "Skipped release App setup on furedea/alpha" in result.stdout
    assert not release_item_reads(apps)
    assert not gh_calls(apps, "secret")


@pytest.mark.parametrize(
    "expression", ["${{ secrets.RELEASE_APP_PRIVATE_KEY }}", "${{ secrets['RELEASE_APP_PRIVATE_KEY'] }}"]
)
@pytest.mark.stateful
def test_configure_recognizes_every_form_of_secret_expression(
    run_cli: CliRunner, apps: Path, executable: StubWriter, expression: str
) -> None:
    with_workflow(apps, "alpha", f"jobs:\n  apps:\n    secrets:\n      app: {expression}\n")
    with_stored_key(apps, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert len(gh_calls(apps, "secret", "set")) == 1


@pytest.mark.stateful
def test_configure_reads_a_workflow_whose_file_name_has_a_space(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW, "publish release.yml")
    with_stored_key(apps, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert len(gh_calls(apps, "secret", "set")) == 1


@pytest.mark.stateful
def test_configure_skips_a_repository_without_workflows_and_never_reads_app_keys(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    executable("op", OP_STUB)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "Skipped release App setup" in result.stdout
    assert not release_item_reads(apps)
    assert not gh_calls(apps, "secret")


@pytest.mark.stateful
def test_configure_reads_every_workflow_file_before_deciding(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", PLAIN_WORKFLOW, "ci.yml")
    with_workflow(apps, "alpha", RELEASING_WORKFLOW, "release.yml")
    with_stored_key(apps, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert len(gh_calls(apps, "secret", "set")) == 1


@pytest.mark.stateful
def test_configure_reads_only_the_release_apps_item_never_the_agent_apps(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_stored_key(apps, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert release_item_reads(apps) == [["item", "get", RELEASE_ITEM, "--format", "json", "--reveal"]]
    every_argument = " ".join(" ".join(row["args"]) for row in calls(apps))
    assert AGENT_ITEM not in every_argument and AGENT_CLIENT_ID not in every_argument
    assert "github_app.pem" not in every_argument


def test_sources_name_neither_the_agent_apps_item_nor_its_client_id_nor_its_key_file() -> None:
    source = (REPO_ROOT / "github/ci_app.py").read_text()
    assert RELEASE_CLIENT_ID in source and RELEASE_ITEM in source
    assert AUTO_MERGE_CLIENT_ID in source and AUTO_MERGE_ITEM in source
    for forbidden in (AGENT_ITEM, AGENT_CLIENT_ID, "github_app", ".ssh", "furedea-agent"):
        assert forbidden not in source


@pytest.mark.stateful
def test_the_key_is_found_by_content_whatever_the_field_is_called(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    fields = [
        {"id": "username", "label": "username", "type": "STRING", "value": "furedea-release"},
        {"id": "notes", "label": "notes", "type": "STRING", "value": "App ID 123"},
        {"id": "pem", "label": "private key", "type": "CONCEALED", "value": KEY.rstrip("\n")},
    ]
    with_stored_key(apps, executable, fields)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert gh_calls(apps, "secret", "set")[0]["stdin"] == KEY


@pytest.mark.stateful
def test_configure_warns_without_registering_a_secret_when_the_item_holds_no_private_key(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_stored_key(apps, executable, [{"id": "notes", "label": "notes", "type": "STRING", "value": "no key here"}])
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "holds no readable PEM private key" in result.stderr
    assert "repo app register release" in result.stderr
    assert "no key here" not in result.stdout + result.stderr
    assert gh_calls(apps, "variable", "set") and not gh_calls(apps, "secret", "set")


@pytest.mark.stateful
def test_configure_warns_that_the_item_was_not_found_when_it_does_not_exist(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    executable("op", OP_STUB)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert (
        "not found or could not be read" in result.stderr and "holds no readable PEM private key" not in result.stderr
    )
    assert not gh_calls(apps, "secret", "set")


@pytest.mark.stateful
def test_configure_warns_when_1password_is_not_installed(run_cli: CliRunner, apps: Path) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "1Password (op) is not installed" in result.stderr
    assert not gh_calls(apps, "secret", "set")


@pytest.mark.stateful
def test_configure_requires_signing_in_when_1password_is_installed_but_signed_out(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_stored_key(apps, executable)
    result = configure(run_cli, env={"OP_SIGNED_IN": "0"})
    assert result.returncode == 1
    assert "op signin" in result.stderr
    assert not gh_calls(apps, "secret", "set")


@pytest.mark.stateful
def test_the_key_stored_as_a_1password_document_is_registered(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_stored_document(apps, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert release_document_reads(apps) == [["document", "get", RELEASE_ITEM]]
    [secret] = gh_calls(apps, "secret", "set")
    assert secret["args"] == ["secret", "set", "RELEASE_APP_PRIVATE_KEY", "--repo", "furedea/alpha"]
    assert secret["stdin"] == KEY
    assert_key_never_exposed(apps, result)


@pytest.mark.stateful
def test_a_document_without_a_pem_key_is_reported_without_printing_its_content(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_stored_document(apps, executable, "just some notes\n")
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "holds no readable PEM private key" in result.stderr
    assert "just some notes" not in result.stdout + result.stderr
    assert not gh_calls(apps, "secret", "set")


@pytest.mark.stateful
def test_a_field_key_is_read_without_downloading_a_document(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_stored_key(apps, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert not release_document_reads(apps)


@pytest.mark.stateful
def test_configure_neither_calls_the_installation_endpoints_nor_prints_an_installation_step(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_stored_key(apps, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert not [row for row in gh_calls(apps, "api") if "installations" in row["args"][1]]
    assert "install" not in (result.stdout + result.stderr).lower()


@pytest.mark.stateful
def test_the_skip_message_says_to_merge_the_workflow_first(run_cli: CliRunner, apps: Path) -> None:
    with_workflow(apps, "alpha", PLAIN_WORKFLOW)
    result = configure(run_cli)
    assert "merge the workflow that reads it into the default branch first" in result.stdout


@pytest.mark.stateful
def test_a_failed_secret_registration_never_prints_the_key(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", RELEASING_WORKFLOW)
    with_stored_key(apps, executable)
    result = configure(run_cli, env={"GH_SECRET_FAILURES": "alpha"})
    assert result.returncode != 0
    assert "Enabled immutable releases on furedea/alpha" in result.stdout
    assert_key_never_exposed(apps, result)


@pytest.mark.stateful
@pytest.mark.parametrize("release_workflow", [PLAIN_WORKFLOW, RELEASING_WORKFLOW])
def test_configure_sets_each_referenced_apps_own_client_id_and_key(
    run_cli: CliRunner, apps: Path, executable: StubWriter, release_workflow: str
) -> None:
    with_workflow(apps, "alpha", release_workflow)
    with_workflow(apps, "alpha", AUTO_MERGE_WORKFLOW, "auto-merge.yaml")
    with_stored_key(apps, executable)
    with_stored_document(apps, executable, AUTO_MERGE_KEY, AUTO_MERGE_ITEM)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    expected_variables = {"AUTO_MERGE_APP_CLIENT_ID": AUTO_MERGE_CLIENT_ID}
    expected_keys = {"AUTO_MERGE_APP_PRIVATE_KEY": AUTO_MERGE_KEY}
    if release_workflow == RELEASING_WORKFLOW:
        expected_variables["RELEASE_APP_CLIENT_ID"] = RELEASE_CLIENT_ID
        expected_keys["RELEASE_APP_PRIVATE_KEY"] = KEY
    else:
        assert not release_item_reads(apps)
    assert {row["args"][2]: row["args"][-1] for row in gh_calls(apps, "variable", "set")} == expected_variables
    assert {row["args"][2]: row["stdin"] for row in gh_calls(apps, "secret", "set")} == expected_keys
    assert_key_never_exposed(apps, result)


@pytest.mark.stateful
def test_configure_a_missing_release_key_does_not_block_auto_merge(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", BOTH_WORKFLOW)
    with_stored_document(apps, executable, AUTO_MERGE_KEY, AUTO_MERGE_ITEM)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert RELEASE_ITEM in result.stderr
    [secret] = gh_calls(apps, "secret", "set")
    assert secret["args"] == ["secret", "set", "AUTO_MERGE_APP_PRIVATE_KEY", "--repo", "furedea/alpha"]
    assert secret["stdin"] == AUTO_MERGE_KEY
    assert_key_never_exposed(apps, result)


@pytest.mark.stateful
def test_configure_attempts_both_apps_even_when_gh_fails_and_echoes_a_key(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", BOTH_WORKFLOW)
    with_stored_key(apps, executable)
    with_stored_document(apps, executable, AUTO_MERGE_KEY, AUTO_MERGE_ITEM)
    result = configure(run_cli, env={"FAIL_SECRET": "RELEASE_APP_PRIVATE_KEY"})
    assert result.returncode == 1
    assert_key_never_exposed(apps, result)
    assert "RELEASE_APP_PRIVATE_KEY" in result.stderr
    assert "Registered AUTO_MERGE_APP_PRIVATE_KEY" in result.stdout


@pytest.mark.stateful
def test_configure_warns_without_disclosing_binary_document_bytes(
    run_cli: CliRunner, apps: Path, executable: StubWriter
) -> None:
    with_workflow(apps, "alpha", AUTO_MERGE_WORKFLOW)
    with_stored_document(apps, executable, AUTO_MERGE_KEY, AUTO_MERGE_ITEM)
    (apps / f"{AUTO_MERGE_ITEM}.pem").write_bytes(b"\xff" + AUTO_MERGE_KEY.encode())
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "repo app register auto-merge" in result.stderr and "0xff" not in result.stderr
    assert not gh_calls(apps, "secret")
    assert_key_never_exposed(apps, result)
