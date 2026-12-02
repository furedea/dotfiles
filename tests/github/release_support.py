"""Fakes and helpers shared by the release App tests; no real key or token is involved."""

import json
import subprocess
from pathlib import Path

from tests.runtime import CliRunner, StubWriter

SCRIPT = "github/repo.py"
RELEASE_CLIENT_ID = "Iv23li3IPOcxMB0DwJqh"
AGENT_CLIENT_ID = "Iv23liwy74tXOWHxYXo9"
RELEASE_ITEM = "Release app private key"
AGENT_ITEM = "Agent app private key"
PEM_LABEL = "RSA PRIVATE" + " KEY"
KEY = f"-----BEGIN {PEM_LABEL}-----\nFAKEKEYBODY0123456789\n-----END {PEM_LABEL}-----\n"
RELEASING_WORKFLOW = "jobs:\n  release:\n    secrets:\n      app_private_key: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}\n"
MENTIONING_WORKFLOW = (
    "# store RELEASE_APP_PRIVATE_KEY in Actions secrets: secrets.RELEASE_APP_PRIVATE_KEY\n"
    "jobs:\n  ci:\n    env:\n      NOTE: RELEASE_APP_PRIVATE_KEY is not used here\n"
)
PLAIN_WORKFLOW = "jobs:\n  ci:\n    runs-on: ubuntu-latest\n"

FAKE_RUNTIME = """
import json, os, sys
from pathlib import Path
from urllib.parse import unquote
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
    print((root / "workflows" / name / unquote(args[1].rsplit("/", 1)[1])).read_text(), end="")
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


def release_installation(selection: str = "selected", identifier: int = 9, account: str = "furedea") -> dict:
    return {
        "id": identifier,
        "client_id": RELEASE_CLIENT_ID,
        "app_slug": "furedea-release",
        "account": {"login": account},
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
