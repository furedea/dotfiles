"""Set up the release App behind `repo configure` and `repo release-app register`.

The release App (`furedea-release`) signs in `furedea/reusable-workflows` `release-pr.yml`. This module only ever
touches that App's client ID and its private key item; the agents' token App is a different App whose key
must never reach Actions.
"""

import json
import re
import subprocess
import sys

# repo.py loads review_token before this module; -I keeps the script directory off sys.path.
import review_token

APP_SLUG = "furedea-release"
CLIENT_ID = "Iv23li3IPOcxMB0DwJqh"
CLIENT_ID_VARIABLE = "RELEASE_APP_CLIENT_ID"
PRIVATE_KEY_SECRET = "RELEASE_APP_PRIVATE_KEY"
PRIVATE_KEY_ITEM_TITLE = "Release app private key"
WORKFLOWS_DIRECTORY = ".github/workflows"
PEM_PRIVATE_KEY = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")
INSTALL_URL = f"https://github.com/apps/{APP_SLUG}/installations/new"


def releases_with_app(repository: str) -> bool:
    """Report whether a workflow on the default branch references the release App's secret.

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
        PRIVATE_KEY_SECRET in review_token.output("gh", "api", *raw_content(repository, name))
        for name in listing.stdout.split()
    )


def raw_content(repository: str, workflow: str) -> list[str]:
    """Name the `gh api` arguments that read one workflow file as text."""
    endpoint = f"repos/{repository}/contents/{WORKFLOWS_DIRECTORY}/{workflow}"
    return [endpoint, "-H", "Accept: application/vnd.github.raw+json"]


def stored_private_key() -> str | None:
    """Read the PEM key from the release App's 1Password item without naming its field, or return None."""
    if not review_token.uses_one_password():
        return None
    item = review_token.read_secret_output(
        ["op", "item", "get", PRIVATE_KEY_ITEM_TITLE, "--format", "json", "--reveal"]
    )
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


def set_private_key(repository: str, key: str) -> None:
    """Register the private key as the repository's Actions secret, passing it on stdin only."""
    subprocess.run(
        ["gh", "secret", "set", PRIVATE_KEY_SECRET, "--repo", repository],
        input=key,
        stdout=subprocess.DEVNULL,
        text=True,
        check=True,
    )


def release_app_installation() -> dict | None:
    """Find this user's installation of the release App by its client ID, or None when not installed."""
    lines = review_token.output("gh", "api", "user/installations", "--paginate", "--jq", ".installations[]")
    installations = [json.loads(line) for line in lines.splitlines() if line]
    return next((entry for entry in installations if entry.get("client_id") == CLIENT_ID), None)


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


def ensure_installed(repository: str) -> None:
    """Make sure the release App is installed on the repository, or print the manual step."""
    installation = release_app_installation()
    if installation is None:
        print(f"warning: {APP_SLUG} is not installed; install it on {repository} at {INSTALL_URL}", file=sys.stderr)
        return
    installation_id = installation["id"]
    manual_step = f"add {repository} at https://github.com/settings/installations/{installation_id}"
    if installation.get("repository_selection") == "all" or repository in installed_repositories(installation_id):
        print(f"{APP_SLUG} is installed on {repository}")
        return
    try:
        add_to_installation(installation_id, repository)
    except subprocess.CalledProcessError:
        print(f"warning: could not install {APP_SLUG} on {repository}; {manual_step}", file=sys.stderr)
        return
    print(f"Installed {APP_SLUG} on {repository}")


def configure_release_app(repository: str) -> None:
    """Set up the release App on a repository that releases through it, or say why not."""
    if not releases_with_app(repository):
        print(f"Skipped release App setup on {repository}: no workflow references {PRIVATE_KEY_SECRET}")
        return
    key = stored_private_key()
    set_client_id(repository)
    print(f"Registered {CLIENT_ID_VARIABLE} on {repository}")
    if key is None:
        print(
            f"warning: no release App private key in the 1Password item {PRIVATE_KEY_ITEM_TITLE!r}; "
            f"store it and run `repo release-app register` to register {PRIVATE_KEY_SECRET}",
            file=sys.stderr,
        )
    else:
        set_private_key(repository, key)
        print(f"Registered {PRIVATE_KEY_SECRET} on {repository}")
    ensure_installed(repository)


def register_on(repository: str, key: str) -> str:
    """Register the key when the repository releases through the App, and name the outcome."""
    try:
        if not releases_with_app(repository):
            return "skipped"
        set_private_key(repository, key)
    except subprocess.CalledProcessError:
        print(f"Failed to register {PRIVATE_KEY_SECRET} on {repository}", file=sys.stderr)
        return "failed"
    return "registered"


def register_everywhere() -> int:
    """Register the stored private key on every owned repository that releases through the App."""
    key = stored_private_key()
    if key is None:
        raise ValueError(
            f"repo release-app: no private key in the 1Password item {PRIVATE_KEY_ITEM_TITLE!r}; "
            "1Password must be installed and signed in"
        )
    counts = {"registered": 0, "skipped": 0, "failed": 0}
    for repository in review_token.review_token_targets():
        counts[register_on(repository, key)] += 1
    print("[summary release-app] " + " ".join(f"{name}={count}" for name, count in counts.items()))
    return int(counts["failed"] != 0)
