#!/usr/bin/env python3
"""Detached per-worktree CodeGraph session worker.

Resolves the Git worktree from ``cwd``, returns early unless the worktree root
holds a real ``.codegraph`` directory (so an unindexed checkout gets no lock
file), acquires a nonblocking flock in the worktree's actual Git metadata
directory, proves the checkout boundary, and
only then runs ``codegraph sync -q ROOT`` from the canonical worktree root with
``CODEGRAPH_DIR=.codegraph``, telemetry off, watch-fallback Git hooks off, and
``core.fsmonitor=false`` for child Git calls. It never runs ``init`` or any
daemon command. The boundary proof requires a valid local index (a real
``.codegraph`` directory without symlinks and a readable SQLite
``codegraph.db`` holding a ``nodes`` table, matching CodeGraph's own
initialized test so it cannot select an ancestor index), no submodules or
nested repositories, no symlinked, protected, or oddly formed source paths, and
no effective Git ``clean``/``process`` filter. The proof is a point-in-time
check under a worker-only lock. Any missing tool, non-worktree path, lock
contention, failed or unprovable check, or command error is a silent no-op.
"""

from __future__ import annotations

import contextlib
import fcntl
import json
import os
import re
import shutil
import sqlite3
import stat
import subprocess
import sys
import urllib.parse

LOCK_NAME = "b-agentic-codegraph.lock"
GIT_TIMEOUT_S = 15
CODEGRAPH_TIMEOUT_S = 600
MAX_CONFIG_BYTES = 1 << 20
SQLITE_MAGIC = b"SQLite format 3\x00"
# Mirrors CodeGraph v1.6.7 isInitialized (directory.js): a regular file of at least 100 bytes holding a `nodes` table.
# A weaker check lets `sync` walk up to an unchecked ancestor index.
SQLITE_HEADER_SIZE = 100
INDEX_DB = "codegraph.db"

# Matches claude/bin/b-protected.mjs: last matching rule wins, case-insensitive,
# `*` spans `/` and `?` matches one character. registry_sync.py keeps it in step
# with the generated path rules.
_PROTECTED_RULES = (
    ("*.env", False),
    ("*.env.*", False),
    ("*.env.example", True),
    ("*.pem", False),
    ("*credentials.*", False),
    ("*secrets.*", False),
)


def _compile_glob(pattern: str) -> re.Pattern[str]:
    parts: list[str] = ["^"]
    for ch in pattern:
        if ch == "*":
            parts.append(".*")
        elif ch == "?":
            parts.append(".")
        else:
            parts.append(re.escape(ch))
    parts.append("$")
    return re.compile("".join(parts), re.IGNORECASE | re.DOTALL)


_COMPILED_PROTECTED_RULES = tuple((_compile_glob(pat), allow) for pat, allow in _PROTECTED_RULES)


def is_protected_path(rel_path: str) -> bool:
    allowed = True
    for matcher, allow in _COMPILED_PROTECTED_RULES:
        if matcher.match(rel_path):
            allowed = allow
    return not allowed


def sanitize_path(raw_path: str) -> str:
    dirs: list[str] = []
    for entry in raw_path.split(os.pathsep):
        if entry and "\x00" not in entry and os.path.isabs(entry) and entry not in dirs:
            dirs.append(entry)
    return os.pathsep.join(dirs)


def _git_bytes(
    git_bin: str,
    cwd_bytes: bytes,
    git_env: dict[str, str],
    *git_args: bytes,
) -> bytes | None:
    try:
        proc = subprocess.run(
            [
                os.fsencode(git_bin),
                b"--no-replace-objects",
                b"-c",
                b"core.fsmonitor=false",
                b"-c",
                b"core.quotePath=false",
                b"-C",
                cwd_bytes,
                *git_args,
            ],
            capture_output=True,
            env=git_env,
            stdin=subprocess.DEVNULL,
            timeout=GIT_TIMEOUT_S,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0:
        return None
    return proc.stdout


def _strip_single_lf(raw: bytes | None) -> str | None:
    if raw is None:
        return None
    value = raw[:-1] if raw.endswith(b"\n") else raw
    if not value or b"\x00" in value:
        return None
    return os.fsdecode(value)


def resolve_worktree(cwd: str, git_bin: str, base_env: dict[str, str]) -> tuple[str, str] | None:
    git_env = {**base_env, "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"}
    cwd_bytes = os.fsencode(cwd)
    flags = _git_bytes(
        git_bin,
        cwd_bytes,
        git_env,
        b"rev-parse",
        b"--is-inside-work-tree",
        b"--is-bare-repository",
    )
    if flags != b"true\nfalse\n":
        return None
    toplevel = _strip_single_lf(_git_bytes(git_bin, cwd_bytes, git_env, b"rev-parse", b"--show-toplevel"))
    git_dir = _strip_single_lf(_git_bytes(git_bin, cwd_bytes, git_env, b"rev-parse", b"--git-dir"))
    if not toplevel or not git_dir:
        return None
    worktree_root = os.path.realpath(toplevel)
    git_dir_raw = git_dir if os.path.isabs(git_dir) else os.path.join(cwd, git_dir)
    git_meta_dir = os.path.realpath(git_dir_raw)
    if not os.path.isdir(worktree_root) or not os.path.isdir(git_meta_dir):
        return None
    return worktree_root, git_meta_dir


def has_valid_local_index(worktree_root: str) -> bool:
    """A local index CodeGraph resolves to this root, never an ancestor's."""
    cg_path = os.path.join(worktree_root, ".codegraph")
    try:
        if not stat.S_ISDIR(os.lstat(cg_path).st_mode):
            return False
        with os.scandir(cg_path) as entries:
            for entry in entries:
                if entry.is_symlink():
                    return False
        db_path = os.path.join(cg_path, INDEX_DB)
        info = os.lstat(db_path)
        if not stat.S_ISREG(info.st_mode) or info.st_size < SQLITE_HEADER_SIZE:
            return False
        with open(db_path, "rb") as fh:
            if fh.read(len(SQLITE_MAGIC)) != SQLITE_MAGIC:
                return False
        uri = "file:" + urllib.parse.quote(db_path) + "?mode=ro"
        conn = sqlite3.connect(uri, uri=True, timeout=1)
        try:
            row = conn.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'nodes'").fetchone()
        finally:
            conn.close()
        return row is not None
    except (OSError, sqlite3.Error):
        return False


def has_executable_git_filter(worktree_root: str, git_bin: str, git_env: dict[str, str]) -> bool:
    """True when effective Git config defines a clean/process filter, or when that cannot be proven."""
    try:
        proc = subprocess.run(
            [
                os.fsencode(git_bin),
                b"-C",
                os.fsencode(worktree_root),
                b"config",
                b"--null",
                b"--get-regexp",
                rb"^filter\..*\.(clean|process)$",
            ],
            capture_output=True,
            env=git_env,
            stdin=subprocess.DEVNULL,
            timeout=GIT_TIMEOUT_S,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return True
    return proc.returncode != 1


def _has_safe_project_config(worktree_root: str) -> bool:
    for rel in ("codegraph.json", os.path.join(".codegraph", "config.json")):
        cfg_path = os.path.join(worktree_root, rel)
        try:
            info = os.lstat(cfg_path)
        except FileNotFoundError:
            continue
        except OSError:
            return False
        if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode) or info.st_size > MAX_CONFIG_BYTES:
            return False
        try:
            with open(cfg_path, encoding="utf-8") as fh:
                parsed = json.load(fh)
        except (OSError, ValueError):
            return False
        if isinstance(parsed, dict) and (parsed.get("include") or parsed.get("includeIgnored")):
            return False
    return True


def _is_safe_rel_path(rel: str) -> bool:
    if not rel or "\\" in rel or rel.startswith("/") or rel.endswith("/"):
        return False
    return all(part not in ("", ".", "..") for part in rel.split("/"))


def is_worktree_safe(worktree_root: str, git_bin: str, base_env: dict[str, str]) -> bool:
    if not _has_safe_project_config(worktree_root):
        return False
    if os.path.lexists(os.path.join(worktree_root, ".gitmodules")):
        return False
    git_env = {**base_env, "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"}
    root_bytes = os.fsencode(worktree_root)

    staged = _git_bytes(git_bin, root_bytes, git_env, b"ls-files", b"-z", b"-s")
    if staged is None:
        return False
    for record in staged.split(b"\x00"):
        if record.startswith(b"160000 "):
            return False

    listing = _git_bytes(git_bin, root_bytes, git_env, b"ls-files", b"-z", b"-c", b"-o", b"--exclude-standard")
    if listing is None:
        return False
    for entry in listing.split(b"\x00"):
        if not entry:
            continue
        rel = os.fsdecode(entry)
        if not _is_safe_rel_path(rel) or is_protected_path(rel):
            return False
        cur = worktree_root
        for part in rel.split("/"):
            cur = os.path.join(cur, part)
            try:
                st = os.lstat(cur)
            except FileNotFoundError:
                break
            except OSError:
                return False
            if stat.S_ISLNK(st.st_mode):
                return False
            if part == ".git":
                return False
    return not has_executable_git_filter(worktree_root, git_bin, git_env)


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if len(args) != 1:
        return 0
    raw_cwd = args[0]
    if not raw_cwd or "\x00" in raw_cwd or not os.path.isabs(raw_cwd):
        return 0
    try:
        cwd = os.path.realpath(raw_cwd)
    except OSError:
        return 0
    if not os.path.isdir(cwd):
        return 0

    clean_env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_") and k != "CODEGRAPH_NO_WATCH"}
    clean_path = sanitize_path(clean_env.get("PATH", ""))
    if not clean_path:
        return 0
    clean_env["PATH"] = clean_path
    clean_env["CODEGRAPH_DIR"] = ".codegraph"
    clean_env["CODEGRAPH_TELEMETRY"] = "0"
    clean_env["DO_NOT_TRACK"] = "1"
    clean_env["CODEGRAPH_FORCE_WATCH"] = "1"
    clean_env["GIT_CONFIG_COUNT"] = "1"
    clean_env["GIT_CONFIG_KEY_0"] = "core.fsmonitor"
    clean_env["GIT_CONFIG_VALUE_0"] = "false"

    git_bin = shutil.which("git", path=clean_path)
    cg_bin = shutil.which("codegraph", path=clean_path)
    if not git_bin or not cg_bin or not os.path.isabs(git_bin) or not os.path.isabs(cg_bin):
        return 0

    resolved = resolve_worktree(cwd, git_bin, clean_env)
    if resolved is None:
        return 0
    worktree_root, git_meta_dir = resolved

    # Cheap pre-lock gate: an unindexed checkout must not get a lock file. The full index proof still runs under the lock.
    try:
        if not stat.S_ISDIR(os.lstat(os.path.join(worktree_root, ".codegraph")).st_mode):
            return 0
    except OSError:
        return 0

    lock_path = os.path.join(git_meta_dir, LOCK_NAME)
    flags = os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
    try:
        fd = os.open(lock_path, flags, 0o600)
    except OSError:
        return 0

    try:
        try:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                return 0
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return 0

        if not has_valid_local_index(worktree_root):
            return 0
        if not is_worktree_safe(worktree_root, git_bin, clean_env):
            return 0
        try:
            subprocess.run(
                [cg_bin, "sync", "-q", worktree_root],
                cwd=worktree_root,
                env=clean_env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=CODEGRAPH_TIMEOUT_S,
                check=False,
            )
        except (OSError, subprocess.SubprocessError):
            return 0
    finally:
        with contextlib.suppress(OSError):
            os.close(fd)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
