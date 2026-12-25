#!/usr/bin/env python3
"""Live MCP tool-list probe, compared with the MCP policy and the agent allowlists.

--live starts or contacts the servers in the managed MCP template, sends only initialize,
notifications/initialized, and tools/list, and writes no files. --self-test uses only fake stdio
servers, loopback HTTP fixtures, and an injected environment.

Server data is untrusted: only restricted names, versions, and schema property names are printed,
never raw error text, descriptions, URLs, or key values.

Exit codes: 1 for an unclassified live tool, 2 for bad input, 130 when interrupted, 0 otherwise.
An unverified server does not fail the run.
"""

from __future__ import annotations

import argparse
import contextlib
import http.client
import io
import json
import os
import re
import selectors
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from collections.abc import Callable, Generator, Mapping
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import IO, TextIO, cast
from urllib.parse import urljoin, urlsplit

ROOT = Path(__file__).resolve().parents[2]

PROTOCOL_VERSION = "2025-06-18"
CLIENT_INFO = {"name": "mcp-probe", "version": "0"}
USER_AGENT = "mcp-probe/0"
BASE_ENV = ("PATH", "HOME", "LANG", "TMPDIR")
NEVER_STARTED = {"codegraph": "never started"}
AUTO_ALLOWED = ("read-only", "conditional-read", "trusted-mutation")
LOOPBACK_HOSTS = ("127.0.0.1", "localhost", "::1")
SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)

MAX_BYTES = 8 * 1024 * 1024
MAX_PAGES = 30
MAX_TOOLS = 500
MAX_PROPERTIES = 300
MAX_SCHEMA_DEPTH = 16
MAX_SCHEMA_ENTRIES = 4096
MAX_CURSOR = 4096

VAR_REF = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}")
TOOL_NAME = re.compile(r"[A-Za-z0-9_.-]{1,128}")
PROPERTY_NAME = re.compile(r"[A-Za-z0-9_.$@-]{1,64}")
VERSION = re.compile(r"[A-Za-z0-9_.+-]{1,40}")
HEADER_TOKEN = re.compile(r"[\x21-\x7e]{1,1024}")


@dataclass(frozen=True)
class Limits:
    request: float = 90.0
    server: float = 180.0
    grace: float = 5.0
    max_bytes: int = MAX_BYTES


DEFAULT_LIMITS = Limits()
TEST_LIMITS = Limits(request=10, server=20, grace=0.3)


class BadInput(Exception):
    """A repository input is missing or malformed; the message names the input only."""


class Unverified(Exception):
    """The server could not be verified; the message is a fixed failure class."""


@dataclass
class Listing:
    version: object
    tools: list[dict]


def deadline_in(seconds: float, overall: float) -> float:
    return min(time.monotonic() + seconds, overall)


def remaining(deadline: float) -> float:
    left = deadline - time.monotonic()
    if left <= 0:
        raise Unverified("timeout")
    return left


def rpc_message(ident: int | None, method: str, params: dict | None = None) -> dict:
    message: dict = {"jsonrpc": "2.0", "method": method}
    if ident is not None:
        message["id"] = ident
    if params is not None:
        message["params"] = params
    return message


def matching_response(raw: bytes, ident: int) -> dict | None:
    try:
        data = json.loads(raw)
    except (ValueError, RecursionError):
        return None
    if not isinstance(data, dict) or data.get("id") != ident or "method" in data:
        return None
    return data if "result" in data or "error" in data else None


def result_of(response: dict) -> dict:
    if "error" in response:
        raise Unverified("RPC error")
    result = response.get("result")
    if not isinstance(result, dict):
        raise Unverified("invalid response")
    return result


def collect(request: Callable[[int, str, dict], dict], notify: Callable[[str], None]) -> Listing:
    info = request(
        1, "initialize", {"protocolVersion": PROTOCOL_VERSION, "capabilities": {}, "clientInfo": CLIENT_INFO}
    )
    notify("notifications/initialized")
    server_info = info.get("serverInfo")
    version = server_info.get("version") if isinstance(server_info, dict) else None
    tools: list[dict] = []
    cursor: str | None = None
    for page in range(MAX_PAGES):
        result = request(page + 2, "tools/list", {"cursor": cursor} if cursor else {})
        batch = result.get("tools")
        if not isinstance(batch, list) or not all(isinstance(tool, dict) for tool in batch):
            raise Unverified("invalid response")
        tools += batch
        if len(tools) > MAX_TOOLS:
            raise Unverified("listing too long")
        cursor = result.get("nextCursor")
        if not cursor:
            return Listing(version, tools)
        if not isinstance(cursor, str) or len(cursor) > MAX_CURSOR:
            raise Unverified("invalid response")
    raise Unverified("listing too long")


# stdio transport


@contextlib.contextmanager
def deferred_signals() -> Generator[list[int], None, None]:
    """Hold termination signals so a new process cannot escape before its cleanup is armed."""
    pending: list[int] = []
    previous = {number: signal.signal(number, lambda received, _frame: pending.append(received)) for number in SIGNALS}
    try:
        yield pending
    finally:
        for number, handler in previous.items():
            signal.signal(number, handler)


def group_alive(group: int) -> bool:
    try:
        os.killpg(group, 0)
    except (ProcessLookupError, PermissionError):
        return False
    return True


def stop_group(process: subprocess.Popen, grace: float) -> None:
    with deferred_signals() as pending:
        for number in (signal.SIGTERM, signal.SIGKILL):
            try:
                os.killpg(process.pid, number)
            except (ProcessLookupError, PermissionError):
                break
            end = time.monotonic() + grace
            while time.monotonic() < end:
                process.poll()
                if not group_alive(process.pid):
                    break
                time.sleep(0.02)
            if not group_alive(process.pid):
                break
        with contextlib.suppress(subprocess.TimeoutExpired):
            process.wait(timeout=grace)
        for stream in (process.stdin, process.stdout):
            if stream:
                stream.close()
    if pending:
        raise KeyboardInterrupt


class StdioSession:
    """Newline-delimited JSON-RPC over non-blocking pipes, so every wait honors its deadline."""

    def __init__(self, process: subprocess.Popen, limits: Limits) -> None:
        self.limits = limits
        self.overall = time.monotonic() + limits.server
        self.stdin = cast(IO[bytes], process.stdin).fileno()
        self.stdout = cast(IO[bytes], process.stdout).fileno()
        os.set_blocking(self.stdin, False)
        os.set_blocking(self.stdout, False)
        self.buffer = bytearray()
        self.scanned = 0
        self.received = 0

    def wait(self, fd: int, event: int, deadline: float) -> None:
        with selectors.DefaultSelector() as selector:
            selector.register(fd, event)
            while not selector.select(min(remaining(deadline), 0.5)):
                pass

    def send(self, message: dict, deadline: float) -> None:
        data = memoryview((json.dumps(message) + "\n").encode())
        while data:
            self.wait(self.stdin, selectors.EVENT_WRITE, deadline)
            try:
                data = data[os.write(self.stdin, data) :]
            except BlockingIOError:
                continue
            except OSError:
                raise Unverified("server exited") from None

    def line(self, deadline: float) -> bytes:
        while True:
            remaining(deadline)
            end = self.buffer.find(b"\n", self.scanned)
            if end >= 0:
                line = bytes(self.buffer[:end])
                del self.buffer[: end + 1]
                self.scanned = 0
                return line
            self.scanned = len(self.buffer)
            self.wait(self.stdout, selectors.EVENT_READ, deadline)
            try:
                chunk = os.read(self.stdout, 65536)
            except BlockingIOError:
                continue
            if not chunk:
                raise Unverified("server exited")
            self.received += len(chunk)
            if self.received > self.limits.max_bytes:
                raise Unverified("response too large")
            self.buffer += chunk

    def request(self, ident: int, method: str, params: dict) -> dict:
        deadline = deadline_in(self.limits.request, self.overall)
        self.send(rpc_message(ident, method, params), deadline)
        while True:
            response = matching_response(self.line(deadline), ident)
            if response is not None:
                return result_of(response)

    def notify(self, method: str) -> None:
        self.send(rpc_message(None, method), deadline_in(self.limits.request, self.overall))


def probe_stdio(entry: dict, declared: dict[str, str], environ: Mapping[str, str], limits: Limits) -> Listing:
    env = {name: environ[name] for name in BASE_ENV if name in environ}
    env.update(declared)
    with tempfile.TemporaryDirectory(prefix="mcp-probe-", ignore_cleanup_errors=True) as folder:
        process = None
        try:
            with deferred_signals() as pending:
                try:
                    process = subprocess.Popen(
                        [entry["command"], *entry.get("args", [])],
                        cwd=folder,
                        env=env,
                        stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE,
                        stderr=subprocess.DEVNULL,
                        start_new_session=True,
                        bufsize=0,
                    )
                except FileNotFoundError:
                    raise Unverified("command not found") from None
                except (OSError, ValueError):
                    raise Unverified("start failed") from None
            if pending:
                raise KeyboardInterrupt
            session = StdioSession(process, limits)
            return collect(session.request, session.notify)
        finally:
            if process is not None:
                stop_group(process, limits.grace)


# HTTP transport


def origin(url: str) -> tuple[str, str | None, int | None]:
    parts = urlsplit(url)
    default = {"http": 80, "https": 443}.get(parts.scheme)
    return parts.scheme, parts.hostname, parts.port if parts.port is not None else default


def redirect_target(url: str, status: int, location: str | None) -> str:
    try:
        target = urljoin(url, location) if location else ""
        same = bool(target) and origin(target) == origin(url)
        userinfo = "@" in urlsplit(target).netloc
    except ValueError:
        raise Unverified("redirect not allowed (not followed)") from None
    if target and not same:
        raise Unverified("redirect to another origin (not followed, no credential sent)")
    if status not in (307, 308) or not target or userinfo:
        raise Unverified("redirect not allowed (not followed)")
    return target


@contextlib.contextmanager
def http_post(url: str, body: bytes, headers: dict, deadline: float) -> Generator[http.client.HTTPResponse, None, None]:
    """One POST without redirect or proxy handling. A watchdog enforces the deadline against slow trickles."""
    parts = urlsplit(url)
    kind = http.client.HTTPSConnection if parts.scheme == "https" else http.client.HTTPConnection
    connection = kind(cast(str, parts.hostname), parts.port, timeout=remaining(deadline))
    watchdog = None
    try:
        connection.connect()
        # Kept apart because http.client drops connection.sock once a response closes the connection.
        sock = connection.sock

        def expire() -> None:
            with contextlib.suppress(OSError):
                socket.socket.shutdown(sock, socket.SHUT_RDWR)

        watchdog = threading.Timer(remaining(deadline), expire)
        watchdog.daemon = True
        watchdog.start()
        target = (parts.path or "/") + (f"?{parts.query}" if parts.query else "")
        connection.request("POST", target, body, headers)
        with connection.getresponse() as response:
            yield response
    except (OSError, http.client.HTTPException) as error:
        if isinstance(error, TimeoutError) or time.monotonic() >= deadline:
            raise Unverified("timeout") from None
        raise Unverified("connection failed") from None
    finally:
        if watchdog:
            watchdog.cancel()
        connection.close()


class HttpSession:
    def __init__(self, url: str, headers: dict[str, str], limits: Limits) -> None:
        self.url = url
        self.limits = limits
        self.overall = time.monotonic() + limits.server
        self.headers = {
            **headers,
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
            "User-Agent": USER_AGENT,
        }
        self.session: dict[str, str] = {}

    def post(self, message: dict) -> dict | None:
        deadline = deadline_in(self.limits.request, self.overall)
        body = json.dumps(message).encode()
        url = self.url
        for hop in range(2):
            with http_post(url, body, {**self.headers, **self.session}, deadline) as response:
                status = response.status
                if 300 <= status < 400:
                    if hop:
                        raise Unverified("redirect not allowed (not followed)")
                    url = redirect_target(url, status, response.getheader("location"))
                    continue
                if status in (401, 403):
                    raise Unverified("auth required")
                if not 200 <= status < 300:
                    raise Unverified(f"HTTP error {int(status)}")
                session_id = response.getheader("mcp-session-id")
                if session_id:
                    if not HEADER_TOKEN.fullmatch(session_id):
                        raise Unverified("invalid response")
                    self.session["Mcp-Session-Id"] = session_id
                if "id" not in message:
                    return None
                content_type = response.getheader("content-type", "")
                found = (
                    self.read_events(response, message["id"], deadline)
                    if "text/event-stream" in content_type.lower()
                    else matching_response(self.read_body(response, deadline), message["id"])
                )
                remaining(deadline)
                if found is None:
                    raise Unverified("invalid response")
                return found
        raise Unverified("redirect not allowed (not followed)")

    def read_body(self, response: http.client.HTTPResponse, deadline: float) -> bytes:
        body = bytearray()
        while chunk := response.read1(65536):
            remaining(deadline)
            body += chunk
            if len(body) > self.limits.max_bytes:
                raise Unverified("response too large")
        return bytes(body)

    def read_events(self, response: http.client.HTTPResponse, ident: int, deadline: float) -> dict | None:
        data: list[bytes] = []
        total = 0
        while True:
            line = response.readline(self.limits.max_bytes + 1)
            remaining(deadline)
            total += len(line)
            if total > self.limits.max_bytes:
                raise Unverified("response too large")
            stripped = line.rstrip(b"\r\n")
            if stripped.startswith(b"data:"):
                data.append(stripped[5:].removeprefix(b" "))
            elif not stripped and data:
                found = matching_response(b"\n".join(data), ident)
                if found is not None:
                    return found
                data = []
            if not line:
                return None

    def request(self, ident: int, method: str, params: dict) -> dict:
        response = self.post(rpc_message(ident, method, params))
        result = result_of(cast(dict, response))
        if method == "initialize":
            negotiated = result.get("protocolVersion")
            valid = isinstance(negotiated, str) and VERSION.fullmatch(negotiated)
            self.session["MCP-Protocol-Version"] = negotiated if valid else PROTOCOL_VERSION
        return result

    def notify(self, method: str) -> None:
        self.post(rpc_message(None, method))


def probe_http(entry: dict, declared: dict[str, str], limits: Limits) -> Listing:
    url = entry["url"]
    parts = urlsplit(url)
    if parts.scheme != "https" and parts.hostname not in LOOPBACK_HOSTS:
        raise Unverified("insecure URL (not contacted)")
    session = HttpSession(url, declared, limits)
    return collect(session.request, session.notify)


# Inputs


def load_json(path: Path, label: str) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError, RecursionError):
        raise BadInput(f"{label} is unreadable or invalid") from None
    if not isinstance(data, dict):
        raise BadInput(f"{label} is unreadable or invalid")
    return data


def is_string_map(value: object) -> bool:
    return isinstance(value, dict) and all(isinstance(item, str) for item in value.values())


def valid_references(value: str) -> bool:
    return "${" not in VAR_REF.sub("", value)


def load_template(path: Path) -> dict[str, dict]:
    servers = load_json(path, "MCP template").get("mcpServers")
    if not isinstance(servers, dict) or not servers:
        raise BadInput("MCP template has no servers")
    for entry in servers.values():
        if not isinstance(entry, dict) or entry.get("type") not in ("stdio", "http"):
            raise BadInput("MCP template has an unsupported server entry")
        if entry["type"] == "stdio":
            args = entry.get("args", [])
            declared = entry.get("env", {})
            fixed = [entry.get("command"), *args] if isinstance(args, list) else [None]
        else:
            declared = entry.get("headers", {})
            fixed = [entry.get("url")]
        # ${VAR} is expanded only in env and header values; any other form would be sent literally.
        if not all(isinstance(item, str) and item and "${" not in item for item in fixed):
            raise BadInput("MCP template has an unsupported server entry")
        if not is_string_map(declared) or not all(valid_references(value) for value in declared.values()):
            raise BadInput("MCP template has an unsupported server entry")
        if entry["type"] == "http":
            try:
                scheme, host, _port = origin(entry["url"])
            except ValueError:
                scheme, host = "", None
            if scheme not in ("http", "https") or not host:
                raise BadInput("MCP template has an unsupported server URL")
    return servers


def load_policy(path: Path) -> dict[str, dict[str, str]]:
    servers = load_json(path, "MCP policy").get("servers")
    if not isinstance(servers, dict) or not servers:
        raise BadInput("MCP policy has no servers")
    policy: dict[str, dict[str, str]] = {}
    for name, server in servers.items():
        tools = server.get("tools") if isinstance(server, dict) else None
        if not is_string_map(tools):
            raise BadInput("MCP policy has an invalid server entry")
        policy[name] = cast("dict[str, str]", tools)
    return policy


def load_oauth_servers(path: Path) -> set[str]:
    capabilities = load_json(path, "capability registry").get("capabilities")
    if not isinstance(capabilities, list):
        raise BadInput("capability registry has no capabilities")
    servers = set()
    for capability in capabilities:
        mcp = capability.get("mcp") if isinstance(capability, dict) else None
        if isinstance(mcp, dict) and mcp.get("auth") == "oauth" and isinstance(mcp.get("server"), str):
            servers.add(mcp["server"])
    return servers


def load_allowlists(folder: Path) -> dict[str, set[str]]:
    allowed: dict[str, set[str]] = {}
    found = False
    try:
        for path in sorted(folder.glob("b-*.md")):
            for line in path.read_text(encoding="utf-8").splitlines():
                if not line.startswith("tools:"):
                    continue
                found = True
                for item in line.removeprefix("tools:").split(","):
                    parts = item.strip().split("__", 2)
                    if len(parts) == 3 and parts[0] == "mcp":
                        allowed.setdefault(parts[1], set()).add(parts[2])
                break
    except (OSError, ValueError):
        raise BadInput("agent allowlists are unreadable") from None
    if not found:
        raise BadInput("no agent allowlists were found")
    return allowed


# Report


def contains_secret(value: str, secrets: list[str]) -> bool:
    return any(secret in value for secret in secrets)


def tool_names(listing: Listing, secrets: list[str]) -> dict[str, dict]:
    tools = {}
    for tool in listing.tools:
        name = tool.get("name")
        if not isinstance(name, str) or not TOOL_NAME.fullmatch(name) or contains_secret(name, secrets):
            raise Unverified("invalid tool name")
        tools[name] = tool
    return tools


def safe_version(version: object, secrets: list[str]) -> str:
    if isinstance(version, str) and VERSION.fullmatch(version) and not contains_secret(version, secrets):
        return version
    return "unknown version"


def schema_children(schema: object) -> Generator[tuple[str, object, object], None, None]:
    if not isinstance(schema, dict):
        return
    properties = schema.get("properties")
    if isinstance(properties, dict):
        for name, child in properties.items():
            yield "property", name, child
    for key in ("anyOf", "oneOf", "allOf", "items", "prefixItems"):
        children = schema.get(key)
        kind = "item" if key in ("items", "prefixItems") else "branch"
        if isinstance(children, list):
            for child in children:
                yield kind, None, child
        elif key == "items" and isinstance(children, dict):
            yield kind, None, children


def property_names(tool: dict, secrets: list[str]) -> str:
    names: dict[str, None] = {}
    entries = 0
    truncated = False

    def visit(schema: object, prefix: str, depth: int) -> bool:
        nonlocal entries, truncated
        for kind, name, child in schema_children(schema):
            if entries == MAX_SCHEMA_ENTRIES:
                truncated = True
                return False
            entries += 1
            if depth == MAX_SCHEMA_DEPTH:
                truncated = True
                break
            path = prefix
            if kind == "item":
                path += "[]"
            elif kind == "property":
                segment = (
                    name
                    if isinstance(name, str) and PROPERTY_NAME.fullmatch(name) and not contains_secret(name, secrets)
                    else "(omitted)"
                )
                path = f"{prefix}.{segment}" if prefix else segment
            # Safe segments can form a configured secret when joined.
            if contains_secret(path, secrets):
                path = "(omitted)"
            if kind == "property" and path not in names:
                if len(names) == MAX_PROPERTIES:
                    truncated = True
                    return False
                names[path] = None
            if not visit(child, path, depth + 1):
                return False
        return True

    visit(tool.get("inputSchema"), "", 0)
    return ", ".join([*names, "(truncated)"] if truncated else names) or "none"


def listed(names: set[str]) -> str:
    return ", ".join(sorted(names)) or "none"


def report_verified(
    name: str, listing: Listing, secrets: list[str], policy: dict[str, str], allowed: set[str], out: TextIO
) -> int:
    tools = tool_names(listing, secrets)
    unclassified = set(tools) - set(policy)
    version = safe_version(listing.version, secrets)
    print(f"{name}: verified {len(tools)} tools ({version}); unclassified: {listed(unclassified)}", file=out)
    print(f"  policy names not listed: {listed(set(policy) - set(tools))}", file=out)
    print(f"  allowlisted but missing: {listed(allowed - set(tools))}", file=out)
    # A line-by-line check cannot catch secrets spanning report lines.
    if any("\n" in secret or "\r" in secret for secret in secrets):
        return len(unclassified)
    for tool in sorted(tools):
        kind = "unclassified" if tool in unclassified else policy[tool]
        if kind == "unclassified" or kind in AUTO_ALLOWED:
            line = f"  schema {tool} [{kind}]: {property_names(tools[tool], secrets)}"
            # A secret can span the heading, delimiters, or the truncation marker.
            if not contains_secret(line, secrets):
                print(line, file=out)
    return len(unclassified)


def run_probe(
    template_path: Path,
    policy_path: Path,
    capabilities_path: Path,
    agents_path: Path,
    environ: Mapping[str, str],
    out: TextIO,
    limits: Limits = DEFAULT_LIMITS,
) -> int:
    try:
        servers = load_template(template_path)
        policy = load_policy(policy_path)
        oauth = load_oauth_servers(capabilities_path)
        allowlists = load_allowlists(agents_path)
    except BadInput as error:
        print(f"bad input: {error}", file=sys.stderr)
        return 2
    counts = {"verified": 0, "unverified": 0, "skipped by design": 0}
    unclassified = 0
    for name, entry in servers.items():
        reason = NEVER_STARTED.get(name) or ("OAuth server, not contacted" if name in oauth else None)
        if reason:
            counts["skipped by design"] += 1
            print(f"{name}: skipped by design ({reason})", file=out, flush=True)
            continue
        declared = entry.get("env" if entry["type"] == "stdio" else "headers", {})
        references = sorted({ref for value in declared.values() for ref in VAR_REF.findall(value)})
        missing = [ref for ref in references if not environ.get(ref)]
        if missing:
            counts["unverified"] += 1
            action = "started" if entry["type"] == "stdio" else "contacted"
            print(f"{name}: unverified: {', '.join(missing)} not set (not {action})", file=out, flush=True)
            continue
        values = {key: VAR_REF.sub(lambda match: environ[match[1]], value) for key, value in declared.items()}
        secrets = [environ[ref] for ref in references]
        try:
            if entry["type"] == "stdio":
                listing = probe_stdio(entry, values, environ, limits)
            else:
                listing = probe_http(entry, values, limits)
            unclassified += report_verified(
                name, listing, secrets, policy.get(name, {}), allowlists.get(name, set()), out
            )
            counts["verified"] += 1
        except Unverified as failure:
            counts["unverified"] += 1
            print(f"{name}: unverified: {failure}", file=out)
        except Exception:
            # Exception text can carry server data or key values, so only the class is reported.
            counts["unverified"] += 1
            print(f"{name}: unverified: probe error", file=out)
        out.flush()
    for name in policy:
        if name not in servers:
            counts["skipped by design"] += 1
            print(f"{name}: skipped by design (not in the template, not probed)", file=out)
    summary = ", ".join(f"{count} {status}" for status, count in counts.items())
    print(f"summary: {summary}; unclassified live tools: {unclassified}", file=out, flush=True)
    return 1 if unclassified else 0


@contextlib.contextmanager
def interruptible() -> Generator[None, None, None]:
    """Turn the first termination signal into KeyboardInterrupt, so process cleanup runs."""

    def interrupt(_number: int, _frame: object) -> None:
        for number in SIGNALS:
            signal.signal(number, signal.SIG_IGN)
        raise KeyboardInterrupt

    previous = {number: signal.signal(number, interrupt) for number in SIGNALS}
    try:
        yield
    finally:
        for number, handler in previous.items():
            signal.signal(number, handler)


# Self-test fixtures: nothing below reads the template, a real key, or a non-loopback host.

SENTINEL = "SENTINEL-raw-server-text"
HOSTILE_NAME = f"evil\n\x1b[31mfake: verified\n{SENTINEL}"
KEY_A = "key-alpha-0123456789"
KEY_B = "key-bravo-9876543210"
CHILD_CODE = "import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); print(flush=True); time.sleep(60)"

FAKE_SERVER = r"""
import json, os, subprocess, sys, time
mode, record, child_code, sentinel, hostile = sys.argv[1:6]
state = {"pid": os.getpid(), "env": dict(os.environ), "cwd": os.listdir("."), "methods": []}
def save():
    with open(record, "w") as handle:
        json.dump(state, handle)
if mode in ("hang", "ok-child"):
    child = subprocess.Popen([sys.executable, "-c", child_code], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
    child.stdout.readline()
    state["child"] = child.pid
save()
sys.stderr.write(sentinel + "\n")
if mode == "hang":
    time.sleep(60)
if mode == "partial":
    sys.stdout.write("{" + sentinel)
    sys.stdout.flush()
    time.sleep(60)
if mode in ("flood", "endless-line"):
    chunk = (sentinel + "\n") * 1000 if mode == "flood" else "x" * 65536
    while True:
        sys.stdout.write(chunk)
        sys.stdout.flush()
if mode == "exit":
    sys.exit(sentinel)
for line in sys.stdin:
    message = json.loads(line)
    state["methods"].append(message["method"])
    save()
    if "id" not in message:
        continue
    reply = {"jsonrpc": "2.0", "id": message["id"]}
    key = os.environ.get("ALPHA_KEY", "")
    if mode == "rpc-error":
        reply["error"] = {"code": -1, "message": sentinel + key}
    elif message["method"] == "initialize":
        version = key if mode == "echo" else "1.2.3"
        reply["result"] = {"serverInfo": {"name": sentinel, "version": version}, "instructions": sentinel}
    elif mode == "hostile":
        reply["result"] = {"tools": [{"name": hostile}]}
    elif mode == "secret-name":
        reply["result"] = {"tools": [{"name": "tool_" + key}]}
    elif mode == "bad-shape":
        reply["result"] = {"tools": sentinel}
    elif mode == "endless-pages":
        reply["result"] = {"tools": [], "nextCursor": "again"}
    elif mode == "echo":
        schema = {"properties": {key: {}, hostile: {}, "safe": {"properties": {key: {}}}}}
        reply["result"] = {"tools": [{"name": "one", "description": sentinel, "inputSchema": schema}]}
    elif not message["params"].get("cursor"):
        schema = {"properties": {"url": {}, "scrapeOptions": {"anyOf": [{"properties": {"actions": {}}}]}}}
        reply["result"] = {"tools": [{"name": "one", "description": sentinel, "inputSchema": schema}],
                           "nextCursor": "page-2"}
    else:
        reply["result"] = {"tools": [{"name": "two", "inputSchema": {"properties": {"hidden": {}}}},
                                     {"name": "extra"}]}
    print(json.dumps({"jsonrpc": "2.0", "method": "notifications/message", "params": {"data": sentinel}}))
    print(json.dumps(reply), flush=True)
"""


class FixtureServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self) -> None:
        super().__init__(("127.0.0.1", 0), FixtureHandler)
        self.requests: list[tuple[str, str, dict[str, str], dict]] = []
        self.other = ""

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.server_address[1]}"

    def handle_error(self, request: object, client_address: object) -> None:
        pass


class FixtureHandler(BaseHTTPRequestHandler):
    server: FixtureServer  # ty: ignore[incompatible-mutable-override]  # only FixtureServer builds this handler

    def log_message(self, format: str, *args: object) -> None:
        pass

    def reply(self, status: int, body: bytes = b"", headers: dict[str, str] | None = None) -> None:
        self.send_response(status)
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        self.server.requests.append(("GET", self.path, dict(self.headers), {}))
        self.reply(405)

    def do_POST(self) -> None:
        message = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.requests.append(("POST", self.path, dict(self.headers), message))
        mode = self.path.strip("/")
        redirects = {
            "same-307": (307, "/json"),
            "same-308": (308, "/json"),
            "same-301": (301, "/json"),
            "same-302": (302, "/json"),
            "same-303": (303, "/json"),
            "twice": (307, "/same-307"),
            "cross-307": (307, f"{self.server.other}/json?{SENTINEL}"),
            "cross-308": (308, f"{self.server.other}/json?{SENTINEL}"),
            "cross-302": (302, f"{self.server.other}/json"),
            "bad-location": (307, f"http://127.0.0.1:{SENTINEL}/"),
        }
        if mode in redirects:
            status, location = redirects[mode]
            self.reply(status, SENTINEL.encode(), {"Location": location})
        elif mode in ("401", "403", "500"):
            self.reply(int(mode), SENTINEL.encode(), {"WWW-Authenticate": SENTINEL})
        elif mode == "garbage":
            self.reply(200, SENTINEL.encode(), {"Content-Type": "application/json"})
        elif mode == "huge":
            self.reply(200, b"x" * 100_000, {"Content-Type": "application/json"})
        elif mode == "trickle":
            self.send_response(200)
            self.end_headers()
            for _ in range(200):
                self.wfile.write(b" ")
                self.wfile.flush()
                time.sleep(0.05)
        else:
            self.answer(mode, message)

    def answer(self, mode: str, message: dict) -> None:
        if message["method"] != "initialize" and self.headers.get("Mcp-Session-Id") != "session-1":
            self.reply(400)
            return
        if "id" not in message:
            self.reply(202)
            return
        reply: dict = {"jsonrpc": "2.0", "id": message["id"]}
        if mode == "rpc-error":
            reply["error"] = {"code": -1, "message": SENTINEL}
        elif message["method"] == "initialize":
            reply["result"] = {"protocolVersion": PROTOCOL_VERSION, "serverInfo": {"version": "2.0.0"}}
        elif mode == "hostile":
            reply["result"] = {"tools": [{"name": HOSTILE_NAME}]}
        elif not message["params"].get("cursor"):
            reply["result"] = {"tools": [{"name": "one"}], "nextCursor": "page-2"}
        else:
            reply["result"] = {"tools": [{"name": "two"}]}
        headers = {"Mcp-Session-Id": "session-1"}
        if mode == "sse":
            body = f": {SENTINEL}\r\n\r\nevent: message\r\ndata: {json.dumps(reply)}\r\n\r\n".encode()
            headers["Content-Type"] = "text/event-stream"
        else:
            body = json.dumps(reply).encode()
            headers["Content-Type"] = "application/json"
        self.reply(200, body, headers)


@contextlib.contextmanager
def fixture_servers() -> Generator[tuple[FixtureServer, FixtureServer], None, None]:
    servers = (FixtureServer(), FixtureServer())
    servers[0].other = servers[1].url
    threads = [threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True) for server in servers]
    for thread in threads:
        thread.start()
    try:
        yield servers
    finally:
        for server in servers:
            server.shutdown()
            server.server_close()


def expect(condition: object, label: str) -> None:
    if not condition:
        raise AssertionError(label)


def process_gone(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    # An orphan can stay a zombie until its new parent reaps it.
    try:
        return Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0] == "Z"
    except FileNotFoundError:
        return False


def passed_env(env: dict[str, str]) -> dict[str, str]:
    # The child adds these itself on macOS: Python's C locale coercion and CoreFoundation.
    return {name: value for name, value in env.items() if name not in ("LC_CTYPE", "__CF_USER_TEXT_ENCODING")}


def expect_stopped(record: Path, label: str) -> None:
    state = json.loads(record.read_text())
    pids = [state["pid"], *([state["child"]] if "child" in state else [])]
    end = time.monotonic() + 5
    while not all(process_gone(pid) for pid in pids) and time.monotonic() < end:
        time.sleep(0.02)
    expect(all(process_gone(pid) for pid in pids), f"{label}: process group survived")


class Fixture:
    def __init__(self, folder: Path) -> None:
        self.folder = folder
        self.script = folder / "fake_server.py"
        self.script.write_text(FAKE_SERVER, encoding="utf-8")
        self.agents = folder / "agents"
        self.agents.mkdir()
        self.write_agents("mcp__alpha__one, mcp__alpha__gone, mcp__web__one")
        self.environ = {
            "PATH": os.defpath,
            "HOME": str(folder),
            "LANG": "C.UTF-8",
            "TMPDIR": str(folder),
            "ALPHA_KEY": KEY_A,
            "BETA_KEY": KEY_B,
            "UNRELATED_KEY": SENTINEL,
            "EMPTY_KEY": "",
        }

    def write_agents(self, tools: str) -> None:
        (self.agents / "b-fake.md").write_text(f"---\ntools: Read, {tools}\n---\n", encoding="utf-8")

    def stdio(self, mode: str, record: str, env: dict[str, str] | None = None) -> dict:
        args = [str(self.script), mode, str(self.folder / record), CHILD_CODE, SENTINEL, HOSTILE_NAME]
        return {"type": "stdio", "command": sys.executable, "args": args, "env": env or {}}

    def run(
        self,
        servers: dict,
        policy: dict,
        limits: Limits = TEST_LIMITS,
        oauth: str = "",
    ) -> tuple[int, str]:
        paths = [self.folder / name for name in ("template.json", "policy.json", "capabilities.json")]
        capabilities = [{"mcp": {"server": oauth, "auth": "oauth"}}] if oauth else []
        documents = (
            {"mcpServers": servers},
            {"servers": {name: {"tools": tools} for name, tools in policy.items()}},
            {"capabilities": capabilities},
        )
        for path, document in zip(paths, documents, strict=True):
            path.write_text(json.dumps(document), encoding="utf-8")
        out = io.StringIO()
        code = run_probe(*paths, self.agents, self.environ, out, limits)
        output = out.getvalue()
        for secret in (SENTINEL, KEY_A, KEY_B, "\x1b", "fake: verified", "http://", "Traceback"):
            expect(secret not in output, f"output leaked {secret!r}")
        return code, output


def test_listing_policy_and_isolation(fixture: Fixture) -> None:
    servers = {
        "alpha": fixture.stdio("ok-child", "alpha.json", {"ALPHA_KEY": "${ALPHA_KEY}", "FIXED": "off"}),
        "beta": fixture.stdio("ok", "beta.json", {"BETA_TOKEN": "Bearer ${BETA_KEY}"}),
    }
    classified = {"one": "read-only", "two": "external-mutation", "extra": "auth", "retired": "read-only"}
    code, output = fixture.run(servers, {"alpha": {k: v for k, v in classified.items() if k != "extra"}})
    expect(code == 1, "unclassified live tool must exit 1")
    expect("alpha: verified 3 tools (1.2.3); unclassified: extra\n" in output, "paginated listing")
    expect("  policy names not listed: retired\n  allowlisted but missing: gone\n" in output, "comparison")
    expect("  schema one [read-only]: url, scrapeOptions, scrapeOptions.actions\n" in output, "schema names")
    expect("  schema extra [unclassified]: none\n" in output, "unclassified schema")
    alpha_output = output.split("beta:")[0]
    expect("schema two" not in alpha_output and "hidden" not in alpha_output, "approval-class schema")
    state = json.loads((fixture.folder / "alpha.json").read_text())
    expected = {name: fixture.environ[name] for name in BASE_ENV} | {"ALPHA_KEY": KEY_A, "FIXED": "off"}
    expect(passed_env(state["env"]) == expected, "stdio env isolation")
    expect(state["cwd"] == [], "empty working folder")
    methods = ["initialize", "notifications/initialized", "tools/list", "tools/list"]
    expect(state["methods"] == methods, "only listing methods are sent")
    expect_stopped(fixture.folder / "alpha.json", "success")
    state = json.loads((fixture.folder / "beta.json").read_text())
    expected = {name: fixture.environ[name] for name in BASE_ENV} | {"BETA_TOKEN": f"Bearer {KEY_B}"}
    expect(passed_env(state["env"]) == expected, "second server env isolation")
    code, output = fixture.run({"alpha": servers["alpha"]}, {"alpha": classified, "untemplated": {"x": "auth"}})
    expect(code == 0, "classified listing must exit 0")
    expect("unclassified: none" in output, "no unclassified")
    expect("untemplated: skipped by design (not in the template, not probed)" in output, "untemplated server")


def test_skips(fixture: Fixture, web: FixtureServer) -> None:
    servers = {
        "alpha": fixture.stdio("ok", "no-spawn-a.json", {"ALPHA_KEY": "${ABSENT_KEY}"}),
        "beta": fixture.stdio("ok", "no-spawn-b.json", {"BETA_KEY": "${EMPTY_KEY}"}),
        "web": {"type": "http", "url": f"{web.url}/json", "headers": {"Authorization": "Bearer ${ABSENT_KEY}"}},
        "codegraph": fixture.stdio("ok", "no-spawn-c.json"),
        "cloud": {"type": "http", "url": f"{web.url}/json"},
        "plain": {"type": "http", "url": "http://mcp.invalid/mcp"},
    }
    before = len(web.requests)
    code, output = fixture.run(servers, {"alpha": {}}, oauth="cloud")
    expect(code == 0, "unverified servers do not fail the run")
    for line in (
        "alpha: unverified: ABSENT_KEY not set (not started)",
        "beta: unverified: EMPTY_KEY not set (not started)",
        "web: unverified: ABSENT_KEY not set (not contacted)",
        "codegraph: skipped by design (never started)",
        "cloud: skipped by design (OAuth server, not contacted)",
        "plain: unverified: insecure URL (not contacted)",
        "summary: 0 verified, 4 unverified, 2 skipped by design; unclassified live tools: 0",
    ):
        expect(f"{line}\n" in output, line)
    expect(not list(fixture.folder.glob("no-spawn-*")), "skipped server was spawned")
    expect(len(web.requests) == before, "skipped server was contacted")


def test_stdio_failures(fixture: Fixture) -> None:
    key = {"ALPHA_KEY": "${ALPHA_KEY}"}
    cases = {
        "hang": "timeout",
        "partial": "timeout",
        "flood": None,
        "endless-line": None,
        "exit": "server exited",
        "rpc-error": "RPC error",
        "hostile": "invalid tool name",
        "secret-name": "invalid tool name",
        "bad-shape": "invalid response",
        "endless-pages": "listing too long",
    }
    for mode, failure in cases.items():
        limits = Limits(request=1.5, server=3, grace=0.3, max_bytes=200_000)
        started = time.monotonic()
        code, output = fixture.run({"alpha": fixture.stdio(mode, f"{mode}.json", key)}, {"alpha": {}}, limits)
        expect(time.monotonic() - started < 10, f"{mode}: time limit")
        expected = [failure] if failure else ["timeout", "response too large"]
        expect(code == 0, f"{mode}: exit code")
        expect(output.splitlines()[0] in [f"alpha: unverified: {item}" for item in expected], f"{mode}: class")
        expect_stopped(fixture.folder / f"{mode}.json", mode)
    # The overall limit holds even when each request limit is longer.
    started = time.monotonic()
    _, output = fixture.run(
        {"alpha": fixture.stdio("hang", "overall.json")}, {"alpha": {}}, Limits(request=30, server=1, grace=0.3)
    )
    expect("alpha: unverified: timeout" in output and time.monotonic() - started < 10, "overall limit")
    _, output = fixture.run({"alpha": {"type": "stdio", "command": str(fixture.folder / "absent")}}, {"alpha": {}})
    expect("alpha: unverified: command not found" in output, "missing command")
    _, output = fixture.run({"alpha": fixture.stdio("echo", "echo.json", key)}, {"alpha": {"one": "read-only"}})
    expect("alpha: verified 1 tools (unknown version)" in output, "echoed key as version")
    expect("  schema one [read-only]: (omitted), safe, safe.(omitted)\n" in output, "hostile properties")


def test_interrupt(fixture: Fixture) -> None:
    record = fixture.folder / "interrupt.json"
    done = threading.Event()

    def interrupt_when_started() -> None:
        end = time.monotonic() + 10
        while time.monotonic() < end and not done.is_set():
            with contextlib.suppress(OSError, ValueError):
                if "child" in json.loads(record.read_text()):
                    time.sleep(0.2)
                    os.kill(os.getpid(), signal.SIGTERM)
                    return
            time.sleep(0.02)

    with interruptible():
        thread = threading.Thread(target=interrupt_when_started)
        thread.start()
        try:
            fixture.run({"alpha": fixture.stdio("hang", record.name)}, {"alpha": {}})
        except KeyboardInterrupt:
            interrupted = True
        else:
            interrupted = False
        finally:
            done.set()
            thread.join()
    expect(interrupted, "interrupt propagates")
    expect_stopped(record, "interrupt")


def test_http(fixture: Fixture, web: FixtureServer, other: FixtureServer) -> None:
    def probe(mode: str, limits: Limits = TEST_LIMITS) -> tuple[int, str, list]:
        web.requests.clear()
        entry = {"type": "http", "url": f"{web.url}/{mode}", "headers": {"X-Alpha": "${ALPHA_KEY}"}}
        code, output = fixture.run({"web": entry}, {"web": {"one": "read-only", "two": "read-only"}}, limits)
        return code, output, list(web.requests)

    for mode in ("json", "sse", "same-307", "same-308"):
        code, output, requests = probe(mode)
        expect(code == 0 and "web: verified 2 tools (2.0.0); unclassified: none" in output, f"{mode}: verified")
        expect("  allowlisted but missing: none" in output, f"{mode}: allowlist")
        for method, _path, headers, _message in requests:
            expect(method == "POST", f"{mode}: POST preserved")
            expect(headers.get("X-Alpha") == KEY_A, f"{mode}: own header")
            expect(headers.get("User-Agent") == USER_AGENT, f"{mode}: client name")
            sent = json.dumps(headers)
            expect(KEY_B not in sent and SENTINEL not in sent, f"{mode}: header isolation")
        expect(requests[-1][2].get("MCP-Protocol-Version") == PROTOCOL_VERSION, f"{mode}: protocol header")

    cross = "redirect to another origin (not followed, no credential sent)"
    refused = "redirect not allowed (not followed)"
    cases = {
        "401": "auth required",
        "403": "auth required",
        "500": "HTTP error 500",
        "cross-307": cross,
        "cross-308": cross,
        "cross-302": cross,
        "same-301": refused,
        "same-302": refused,
        "same-303": refused,
        "bad-location": refused,
        "twice": refused,
        "garbage": "invalid response",
        "rpc-error": "RPC error",
        "hostile": "invalid tool name",
        "huge": "response too large",
        "trickle": "timeout",
    }
    for mode, failure in cases.items():
        limits = Limits(request=1, server=3, grace=0.3, max_bytes=50_000)
        started = time.monotonic()
        code, output, requests = probe(mode, limits)
        expect(code == 0 and output.splitlines()[0] == f"web: unverified: {failure}", f"{mode}: class")
        expect(time.monotonic() - started < 8, f"{mode}: time limit")
        expect(all(method == "POST" for method, *_ in requests), f"{mode}: no GET")
        if mode.startswith(("cross", "same-30", "bad")):
            expect(len(requests) == 1, f"{mode}: redirect was followed")
        if mode == "twice":
            expect([path for _, path, *_ in requests] == ["/twice", "/same-307"], "single redirect only")
    expect(not other.requests, "the other origin received a request")


def test_bad_input(fixture: Fixture) -> None:
    good = fixture.folder / "good"
    good.mkdir()
    (good / "template.json").write_text(json.dumps({"mcpServers": {"codegraph": fixture.stdio("ok", "x")}}))
    (good / "policy.json").write_text(json.dumps({"servers": {"codegraph": {"tools": {}}}}))
    (good / "capabilities.json").write_text(json.dumps({"capabilities": []}))
    paths = [good / "template.json", good / "policy.json", good / "capabilities.json", fixture.agents]

    def run(arguments: list) -> int:
        with contextlib.redirect_stderr(io.StringIO()):
            inputs = cast("tuple[Path, Path, Path, Path]", arguments)
            return run_probe(*inputs, fixture.environ, io.StringIO())

    expect(run(paths) == 0, "good inputs")
    for index in range(len(paths)):
        broken = list(paths)
        broken[index] = good / "absent"
        expect(run(broken) == 2, f"missing input {index}")
    invalid = good / "invalid.json"
    for index, content in (
        (0, "{"),
        (0, json.dumps({"mcpServers": {"a": {"type": "other"}}})),
        (0, json.dumps({"mcpServers": {"a": {"type": "http", "url": "https://h/${KEY}"}}})),
        (0, json.dumps({"mcpServers": {"a": {"type": "stdio", "command": "x", "env": {"K": "${K:-v}"}}}})),
        (1, "[]"),
        (1, json.dumps({"servers": {"a": {"tools": []}}})),
        (2, "{}"),
    ):
        invalid.write_text(content)
        broken = list(paths)
        broken[index] = invalid
        expect(run(broken) == 2, f"invalid input {index}")
    for arguments in ([], ["--live", "--self-test"], ["--liv"], ["--unknown"]):
        try:
            with contextlib.redirect_stderr(io.StringIO()):
                parse_args(arguments)
        except SystemExit as error:
            expect(error.code == 2, "argument exit code")
        else:
            raise AssertionError(f"arguments accepted: {arguments}")


def test_schema_names() -> None:
    def render(schema: object, secrets: list[str] | None = None) -> str:
        return property_names({"inputSchema": schema}, secrets or [])

    expect(render(None) == render({"properties": []}) == "none", "empty schema names")
    leaf = {"properties": {"leaf": True}}
    schema = {
        "properties": {
            "cfg": {"properties": {"inner": leaf}},
            "rows": {"items": {"allOf": [{"properties": {"name": {}}}]}},
            "tuple": {"prefixItems": [None, leaf], "items": [leaf, False]},
        },
        "anyOf": [{"oneOf": [{"properties": {"cfg": {"properties": {"inner": leaf, "other": 7}}}}]}],
    }
    expect(
        render(schema) == "cfg, cfg.inner, cfg.inner.leaf, rows, rows[].name, tuple, tuple[].leaf, cfg.other",
        "nested names and deduplicated paths",
    )
    private = {
        "properties": {
            KEY_A: {"default": SENTINEL},
            HOSTILE_NAME: {"examples": [SENTINEL]},
            "api": {"properties": {"token": {}, "safe": {"enum": [SENTINEL]}}},
            "rows": {"items": {"properties": {"token": {}}}},
        },
        "additionalProperties": {"properties": {SENTINEL: {}}},
    }
    expect(
        render(private, [KEY_A, "api.token", "rows[].token"]) == "(omitted), api, api.safe, rows",
        "redact individual and joined names without outputting schema values",
    )
    capped = {f"p{i}": {} for i in range(MAX_PROPERTIES)}
    exactly = ", ".join(capped)
    expect(render({"properties": capped, "allOf": [{"properties": capped}]}) == exactly, "exact output cap")
    expect(render({"properties": {**capped, "extra": {}}}) == f"{exactly}, (truncated)", "output limit")
    deep: object = leaf
    for _ in range(MAX_SCHEMA_DEPTH):
        deep = {"anyOf": [deep]}
    expect(render(deep) == "(truncated)", "depth limit counts composition")
    expect(render({"allOf": [None] * MAX_SCHEMA_ENTRIES}) == "none", "exact entry cap")
    expect(render({"allOf": [None] * MAX_SCHEMA_ENTRIES + [leaf]}) == "(truncated)", "entry limit counts bad slots")
    listing = Listing("1.2.3", [{"name": "example", "inputSchema": {"properties": {**capped, "extra": {}}}}])
    for classification in ("read-only", "unclassified", "external-mutation"):
        policy = {} if classification == "unclassified" else {"example": classification}
        for secret in ("", "p0, p1", f"[{classification}]: p0", f"p{MAX_PROPERTIES - 1}, (truncated)"):
            out = io.StringIO()
            report_verified("fake", listing, [secret] if secret else [], policy, set(), out)
            output = out.getvalue()
            if secret:
                expect(secret not in output, "redact secrets that span rendered boundaries")
            expect(
                (f"schema example [{classification}]: {exactly}, (truncated)\n" in output)
                == (not secret and classification != "external-mutation"),
                "schema line is printed only when classified for display and safe in full",
            )

    listing = Listing("1.2.3", [{"name": name, "inputSchema": schema} for name in ("first", "second")])
    for classification in ("read-only", "unclassified"):
        policy = {} if classification == "unclassified" else {"first": classification, "second": classification}
        for secret in ("cfg.other\n", f"cfg.other\n  schema second [{classification}]: cfg", "cfg.other\r\n"):
            out = io.StringIO()
            count = report_verified("fake", listing, [secret], policy, set(), out)
            output = out.getvalue()
            expect(secret not in output and "  schema " not in output, "omit schemas for line-breaking secrets")
            expect("fake: verified 2 tools" in output and count == (2 if not policy else 0), "keep policy summary")


def self_test() -> int:
    try:
        test_schema_names()
        with tempfile.TemporaryDirectory(prefix="mcp-probe-test-") as folder, fixture_servers() as (web, other):
            fixture = Fixture(Path(folder))
            test_listing_policy_and_isolation(fixture)
            test_skips(fixture, web)
            test_stdio_failures(fixture)
            test_interrupt(fixture)
            test_http(fixture, web, other)
            test_bad_input(fixture)
    except AssertionError as error:
        print(f"MCP probe self-test failed: {error}", file=sys.stderr)
        return 1
    print("MCP probe self-test passed.")
    return 0


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter, allow_abbrev=False
    )
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--live", action="store_true", help="start or contact the template's real MCP servers")
    mode.add_argument("--self-test", action="store_true", help="test against local fake servers only")
    return parser.parse_args(argv)


def main() -> int:
    args = parse_args()
    if args.self_test:
        return self_test()
    try:
        with interruptible():
            return run_probe(
                ROOT / "claude/configs/mcp.base.json",
                ROOT / "references/mcp_operations.yaml",
                ROOT / "references/capabilities.yaml",
                ROOT / "claude/agents",
                os.environ,
                sys.stdout,
            )
    except KeyboardInterrupt:
        print("interrupted", file=sys.stderr)
        return 130


if __name__ == "__main__":
    raise SystemExit(main())
