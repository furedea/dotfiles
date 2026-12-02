"""Set up the release App behind `repo configure` and `repo release-app register`.

The release App (`furedea-release`) signs in `furedea/reusable-workflows` `release-pr.yml`. This module only ever
touches that App's client ID and its private key item; the agents' token App is a different App whose key
must never reach Actions.
"""

import json
import re
import subprocess
import sys
from urllib.parse import quote

review_token = sys.modules["review_token"]  # repo.py loads it first; -I keeps the script directory off sys.path

APP_SLUG = "furedea-release"
CLIENT_ID = "Iv23li3IPOcxMB0DwJqh"
CLIENT_ID_VARIABLE = "RELEASE_APP_CLIENT_ID"
KEY_ACTIONS_ENTRY = "RELEASE_APP_PRIVATE_KEY"
KEY_ITEM_TITLE = "Release app private key"
DOCUMENT_CATEGORY = "DOCUMENT"
WORKFLOWS_DIRECTORY = ".github/workflows"
SECRET_REFERENCE = re.compile(rf"\bsecrets(?:\.|\[\s*['\"]){KEY_ACTIONS_ENTRY}\b")
PEM_PRIVATE_KEY = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")


def releases_with_app(repository: str) -> bool:
    """Report whether a workflow on the default branch reads the release App's secret.

    That reference is the evidence that the repository releases through the App; a release-please configuration
    alone is not, since some repositories run release-please with their own token.
    """
    listing = subprocess.run(
        ["gh", "api", f"repos/{repository}/contents/{WORKFLOWS_DIRECTORY}", "--jq", ".[].name"],
        capture_output=True,
        text=True,
        check=False,
    )
    if listing.returncode != 0:
        if "HTTP 404" in listing.stderr:
            return False
        raise subprocess.CalledProcessError(listing.returncode, listing.args, stderr=listing.stderr)
    return any(
        references_key(review_token.output("gh", "api", *raw_content(repository, name)))
        for name in listing.stdout.splitlines()
    )


def references_key(workflow: str) -> bool:
    """Report whether a workflow reads the Actions entry through a secrets expression, ignoring comment lines."""
    code = (line for line in workflow.splitlines() if not line.lstrip().startswith("#"))
    return any(SECRET_REFERENCE.search(line) for line in code)


def raw_content(repository: str, workflow: str) -> list[str]:
    """Name the `gh api` arguments that read one workflow file as text."""
    endpoint = f"repos/{repository}/contents/{WORKFLOWS_DIRECTORY}/{quote(workflow)}"
    return [endpoint, "-H", "Accept: application/vnd.github.raw+json"]


class ReleaseKeyUnavailableError(ValueError):
    """The release App's private key cannot be read; the message names which of the possible causes applies."""


def stored_key() -> str:
    """Read the PEM key from the release App's 1Password item, as a field or as a Document.

    Raises ReleaseKeyUnavailableError when 1Password is absent, the item is missing, or it holds no PEM key. A key
    attached as a file to a non-Document item is not read: `op document get` serves Documents only.
    """
    item = read_key_item()
    candidates = [field.get("value") for field in item.get("fields", []) if isinstance(field, dict)]
    if item.get("category") == DOCUMENT_CATEGORY:
        candidates.append(review_token.read_secret_output(["op", "document", "get", KEY_ITEM_TITLE]))
    for value in candidates:
        if isinstance(value, str) and PEM_PRIVATE_KEY.match(value.strip()):
            return value.strip() + "\n"
    raise ReleaseKeyUnavailableError(
        f"cannot read the release App private key: item {KEY_ITEM_TITLE!r} holds no readable PEM private key, "
        "as a field or as a Document"
    )


def read_key_item() -> dict:
    """Fetch the release App's 1Password item as parsed JSON, or raise with the cause."""
    if not review_token.uses_one_password():
        raise ReleaseKeyUnavailableError("cannot read the release App private key: 1Password (op) is not installed")
    raw_item = review_token.read_secret_output(["op", "item", "get", KEY_ITEM_TITLE, "--format", "json", "--reveal"])
    if raw_item is None:
        raise ReleaseKeyUnavailableError(
            f"cannot read the release App private key: item {KEY_ITEM_TITLE!r} was not found or could not be read"
        )
    return parse_item(raw_item)


def parse_item(raw_item: str) -> dict:
    """Parse `op item get --format json` output; anything else counts as an item without fields."""
    try:
        item = json.loads(raw_item)
    except ValueError:
        return {}
    return item if isinstance(item, dict) else {}


def set_client_id(repository: str) -> None:
    """Register the public client ID as the repository's Actions variable."""
    command = ["gh", "variable", "set", CLIENT_ID_VARIABLE, "--repo", repository, "--body", CLIENT_ID]
    subprocess.run(command, stdout=subprocess.DEVNULL, check=True)


def set_key(repository: str, key: str) -> None:
    """Register the private key as the repository's Actions secret, passing it on stdin only."""
    subprocess.run(
        ["gh", "secret", "set", KEY_ACTIONS_ENTRY, "--repo", repository],
        input=key,
        stdout=subprocess.DEVNULL,
        text=True,
        check=True,
    )


def configure_release_app(repository: str) -> None:
    """Set up the release App on a repository that releases through it, or say why not.

    The App is installed on all of the owner's repositories, so no per-repository installation step exists.
    """
    if not releases_with_app(repository):
        print(
            f"Skipped release App setup on {repository}: no workflow on the default branch references "
            f"{KEY_ACTIONS_ENTRY}; merge the workflow that reads it into the default branch first, then rerun"
        )
        return
    set_client_id(repository)
    print(f"Registered {CLIENT_ID_VARIABLE} on {repository}")
    register_stored_key(repository)


def register_stored_key(repository: str) -> None:
    """Register the stored key, or warn with the cause when it cannot be read."""
    try:
        key = stored_key()
    except ReleaseKeyUnavailableError as error:
        print(
            f"warning: {error}; store the key there and run `repo release-app register` "
            f"to register {KEY_ACTIONS_ENTRY}",
            file=sys.stderr,
        )
        return
    set_key(repository, key)
    print(f"Registered {KEY_ACTIONS_ENTRY} on {repository}")


def register_on(repository: str, key: str) -> str:
    """Register the key when the repository releases through the App, and name the outcome."""
    try:
        if not releases_with_app(repository):
            return "skipped"
        set_key(repository, key)
    except subprocess.CalledProcessError:
        print(f"Failed to register {KEY_ACTIONS_ENTRY} on {repository}", file=sys.stderr)
        return "failed"
    return "registered"


def register_everywhere() -> int:
    """Register the stored private key on every owned repository that releases through the App."""
    try:
        key = stored_key()
    except ReleaseKeyUnavailableError as error:
        raise ValueError(f"repo release-app: {error}") from error
    counts = {"registered": 0, "skipped": 0, "failed": 0}
    for repository in review_token.review_token_targets():
        counts[register_on(repository, key)] += 1
    print("[summary release-app] " + " ".join(f"{name}={count}" for name, count in counts.items()))
    return int(counts["failed"] != 0)
