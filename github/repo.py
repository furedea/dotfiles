#!/usr/bin/env -S python3 -IB
"""Run the personal GitHub workflow without shell-based data processing."""

import contextlib
import json
import re
import shutil
import subprocess
import sys
from importlib import util
from pathlib import Path
from types import ModuleType

ROOT = Path(__file__).resolve().parent


def load_sibling(name: str) -> ModuleType:
    """Import a module next to this script; -I keeps the script directory off sys.path."""
    spec = util.spec_from_file_location(name, ROOT / f"{name}.py")
    if spec is None or spec.loader is None:
        raise ImportError(f"repo: cannot load {name} from {ROOT}")
    module = util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


review_token = load_sibling("review_token")
release_app = load_sibling("release_app")
LANGUAGE_TEMPLATES = {
    "python": "furedea/template-python",
    "typescript": "furedea/template-typescript",
    "rust": "furedea/template-rust",
    "go": "furedea/template-go",
    "tex": "furedea/template-tex",
    "minimal": "furedea/template-minimal",
}
TEMPLATE_OPTIONS = {"--template", "-p"}
VISIBILITIES = {"--public", "--private", "--internal"}
LOCAL_OPTIONS = {"--clone", "-c", "--source", "-s", "--push", "--remote", "-r"}


def output(*arguments: str) -> str:
    """Read a command's stdout without interpreting its arguments as shell input."""
    return subprocess.check_output(arguments, text=True).rstrip("\n")


def repository_name(name: str) -> str:
    """Resolve a short repository name against the authenticated owner."""
    if "/" in name:
        return name
    return f"{output('gh', 'api', 'user', '--jq', '.login')}/{name}"


def usage(command: str = "") -> int:
    """Describe the selected command on stderr, preserving the existing CLI status."""
    descriptions = {
        "create": "repo create <name-or-owner/name> <visibility> [options]",
        "configure": "repo configure <name-or-owner/name>",
        "sync": "repo sync [--dry-run]",
        "review-token": "repo review-token rotate [claude|codex]",
        "release-app": "repo release-app register",
    }
    print(f"Usage: {descriptions.get(command, 'repo <command> [arguments]')}", file=sys.stderr)
    if not command:
        print("Commands: create, configure, sync, review-token, release-app", file=sys.stderr)
    print("Options: --help, -h", file=sys.stderr)
    if command == "create":
        print("Visibility: set exactly one of --public, --private, or --internal.", file=sys.stderr)
        print(
            "Supports --lang, --template/-p, --description/-d, --homepage, --add-readme, --gitignore/-g,",
            file=sys.stderr,
        )
        print("--license/-l, --team/-t, --include-all-branches, --disable-issues and --disable-wiki.", file=sys.stderr)
        print(
            f"--lang <{'|'.join(LANGUAGE_TEMPLATES)}> selects the standard template; it excludes --template.",
            file=sys.stderr,
        )
        print("Local --clone, --source, --push and --remote options are not supported.", file=sys.stderr)
        print(
            "Other compatible gh repo create options are forwarded. The clone destination is printed to stdout.",
            file=sys.stderr,
        )
        print("Example: repo create agent-harness --private --lang rust", file=sys.stderr)
    if command == "review-token":
        print("rotate issues a review token, stores it in 1Password (or the macOS Keychain) and", file=sys.stderr)
        print("registers it as an Actions secret on every owned, non-archived, non-fork repository:", file=sys.stderr)
        print(
            "claude runs `claude setup-token` (CLAUDE_CODE_OAUTH_TOKEN); codex asks for a fine-grained",
            file=sys.stderr,
        )
        print(
            "token that posts `@codex review` (CODEX_REVIEW_TOKEN). Without a kind, both are rotated.", file=sys.stderr
        )
    if command == "release-app":
        print("register reads the release App's private key from the 1Password item", file=sys.stderr)
        print(
            f"{release_app.KEY_ITEM_TITLE!r} (a field or a Document; run it after you rotated the key) and",
            file=sys.stderr,
        )
        print(
            f"registers it as the Actions secret {release_app.KEY_ACTIONS_ENTRY} on every owned repository whose",
            file=sys.stderr,
        )
        print(
            "default-branch workflows reference that secret: merge that workflow first, then run it.", file=sys.stderr
        )
        print(f"{release_app.APP_SLUG} is installed on all of the owner's repositories.", file=sys.stderr)
    if command == "configure":
        print("configure also sets up the release App (variable and secret) on a repository whose", file=sys.stderr)
        print(
            f"default-branch workflows reference {release_app.KEY_ACTIONS_ENTRY}; other repositories are skipped,",
            file=sys.stderr,
        )
        print("so merge that workflow first, then run it.", file=sys.stderr)
        print(f"{release_app.APP_SLUG} is installed on all of the owner's repositories;", file=sys.stderr)
        print("nothing per repository is needed.", file=sys.stderr)
    return 1


def create_options(arguments: list[str]) -> bool:
    """Validate the local clone contract and report whether a template was selected."""
    for argument in arguments:
        if argument.split("=", 1)[0] in LOCAL_OPTIONS:
            raise ValueError(
                f"repo create: {argument} is not supported; repo create controls the local clone destination"
            )
    if sum(argument in VISIBILITIES for argument in arguments) != 1:
        raise ValueError("repo create: exactly one of --public, --private, or --internal is required")
    return any(argument.split("=", 1)[0] in TEMPLATE_OPTIONS for argument in arguments)


def expand_language(options: list[str]) -> list[str]:
    """Replace --lang with the --template it stands for, so downstream behaves as if --template was given."""
    expanded: list[str] = []
    language: str | None = None
    remaining = iter(options)
    for argument in remaining:
        flag, separator, value = argument.partition("=")
        if flag != "--lang":
            expanded.append(argument)
            continue
        if language is not None:
            raise ValueError("repo create: --lang may be given only once")
        language = value if separator else next(remaining, "")
    if language is None:
        return options
    if any(argument.split("=", 1)[0] in TEMPLATE_OPTIONS for argument in expanded):
        raise ValueError("repo create: --lang and --template/-p are mutually exclusive")
    if language not in LANGUAGE_TEMPLATES:
        raise ValueError(f"repo create: unsupported language {language!r}; supported: {', '.join(LANGUAGE_TEMPLATES)}")
    return [*expanded, "--template", LANGUAGE_TEMPLATES[language]]


def wait_for_default_branch(repository: str) -> None:
    """Wait until GitHub exposes the template's actual default branch reference."""
    for _ in range(30):
        if default_branch_ready(repository):
            return
        subprocess.run(["sleep", "2"], check=True)
    raise ValueError(f"repo create: remote default branch is not ready: {repository}")


def default_branch_ready(repository: str) -> bool:
    """Report whether GitHub resolves the default branch name to its reference yet."""
    try:
        branch = subprocess.check_output(
            ["gh", "api", f"repos/{repository}", "--jq", ".default_branch // empty"],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        if not branch:
            return False
        reference = subprocess.check_output(
            ["gh", "api", f"repos/{repository}/git/ref/heads/{branch}", "--jq", ".ref // empty"],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
    except subprocess.CalledProcessError:
        return False
    return reference == f"refs/heads/{branch}"


def apply_template(destination: Path, repository: str) -> None:
    """Rename template packages and the Go module while retaining unrelated manifest content."""
    owner, name = repository.split("/", 1)
    for filename in ("pyproject.toml", "Cargo.toml"):
        path = destination / filename
        if path.is_file():
            contents = path.read_text()
            path.write_text(
                re.sub(
                    r'^name = "template-[a-z]*"', lambda _: f'name = "{name}"', contents, count=1, flags=re.MULTILINE
                )
            )
    package = destination / "package.json"
    if package.is_file():
        data = json.loads(package.read_text())
        data["name"] = name
        package.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    go_module = destination / "go.mod"
    if go_module.is_file():
        go_module.write_text(
            re.sub(
                r"^module .*$",
                lambda _: f"module github.com/{owner}/{name}",
                go_module.read_text(),
                count=1,
                flags=re.MULTILINE,
            )
        )


def codeql_skip_reason(repository: str) -> str:
    """Name why default setup must not be applied, or return "" when it should be."""
    if output("gh", "api", f"repos/{repository}", "--jq", ".visibility") != "public":
        return "not a public repository"
    endpoint = f"repos/{repository}/code-scanning/default-setup"
    if output("gh", "api", endpoint, "--jq", ".state") == "configured":
        return "already configured"
    return ""


def enable_codeql_default_setup(repository: str) -> None:
    """Enable default setup on public repositories; a failure only warns.

    Policy: every repository uses default setup and no codeql.yml. Enabling it deliberately takes over from any
    advanced workflow, whose upload is then rejected; turning default setup off reverses that.
    """
    try:
        reason = codeql_skip_reason(repository)
        if reason:
            print(f"Skipped CodeQL default setup on {repository}: {reason}")
            return
        endpoint = f"repos/{repository}/code-scanning/default-setup"
        command = ["gh", "api", endpoint, "-X", "PATCH", "-f", "state=configured", "-f", "query_suite=default"]
        subprocess.run(command, stdout=subprocess.DEVNULL, check=True)
        print(f"Enabled CodeQL default setup on {repository}")
    except subprocess.CalledProcessError:
        print(f"warning: could not enable CodeQL default setup on {repository}", file=sys.stderr)


def enable_immutable_releases(repository: str) -> None:
    """Lock future releases' tags and assets (existing releases stay mutable); a failure only warns."""
    command = ["gh", "api", f"repos/{repository}/immutable-releases", "-X", "PUT"]
    try:
        subprocess.run(command, stdout=subprocess.DEVNULL, check=True)
    except subprocess.CalledProcessError:
        print(f"warning: could not enable immutable releases on {repository}", file=sys.stderr)
        return
    print(f"Enabled immutable releases on {repository}")


def configure(repository: str) -> None:
    """Apply the source-controlled settings and upsert the named ruleset."""
    subprocess.run(
        ["gh", "api", f"repos/{repository}", "-X", "PATCH", "--input", str(ROOT / "repo_settings.json")],
        stdout=subprocess.DEVNULL,
        check=True,
    )
    print(f"Applied repo settings to {repository}")
    subprocess.run(
        ["gh", "api", f"repos/{repository}/vulnerability-alerts", "-X", "PUT"], stdout=subprocess.DEVNULL, check=True
    )
    print(f"Enabled vulnerability alerts and dependency graph on {repository}")
    ruleset = ROOT / "ruleset.json"
    name = json.loads(ruleset.read_text())["name"]
    identifier = output(
        "gh", "api", f"repos/{repository}/rulesets", "--jq", f".[] | select(.name == {json.dumps(name)}) | .id"
    )
    endpoint = f"repos/{repository}/rulesets" + (f"/{identifier}" if identifier else "")
    subprocess.run(
        ["gh", "api", endpoint, "-X", "PUT" if identifier else "POST", "--input", str(ruleset)],
        stdout=subprocess.DEVNULL,
        check=True,
    )
    print(f"Updated ruleset {identifier} on {repository}" if identifier else f"Created ruleset on {repository}")
    for reviewer in review_token.REVIEWERS.values():
        review_token.register_stored_review_token(repository, reviewer)
    enable_immutable_releases(repository)
    enable_codeql_default_setup(repository)
    release_app.configure_release_app(repository)


def create(arguments: list[str]) -> int:
    """Create and configure a repository, printing only its clone destination."""
    if not arguments or any(argument in {"--help", "-h"} for argument in arguments):
        return usage("create")
    name, *requested = arguments
    options = expand_language(requested)
    has_template = create_options(options)
    repository = repository_name(name)
    destination = Path(output("ghq", "root")) / "github.com" / repository
    if destination.exists() or destination.is_symlink():
        raise ValueError(f"repo create: local destination already exists: {destination}")
    print(f"→ creating GitHub repo: {repository}", file=sys.stderr)
    subprocess.run(["gh", "repo", "create", name, *options], stdout=sys.stderr, check=True)
    if has_template:
        print(f"→ waiting for template repository to become cloneable: {repository}", file=sys.stderr)
        wait_for_default_branch(repository)
    print(f"→ cloning into {destination}", file=sys.stderr)
    destination.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["gh", "repo", "clone", repository, str(destination)], stdout=sys.stderr, check=True)
    apply_template(destination, repository)
    with contextlib.redirect_stdout(sys.stderr):
        configure(repository)
    if (destination / "lefthook.yml").is_file() and shutil.which("lefthook"):
        subprocess.run(["lefthook", "install"], cwd=destination, stdout=sys.stderr, check=True)
    print(destination)
    return 0


def sync_repository(repository: str, target: Path, dry_run: bool) -> str:
    """Clone or fast-forward one repository without replacing an unrelated path."""
    if not target.exists():
        print(f"[clone] {repository} -> {target}", flush=True)
        if not dry_run:
            subprocess.run(["gh", "repo", "clone", repository, str(target)], check=True)
        return "cloned"
    if not (target / ".git").exists():
        raise ValueError(f"Not a Git repository: {target}")
    print(f"[pull] {target}", flush=True)
    if not dry_run:
        subprocess.run(["git", "-C", str(target), "pull", "--ff-only"], check=True)
    return "pulled"


def sync(arguments: list[str]) -> int:
    """Synchronize owned repositories and report independent failures."""
    if arguments not in ([], ["--dry-run"]):
        return usage("sync")
    dry_run = bool(arguments)
    owner = output("gh", "api", "user", "--jq", ".login")
    owner_directory = Path(output("ghq", "root")) / "github.com" / owner
    repositories = output(
        "gh", "repo", "list", owner, "--limit", "10000", "--json", "nameWithOwner", "--jq", ".[].nameWithOwner"
    )
    if not dry_run:
        owner_directory.mkdir(parents=True, exist_ok=True)
    counts = {"cloned": 0, "pulled": 0, "failed": 0}
    for repository in filter(None, repositories.splitlines()):
        try:
            operation = sync_repository(repository, owner_directory / repository.split("/", 1)[-1], dry_run)
            counts[operation] += 1
        except (subprocess.CalledProcessError, OSError, ValueError) as error:
            print(error, file=sys.stderr)
            counts["failed"] += 1
    print("[summary] " + " ".join(f"{key}={count}" for key, count in counts.items()))
    return int(counts["failed"] != 0)


def review_token_command(arguments: list[str]) -> int:
    """Dispatch the review-token subcommands; without a kind, rotate every review token."""
    kinds = review_token.requested_kinds(arguments)
    return usage("review-token") if kinds is None else review_token.rotate(kinds)


def release_app_command(arguments: list[str]) -> int:
    """Dispatch the release-app subcommands."""
    return release_app.register_everywhere() if arguments == ["register"] else usage("release-app")


def configure_command(arguments: list[str]) -> int:
    """Configure exactly one named repository."""
    if len(arguments) != 1 or arguments[0].startswith("-"):
        return usage("configure")
    configure(repository_name(arguments[0]))
    return 0


COMMANDS = {
    "create": create,
    "sync": sync,
    "configure": configure_command,
    "review-token": review_token_command,
    "release-app": release_app_command,
}


def main(arguments: list[str]) -> int:
    """Dispatch the public repository commands."""
    if not arguments:
        return usage()
    command, *remaining = arguments
    handler = COMMANDS.get(command)
    if handler is None:
        return usage()
    try:
        return handler(remaining)
    except subprocess.CalledProcessError as error:
        return error.returncode if error.returncode > 0 else 1
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
