"""Contract of the source-controlled main branch ruleset."""

import json

import pytest
from tests.runtime import REPO_ROOT

ADMIN_ROLE_ID = 5
GITHUB_ACTIONS_INTEGRATION_ID = 15368


@pytest.fixture
def ruleset() -> dict:
    return json.loads((REPO_ROOT / "github/ruleset.json").read_text())


@pytest.fixture
def pull_request(ruleset: dict) -> dict:
    return next(rule for rule in ruleset["rules"] if rule["type"] == "pull_request")["parameters"]


def test_review_gate_replaces_the_approval_count_on_up_to_date_branches(ruleset: dict, pull_request: dict) -> None:
    checks = next(rule for rule in ruleset["rules"] if rule["type"] == "required_status_checks")["parameters"]
    assert checks["strict_required_status_checks_policy"] is True
    assert sorted(checks["required_status_checks"], key=lambda check: check["context"]) == [
        {"context": "all-green", "integration_id": GITHUB_ACTIONS_INTEGRATION_ID},
        {"context": "review-gate / review-gate", "integration_id": GITHUB_ACTIONS_INTEGRATION_ID},
    ]
    assert pull_request["required_approving_review_count"] == 0


def test_pull_request_rule_dismisses_stale_reviews_and_only_allows_squash(pull_request: dict) -> None:
    assert pull_request["dismiss_stale_reviews_on_push"] is True
    assert pull_request["require_last_push_approval"] is False
    assert pull_request["allowed_merge_methods"] == ["squash"]


def test_only_repository_admins_bypass_and_only_through_a_pull_request(ruleset: dict) -> None:
    assert ruleset["bypass_actors"] == [
        {"actor_id": ADMIN_ROLE_ID, "actor_type": "RepositoryRole", "bypass_mode": "pull_request"}
    ]


def test_pull_request_rule_requires_every_review_thread_resolved(pull_request: dict) -> None:
    assert pull_request["required_review_thread_resolution"] is True
