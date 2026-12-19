"""Fakes and helpers shared by the CI App tests; no real key or token is involved."""

import json
import subprocess
from pathlib import Path

from tests.runtime import CliRunner, StubWriter

SCRIPT = "github/repo.py"
RELEASE_CLIENT_ID = "Iv23li3IPOcxMB0DwJqh"
AUTO_MERGE_CLIENT_ID = "Iv23liCOUI4dQ1BsJ29D"
AGENT_CLIENT_ID = "Iv23liwy74tXOWHxYXo9"
RELEASE_ITEM = "Release app private key"
AUTO_MERGE_ITEM = "Auto merge app private key"
AGENT_ITEM = "Agent app private key"
PEM_LABEL = "RSA PRIVATE" + " KEY"
KEY = f"-----BEGIN {PEM_LABEL}-----\nFAKEKEYBODY0123456789\n-----END {PEM_LABEL}-----\n"
AUTO_MERGE_KEY = KEY.replace("FAKEKEYBODY0123456789", "AUTOFAKEKEYBODY12345")
AUTO_MERGE_WORKFLOW = "jobs:\n  merge:\n    secrets:\n      key: ${{ secrets['AUTO_MERGE_APP_PRIVATE_KEY'] }}\n"
RELEASING_WORKFLOW = "jobs:\n  release:\n    secrets:\n      app_private_key: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}\n"
BOTH_WORKFLOW = RELEASING_WORKFLOW + AUTO_MERGE_WORKFLOW.removeprefix("jobs:\n")
MENTIONING_WORKFLOW = (
    "# store RELEASE_APP_PRIVATE_KEY in Actions secrets: secrets.RELEASE_APP_PRIVATE_KEY\n"
    "jobs:\n  ci:\n    env:\n      NOTE: RELEASE_APP_PRIVATE_KEY is not used here\n"
)
PLAIN_WORKFLOW = "jobs:\n  ci:\n    runs-on: ubuntu-latest\n"

FAKE_RUNTIME = """
import json, os, sys
from pathlib import Path
from urllib.parse import unquote
root = Path(os.environ["APP_FIXTURE"])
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
elif args[0] == "api" and args[1].startswith("user/repos?"):
    assert "affiliation=owner" in args[1] and "--paginate" in args and "--slurp" in args
    active = [{"full_name": "furedea/" + name, "archived": False, "fork": False}
              for name in os.environ["GH_REPOSITORY_NAMES"].splitlines()]
    print(json.dumps([active[:2], active[2:] + [
        {"full_name": "furedea/fork", "archived": False, "fork": True},
        {"full_name": "furedea/archive", "archived": True, "fork": False},
    ]]))
elif args[0] == "api" and args[1].endswith("/contents/.github/workflows"):
    directory = root / "workflows" / args[1].split("/")[2]
    if not directory.is_dir():
        print("HTTP 404", file=sys.stderr)
        sys.exit(1)
    entries = [{"name": path.name, "type": "file" if path.is_file() else "dir"} for path in directory.iterdir()]
    print(json.dumps(entries))
elif args[0] == "api" and "/contents/.github/workflows/" in args[1]:
    name = args[1].split("/")[2]
    if os.environ.get("GH_WORKFLOW_FAILURE") == name:
        sys.exit("HTTP 403")
    sys.stdout.buffer.write((root / "workflows" / name / unquote(args[1].rsplit("/", 1)[1])).read_bytes())
elif args[:2] == ["variable", "set"]:
    pass
elif args[:2] == ["secret", "set"]:
    repository = args[args.index("--repo") + 1]
    failures = os.environ.get("GH_SECRET_FAILURES", "").split()
    if repository.split("/")[-1] in failures or args[2] == os.environ.get("FAIL_SECRET"):
        print(stdin)
        print(stdin, file=sys.stderr)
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
elif args[:2] == ["item", "get"]:
    item = root / (args[2] + ".json")
    if not item.exists():
        sys.exit(1)
    print(item.read_text())
elif args[:2] == ["document", "get"]:
    document = root / (args[2] + ".pem")
    if not document.exists():
        sys.exit(1)
    sys.stdout.buffer.write(document.read_bytes())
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
    (root / f"{RELEASE_ITEM}.json").write_text(json.dumps({"title": RELEASE_ITEM, "fields": fields}))


def with_stored_document(root: Path, executable: StubWriter, content: str = KEY, title: str = RELEASE_ITEM) -> None:
    """Store the key as a 1Password Document: the item has the DOCUMENT category and no field values."""
    executable("op", OP_STUB)
    (root / f"{title}.json").write_text(json.dumps({"title": title, "category": "DOCUMENT", "fields": []}))
    (root / f"{title}.pem").write_text(content)


def calls(root: Path, tool: str | None = None) -> list[dict]:
    path = root / "calls.jsonl"
    rows = [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []
    return [row for row in rows if tool is None or row["tool"] == tool]


def gh_calls(root: Path, *prefix: str) -> list[dict]:
    return [row for row in calls(root, "gh") if row["args"][: len(prefix)] == list(prefix)]


def release_item_reads(root: Path) -> list[list[str]]:
    return [row["args"] for row in calls(root, "op") if row["args"][:3] == ["item", "get", RELEASE_ITEM]]


def release_document_reads(root: Path) -> list[list[str]]:
    return [row["args"] for row in calls(root, "op") if row["args"][:3] == ["document", "get", RELEASE_ITEM]]


def configure(
    run_cli: CliRunner, repository: str = "furedea/alpha", env: dict[str, str] | None = None
) -> subprocess.CompletedProcess[str]:
    return run_cli(SCRIPT, "configure", repository, env={"OP_SIGNED_IN": "1", **(env or {})})


def register(run_cli: CliRunner, *kinds: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return run_cli(SCRIPT, "app", "register", *kinds, env={"OP_SIGNED_IN": "1", **(env or {})})


def assert_key_never_exposed(root: Path, result: subprocess.CompletedProcess[str]) -> None:
    arguments = " ".join(" ".join(row["args"]) for row in calls(root))
    assert AGENT_ITEM not in arguments and AGENT_CLIENT_ID not in arguments
    for key in (KEY, AUTO_MERGE_KEY):
        body = key.splitlines()[1]
        assert body not in arguments
        assert body not in result.stdout + result.stderr
