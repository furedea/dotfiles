"""The nix-dotfiles skill stays in sync with the repository it describes."""

import re

import pytest
from tests.runtime import REPO_ROOT

SKILL_PATH = REPO_ROOT / "skills/nix-dotfiles/SKILL.md"
FLAKE_PATH = REPO_ROOT / "flake.nix"
DARWIN_PATH = REPO_ROOT / "nix/darwin/default.nix"

REFERENCED_PATHS = (
    "flake.nix",
    "flake.lock",
    "nix/darwin/default.nix",
    "nix/home/default.nix",
    "zsh/zshrc",
    "ghostty/config",
    "karabiner/karabiner.json",
    "starship/starship.toml",
    "nvim/",
    "docs/adr/0027_let_nix_own_python_entry_points.md",
)

REFERENCED_HOSTS = ("mba", "mbp")

# The standalone-home-services-match-host check is defined in nix/checks.nix,
# which flake.nix loads through checkSetFor; the other symbols live in the
# file the skill names alongside them.
SYMBOL_LOCATIONS = (
    ("allowUnfreePredicate", "flake.nix"),
    ("homeSpecialArgs", "flake.nix"),
    ("standalone-home-services-match-host", "nix/checks.nix"),
    ("mkOutOfStoreSymlink", "nix/home/default.nix"),
)


@pytest.fixture
def skill_text() -> str:
    return SKILL_PATH.read_text()


def _defined_flake_hosts(flake_text: str) -> set[str]:
    lines = flake_text.splitlines()
    hosts_index = next(
        (index for index, line in enumerate(lines) if re.match(r"\s*hosts\s*=\s*\{", line)),
        None,
    )
    if hosts_index is None:
        return set()
    hosts_indent = len(lines[hosts_index]) - len(lines[hosts_index].lstrip())
    hosts = set()
    for line in lines[hosts_index + 1 :]:
        indent = len(line) - len(line.lstrip())
        if indent == hosts_indent and line.strip() == "};":
            break
        if indent != hosts_indent + 2:
            continue
        match = re.match(r"([A-Za-z][\w-]*)\s*=\s*\{", line.strip())
        if match:
            hosts.add(match.group(1))
    return hosts


@pytest.mark.parametrize("referenced_path", REFERENCED_PATHS)
def test_skill_references_each_listed_repository_path(skill_text: str, referenced_path: str) -> None:
    assert referenced_path in skill_text


@pytest.mark.parametrize("referenced_path", REFERENCED_PATHS)
def test_each_referenced_repository_path_exists(referenced_path: str) -> None:
    assert (REPO_ROOT / referenced_path).exists(), referenced_path


def test_skill_hosts_match_flake_hosts(skill_text: str) -> None:
    flake_text = FLAKE_PATH.read_text()
    assert _defined_flake_hosts(flake_text) == set(REFERENCED_HOSTS)
    for host in REFERENCED_HOSTS:
        assert re.search(rf"\b{re.escape(host)}\b", skill_text), host
    assert re.search(r"darwinConfigurations\s*=.*\bhosts\b", flake_text)
    assert re.search(r"homeConfigurations\s*=.*?\)\s*hosts;", flake_text, re.DOTALL)


@pytest.mark.parametrize(("symbol", "documenting_file"), SYMBOL_LOCATIONS)
def test_skill_symbols_exist_in_documented_file(skill_text: str, symbol: str, documenting_file: str) -> None:
    assert symbol in skill_text
    assert symbol in (REPO_ROOT / documenting_file).read_text()


def test_homebrew_cleanup_setting_matches_skill(skill_text: str) -> None:
    assert 'onActivation.cleanup = "uninstall"' in skill_text
    assert re.search(
        r'onActivation\s*=\s*\{[^}]*cleanup\s*=\s*"uninstall"\s*;',
        DARWIN_PATH.read_text(),
        re.DOTALL,
    )
