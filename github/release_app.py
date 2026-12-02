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
WORKFLOWS_DIRECTORY = ".github/workflows"
SECRET_REFERENCE = re.compile(rf"\bsecrets(?:\.|\[\s*['\"]){KEY_ACTIONS_ENTRY}\b")
PEM_PRIVATE_KEY = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")
INSTALL_URL = f"https://github.com/apps/{APP_SLUG}/installations/new"
SETTINGS_URL = "https://github.com/settings/installations"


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


def stored_key() -> str | None:
    """Read the PEM key from the release App's 1Password item without naming its field, or return None."""
    if not review_token.uses_one_password():
        return None
    item = review_token.read_secret_output(["op", "item", "get", KEY_ITEM_TITLE, "--format", "json", "--reveal"])
    if item is None:
        return None
    try:
        fields = json.loads(item).get("fields", [])
    except ValueError, AttributeError:
        return None
    for field in fields:
        value = field.get("value") if isinstance(field, dict) else None
        if isinstance(value, str) and PEM_PRIVATE_KEY.match(value.strip()):
            return value.strip() + "\n"
    return None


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


def release_app_installation(owner: str) -> dict | None:
    """Find the release App's installation on the owner's account, or None when not installed there.

    The App is identified by its slug; a client ID in the response must also be the release App's.
    """
    lines = review_token.output("gh", "api", "user/installations", "--paginate", "--jq", ".installations[]")
    installations = [json.loads(line) for line in lines.splitlines() if line]
    return next(
        (
            entry
            for entry in installations
            if entry.get("app_slug") == APP_SLUG
            and entry.get("client_id", CLIENT_ID) == CLIENT_ID
            and str(entry.get("account", {}).get("login")).lower() == owner.lower()
        ),
        None,
    )


def installed_repositories(installation_id: int) -> set[str]:
    """List the repositories that an installation for selected repositories covers."""
    names = review_token.output(
        "gh",
        "api",
        f"user/installations/{installation_id}/repositories",
        "--paginate",
        "--jq",
        ".repositories[].full_name",
    )
    return set(names.splitlines())


def add_to_installation(installation_id: int, repository: str) -> None:
    """Add the repository to an installation for selected repositories."""
    repository_id = review_token.output("gh", "api", f"repos/{repository}", "--jq", ".id")
    endpoint = f"user/installations/{installation_id}/repositories/{repository_id}"
    subprocess.run(["gh", "api", endpoint, "-X", "PUT"], stdout=subprocess.DEVNULL, check=True)


def covers(installation: dict, repository: str) -> bool:
    """Report whether the installation already includes the repository."""
    return installation.get("repository_selection") == "all" or repository in installed_repositories(
        installation["id"]
    )


def ensure_installed(repository: str) -> None:
    """Make sure the release App is installed on the repository; any failure only warns with the manual step.

    GitHub documents the installation endpoints for user access tokens, so a token that they refuse degrades
    this step to the manual step instead of failing the command.
    """
    installation = None
    try:
        installation = release_app_installation(repository.split("/", 1)[0])
        if installation is None:
            print(
                f"warning: {APP_SLUG} is not installed; install it on {repository} at {INSTALL_URL}", file=sys.stderr
            )
            return
        if covers(installation, repository):
            print(f"{APP_SLUG} is installed on {repository}")
            return
        add_to_installation(installation["id"], repository)
    except subprocess.CalledProcessError, ValueError:
        settings = f"{SETTINGS_URL}/{installation['id']}" if installation else SETTINGS_URL
        print(
            f"warning: could not install {APP_SLUG} on {repository}; add {repository} at {settings}", file=sys.stderr
        )
        return
    print(f"Installed {APP_SLUG} on {repository}")


def configure_release_app(repository: str) -> None:
    """Set up the release App on a repository that releases through it, or say why not."""
    if not releases_with_app(repository):
        print(f"Skipped release App setup on {repository}: no workflow references {KEY_ACTIONS_ENTRY}")
        return
    key = stored_key()
    set_client_id(repository)
    print(f"Registered {CLIENT_ID_VARIABLE} on {repository}")
    if key is None:
        print(
            f"warning: no release App private key in the 1Password item {KEY_ITEM_TITLE!r}; "
            f"store it and run `repo release-app register` to register {KEY_ACTIONS_ENTRY}",
            file=sys.stderr,
        )
    else:
        set_key(repository, key)
        print(f"Registered {KEY_ACTIONS_ENTRY} on {repository}")
    ensure_installed(repository)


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
    key = stored_key()
    if key is None:
        raise ValueError(
            f"repo release-app: no private key in the 1Password item {KEY_ITEM_TITLE!r}; "
            "1Password must be installed and signed in"
        )
    counts = {"registered": 0, "skipped": 0, "failed": 0}
    for repository in review_token.review_token_targets():
        counts[register_on(repository, key)] += 1
    print("[summary release-app] " + " ".join(f"{name}={count}" for name, count in counts.items()))
    return int(counts["failed"] != 0)
