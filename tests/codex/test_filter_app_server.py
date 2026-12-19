"""The T3 Codex app-server filter keeps the denied T3 MCP tools disabled in runtime config."""

import json
import os
import signal
import subprocess
import sys
import textwrap
import time
from pathlib import Path
from types import ModuleType
from typing import Any

import pytest
from hypothesis import given
from hypothesis import strategies as st
from tests.runtime import REPO_ROOT, load_script_module

SCRIPT = "scripts/codex/filter_app_server.py"
DENIED = frozenset({"pull_request_merge", "request_secret", "tool_call"})
ALLOWED = ("delegate_task", "orchestrator_capabilities", "pull_request_read")


@pytest.fixture(scope="module")
def filter_module() -> ModuleType:
    return load_script_module(SCRIPT, "filter_codex_app_server")


def config_message(config: dict[str, Any], method: str = "thread/start") -> bytes:
    payload = {
        "jsonrpc": "2.0",
        "id": 4,
        "method": method,
        "params": {"threadId": "thread:1", "config": config},
    }
    return json.dumps(payload, separators=(",", ":")).encode() + b"\n"


def rewritten_config(
    filter_module: ModuleType, config: dict[str, Any], method: str = "thread/start"
) -> dict[str, Any]:
    output = filter_module.rewrite_line(config_message(config, method), DENIED)
    message = json.loads(output)
    return message["params"]["config"]


def write_agent(path: Path, body: str) -> Path:
    path.write_text(f"#!{sys.executable} -I\n" + textwrap.dedent(body))
    path.chmod(0o700)
    return path


def run_filter(agent: Path, lines: bytes) -> subprocess.CompletedProcess[bytes]:
    environment = os.environ.copy()
    environment["SANDBOX_CODEX_DENIED_TOOLS"] = json.dumps(sorted(DENIED))
    return subprocess.run(
        [sys.executable, "-I", "-B", str(REPO_ROOT / SCRIPT), str(agent)],
        input=lines,
        capture_output=True,
        env=environment,
        timeout=10,
        check=False,
    )


def test_thread_start_merges_denied_tools_into_disabled_tools(filter_module: ModuleType) -> None:
    config = rewritten_config(
        filter_module,
        {
            "mcp_servers.t3-code": {
                "url": "http://127.0.0.1:3774/mcp",
                "disabled_tools": ["t3_thread_wait", "pull_request_merge", "t3_thread_wait"],
            }
        },
    )

    server = config["mcp_servers.t3-code"]
    assert server["url"] == "http://127.0.0.1:3774/mcp"
    assert server["disabled_tools"][:2] == ["t3_thread_wait", "pull_request_merge"]
    assert set(DENIED) <= set(server["disabled_tools"])
    assert len(server["disabled_tools"]) == len(set(server["disabled_tools"]))
    assert not (set(ALLOWED) & set(server["disabled_tools"]))


def test_thread_resume_strips_denied_tools_from_enabled_tools(filter_module: ModuleType) -> None:
    config = rewritten_config(
        filter_module,
        {
            "mcp_servers.t3-code-direct": {
                "url": "http://127.0.0.1:3774/mcp",
                "headers": {"t3-direct-tools": "1"},
                "enabled_tools": ["delegate_task", "pull_request_merge", "tool_call", "orchestrator_capabilities"],
            }
        },
        method="thread/resume",
    )

    server = config["mcp_servers.t3-code-direct"]
    assert server["enabled_tools"] == ["delegate_task", "orchestrator_capabilities"]
    assert set(DENIED) <= set(server["disabled_tools"])
    assert server["headers"] == {"t3-direct-tools": "1"}


def test_nested_mcp_servers_config_is_filtered(filter_module: ModuleType) -> None:
    config = rewritten_config(
        filter_module,
        {
            "mcp_servers": {
                "t3-code": {"url": "http://t3", "disabled_tools": ["t3_thread_wait"]},
                "t3-code-direct": {"url": "http://t3", "enabled_tools": ["delegate_task", "request_secret"]},
                "other": {"url": "http://other", "disabled_tools": []},
            }
        },
        method="thread/fork",
    )

    assert set(DENIED) <= set(config["mcp_servers"]["t3-code"]["disabled_tools"])
    assert config["mcp_servers"]["t3-code-direct"]["enabled_tools"] == ["delegate_task"]
    assert set(DENIED) <= set(config["mcp_servers"]["t3-code-direct"]["disabled_tools"])
    assert config["mcp_servers"]["other"] == {"url": "http://other", "disabled_tools": []}


def test_missing_disabled_tools_is_created_and_other_servers_are_untouched(filter_module: ModuleType) -> None:
    config = rewritten_config(
        filter_module,
        {
            "mcp_servers.t3-code": {"url": "http://t3", "tool_timeout_sec": 3900},
            "mcp_servers.other": {"url": "http://other"},
        },
    )

    assert config["mcp_servers.t3-code"]["tool_timeout_sec"] == 3900
    assert set(DENIED) <= set(config["mcp_servers.t3-code"]["disabled_tools"])
    assert config["mcp_servers.other"] == {"url": "http://other"}


def test_tool_call_proxy_is_disabled(filter_module: ModuleType) -> None:
    config = rewritten_config(
        filter_module,
        {"mcp_servers.t3-code": {"url": "http://t3", "enabled_tools": ["tool_call", "delegate_task"]}},
    )

    server = config["mcp_servers.t3-code"]
    assert "tool_call" in server["disabled_tools"]
    assert server["enabled_tools"] == ["delegate_task"]


@pytest.mark.parametrize(
    "line",
    [
        b'{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"read"}}\n',
        b'{"jsonrpc":"2.0","id":2,"method":"thread/start","params":{"config":{"model":"gpt"}}}\n',
        b"not json\n",
        b'["not an object"]\n',
        b'{"jsonrpc":"2.0"}\r\n',
        b"",
    ],
)
def test_unrelated_and_malformed_lines_pass_through_unchanged(filter_module: ModuleType, line: bytes) -> None:
    assert filter_module.rewrite_line(line, DENIED) == line


def test_messages_with_config_are_reserialized_only_when_changed(filter_module: ModuleType) -> None:
    unchanged = config_message({"mcp_servers.other": {"url": "http://other"}})
    assert filter_module.rewrite_line(unchanged, DENIED) == unchanged

    changed = config_message({"mcp_servers.t3-code": {"url": "http://t3"}})
    assert filter_module.rewrite_line(changed, DENIED) != changed
    assert json.loads(filter_module.rewrite_line(changed, DENIED))["params"]["config"]["mcp_servers.t3-code"][
        "disabled_tools"
    ]


@pytest.mark.parametrize(
    ("raw", "expected"),
    [
        (json.dumps(sorted(DENIED)), DENIED),
        (None, ValueError),
        ("not json", ValueError),
        (json.dumps(["pull_request_merge", 1]), ValueError),
        (json.dumps({"denied": ["pull_request_merge"]}), ValueError),
    ],
)
def test_denied_tools_are_read_from_valid_json_array_and_invalid_values_refuse_to_run(
    filter_module: ModuleType, raw: str | None, expected: frozenset[str] | type[ValueError]
) -> None:
    environment = {} if raw is None else {"SANDBOX_CODEX_DENIED_TOOLS": raw}
    if expected is ValueError:
        with pytest.raises(ValueError):
            filter_module.load_denied_tools(environment)
    else:
        assert filter_module.load_denied_tools(environment) == expected


@given(
    existing_disabled=st.lists(st.sampled_from(sorted(DENIED) + list(ALLOWED) + ["t3_thread_wait"]), max_size=8),
    enabled=st.lists(st.sampled_from(sorted(DENIED) + list(ALLOWED)), max_size=8),
    include_enabled=st.booleans(),
    method=st.sampled_from(["thread/start", "thread/resume", "thread/fork"]),
)
def test_filter_is_idempotent_and_keeps_denied_tools_absent_from_exposed_lists(
    filter_module: ModuleType,
    existing_disabled: list[str],
    enabled: list[str],
    include_enabled: bool,
    method: str,
) -> None:
    server: dict[str, object] = {"url": "http://t3", "disabled_tools": existing_disabled}
    if include_enabled:
        server["enabled_tools"] = enabled
    first = filter_module.rewrite_line(config_message({"mcp_servers.t3-code": server}, method), DENIED)
    parsed = json.loads(first)

    filtered = parsed["params"]["config"]["mcp_servers.t3-code"]
    assert DENIED <= set(filtered["disabled_tools"])
    if include_enabled:
        assert not (DENIED & set(filtered["enabled_tools"]))
    assert filter_module.rewrite_line(first, DENIED) == first


@pytest.mark.stateful
def test_process_rewrites_stdin_and_preserves_stdout_stderr_and_exit_status(tmp_path: Path) -> None:
    agent = write_agent(
        tmp_path / "agent",
        """
        import sys
        for line in sys.stdin:
            sys.stdout.write("agent:" + line)
            sys.stdout.flush()
        sys.stderr.write("agent-stderr\\n")
        sys.stderr.flush()
        raise SystemExit(7)
        """,
    )
    lines = config_message({"mcp_servers.t3-code": {"url": "http://t3"}}) + b"not json\n"

    result = run_filter(agent, lines)

    assert result.returncode == 7
    assert result.stderr == b"agent-stderr\n"
    output_lines = result.stdout.splitlines(keepends=True)
    rewritten = json.loads(output_lines[0].removeprefix(b"agent:"))
    server = rewritten["params"]["config"]["mcp_servers.t3-code"]
    assert set(DENIED) <= set(server["disabled_tools"])
    assert output_lines[1] == b"agent:not json\n"


@pytest.mark.stateful
def test_process_flushes_each_rewritten_line_without_closing_stdin(tmp_path: Path) -> None:
    agent = write_agent(
        tmp_path / "agent",
        """
        import sys
        for line in sys.stdin:
            sys.stdout.write(line)
            sys.stdout.flush()
        """,
    )
    environment = os.environ | {"SANDBOX_CODEX_DENIED_TOOLS": json.dumps(sorted(DENIED))}
    process = subprocess.Popen(
        [sys.executable, "-I", "-B", str(REPO_ROOT / SCRIPT), str(agent)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=environment,
    )
    try:
        assert process.stdin is not None
        assert process.stdout is not None
        process.stdin.write(config_message({"mcp_servers.t3-code": {"url": "http://t3"}}))
        process.stdin.flush()
        response = json.loads(process.stdout.readline())
        assert "tool_call" in response["params"]["config"]["mcp_servers.t3-code"]["disabled_tools"]
    finally:
        if process.stdin is not None:
            process.stdin.close()
        process.wait(timeout=5)


@pytest.mark.stateful
def test_process_exits_when_child_exits_before_stdin_closes(tmp_path: Path) -> None:
    agent = write_agent(tmp_path / "agent", 'print("help")\n')
    environment = os.environ | {"SANDBOX_CODEX_DENIED_TOOLS": json.dumps(sorted(DENIED))}
    process = subprocess.Popen(
        [sys.executable, "-I", "-B", str(REPO_ROOT / SCRIPT), str(agent)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=environment,
    )
    try:
        assert process.stdout is not None
        assert process.stdout.readline() == b"help\n"
        assert process.wait(timeout=5) == 0
    finally:
        if process.stdin is not None:
            process.stdin.close()


@pytest.mark.stateful
@pytest.mark.parametrize("denied", [None, "not json", '["ok", 1]'])
def test_process_refuses_to_start_without_a_valid_denied_tools_list(tmp_path: Path, denied: str | None) -> None:
    marker = tmp_path / "started"
    agent = write_agent(tmp_path / "agent", f'open({str(marker)!r}, "w").write("started")\n')
    environment = os.environ.copy()
    environment.pop("SANDBOX_CODEX_DENIED_TOOLS", None)
    if denied is not None:
        environment["SANDBOX_CODEX_DENIED_TOOLS"] = denied
    result = subprocess.run(
        [sys.executable, "-I", "-B", str(REPO_ROOT / SCRIPT), str(agent)],
        input=b"",
        capture_output=True,
        env=environment,
        timeout=10,
        check=False,
    )

    assert result.returncode != 0
    assert b"SANDBOX_CODEX_DENIED_TOOLS" in result.stderr
    assert not marker.exists()


@pytest.mark.stateful
def test_process_forwards_termination_signal_to_the_child(tmp_path: Path) -> None:
    pid_file = tmp_path / "child.pid"
    agent = write_agent(
        tmp_path / "agent",
        f"""
        import os, time
        open({str(pid_file)!r}, "w").write(str(os.getpid()))
        time.sleep(60)
        """,
    )
    environment = os.environ | {"SANDBOX_CODEX_DENIED_TOOLS": json.dumps(sorted(DENIED))}
    process = subprocess.Popen(
        [sys.executable, "-I", "-B", str(REPO_ROOT / SCRIPT), str(agent)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=environment,
    )
    try:
        deadline = time.monotonic() + 5
        while not pid_file.exists() and time.monotonic() < deadline:
            time.sleep(0.02)
        assert pid_file.exists()
        child_pid = int(pid_file.read_text())
        process.send_signal(signal.SIGTERM)
        assert process.wait(timeout=5) == -signal.SIGTERM
        with pytest.raises(ProcessLookupError):
            os.kill(child_pid, 0)
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=5)
