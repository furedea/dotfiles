#!/usr/bin/env -S python3 -IB
"""Check that the agent harness still works on this Mac; report only, and notify when a check changes state."""

import argparse
import enum
import json
import os
import re
import signal
import subprocess
import sys
import time
from collections.abc import Sequence
from dataclasses import asdict, dataclass
from datetime import UTC, datetime
from pathlib import Path
from typing import Protocol

TITLE = "harness-doctor"
RUN_COMMAND = "run"
STATUS_COMMAND = "status"
LAUNCHD_KIND = "launchd"
SUMMARY_LINES = 10
NOTIFIER_TIMEOUT_SECS = 30
LAUNCHCTL_TIMEOUT_SECS = 30
# Check output may echo what a broken boundary let through; logs and results never keep a token or key.
SECRET_PATTERNS = (
    re.compile(r"\b(?:gh[opsur]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})"),
    re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\Z)", re.DOTALL),
)
REDACTED = "[REDACTED]"


class Status(enum.StrEnum):
    """A check either holds (OK) or does not (NG)."""

    OK = "OK"
    NG = "NG"


@dataclass(frozen=True, slots=True)
class Outcome:
    """What one check found: its status, the lines that explain an NG, and its full output."""

    status: Status
    summary: str
    output: str


@dataclass(frozen=True, slots=True)
class Result:
    """One check's recorded outcome, as `status` prints it."""

    name: str
    status: Status
    checked_at: str
    log: str
    summary: str


@dataclass(frozen=True, slots=True)
class Report:
    """The results of one run, as the results file keeps them."""

    finished_at: str
    results: list[Result]


class Check(Protocol):
    """A named check that inspects this Mac without changing it."""

    @property
    def name(self) -> str:
        """The check's name in results, logs, and notifications."""
        ...

    def inspect(self, timeout_secs: int) -> Outcome:
        """Inspect the machine and judge the outcome."""
        ...


@dataclass(frozen=True, slots=True)
class Config:
    """Where results go, how notifications are sent, and the checks to run."""

    state_dir: Path
    notifier: str
    timeout_secs: int
    checks: list[Check]


def main(argv: Sequence[str]) -> int:
    """Run the checks or show the latest results; exit 0 only when every check is OK."""
    parser = argparse.ArgumentParser(prog=TITLE, description=__doc__)
    parser.add_argument("--config", required=True, type=Path, help="checks and state directory (JSON)")
    parser.add_argument(
        "command", choices=[RUN_COMMAND, STATUS_COMMAND], help="run the checks, or show the latest results"
    )
    arguments = parser.parse_args(argv)
    config = load_config(arguments.config)
    if arguments.command == RUN_COMMAND:
        return run(config)
    return show_status(ResultStore(config.state_dir))


def run(config: Config) -> int:
    """Run every check, record the results, and notify the checks whose status changed."""
    store = ResultStore(config.state_dir)
    previous = store.previous_statuses()
    results = [run_check(check, config.timeout_secs, store) for check in config.checks]
    store.save(results)
    message = transition_message(previous, results)
    if message is not None:
        notify(config.notifier, message)
    print_results(results)
    return exit_status(results)


def show_status(store: ResultStore) -> int:
    """Print the latest results with their logs and NG details."""
    report = store.load()
    if report is None:
        print(f"{TITLE}: no results yet; run `{TITLE} run`", file=sys.stderr)
        return 1
    print(f"{TITLE}: results of {report.finished_at} in {store.results_path}")
    print_results(report.results)
    return exit_status(report.results)


def run_check(check: Check, timeout_secs: int, store: ResultStore) -> Result:
    """Run one check and keep its output as its log."""
    outcome = check.inspect(timeout_secs)
    log = store.write_log(check.name, outcome.output)
    return Result(check.name, outcome.status, now_text(), str(log), outcome.summary)


def transition_message(previous: dict[str, Status], results: list[Result]) -> str | None:
    """Name the checks that turned NG (including on their first run) and those that are OK again."""
    broken = [
        result.name for result in results if result.status is Status.NG and previous.get(result.name) is not Status.NG
    ]
    recovered = [
        result.name for result in results if result.status is Status.OK and previous.get(result.name) is Status.NG
    ]
    parts = [f"NG: {', '.join(broken)}"] * bool(broken) + [f"OK again: {', '.join(recovered)}"] * bool(recovered)
    if not parts:
        return None
    return f"{'; '.join(parts)}. Details: {TITLE} status"


def notify(notifier: str, message: str) -> None:
    """Show a macOS notification; a failure is reported on stderr and never stops the run."""
    script = [
        "-e",
        "on run argv",
        "-e",
        "display notification (item 1 of argv) with title (item 2 of argv)",
        "-e",
        "end run",
    ]
    try:
        completed = subprocess.run(
            [notifier, *script, message, TITLE],
            capture_output=True,
            text=True,
            check=False,
            timeout=NOTIFIER_TIMEOUT_SECS,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"{TITLE}: could not notify: {error}", file=sys.stderr)
        return
    if completed.returncode != 0:
        print(f"{TITLE}: could not notify: {completed.stderr.strip()}", file=sys.stderr)


def print_results(results: list[Result]) -> None:
    """Print each check's status, time, and log, with the NG details indented below."""
    for result in results:
        print(f"{result.status}  {result.name}  {result.checked_at}")
        print(f"    log: {result.log}")
        for line in result.summary.splitlines() if result.status is Status.NG else []:
            print(f"    {line}")


def exit_status(results: list[Result]) -> int:
    """Return 0 when every check is OK and 1 otherwise."""
    return 0 if all(result.status is Status.OK for result in results) else 1


def redact(text: str) -> str:
    """Replace GitHub tokens and private keys with a placeholder."""
    for pattern in SECRET_PATTERNS:
        text = pattern.sub(REDACTED, text)
    return text


def now_text() -> str:
    """Return the local time with its offset, to the second."""
    return datetime.now(UTC).astimezone().isoformat(timespec="seconds")


class ResultStore:
    """The results file and per-check logs under the doctor's state directory."""

    def __init__(self, state_dir: Path) -> None:
        self.results_path = state_dir / "results.json"
        self.logs_dir = state_dir / "logs"

    def load(self) -> Report | None:
        """Return the latest results, or None when there are none or they are unreadable."""
        try:
            document = json.loads(self.results_path.read_text())
            results = [Result(**{**check, "status": Status(check["status"])}) for check in document["checks"]]
            return Report(str(document["finished_at"]), results)
        except FileNotFoundError, json.JSONDecodeError, KeyError, TypeError, ValueError:
            return None

    def previous_statuses(self) -> dict[str, Status]:
        """Return each check's status from the latest results."""
        report = self.load()
        return {} if report is None else {result.name: result.status for result in report.results}

    def write_log(self, name: str, output: str) -> Path:
        """Replace the check's log with this run's output."""
        self.logs_dir.mkdir(parents=True, exist_ok=True)
        path = self.logs_dir / f"{name}.log"
        path.write_text(output)
        return path

    def save(self, results: list[Result]) -> None:
        """Replace the results file; readers see the old or the new file, never a partial one."""
        document = {"finished_at": now_text(), "checks": [asdict(result) for result in results]}
        self.results_path.parent.mkdir(parents=True, exist_ok=True)
        temporary = self.results_path.with_name(f".{self.results_path.name}.{os.getpid()}")
        temporary.write_text(json.dumps(document, indent=2) + "\n")
        temporary.replace(self.results_path)


# ============================================================
# Test-suite and command checks
# ============================================================


class OutputFormat(enum.StrEnum):
    """How a command's output is judged beyond its exit status."""

    COMMAND = "command"
    BATS = "bats"
    PYTEST = "pytest"


@dataclass(frozen=True, slots=True)
class CommandCheck:
    """Run a command, such as an existing test suite, and judge its exit status and output."""

    name: str
    argv: list[str]
    cwd: str | None
    output_format: OutputFormat

    def inspect(self, timeout_secs: int) -> Outcome:
        """Run the command; a crash, a timeout, a failed test, or a skipped test is NG."""
        header = f"$ {' '.join(self.argv)}\n(in {self.cwd or Path.cwd()})\n"
        try:
            exit_code, output = run_command(self.argv, self.cwd, timeout_secs)
        except OSError as error:
            return Outcome(Status.NG, f"cannot run {self.argv[0]}: {error}", header + str(error))
        if exit_code is None:
            return Outcome(Status.NG, f"timed out after {timeout_secs} s", header + output)
        problems = self.problems(output)
        if exit_code == 0 and not problems:
            return Outcome(Status.OK, "", header + output)
        summary = problems or last_lines(output) or [f"exited with status {exit_code}"]
        return Outcome(Status.NG, "\n".join(summary[:SUMMARY_LINES]), header + output)

    def problems(self, output: str) -> list[str]:
        """Return the lines that make the output NG even when the command exits 0."""
        match self.output_format:
            case OutputFormat.COMMAND:
                return []
            case OutputFormat.BATS:
                return bats_problems(output)
            case OutputFormat.PYTEST:
                return pytest_problems(output)


def run_command(argv: list[str], cwd: str | None, timeout_secs: int) -> tuple[int | None, str]:
    """Return the exit code and redacted merged output; the code is None when the timeout killed the process group.

    Redacting the whole output before any line is picked keeps a truncated key out of summaries.
    """
    with subprocess.Popen(
        argv,
        cwd=cwd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors="replace",
        start_new_session=True,
    ) as process:
        try:
            output, _ = process.communicate(timeout=timeout_secs)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            output, _ = process.communicate()
            return None, redact(output)
    return process.returncode, redact(output)


def bats_problems(output: str) -> list[str]:
    """Return failed and skipped tests from TAP output, or a note when no test ran."""
    lines = output.splitlines()
    planned = [int(match[1]) for line in lines if (match := re.fullmatch(r"1\.\.(\d+)", line))]
    if not planned or planned[0] == 0:
        return ["no test ran"]
    return [line for line in lines if line.startswith("not ok ") or re.match(r"ok .* # skip\b", line)]


def pytest_problems(output: str) -> list[str]:
    """Return pytest's failed, errored, and skipped test lines, or a note when no test passed."""
    lines = output.splitlines()
    reported = [line for line in lines if line.startswith(("FAILED ", "ERROR ", "SKIPPED "))]
    final = last_lines(output)[-1:] or [""]
    if re.search(r"\b\d+ (?:failed|errors?|skipped)\b", final[0]) and not reported:
        reported = final
    if not re.search(r"\b\d+ passed\b", final[0]):
        reported = [*reported, "no test passed"]
    return reported


def last_lines(output: str) -> list[str]:
    """Return the last non-empty lines of the output."""
    return [line for line in output.splitlines() if line.strip()][-SUMMARY_LINES:]


# ============================================================
# launchd jobs
# ============================================================


@dataclass(frozen=True, slots=True)
class JobReport:
    """One launchd job's state as a log line."""

    healthy: bool
    line: str


@dataclass(frozen=True, slots=True)
class ScheduledJob:
    """A job that runs on an interval and stamps each success through record_success.sh."""

    name: str
    success_file: Path
    max_age_secs: int
    log: str

    def report(self, now: float) -> JobReport:
        """Report the job NG when its last success is missing or older than the maximum age."""
        try:
            stamp = int(self.success_file.read_text().strip())
        except FileNotFoundError:
            return JobReport(False, f"{self.name}: no success recorded in {self.success_file}; see {self.log}")
        except ValueError:
            return JobReport(False, f"{self.name}: unreadable success stamp {self.success_file}")
        age_minutes = int(now - stamp) // 60
        when = datetime.fromtimestamp(stamp, UTC).astimezone().isoformat(timespec="seconds")
        line = f"{self.name}: last success {when} ({age_minutes} min ago)"
        if now - stamp > self.max_age_secs:
            return JobReport(False, f"{line}, over {self.max_age_secs // 60} min; see {self.log}")
        return JobReport(True, line)


@dataclass(frozen=True, slots=True)
class ResidentJob:
    """A job that launchd keeps running."""

    name: str
    label: str
    log: str

    def report(self, launchctl: str) -> JobReport:
        """Report the job NG unless launchd shows it running."""
        state = launchd_state(launchctl, self.label)
        if state == "running":
            return JobReport(True, f"{self.name}: running")
        return JobReport(False, f"{self.name}: {state}; see {self.log}")


def launchd_state(launchctl: str, label: str) -> str:
    """Return the job's top-level launchd state, or why it could not be read."""
    try:
        completed = subprocess.run(
            [launchctl, "print", f"gui/{os.getuid()}/{label}"],
            capture_output=True,
            text=True,
            check=False,
            timeout=LAUNCHCTL_TIMEOUT_SECS,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        return f"launchctl failed: {error}"
    match = re.search(r"^\tstate = (.+)$", completed.stdout, re.MULTILINE)
    if completed.returncode != 0 or match is None:
        reason = (completed.stderr or completed.stdout).strip().splitlines()[:1]
        return f"launchctl print failed: {reason[0] if reason else f'status {completed.returncode}'}"
    return match[1]


@dataclass(frozen=True, slots=True)
class LaunchdCheck:
    """Scheduled jobs must have succeeded recently, and resident jobs must be running."""

    name: str
    launchctl: str
    scheduled: list[ScheduledJob]
    resident: list[ResidentJob]
    # After a wake, launchd starts missed scheduled runs beside the doctor; a stale stamp gets this long to refresh.
    stale_grace_secs: int

    def inspect(self, timeout_secs: int) -> Outcome:
        """Report every job; any unhealthy job makes the check NG."""
        reports = self.scheduled_reports()
        if not all(report.healthy for report in reports) and self.stale_grace_secs > 0:
            time.sleep(self.stale_grace_secs)
            reports = self.scheduled_reports()
        reports += [job.report(self.launchctl) for job in self.resident]
        problems = [report.line for report in reports if not report.healthy]
        output = "".join(f"{'OK' if report.healthy else 'NG'} {report.line}\n" for report in reports)
        return Outcome(Status.NG if problems else Status.OK, "\n".join(problems), output)

    def scheduled_reports(self) -> list[JobReport]:
        """Report each scheduled job's last success as of now."""
        now = time.time()
        return [job.report(now) for job in self.scheduled]


# ============================================================
# Configuration
# ============================================================


def load_config(path: Path) -> Config:
    """Parse the Nix-generated configuration once at the boundary."""
    document = json.loads(path.read_text())
    return Config(
        state_dir=Path(document["state_dir"]),
        notifier=document["notifier"],
        timeout_secs=int(document["timeout_secs"]),
        checks=[parse_check(check) for check in document["checks"]],
    )


def parse_check(document: dict[str, object]) -> Check:
    """Build the check that the entry's kind names."""
    name = str(document["name"])
    if document["kind"] == LAUNCHD_KIND:
        return LaunchdCheck(
            name=name,
            launchctl=str(document["launchctl"]),
            scheduled=[parse_scheduled_job(job) for job in as_list(document["scheduled"])],
            resident=[
                ResidentJob(str(job["name"]), str(job["label"]), str(job["log"]))
                for job in as_list(document["resident"])
            ],
            stale_grace_secs=int(str(document["stale_grace_secs"])),
        )
    cwd = document.get("cwd")
    return CommandCheck(
        name=name,
        argv=[str(argument) for argument in as_list(document["argv"])],
        cwd=None if cwd is None else str(cwd),
        output_format=OutputFormat(document["kind"]),
    )


def parse_scheduled_job(document: dict[str, object]) -> ScheduledJob:
    """Build a scheduled job from its configuration entry."""
    return ScheduledJob(
        name=str(document["name"]),
        success_file=Path(str(document["success_file"])),
        max_age_secs=int(str(document["max_age_secs"])),
        log=str(document["log"]),
    )


def as_list(value: object) -> list:
    """Return a JSON array, rejecting any other value."""
    if not isinstance(value, list):
        raise TypeError(f"expected a list, got {value!r}")
    return value


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
