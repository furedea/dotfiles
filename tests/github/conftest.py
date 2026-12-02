"""Fixtures for the GitHub automation tests."""

from pathlib import Path

import pytest
from tests.github.release_support import GH_STUB
from tests.runtime import StubWriter


@pytest.fixture
def release(tmp_path: Path, executable: StubWriter, monkeypatch: pytest.MonkeyPatch) -> Path:
    """Fake gh; op is installed per test, and PATH holds only the fakes."""
    monkeypatch.setenv("RELEASE_FIXTURE", str(tmp_path))
    monkeypatch.setenv("PATH", str(tmp_path / "bin"))
    monkeypatch.setenv("GH_REPOSITORY_NAMES", "alpha\nbeta\ngamma\nobsidian")
    executable("gh", GH_STUB)
    return tmp_path
