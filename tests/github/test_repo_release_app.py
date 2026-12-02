"""Release App contracts; gh and op are isolated process fakes, and no real key or token is involved."""

import json
import subprocess
from pathlib import Path

import pytest
from tests.runtime import REPO_ROOT, CliRunner, StubWriter

SCRIPT = "github/repo.py"
RELEASE_CLIENT_ID = "Iv23li3IPOcxMB0DwJqh"
AGENT_CLIENT_ID = "Iv23liwy74tXOWHxYXo9"
RELEASE_ITEM = "Release app private key"
AGENT_ITEM = "Agent app private key"
PEM_LABEL = "RSA PRIVATE" + " KEY"
KEY = f"-----BEGIN {PEM_LABEL}-----\nFAKEKEYBODY0123456789\n-----END {PEM_LABEL}-----\n"
RELEASING_WORKFLOW = "jobs:\n  release:\n    secrets:\n      app_private_key: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}\n"
PLAIN_WORKFLOW = "jobs:\n  ci:\n    runs-on: ubuntu-latest\n"

FAKE_RUNTIME = """
import json, os, sys
from pathlib import Path
root = Path(os.environ["RELEASE_FIXTURE"])
args = sys.argv[1:]
tool_name = Path(sys.argv[0]).name
stdin = sys.stdin.read() if tool_name == "gh" and args[:2] == ["secret", "set"] else ""

def record():
    with (root / "calls.jsonl").open("a") as stream:
        stream.write(json.dumps({"tool": TOOL, "args": args, "stdin": stdin}) + "\\n")
"""

GH_STUB = (
    FAKE_RUNTIME
    + """
TOOL = "gh"
record()
if args[:2] == ["api", "user"]:
    print("furedea")
elif args[:2] == ["repo", "list"]:
    print(os.environ.get("GH_REPOSITORY_NAMES", ""))
elif args[0] == "api" and args[1].endswith("/contents/.github/workflows"):
    directory = root / "workflows" / args[1].split("/")[2]
    if not directory.is_dir():
        print("HTTP 404", file=sys.stderr)
        sys.exit(1)
    print("\\n".join(sorted(path.name for path in directory.iterdir())))
elif args[0] == "api" and "/contents/.github/workflows/" in args[1]:
    name = args[1].split("/")[2]
    print((root / "workflows" / name / args[1].rsplit("/", 1)[1]).read_text(), end="")
elif args[:3] == ["api", "user/installations", "--paginate"]:
    if os.environ.get("GH_INSTALLATIONS_FAILURE") == "1":
        print("HTTP 403", file=sys.stderr)
        sys.exit(1)
    path = root / "installations.jsonl"
    print(path.read_text() if path.exists() else "", end="")
elif args[0] == "api" and args[1].startswith("user/installations/") and args[1].endswith("/repositories"):
    print((root / "installed_repositories").read_text(), end="")
elif args[0] == "api" and args[1].startswith("user/installations/") and "-X" in args:
    if os.environ.get("GH_INSTALL_FAILURE") == "1":
        print("HTTP 403", file=sys.stderr)
        sys.exit(1)
elif args[0] == "api" and "--jq" in args and args[args.index("--jq") + 1] == ".id":
    if os.environ.get("GH_INSTALL_ID_FAILURE") == "1":
        print("HTTP 404", file=sys.stderr)
        sys.exit(1)
    print(4242)
elif args[:2] == ["variable", "set"]:
    pass
elif args[:2] == ["secret", "set"]:
    repository = args[args.index("--repo") + 1]
    if repository.split("/")[-1] in os.environ.get("GH_SECRET_FAILURES", "").split():
        print("HTTP 403", file=sys.stderr)
        sys.exit(1)
elif args[0] == "api" and ".visibility" in args:
    print("private")
elif args[0] == "api" and args[1].endswith("/rulesets") and "--jq" in args:
    print("")
elif args[0] == "api" and "-X" in args:
    pass
else:
    sys.exit("unexpected gh arguments: " + repr(args))
"""
)

OP_STUB = (
    FAKE_RUNTIME
    + """
TOOL = "op"
record()
if args[0] == "whoami":
    sys.exit(0 if os.environ.get("OP_SIGNED_IN") == "1" else 1)
elif args[:3] == ["item", "get", "Release app private key"]:
    item = root / "release_item.json"
    if not item.exists():
        sys.exit(1)
    print(item.read_text())
else:
    sys.exit("unexpected op arguments: " + repr(args))
"""
)


@pytest.fixture
def release(tmp_path: Path, executable: StubWriter, monkeypatch: pytest.MonkeyPatch) -> Path:
    """Fake gh; op is installed per test, and PATH holds only the fakes."""
    monkeypatch.setenv("RELEASE_FIXTURE", str(tmp_path))
    monkeypatch.setenv("PATH", str(tmp_path / "bin"))
    monkeypatch.setenv("GH_REPOSITORY_NAMES", "alpha\nbeta\ngamma\nobsidian")
    executable("gh", GH_STUB)
    return tmp_path


def with_workflow(root: Path, repository: str, content: str, name: str = "release.yml") -> None:
    directory = root / "workflows" / repository
    directory.mkdir(parents=True, exist_ok=True)
    (directory / name).write_text(content)


def with_stored_key(root: Path, executable: StubWriter, fields: list[dict] | None = None) -> None:
    executable("op", OP_STUB)
    fields = (
        fields if fields is not None else [{"id": "private_key", "label": "key", "type": "CONCEALED", "value": KEY}]
    )
    (root / "release_item.json").write_text(json.dumps({"title": RELEASE_ITEM, "fields": fields}))


def with_installations(root: Path, *installations: dict, repositories: tuple[str, ...] = ()) -> None:
    (root / "installations.jsonl").write_text("".join(json.dumps(entry) + "\n" for entry in installations))
    (root / "installed_repositories").write_text("".join(name + "\n" for name in repositories))


def release_installation(selection: str = "selected", identifier: int = 9) -> dict:
    return {
        "id": identifier,
        "client_id": RELEASE_CLIENT_ID,
        "app_slug": "furedea-release",
        "repository_selection": selection,
    }


def calls(root: Path, tool: str | None = None) -> list[dict]:
    path = root / "calls.jsonl"
    rows = [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []
    return [row for row in rows if tool is None or row["tool"] == tool]


def gh_calls(root: Path, *prefix: str) -> list[dict]:
    return [row for row in calls(root, "gh") if row["args"][: len(prefix)] == list(prefix)]


def installation_puts(root: Path) -> list[list[str]]:
    rows = gh_calls(root, "api")
    return [row["args"] for row in rows if row["args"][1].startswith("user/installations") and "PUT" in row["args"]]


def release_item_reads(root: Path) -> list[list[str]]:
    return [row["args"] for row in calls(root, "op") if row["args"][:3] == ["item", "get", RELEASE_ITEM]]


def configure(
    run_cli: CliRunner, repository: str = "furedea/alpha", env: dict[str, str] | None = None
) -> subprocess.CompletedProcess[str]:
    return run_cli(SCRIPT, "configure", repository, env={"OP_SIGNED_IN": "1", **(env or {})})


def register(run_cli: CliRunner, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return run_cli(SCRIPT, "release-app", "register", env={"OP_SIGNED_IN": "1", **(env or {})})


def assert_key_never_exposed(root: Path, result: subprocess.CompletedProcess[str]) -> None:
    body = KEY.splitlines()[1]
    assert not any(body in " ".join(row["args"]) for row in calls(root))
    assert body not in result.stdout + result.stderr


def test_configure_registers_the_client_id_and_the_key_on_a_releasing_repository(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    with_installations(release, release_installation("all"))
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


def test_configure_skips_a_repository_without_workflows_and_never_touches_1password(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    executable("op", OP_STUB)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "Skipped release App setup" in result.stdout
    assert not release_item_reads(release)
    assert not gh_calls(release, "secret")


def test_configure_reads_every_workflow_file_before_deciding(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", PLAIN_WORKFLOW, "ci.yml")
    with_workflow(release, "alpha", RELEASING_WORKFLOW, "release.yml")
    with_stored_key(release, executable)
    with_installations(release, release_installation("all"))
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert len(gh_calls(release, "secret", "set")) == 1


def test_configure_reads_only_the_release_apps_item_never_the_agent_apps(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    with_installations(release, release_installation("all"))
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
    with_installations(release, release_installation("all"))
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert gh_calls(release, "secret", "set")[0]["stdin"] == KEY


def test_configure_warns_without_registering_a_secret_when_the_item_holds_no_private_key(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable, [{"id": "notes", "label": "notes", "type": "STRING", "value": "no key here"}])
    with_installations(release, release_installation("all"))
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "repo release-app register" in result.stderr
    assert "no key here" not in result.stdout + result.stderr
    assert gh_calls(release, "variable", "set") and not gh_calls(release, "secret", "set")


def test_configure_warns_when_the_item_does_not_exist(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    executable("op", OP_STUB)
    with_installations(release, release_installation("all"))
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "no release App private key" in result.stderr
    assert not gh_calls(release, "secret", "set")


def test_configure_warns_when_1password_is_not_installed(run_cli: CliRunner, release: Path) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_installations(release, release_installation("all"))
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "no release App private key" in result.stderr
    assert not gh_calls(release, "secret", "set")


def test_configure_requires_signing_in_when_1password_is_installed_but_signed_out(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli, env={"OP_SIGNED_IN": "0"})
    assert result.returncode == 1
    assert "op signin" in result.stderr
    assert not gh_calls(release, "secret", "set")


def test_a_failed_secret_registration_never_prints_the_key(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli, env={"GH_SECRET_FAILURES": "alpha"})
    assert result.returncode != 0
    assert_key_never_exposed(release, result)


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


def test_configure_prints_the_install_step_when_the_app_is_not_installed(
    run_cli: CliRunner, release: Path, executable: StubWriter
) -> None:
    with_workflow(release, "alpha", RELEASING_WORKFLOW)
    with_stored_key(release, executable)
    result = configure(run_cli)
    assert result.returncode == 0, result.stderr
    assert "furedea-release is not installed" in result.stderr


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
def test_release_app_requires_exactly_the_register_argument(
    run_cli: CliRunner, release: Path, arguments: tuple[str, ...]
) -> None:
    result = run_cli(SCRIPT, "release-app", *arguments)
    assert result.returncode == 1
    assert "repo release-app register" in result.stderr
    assert not calls(release)


def test_usage_lists_the_release_app_command(run_cli: CliRunner, release: Path) -> None:
    result = run_cli(SCRIPT)
    assert "release-app" in result.stderr
    assert not calls(release)
