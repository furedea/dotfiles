#!/usr/bin/env python3
"""Keep the denied T3 MCP tools disabled in T3 Code's Codex app-server JSON-RPC requests."""

from __future__ import annotations

import contextlib
import json
import os
import signal
import subprocess
import sys
import threading
from collections.abc import Sequence
from typing import BinaryIO

DENIED_TOOLS_ENV = "SANDBOX_CODEX_DENIED_TOOLS"
T3_SERVER_PREFIX = "t3-code"
DOTTED_SERVER_PREFIX = "mcp_servers."
FORWARDED_SIGNALS = (signal.SIGHUP, signal.SIGINT, signal.SIGTERM, signal.SIGQUIT)


def load_denied_tools(environment: dict[str, str] | None = None) -> frozenset[str]:
    """Read the wrapper's JSON array of denied tool names and refuse malformed values."""
    raw = (os.environ if environment is None else environment).get(DENIED_TOOLS_ENV)
    if raw is None:
        raise ValueError(f"{DENIED_TOOLS_ENV} is required")
    try:
        value = json.loads(raw)
    except json.JSONDecodeError as error:
        raise ValueError(f"{DENIED_TOOLS_ENV} is not valid JSON") from error
    if not isinstance(value, list) or not all(isinstance(item, str) and item for item in value):
        raise ValueError(f"{DENIED_TOOLS_ENV} must be a JSON array of tool names")
    return frozenset(value)


def deduplicate_items(items: list[object]) -> list[object]:
    """Keep the first occurrence of each string item and every non-string item."""
    result: list[object] = []
    seen: set[str] = set()
    for item in items:
        if not isinstance(item, str):
            result.append(item)
            continue
        if item in seen:
            continue
        seen.add(item)
        result.append(item)
    return result


def merge_disabled_tools(existing: object, denied: frozenset[str]) -> list[object]:
    """Merge denied tools into an existing disabled_tools value."""
    merged = deduplicate_items(existing if isinstance(existing, list) else [])
    seen = {item for item in merged if isinstance(item, str)}
    for tool in sorted(denied):
        if tool not in seen:
            seen.add(tool)
            merged.append(tool)
    return merged


def apply_denied_tools(server: dict[str, object], denied: frozenset[str]) -> bool:
    """Merge denied tools into disabled_tools and remove them from enabled_tools."""
    if not denied:
        return False
    changed = False
    existing = server.get("disabled_tools")
    merged = merge_disabled_tools(existing, denied)
    if existing != merged:
        server["disabled_tools"] = merged
        changed = True
    enabled = server.get("enabled_tools")
    if isinstance(enabled, list):
        filtered = [item for item in enabled if not (isinstance(item, str) and item in denied)]
        if filtered != enabled:
            server["enabled_tools"] = filtered
            changed = True
    return changed


def rewrite_dotted_server(key: str, server: object, denied: frozenset[str]) -> bool:
    """Rewrite one dotted mcp_servers.<name> config entry."""
    if not key.startswith(DOTTED_SERVER_PREFIX):
        return False
    name = key[len(DOTTED_SERVER_PREFIX) :]
    if not name.startswith(T3_SERVER_PREFIX) or "." in name or not isinstance(server, dict):
        return False
    return apply_denied_tools(server, denied)


def rewrite_nested_servers(nested: object, denied: frozenset[str]) -> bool:
    """Rewrite a nested mcp_servers object."""
    if not isinstance(nested, dict):
        return False
    changed = False
    for name, server in nested.items():
        if isinstance(name, str) and name.startswith(T3_SERVER_PREFIX) and isinstance(server, dict):
            changed = apply_denied_tools(server, denied) or changed
    return changed


def rewrite_config(config: object, denied: frozenset[str]) -> bool:
    """Rewrite every T3 Code MCP server entry in a Codex app-server config object."""
    if not isinstance(config, dict):
        return False
    changed = rewrite_nested_servers(config.get("mcp_servers"), denied)
    for key, server in config.items():
        if isinstance(key, str) and rewrite_dotted_server(key, server, denied):
            changed = True
    return changed


def rewrite_line(line: bytes, denied: frozenset[str]) -> bytes:
    """Rewrite one JSON-RPC line, returning unrelated or malformed input byte for byte."""
    ending = b""
    body = line
    if body.endswith(b"\r\n"):
        ending = b"\r\n"
        body = body[:-2]
    elif body.endswith(b"\n"):
        ending = b"\n"
        body = body[:-1]
    try:
        message = json.loads(body.decode("utf-8"))
    except UnicodeDecodeError, json.JSONDecodeError:
        return line
    if not isinstance(message, dict):
        return line
    params = message.get("params")
    if not isinstance(params, dict):
        return line
    config = params.get("config")
    if not isinstance(config, dict) or not rewrite_config(config, denied):
        return line
    return json.dumps(message, separators=(",", ":"), ensure_ascii=False).encode("utf-8") + ending


def write_all(descriptor: int, payload: bytes) -> None:
    """Write every byte to a pipe descriptor without buffering."""
    view = memoryview(payload)
    while view:
        written = os.write(descriptor, view)
        view = view[written:]


def forward_complete_lines(pending: bytearray, destination_fd: int, denied: frozenset[str]) -> None:
    """Rewrite and forward every complete line currently buffered."""
    while (newline := pending.find(b"\n")) >= 0:
        line = bytes(pending[: newline + 1])
        del pending[: newline + 1]
        write_all(destination_fd, rewrite_line(line, denied))


def read_input(source_fd: int, destination_fd: int, denied: frozenset[str]) -> None:
    """Read stdin chunks, forwarding each complete line as soon as it arrives."""
    pending = bytearray()
    while True:
        chunk = os.read(source_fd, 65536)
        if not chunk:
            break
        pending.extend(chunk)
        forward_complete_lines(pending, destination_fd, denied)
    if pending:
        write_all(destination_fd, rewrite_line(bytes(pending), denied))


def pump_input(source_fd: int, child_stdin: BinaryIO, denied: frozenset[str]) -> None:
    """Read T3's JSON-RPC lines, rewrite each one, and write it to the agent immediately."""
    with contextlib.suppress(BrokenPipeError, OSError, ValueError):
        read_input(source_fd, child_stdin.fileno(), denied)
    with contextlib.suppress(BrokenPipeError, OSError, ValueError):
        child_stdin.close()


def forward_signal(child: subprocess.Popen[bytes], signum: int, _frame: object) -> None:
    """Pass a termination signal to the Codex app-server child."""
    try:
        child.send_signal(signum)
    except ProcessLookupError:
        pass


def run_child(arguments: Sequence[str], denied: frozenset[str]) -> int:
    """Spawn an agent, filter stdin for its lifetime, and preserve its exit status or signal."""
    child = subprocess.Popen(list(arguments), stdin=subprocess.PIPE, bufsize=0)
    if child.stdin is None:
        raise RuntimeError("the agent stdin pipe was not created")
    previous_handlers: dict[signal.Signals, object] = {}
    for signum in FORWARDED_SIGNALS:
        previous_handlers[signum] = signal.signal(signum, lambda number, frame: forward_signal(child, number, frame))
    pump = threading.Thread(target=pump_input, args=(sys.stdin.fileno(), child.stdin, denied), daemon=True)
    pump.start()
    try:
        returncode = child.wait()
    finally:
        for signum, handler in previous_handlers.items():
            signal.signal(signum, handler)
    if returncode < 0:
        signum = -returncode
        os.kill(os.getpid(), signum)
        return 128 + signum
    return returncode


def main(argv: Sequence[str]) -> int:
    """Run the filter around the agent binary named by argv[1:]."""
    if len(argv) < 2:
        print("filter_app_server: an agent binary is required", file=sys.stderr)
        return 2
    try:
        denied = load_denied_tools()
    except ValueError as error:
        print(f"filter_app_server: {error}", file=sys.stderr)
        return 1
    return run_child(argv[1:], denied)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
