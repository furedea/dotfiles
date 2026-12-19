"""Register the two CI Apps on repositories whose default-branch workflows use them."""

import json
import re
import subprocess
import sys
from dataclasses import dataclass
from urllib.parse import quote

review_token = sys.modules["review_token"]  # repo.py loads it first under -I

DOCUMENT_CATEGORY = "DOCUMENT"
OWNED_REPOSITORIES_ENDPOINT = "user/repos?affiliation=owner&per_page=100"
WORKFLOWS_DIRECTORY = ".github/workflows"
WORKFLOW_SUFFIXES = (".yml", ".yaml")
WORKFLOWS_NOT_FOUND = "HTTP 404"
QUOTED_OR_COMMENT = re.compile(r"""(?<!\w)(?:"(?:[^"\\]|\\.)*"|'(?:[^']|'')*')|(?P<comment>(?<!\S)#)""")
SECRET_REFERENCE = re.compile(r"""(?<![\w.-])(?ai:secrets)(?:\.([\w-]+)|\[\s*(['"])([\w-]+)\2\s*\])""")
PEM_PRIVATE_KEY = re.compile(
    r"-----BEGIN ((?:RSA )?PRIVATE KEY)-----\r?\n(?:[A-Za-z0-9+/]+={0,2}\r?\n)+-----END \1-----"
)


@dataclass(frozen=True, slots=True)
class App:
    """Public identifiers and entry names only. Private key values never belong on the App."""

    kind: str
    client_id: str
    client_id_variable: str
    key_entry: str
    item_title: str


RELEASE = App(
    kind="release",
    client_id="Iv23li3IPOcxMB0DwJqh",
    client_id_variable="RELEASE_APP_CLIENT_ID",
    key_entry="RELEASE_APP_PRIVATE_KEY",
    item_title="Release app private key",
)
AUTO_MERGE = App(
    kind="auto-merge",
    client_id="Iv23liCOUI4dQ1BsJ29D",
    client_id_variable="AUTO_MERGE_APP_CLIENT_ID",
    key_entry="AUTO_MERGE_APP_PRIVATE_KEY",
    item_title="Auto merge app private key",
)
APPS = {app.kind: app for app in (RELEASE, AUTO_MERGE)}


class WorkflowReadError(ValueError):
    """The repository's workflows could not be checked for App references."""


def workflow_files(repository: str) -> list[str]:
    """List workflow files on the default branch, treating a missing directory as empty."""
    listing = subprocess.run(
        ["gh", "api", f"repos/{repository}/contents/{WORKFLOWS_DIRECTORY}"],
        capture_output=True,
        text=True,
        check=False,
    )
    if listing.returncode != 0:
        if WORKFLOWS_NOT_FOUND in listing.stderr:
            return []
        raise subprocess.CalledProcessError(listing.returncode, listing.args, stderr=listing.stderr)
    return [
        entry["name"]
        for entry in json.loads(listing.stdout)
        if entry["type"] == "file" and entry["name"].endswith(WORKFLOW_SUFFIXES)
    ]


def workflow_secrets(repository: str) -> set[str]:
    """Collect references in a single pass for both Apps, rejecting incomplete scans."""
    secrets: set[str] = set()
    try:
        for name in workflow_files(repository):
            workflow = review_token.output("gh", "api", *raw_content(repository, name))
            secrets.update(referenced_secrets(workflow))
    except (subprocess.CalledProcessError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise WorkflowReadError(f"Failed to read workflows on {repository}") from error
    return secrets


def referenced_secrets(workflow: str) -> set[str]:
    """Read dot and bracket secrets references before any trailing comment."""
    code = (without_comment(line) for line in workflow.splitlines())
    return {
        (dot or bracket).upper()
        for line in code
        for dot, _, bracket in SECRET_REFERENCE.findall(line)
        if (dot or bracket).isascii()
    }


def without_comment(line: str) -> str:
    """Skip over quoted text when finding a comment, preserving expressions inside quotes."""
    for match in QUOTED_OR_COMMENT.finditer(line):
        if match["comment"]:
            return line[: match.start()]
    return line


def raw_content(repository: str, workflow: str) -> list[str]:
    """Name the `gh api` arguments that read one workflow file as text."""
    endpoint = f"repos/{repository}/contents/{WORKFLOWS_DIRECTORY}/{quote(workflow)}"
    return [endpoint, "-H", "Accept: application/vnd.github.raw+json"]


class KeyUnavailableError(ValueError):
    """A CI App's private key cannot be read; the message names which of the possible causes applies."""


def stored_key(app: App) -> str:
    """Read the PEM key from the App's 1Password item, as a field or as a Document.

    Raises KeyUnavailableError when 1Password is absent, the item is missing, or it holds no PEM key. A key
    attached as a file to a non-Document item is not read: `op document get` serves Documents only.
    """
    item = read_key_item(app)
    fields = item.get("fields")
    if not isinstance(fields, list):
        fields = []
    candidates = [field.get("value") for field in fields if isinstance(field, dict)]
    if item.get("category") == DOCUMENT_CATEGORY:
        candidates.append(read_secret(["op", "document", "get", app.item_title]))
    for value in candidates:
        if isinstance(value, str) and PEM_PRIVATE_KEY.fullmatch(value.strip()):
            return value.strip() + "\n"
    raise KeyUnavailableError(
        f"cannot read the {app.kind} App private key: item {app.item_title!r} holds no readable PEM private key, "
        "as a field or as a Document"
    )


def read_key_item(app: App) -> dict:
    """Fetch the App's 1Password item as parsed JSON, or raise with the cause."""
    if not review_token.uses_one_password():
        raise KeyUnavailableError(f"cannot read the {app.kind} App private key: 1Password (op) is not installed")
    raw_item = read_secret(["op", "item", "get", app.item_title, "--format", "json", "--reveal"])
    item = parse_item(raw_item) if raw_item else {}
    if item.get("title") != app.item_title:
        raise KeyUnavailableError(
            f"cannot read the {app.kind} App private key: item {app.item_title!r} was not found or could not be read"
        )
    return item


def read_secret(arguments: list[str]) -> str | None:
    """Treat binary 1Password output as unreadable without reporting bytes from a decode error."""
    try:
        return review_token.read_secret_output(arguments)
    except UnicodeDecodeError:
        return None


def parse_item(raw_item: str) -> dict:
    """Parse `op item get --format json` output; anything else counts as an item without fields."""
    try:
        item = json.loads(raw_item)
    except ValueError:
        return {}
    return item if isinstance(item, dict) else {}


def set_client_id(repository: str, app: App) -> None:
    """Store the public identifier even when the private key is not available yet."""
    command = ["gh", "variable", "set", app.client_id_variable, "--repo", repository, "--body", app.client_id]
    subprocess.run(command, stdout=subprocess.DEVNULL, check=True)


def set_key(repository: str, app: App, key: str) -> None:
    """Register the private key as the repository's Actions secret, passing it on stdin only."""
    subprocess.run(
        ["gh", "secret", "set", app.key_entry, "--repo", repository],
        input=key,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        text=True,
        check=True,
    )


def configure(repository: str) -> None:
    """Set up only the Apps whose secret is used on the default branch."""
    secrets = workflow_secrets(repository)
    failed: list[str] = []
    for app in APPS.values():
        if app.key_entry not in secrets:
            print(
                f"Skipped {app.kind} App setup on {repository}: no workflow on the default branch references "
                f"{app.key_entry}; merge the workflow that reads it into the default branch first, then rerun"
            )
            continue
        entry = app.client_id_variable
        try:
            set_client_id(repository, app)
            print(f"Registered {app.client_id_variable} on {repository}")
            entry = app.key_entry
            register_stored_key(repository, app)
        except subprocess.CalledProcessError:
            failed.append(entry)
    if failed:
        raise ValueError(f"Failed to configure {', '.join(failed)} on {repository}")


def register_stored_key(repository: str, app: App) -> None:
    """Let setup finish when the key is missing so the owner can register it separately."""
    try:
        key = stored_key(app)
    except KeyUnavailableError as error:
        print(
            f"warning: {error}; run `repo app register {app.kind}` after storing the key for {app.key_entry}",
            file=sys.stderr,
        )
        return
    set_key(repository, app, key)
    print(f"Registered {app.key_entry} on {repository}")


def owned_repositories() -> list[str]:
    """List active owned sources across all pages, independently of review-token exclusions."""
    pages = json.loads(review_token.output("gh", "api", OWNED_REPOSITORIES_ENDPOINT, "--paginate", "--slurp"))
    return [repo["full_name"] for page in pages for repo in page if not repo["archived"] and not repo["fork"]]


def register_on(repository: str, app: App, keys: dict[App, str | None]) -> str:
    """Read each needed key once and report failures without blocking other registrations."""
    if app not in keys:
        try:
            keys[app] = stored_key(app)
        except KeyUnavailableError as error:
            print(f"repo app: {error}", file=sys.stderr)
            keys[app] = None
    key = keys[app]
    if key is None:
        return "failed"
    try:
        set_key(repository, app, key)
    except subprocess.CalledProcessError:
        print(f"Failed to register {app.key_entry} on {repository}", file=sys.stderr)
        return "failed"
    return "registered"


def register_repository(repository: str, apps: list[App], keys: dict[App, str | None]) -> dict[App, str]:
    """Skip unreferenced Apps and distinguish a failed scan from an empty one."""
    try:
        secrets = workflow_secrets(repository)
    except WorkflowReadError as error:
        print(error, file=sys.stderr)
        return dict.fromkeys(apps, "failed")
    return {app: register_on(repository, app, keys) if app.key_entry in secrets else "skipped" for app in apps}


def register_everywhere(apps: list[App]) -> int:
    """Register only referenced keys and report a separate summary for each selected App."""
    keys: dict[App, str | None] = {}
    counts = {app: {"registered": 0, "skipped": 0, "failed": 0} for app in apps}
    for repository in owned_repositories():
        for app, outcome in register_repository(repository, apps, keys).items():
            counts[app][outcome] += 1
    return report_registrations(counts)


def report_registrations(counts: dict[App, dict[str, int]]) -> int:
    """Summarize each App and fail the command if any registration failed."""
    for app, summary in counts.items():
        print(f"[summary {app.kind}] " + " ".join(f"{name}={count}" for name, count in summary.items()))
    return int(any(summary["failed"] for summary in counts.values()))
