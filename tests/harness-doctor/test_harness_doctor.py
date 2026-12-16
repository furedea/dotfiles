"""harness-doctor run and status contracts: results, transition notifications, and what stays out of logs."""

import json
import subprocess
import sys
from pathlib import Path

import pytest
from tests.runtime import REPO_ROOT, StubWriter

SCRIPT = REPO_ROOT / "doctor/harness_doctor.py"

pytestmark = pytest.mark.stateful
# Outcomes the stub check reads: PASS exits 0, anything else exits 1.
PASS = "pass"
FAIL = "fail"
FAKE_TOKEN = "ghs_" + "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"


class Doctor:
    """Runs the doctor CLI against a temporary state directory with one stub check."""

    def __init__(self, tmp_path: Path, executable: StubWriter) -> None:
        self.state_dir = tmp_path / "state"
        self.config = tmp_path / "config.json"
        self.notifications = tmp_path / "notifications.jsonl"
        self.check_outcome = tmp_path / "check_outcome"
        self.executable = executable
        self.notifier = executable(
            "osascript",
            f"""
            import json, sys
            with open({str(self.notifications)!r}, "a") as file:
                file.write(json.dumps(sys.argv[1:]) + "\\n")
            """,
        )
        self.check = executable(
            "check",
            f"""
            import sys
            from pathlib import Path
            outcome = Path({str(self.check_outcome)!r}).read_text()
            print("check output:", outcome)
            sys.exit(0 if outcome == {PASS!r} else 1)
            """,
        )
        self.write_config([{"name": "probe", "kind": "command", "argv": [str(self.check)]}])

    def write_config(self, checks: list[dict[str, object]], timeout_secs: int = 60) -> None:
        settings = {
            "state_dir": str(self.state_dir),
            "notifier": str(self.notifier),
            "timeout_secs": timeout_secs,
            "checks": checks,
        }
        self.config.write_text(json.dumps(settings))

    def run(self, outcome: str = PASS) -> subprocess.CompletedProcess[str]:
        self.check_outcome.write_text(outcome)
        return self.invoke("run")

    def invoke(self, command: str) -> subprocess.CompletedProcess[str]:
        arguments = [sys.executable, "-I", "-B", str(SCRIPT), "--config", str(self.config), command]
        return subprocess.run(arguments, capture_output=True, text=True, check=False, timeout=60)

    def results(self) -> dict[str, dict[str, str]]:
        document = json.loads((self.state_dir / "results.json").read_text())
        return {check["name"]: check for check in document["checks"]}

    def notified_messages(self) -> list[str]:
        if not self.notifications.exists():
            return []
        return [" ".join(json.loads(line)) for line in self.notifications.read_text().splitlines()]


@pytest.fixture
def doctor(tmp_path: Path, executable: StubWriter) -> Doctor:
    return Doctor(tmp_path, executable)


# ============================================================
# Results
# ============================================================


def test_each_check_records_status_time_and_a_log_of_its_output(doctor: Doctor) -> None:
    doctor.run(FAIL)

    probe = doctor.results()["probe"]
    assert probe["status"] == "NG"
    assert probe["checked_at"]
    assert "check output: fail" in Path(probe["log"]).read_text()


def test_run_exits_zero_only_when_every_check_is_ok(doctor: Doctor) -> None:
    assert doctor.run(PASS).returncode == 0
    assert doctor.run(FAIL).returncode == 1


def test_a_missing_check_command_is_ng_instead_of_a_crash(doctor: Doctor, tmp_path: Path) -> None:
    doctor.write_config([{"name": "probe", "kind": "command", "argv": [str(tmp_path / "absent")]}])

    doctor.run()

    assert doctor.results()["probe"]["status"] == "NG"


def test_a_check_that_outlives_the_timeout_is_ng(doctor: Doctor) -> None:
    sleeper = doctor.executable("sleeper", "import time\ntime.sleep(30)\n")
    doctor.write_config([{"name": "probe", "kind": "command", "argv": [str(sleeper)]}], timeout_secs=1)

    doctor.run()

    probe = doctor.results()["probe"]
    assert probe["status"] == "NG"
    assert "timed out" in probe["summary"]


def test_tokens_in_check_output_stay_out_of_the_log_and_results(doctor: Doctor) -> None:
    doctor.run(f"fail with {FAKE_TOKEN}")

    probe = doctor.results()["probe"]
    assert FAKE_TOKEN not in Path(probe["log"]).read_text()
    assert FAKE_TOKEN not in (doctor.state_dir / "results.json").read_text()


# ============================================================
# Notifications on transitions only
# ============================================================


def test_a_check_found_ng_on_the_first_run_is_notified(doctor: Doctor) -> None:
    doctor.run(FAIL)

    assert len(doctor.notified_messages()) == 1
    assert "probe" in doctor.notified_messages()[0]


def test_a_check_turning_from_ok_to_ng_is_notified(doctor: Doctor) -> None:
    doctor.run(PASS)
    doctor.run(FAIL)

    assert len(doctor.notified_messages()) == 1
    assert "probe" in doctor.notified_messages()[0]


def test_a_check_that_stays_ng_is_not_notified_again(doctor: Doctor) -> None:
    doctor.run(FAIL)
    doctor.run(FAIL)

    assert len(doctor.notified_messages()) == 1


def test_a_check_returning_from_ng_to_ok_is_notified(doctor: Doctor) -> None:
    doctor.run(FAIL)
    doctor.run(PASS)

    messages = doctor.notified_messages()
    assert len(messages) == 2
    assert "probe" in messages[1]
    assert messages[0] != messages[1]


def test_checks_that_stay_ok_are_not_notified(doctor: Doctor) -> None:
    doctor.run(PASS)
    doctor.run(PASS)

    assert doctor.notified_messages() == []


def test_a_failing_notifier_does_not_stop_the_results(doctor: Doctor) -> None:
    doctor.notifier.write_text(f"#!{sys.executable} -I\nimport sys\nsys.exit(1)\n")

    completed = doctor.run(FAIL)

    assert completed.returncode == 1
    assert doctor.results()["probe"]["status"] == "NG"


# ============================================================
# status
# ============================================================


def test_status_shows_each_check_with_its_log_and_the_ng_details(doctor: Doctor) -> None:
    doctor.run(FAIL)

    completed = doctor.invoke("status")

    probe = doctor.results()["probe"]
    assert completed.returncode == 1
    assert "NG" in completed.stdout
    assert "probe" in completed.stdout
    assert probe["log"] in completed.stdout
    assert "check output: fail" in completed.stdout


def test_status_exits_zero_when_every_check_is_ok(doctor: Doctor) -> None:
    doctor.run(PASS)

    completed = doctor.invoke("status")

    assert completed.returncode == 0
    assert "OK" in completed.stdout


def test_status_before_any_run_says_there_are_no_results(doctor: Doctor) -> None:
    completed = doctor.invoke("status")

    assert completed.returncode == 1
    assert "harness-doctor run" in completed.stderr


def test_an_unreadable_results_file_counts_as_no_previous_run(doctor: Doctor) -> None:
    doctor.state_dir.mkdir()
    (doctor.state_dir / "results.json").write_text('{"checks": "truncated')

    completed = doctor.run(FAIL)

    assert completed.returncode == 1
    assert len(doctor.notified_messages()) == 1


def test_a_private_key_longer_than_the_summary_stays_out_of_the_results(doctor: Doctor) -> None:
    # Assembled at run time so the file itself holds no key marker for secret scanners to flag.
    dashes = "-" * 5
    body = [f"KEYMATERIAL{index:02d}" for index in range(15)]
    key = "\n".join([f"{dashes}BEGIN RSA PRIVATE KEY{dashes}", *body, f"{dashes}END RSA PRIVATE KEY{dashes}"])

    doctor.run(f"fail\n{key}")

    assert "KEYMATERIAL" not in (doctor.state_dir / "results.json").read_text()
    assert "KEYMATERIAL" not in doctor.invoke("status").stdout
