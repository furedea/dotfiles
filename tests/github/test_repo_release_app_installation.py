"""Release App installation contracts for repo configure; gh is an isolated process fake."""

from pathlib import Path

import pytest
from tests.github.release_support import (
    AGENT_CLIENT_ID,
    RELEASING_WORKFLOW,
    configure,
    installation_puts,
    release_installation,
    with_installations,
    with_stored_key,
    with_workflow,
)
from tests.runtime import CliRunner, StubWriter


def test_configure_leaves_an_installation_for_all_repositories_untouched(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    with_installations(release, release_installation("all"))
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "furedea-release is installed on furedea/alpha" in result.stdout
    assert not installation_puts(release)


def test_configure_leaves_an_installation_that_already_covers_the_repository_untouched(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    with_installations(release, release_installation(), repositories=("furedea/alpha", "furedea/beta"))
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert not installation_puts(release)


def test_configure_adds_the_repository_to_an_installation_for_selected_repositories(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    with_installations(release, release_installation(identifier=9), repositories=("furedea/beta",))
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert installation_puts(release) == [["api", "user/installations/9/repositories/4242", "-X", "PUT"]]
    assert "Installed furedea-release on furedea/alpha" in result.stdout


def test_configure_ignores_the_agent_apps_installation(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    agent = {"id": 7, "client_id": AGENT_CLIENT_ID, "app_slug": "furedea-agent", "repository_selection": "selected"}
    with_installations(release, agent)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "https://github.com/apps/furedea-release/installations/new" in result.stderr
    assert not installation_puts(release)


def test_configure_prints_the_manual_step_when_the_installation_cannot_be_changed(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    with_installations(release, release_installation(identifier=9))
    result = configure(run_cli, env={"GH_INSTALL_FAILURE": "1"})
    assert result.returncode == 0, result.stderr
    assert "add furedea/alpha at https://github.com/settings/installations/9" in result.stderr
    assert "Enabled immutable releases on furedea/alpha" in result.stdout


@pytest.mark.parametrize("failing", ["GH_INSTALLATIONS_FAILURE", "GH_INSTALL_ID_FAILURE"])
def test_configure_only_warns_and_finishes_when_the_installation_cannot_be_inspected(
    run_cli: CliRunner, release: Path, executable: StubWriter, failing: str
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    with_installations(release, release_installation(identifier=9))
    result = configure(run_cli, env={failing: "1"})
    assert result.returncode == 0, result.stderr
    assert "could not install furedea-release on furedea/alpha" in result.stderr
    assert "add furedea/alpha at https://github.com/settings/installations" in result.stderr
    assert "Enabled immutable releases on furedea/alpha" in result.stdout


def test_configure_finds_the_installation_when_the_response_has_no_client_id(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    entry = {key: value for key, value in release_installation("all").items() if key != "client_id"}
    with_installations(release, entry)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "furedea-release is installed on furedea/alpha" in result.stdout


def test_configure_rejects_an_installation_with_the_slug_but_another_client_id(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    with_installations(release, release_installation("all") | {"client_id": AGENT_CLIENT_ID})
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "furedea-release is not installed" in result.stderr


def test_configure_uses_the_installation_on_the_repository_owners_account(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    personal = release_installation(identifier=9, account="furedea")
    organization = release_installation(identifier=11, account="lab")
    with_installations(release, personal, organization, repositories=())
    result = configure(run_cli, repository="lab/alpha")
    assert result.returncode == 0, result.stderr
    assert installation_puts(release) == [["api", "user/installations/11/repositories/4242", "-X", "PUT"]]


def test_configure_prints_the_install_step_when_the_app_is_not_installed(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "furedea-release is not installed" in result.stderr


def test_configure_only_warns_when_the_installation_response_is_malformed(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    (release / "installations.jsonl").write_text("not json\n")
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "could not install furedea-release on furedea/alpha" in result.stderr
    assert "Enabled immutable releases on furedea/alpha" in result.stdout
