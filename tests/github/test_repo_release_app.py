"""Release App contracts for repo configure and repo release-app; gh and op are isolated process fakes."""

from pathlib import Path

import pytest
from tests.github.release_support import (
    AGENT_CLIENT_ID,
    AGENT_ITEM,
    KEY,
    MENTIONING_WORKFLOW,
    OP_STUB,
    PLAIN_WORKFLOW,
    RELEASE_CLIENT_ID,
    RELEASE_ITEM,
    RELEASING_WORKFLOW,
    SCRIPT,
    assert_key_never_exposed,
    calls,
    configure,
    gh_calls,
    register,
    release_document_reads,
    release_item_reads,
    with_stored_document,
    with_stored_key,
    with_workflow,
)
from tests.runtime import REPO_ROOT, CliRunner, StubWriter


@pytest.mark.stateful
def test_configure_registers_the_client_id_and_the_key_on_a_releasing_repository(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    [variable] = gh_calls(release, "variable", "set")
    assert variable["args"] == [
        "variable",
        "set",
        "RELEASE_APP_CLIENT_ID",
        "--repo",
        "furedea/alpha",
        "--body",
        RELEASE_CLIENT_ID,
    ]
    [secret] = gh_calls(release, "secret", "set")
    assert secret["args"] == ["secret", "set", "RELEASE_APP_PRIVATE_KEY", "--repo", "furedea/alpha"]
    assert secret["stdin"] == KEY
    assert_key_never_exposed(release, result)


@pytest.mark.stateful
def test_configure_skips_a_repository_whose_workflows_do_not_reference_the_secret(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", PLAIN_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "Skipped release App setup on furedea/alpha" in result.stdout
    assert not gh_calls(release, "variable") and not gh_calls(release, "secret")
    assert not release_item_reads(release)
    assert "Created ruleset on furedea/alpha" in result.stdout


@pytest.mark.stateful
def test_configure_skips_a_repository_that_only_mentions_the_secret_name(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", MENTIONING_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "Skipped release App setup on furedea/alpha" in result.stdout
    assert not release_item_reads(release)
    assert not gh_calls(release, "secret")


@pytest.mark.parametrize(
    "expression", ["${{ secrets.RELEASE_APP_PRIVATE_KEY }}", "${{ secrets['RELEASE_APP_PRIVATE_KEY'] }}"]
)
@pytest.mark.stateful
def test_configure_recognizes_every_form_of_secret_expression(
    run_cli: CliRunner, release: Path, executable: StubWriter, expression: str
) -> None:
    with_workflow(release, "alpha", f"jobs:\n  release:\n    secrets:\n      app: {expression}\n")
    with_stored_key(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert len(gh_calls(release, "secret", "set")) == 1


@pytest.mark.stateful
def test_configure_reads_a_workflow_whose_file_name_has_a_space(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW, "publish release.yml")
    with_stored_key(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert len(gh_calls(release, "secret", "set")) == 1


@pytest.mark.stateful
def test_configure_skips_a_repository_without_workflows_and_never_touches_1password(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    executable("op", OP_STUB)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "Skipped release App setup" in result.stdout
    assert not release_item_reads(release)
    assert not gh_calls(release, "secret")


@pytest.mark.stateful
def test_configure_reads_every_workflow_file_before_deciding(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", PLAIN_WORKFLOW, "ci.yml")
    with_workflow(release, "alpha", RELEASING_WORKFLOW, "release.yml")
    with_stored_key(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert len(gh_calls(release, "secret", "set")) == 1


@pytest.mark.stateful
def test_configure_reads_only_the_release_apps_item_never_the_agent_apps(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert release_item_reads(release) == [["item", "get", RELEASE_ITEM, "--format", "json", "--reveal"]]
    every_argument = " ".join(" ".join(row["args"]) for row in calls(release))
    assert AGENT_ITEM not in every_argument and AGENT_CLIENT_ID not in every_argument
    assert "github_app.pem" not in every_argument


def test_sources_name_neither_the_agent_apps_item_nor_its_client_id_nor_its_key_file() -> None:
    source = (REPO_ROOT / "github/release_app.py").read_text()
    assert RELEASE_CLIENT_ID in source and RELEASE_ITEM in source
    for forbidden in (AGENT_ITEM, AGENT_CLIENT_ID, "github_app", ".ssh", "furedea-agent"):
        assert forbidden not in source


@pytest.mark.stateful
def test_the_key_is_found_by_content_whatever_the_field_is_called(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    fields = [
        {"id": "username", "label": "username", "type": "STRING", "value": "furedea-release"},
        {"id": "notes", "label": "notes", "type": "STRING", "value": "App ID 123"},
        {"id": "pem", "label": "private key", "type": "CONCEALED", "value": KEY.rstrip("\n")},
    ]
    with_stored_key(release, executable, fields)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert gh_calls(release, "secret", "set")[0]["stdin"] == KEY


@pytest.mark.stateful
def test_configure_warns_without_registering_a_secret_when_the_item_holds_no_private_key(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable, [{"id": "notes", "label": "notes", "type": "STRING", "value": "no key here"}])
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "holds no readable PEM private key" in result.stderr
    assert "repo release-app register" in result.stderr
    assert "no key here" not in result.stdout + result.stderr
    assert gh_calls(release, "variable", "set") and not gh_calls(release, "secret", "set")


@pytest.mark.stateful
def test_configure_warns_that_the_item_was_not_found_when_it_does_not_exist(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    executable("op", OP_STUB)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert (
        "not found or could not be read" in result.stderr and "holds no readable PEM private key" not in result.stderr
    )
    assert not gh_calls(release, "secret", "set")


@pytest.mark.stateful
def test_configure_warns_when_1password_is_not_installed(run_cli: CliRunner, release: Path) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "1Password (op) is not installed" in result.stderr
    assert not gh_calls(release, "secret", "set")


@pytest.mark.stateful
def test_configure_requires_signing_in_when_1password_is_installed_but_signed_out(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli, env={"OP_SIGNED_IN": "0"})
    assert result.returncode == 1
    assert "op signin" in result.stderr
    assert not gh_calls(release, "secret", "set")


@pytest.mark.stateful
def test_the_key_stored_as_a_1password_document_is_registered(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_document(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert release_document_reads(release) == [["document", "get", RELEASE_ITEM]]
    [secret] = gh_calls(release, "secret", "set")
    assert secret["args"] == ["secret", "set", "RELEASE_APP_PRIVATE_KEY", "--repo", "furedea/alpha"]
    assert secret["stdin"] == KEY
    assert_key_never_exposed(release, result)


@pytest.mark.stateful
def test_a_document_without_a_pem_key_is_reported_without_printing_its_content(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_document(release, executable, "just some notes\n")
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "holds no readable PEM private key" in result.stderr
    assert "just some notes" not in result.stdout + result.stderr
    assert not gh_calls(release, "secret", "set")


@pytest.mark.stateful
def test_a_field_key_is_read_without_downloading_a_document(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert not release_document_reads(release)


@pytest.mark.stateful
def test_configure_neither_calls_the_installation_endpoints_nor_prints_an_installation_step(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert not [row for row in gh_calls(release, "api") if "installations" in row["args"][1]]
    assert "install" not in (result.stdout + result.stderr).lower()


@pytest.mark.stateful
def test_the_skip_message_says_to_merge_the_workflow_first(run_cli: CliRunner, release: Path) -> None:
    with_workflow(release, "alpha", PLAIN_WORKFLOW)
    result = configure(run_cli)
    assert "merge the workflow that reads it into the default branch first" in result.stdout


@pytest.mark.stateful
def test_a_failed_secret_registration_never_prints_the_key(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli, env={"GH_SECRET_FAILURES": "alpha"})
    assert result.returncode != 0
    assert "Enabled immutable releases on furedea/alpha" in result.stdout
    assert_key_never_exposed(release, result)


@pytest.mark.stateful
def test_register_reaches_only_releasing_target_repositories(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_workflow(release, "beta", PLAIN_WORKFLOW)
    with_workflow(release, "obsidian", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = register(run_cli)
    assert result.returncode == 0, result.stderr
    assert [row["args"][-1] for row in gh_calls(release, "secret", "set")] == ["furedea/alpha"]
    assert gh_calls(release, "secret", "set")[0]["stdin"] == KEY
    assert "[summary release-app] registered=1 skipped=2 failed=0" in result.stdout
    assert not gh_calls(release, "variable")
    assert_key_never_exposed(release, result)


@pytest.mark.stateful
def test_register_continues_past_failures_and_reports_counts(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    for name in ("alpha", "beta"):
        with_workflow(release, name, RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = register(run_cli, env={"GH_SECRET_FAILURES": "alpha"})
    assert result.returncode == 1
    assert "Failed to register RELEASE_APP_PRIVATE_KEY on furedea/alpha" in result.stderr
    assert "registered=1 skipped=1 failed=1" in result.stdout
    assert_key_never_exposed(release, result)


@pytest.mark.stateful
def test_register_reads_a_key_stored_as_a_document(run_cli: CliRunner, release: Path, executable: StubWriter) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_document(release, executable)
    result = register(run_cli)
    assert result.returncode == 0, result.stderr
    assert gh_calls(release, "secret", "set")[0]["stdin"] == KEY
    assert_key_never_exposed(release, result)


@pytest.mark.stateful
def test_register_registers_nothing_without_a_stored_key(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    executable("op", OP_STUB)
    result = register(run_cli)
    assert result.returncode == 1
    assert "Release app private key" in result.stderr
    assert not gh_calls(release, "secret")


@pytest.mark.parametrize("arguments", [(), ("rotate",), ("register", "extra")])
@pytest.mark.stateful
def test_release_app_requires_exactly_the_register_argument(
    run_cli: CliRunner, release: Path, arguments: tuple[str, ...]
) -> None:
    result = run_cli(SCRIPT, "release-app", *arguments)
    assert result.returncode == 1
    assert "repo release-app register" in result.stderr
    assert not calls(release)


@pytest.mark.parametrize("command", ["configure", "release-app"])
@pytest.mark.stateful
def test_usage_says_that_the_workflow_must_be_merged_first(run_cli: CliRunner, release: Path, command: str) -> None:
    result = run_cli(SCRIPT, command)
    assert "default-branch" in result.stderr and "merge" in result.stderr
    assert "installed on all of the owner's repositories" in result.stderr
    assert not calls(release)


@pytest.mark.stateful
def test_usage_lists_the_release_app_command(run_cli: CliRunner, release: Path) -> None:
    result = run_cli(SCRIPT)
    assert "release-app" in result.stderr
    assert not calls(release)
