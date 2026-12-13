"""Property contracts for harness-doctor's pure parsers, policies, and result store."""

import json
from pathlib import Path
from tempfile import TemporaryDirectory

from hypothesis import example, given
from hypothesis import strategies as st
from tests.runtime import load_script_module

harness_doctor = load_script_module("doctor/harness_doctor.py", "harness_doctor")

BASE_TIME = 1_700_000_000
SAFE_TEXT = st.text(alphabet="abcXYZ012.,:; \n\t", max_size=40)
ALNUM = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"


# ============================================================
# Redaction
# ============================================================


@given(data=st.data())
def test_redact_replaces_only_the_planted_secret(data: st.DataObject) -> None:
    kind = data.draw(st.sampled_from(["github-token", "pat", "pem", "pem-unterminated"]))
    prefix = data.draw(SAFE_TEXT) + data.draw(st.sampled_from([" ", "\n", "\t", ": "]))
    suffix = data.draw(st.sampled_from([" ", "\n", ".", ", "])) + data.draw(SAFE_TEXT)
    if kind == "github-token":
        token = data.draw(st.sampled_from(["ghp_", "gho_", "ghu_", "ghs_", "ghr_"])) + data.draw(
            st.text(alphabet=ALNUM, min_size=20, max_size=30)
        )
        secret = token
    elif kind == "pat":
        secret = "github_pat_" + data.draw(st.text(alphabet=ALNUM + "_", min_size=20, max_size=30))
    elif kind == "pem":
        label = data.draw(st.sampled_from(["", "RSA ", "EC ", "OPENSSH "]))
        body = data.draw(st.text(alphabet=ALNUM + "\n", max_size=40))
        secret = f"-----BEGIN {label}PRIVATE KEY-----\n{body}\n-----END {label}PRIVATE KEY-----"
    else:
        label = data.draw(st.sampled_from(["", "RSA "]))
        body = data.draw(st.text(alphabet=ALNUM + "\n", min_size=1, max_size=40))
        secret = f"-----BEGIN {label}PRIVATE KEY-----\n{body}"
        suffix = ""
    assert harness_doctor.redact(prefix + secret + suffix) == prefix + "[REDACTED]" + suffix


@given(text=SAFE_TEXT)
def test_redact_leaves_text_without_secret_shapes_unchanged(text: str) -> None:
    assert harness_doctor.redact(text) == text


@given(
    prefix=st.sampled_from(["ghp_", "gho_", "ghs_", "github_pat_"]),
    body=st.text(alphabet=ALNUM + "_", max_size=19),
)
def test_redact_leaves_token_fragments_below_the_threshold_unchanged(prefix: str, body: str) -> None:
    text = f" {prefix}{body} "
    assert harness_doctor.redact(text) == text


# ============================================================
# Exit status and transitions
# ============================================================


@given(statuses=st.lists(st.sampled_from(list(harness_doctor.Status)), max_size=8))
def test_exit_status_is_zero_exactly_when_every_result_is_ok(statuses: list[harness_doctor.Status]) -> None:
    results = [harness_doctor.Result(f"check-{index}", status, "", "", "") for index, status in enumerate(statuses)]
    assert harness_doctor.exit_status(results) in (0, 1)
    assert (harness_doctor.exit_status(results) == 0) is all(status is harness_doctor.Status.OK for status in statuses)


@given(
    transitions=st.lists(
        st.tuples(
            st.one_of(st.none(), st.sampled_from(list(harness_doctor.Status))),
            st.sampled_from(list(harness_doctor.Status)),
        ),
        max_size=6,
    )
)
def test_transition_message_names_only_checks_that_changed_state(
    transitions: list[tuple[harness_doctor.Status | None, harness_doctor.Status]],
) -> None:
    previous: dict[str, harness_doctor.Status] = {}
    results: list[harness_doctor.Result] = []
    for index, (before, current) in enumerate(transitions):
        name = f"check-{index}"
        if before is not None:
            previous[name] = before
        results.append(harness_doctor.Result(name, current, "", "", ""))
    broken = [
        result.name
        for result, (before, _) in zip(results, transitions, strict=True)
        if result.status is harness_doctor.Status.NG and before is not harness_doctor.Status.NG
    ]
    recovered = [
        result.name
        for result, (before, _) in zip(results, transitions, strict=True)
        if result.status is harness_doctor.Status.OK and before is harness_doctor.Status.NG
    ]

    message = harness_doctor.transition_message(previous, results)

    if not broken and not recovered:
        assert message is None
    else:
        assert message is not None
        assert message.endswith(". Details: harness-doctor status")
        expected_parts = [f"NG: {', '.join(broken)}"] * bool(broken) + [f"OK again: {', '.join(recovered)}"] * bool(
            recovered
        )
        assert message[: -len(". Details: harness-doctor status")].split("; ") == expected_parts


# ============================================================
# Test-output parsers
# ============================================================


@given(data=st.data())
def test_bats_problems_returns_every_not_ok_and_skipped_line_in_order(data: st.DataObject) -> None:
    plan = data.draw(st.integers(min_value=1, max_value=20))
    tagged = data.draw(
        st.lists(
            st.tuples(
                st.sampled_from(["pass", "fail", "skip"]),
                st.text(alphabet="abcXYZ019 ", min_size=1, max_size=12),
            ),
            max_size=8,
        )
    )
    lines = []
    for index, (kind, name) in enumerate(tagged, start=1):
        if kind == "fail":
            lines.append(f"not ok {index} {name}")
        elif kind == "skip":
            lines.append(f"ok {index} {name} # skip reason")
        else:
            lines.append(f"ok {index} {name}")
    output = "\n".join([f"1..{plan}", *lines]) + "\n"
    expected = [line for line, (kind, _) in zip(lines, tagged, strict=True) if kind != "pass"]
    assert harness_doctor.bats_problems(output) == expected


@given(
    lines=st.lists(st.sampled_from(["ok 1 a", "not ok 1 b", "ok 2 c # skip"]), max_size=4),
    zero_plan=st.booleans(),
)
def test_bats_problems_reports_no_test_ran_without_a_positive_plan(lines: list[str], zero_plan: bool) -> None:
    output = "\n".join([*(["1..0"] if zero_plan else []), *lines])
    assert harness_doctor.bats_problems(output) == ["no test ran"]


@given(
    reported=st.lists(
        st.builds(
            lambda kind, body: f"{kind} {body}",
            st.sampled_from(["FAILED", "ERROR", "SKIPPED"]),
            st.text(alphabet="abcXYZ019::", min_size=1, max_size=16),
        ),
        min_size=1,
        max_size=5,
    ),
    passed=st.booleans(),
    passed_count=st.integers(min_value=1, max_value=100),
    failed_count=st.integers(min_value=1, max_value=9),
)
def test_pytest_problems_returns_reported_lines_and_flags_a_run_with_no_pass(
    reported: list[str], passed: bool, passed_count: int, failed_count: int
) -> None:
    final = f"{passed_count} passed in 1.0s" if passed else f"{failed_count} failed in 1.0s"
    expected = reported if passed else [*reported, "no test passed"]
    assert harness_doctor.pytest_problems("\n".join([*reported, final])) == expected


@given(lines=st.lists(st.text(alphabet="abc \t", max_size=12), max_size=25))
def test_last_lines_returns_the_trailing_non_empty_lines(lines: list[str]) -> None:
    output = "\n".join(lines)
    filtered = [line for line in output.splitlines() if line.strip()]
    result = harness_doctor.last_lines(output)
    assert len(result) == min(len(filtered), harness_doctor.SUMMARY_LINES)
    assert not result or filtered[-len(result) :] == result


# ============================================================
# Scheduled jobs and the result store
# ============================================================


@given(age_secs=st.integers(min_value=-200_000, max_value=200_000), max_age_secs=st.integers(max_value=200_000))
@example(age_secs=3600, max_age_secs=3600)
@example(age_secs=3601, max_age_secs=3600)
def test_scheduled_job_is_healthy_exactly_within_its_maximum_age(age_secs: int, max_age_secs: int) -> None:
    with TemporaryDirectory() as directory:
        stamp = Path(directory) / "job.stamp"
        stamp.write_text(str(BASE_TIME - age_secs))
        job = harness_doctor.ScheduledJob("job", stamp, max_age_secs, "job.log")
        report = job.report(float(BASE_TIME))
        assert report.healthy is (age_secs <= max_age_secs)
        assert "job" in report.line


@given(content=st.text(alphabet="abcdef", min_size=1, max_size=12))
def test_scheduled_job_with_an_unreadable_stamp_is_unhealthy(content: str) -> None:
    with TemporaryDirectory() as directory:
        stamp = Path(directory) / "job.stamp"
        stamp.write_text(content)
        job = harness_doctor.ScheduledJob("job", stamp, 60, "job.log")
        report = job.report(float(BASE_TIME))
        assert report.healthy is False
        assert "unreadable" in report.line


def test_scheduled_job_without_a_stamp_is_unhealthy(tmp_path: Path) -> None:
    job = harness_doctor.ScheduledJob("job", tmp_path / "absent.stamp", 60, "job.log")
    report = job.report(float(BASE_TIME))
    assert report.healthy is False
    assert "no success recorded" in report.line


@given(
    results=st.lists(
        st.builds(
            harness_doctor.Result,
            name=st.text(alphabet="abcXYZ019-_", min_size=1, max_size=12),
            status=st.sampled_from(list(harness_doctor.Status)),
            checked_at=st.text(max_size=20),
            log=st.text(max_size=20),
            summary=st.text(max_size=20),
        ),
        min_size=1,
        max_size=6,
        unique_by=lambda result: result.name,
    )
)
def test_saved_results_round_trip_through_the_store(results: list[harness_doctor.Result]) -> None:
    with TemporaryDirectory() as directory:
        store = harness_doctor.ResultStore(Path(directory) / "state")
        store.save(results)
        loaded = store.load()
        assert loaded is not None
        assert loaded.results == results
        assert loaded.finished_at
        assert store.previous_statuses() == {result.name: result.status for result in results}


@given(
    raw=st.one_of(
        st.dictionaries(st.text(max_size=5), st.integers(), max_size=3).map(lambda item: json.dumps(item) + "!"),
        st.lists(st.integers()).map(json.dumps),
        st.integers().map(lambda value: json.dumps({"checks": value})),
        st.one_of(st.text(max_size=10), st.integers(), st.booleans(), st.none()).map(json.dumps),
    )
)
def test_result_store_loads_nothing_from_unreadable_results(raw: str) -> None:
    with TemporaryDirectory() as directory:
        store = harness_doctor.ResultStore(Path(directory) / "state")
        store.results_path.parent.mkdir(parents=True)
        store.results_path.write_text(raw)
        assert store.load() is None
        assert store.previous_statuses() == {}


def test_result_store_loads_nothing_without_a_results_file(tmp_path: Path) -> None:
    store = harness_doctor.ResultStore(tmp_path / "state")
    assert store.load() is None
    assert store.previous_statuses() == {}
