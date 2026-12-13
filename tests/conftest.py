"""Shared process and disposable-project fixtures for repository tests."""

import json
import os
import subprocess
import sys
import textwrap
from pathlib import Path

import pytest
from hypothesis import settings

from tests.runtime import REPO_ROOT, CliRunner, StubWriter

# Property tests here are pure; parallel load must not trip Hypothesis's per-example deadline.
settings.register_profile("repo", deadline=None)
settings.load_profile("repo")


@pytest.fixture
def executable(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> StubWriter:
    """Install explicit process-boundary fakes on an isolated PATH."""
    directory = tmp_path / "bin"
    directory.mkdir(exist_ok=True)
    monkeypatch.setenv("PATH", str(directory) + os.pathsep + os.environ["PATH"])

    def write(name: str, source: str) -> Path:
        path = directory / name
        path.write_text(f"#!{sys.executable} -I\n" + textwrap.dedent(source))
        path.chmod(0o700)
        return path

    return write


@pytest.fixture
def isolated_project(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """Keep working files and state writes inside the test's project."""
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    return tmp_path


@pytest.fixture
def run_cli(isolated_project: Path) -> CliRunner:
    """Exercise the real isolated Python entry point, never an implicit shell."""

    def run(
        script: str,
        *arguments: str,
        payload: dict | str = "",
        env: dict[str, str] | None = None,
        cwd: Path | None = None,
    ) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "-I", "-B", str(REPO_ROOT / script), *arguments],
            input=json.dumps(payload) if isinstance(payload, dict) else payload,
            cwd=cwd or isolated_project,
            env=os.environ | (env or {}),
            text=True,
            capture_output=True,
            timeout=30,
            check=False,
        )

    return run
