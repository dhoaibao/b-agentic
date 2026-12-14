#!/usr/bin/env python3
"""Install, sync, or remove b-agentic's Claude Code assets.

The installer owns only what it records in `~/.claude/b-agentic/install.json`:
copied skills, agents, hooks, and CLIs (by sha256), the kernel block in
CLAUDE.md (by sha256), the permission rules and hook entries it adds to
settings.json (exact values), and the MCP servers it adds to ~/.claude.json.
Everything else in those files is user-owned and preserved, and byte equality
with a managed value is never treated as ownership.

Every operation first plans in memory: it parses and validates every user file
and every destination (symlinks, non-directory ancestors, the other runtimes) and
refuses on a problem before the first write. It then records its intent in the
manifest as a `pending` section that sits beside the last committed ownership,
applies the plan, and finally commits. An interruption leaves a manifest from
which a retry or an uninstall still recognizes both the old and the new state.
A hook entry or file an earlier release recorded and this one no longer ships is
retired the same way: settings.json stops naming a script before the script is
deleted. A hook the user edited, or one it never recorded, is kept and reported,
and its script is kept too until that entry is gone. An uninstall removes the
recorded hooks first and then the scripts, so such a user-owned entry can outlive
its script.
Nothing is ever written under ~/.config/opencode (the OpenCode runtime, ADR-059) or ~/.pi (the Pi runtime,
ADR-030), each of which has its own installer, and only the default ~/.claude directory is supported because the
managed hooks, agents, and instructions refer to it.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import marshal
import os
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path
from typing import Any

import optional_components
import vendor_tools
from claude_install_ui import Ui

ROOT = Path(__file__).resolve().parents[2]
KERNEL_BLOCK_START = "<!-- b-agentic:start -->"
KERNEL_BLOCK_END = "<!-- b-agentic:end -->"
MANIFEST_SCHEMA = 1
STATUSLINE_SCRIPT = "b-statusline.mjs"
STATUSLINE_SCOPE = "statusline"
MANAGED_ROOTS = ("skills", "agents", "b-agentic")
SKILL_NAME = re.compile(r"^b-[a-z0-9-]+$")
PREREQUISITES = ("bun", "node", "git", "rtk", "codegraph", "bunx", "claude")
# Claude Code runs the managed hooks and status line with Bun (ADR-018). The flags keep Bun from loading the
# working directory's bunfig.toml preload and .env files into a hook, so a cloned repository cannot run code
# inside a guard. The generated commands start with the bare name; the installer swaps in the absolute path it found.
BUN_FLAGS = ("--no-env-file", "--config=/dev/null")
BUN_COMMAND = " ".join(("bun", *BUN_FLAGS))
# Short entry points that skills and the kernel name instead of the long runtime commands (ADR-028). A source
# wrapper carries the bare `bun` like the generated hook commands; the installer swaps in the absolute path it found
# and installs it owner-executable, because the default new-file mode is not executable.
WRAPPERS = ("b-run", "b-snapshot", "b-state")
# The wrappers that name no bun and are installed byte for byte.
VERBATIM_WRAPPERS = ("b-run",)
WRAPPER_MODE = 0o700


# The run CLI: b_run.py is a launcher that imports b_run_lib.py, so Python can use the bytecode installed with it
# (ADR-040).
RUN_CLI_LAUNCHER = "b_run.py"
RUN_CLI_MODULE = "b_run_lib.py"


def run_cli_bytecode_path() -> str | None:
    """Where Python looks for the module's bytecode, relative to its folder; None when it caches none."""
    tag = sys.implementation.cache_tag
    return f"__pycache__/{Path(RUN_CLI_MODULE).stem}.{tag}.pyc" if tag else None


def checked_hash_bytecode(source: bytes) -> bytes:
    """A checked-hash pyc (PEP 552, flags 3): Python uses it only while the source still has this hash, whatever
    its size and time say. It is built in memory from the bytes being installed, so no repository pyc is shipped."""
    try:
        code = compile(source, RUN_CLI_MODULE, "exec", dont_inherit=True, optimize=0)
    except (SyntaxError, ValueError) as exc:
        raise InstallError(f"claude/bin/{RUN_CLI_MODULE} does not compile: {exc}") from exc
    header = importlib.util.MAGIC_NUMBER + (3).to_bytes(4, "little") + importlib.util.source_hash(source)
    return header + marshal.dumps(code)


def run_cli_order(relatives: list[str], folder: str) -> list[str]:
    """The payload paths with the run CLI's last: module, bytecode, launcher. Files are written in this order, so
    an interrupted upgrade never leaves a new launcher without the module it imports."""
    module, launcher = f"{folder}{RUN_CLI_MODULE}", f"{folder}{RUN_CLI_LAUNCHER}"
    if module not in relatives or launcher not in relatives:
        raise InstallError(f"claude/bin must ship both {RUN_CLI_LAUNCHER} and {RUN_CLI_MODULE}")
    bytecode = run_cli_bytecode_path()
    tail = [module, *([f"{folder}{bytecode}"] if bytecode else []), launcher]
    return [relative for relative in relatives if relative not in (module, launcher)] + tail


def run_cli_payload(files: dict[str, bytes], folder: str) -> dict[str, bytes]:
    """The payload with the module's bytecode added, in the run CLI's write order."""
    bytecode = run_cli_bytecode_path()
    added = {f"{folder}{bytecode}": checked_hash_bytecode(files[f"{folder}{RUN_CLI_MODULE}"])} if bytecode else {}
    merged = {**files, **added}
    return {relative: merged[relative] for relative in run_cli_order(list(files), folder)}


def wrapper_bytes(name: str, data: bytes, bun: str) -> bytes:
    """Point a bun wrapper's exec line at the absolute Bun path; refuse a source wrapper without that line."""
    if name in VERBATIM_WRAPPERS:
        return data
    line = f"exec {BUN_COMMAND} "
    text = data.decode()
    if line not in text:
        raise InstallError(f"claude/bin/{name} has no `{line}...` line to point at the absolute Bun path")
    return text.replace(line, f"exec {shlex.quote(bun)} {' '.join(BUN_FLAGS)} ", 1).encode()


def find_bun() -> str:
    """The absolute path of a Bun that runs with the hardening flags; refuses when there is none.

    The path is kept as found (symlinks are not resolved) so a package-manager upgrade keeps working."""
    found = shutil.which("bun")
    if not found:
        raise InstallError("bun is required: the managed hooks and status line run with it; install Bun and retry")
    try:
        working = subprocess.run([found, *BUN_FLAGS, "-e", "0"], capture_output=True, timeout=10).returncode == 0
    except (OSError, subprocess.SubprocessError):
        working = False
    if not working:
        raise InstallError(f"{found} does not run with {' '.join(BUN_FLAGS)}; upgrade Bun and retry")
    return str(Path(found).absolute())


def runtime_command(command: str, bun: str) -> str:
    """Point a managed `bun <flags> "<script>"` command at the absolute Bun path found at install."""
    if not command.startswith(f"{BUN_COMMAND} "):
        return command
    return shlex.quote(bun) + command[len("bun") :]


def apply_bun_path(template: dict[str, Any], bun: str) -> None:
    """Use the absolute Bun path in the template's hook and status line commands, in place."""
    for entries in template.get("hooks", {}).values():
        for entry in entries:
            for hook in entry.get("hooks", []):
                hook["command"] = runtime_command(hook["command"], bun)
    status_line = template.get("statusLine")
    if isinstance(status_line, dict) and isinstance(status_line.get("command"), str):
        status_line["command"] = runtime_command(status_line["command"], bun)


KIT_FIELDS = ("kit_seq", "kit_date", "kit_commit", "kit_dirty")
# What really runs for each runtime, as git pathspecs: the installed sources plus the code that installs
# them (ADR-036). tooling/validate/kit_paths.py fails when an install reads outside its list or a list names
# a file no install reads. Never remove an entry: move a path a runtime stops reading to its `retired` list,
# which keeps counting, so kit_seq never drops for a descendant commit.
_KIT_SHARED = (
    "install.sh",
    "skills/registry.yaml",
    "claude/configs/mcp.base.json",
    "references/kernel.template.md",
    "references/capabilities.yaml",
    "references/mcp_operations.yaml",
    "references/artifacts.yaml",
    "tooling/install/claude_install.py",
    "tooling/install/claude_install_ui.py",
    "tooling/install/optional_components.py",
    "tooling/install/vendor_tools.py",
    "tooling/install/all_install.py",
)
KIT_PATHS: dict[str, dict[str, tuple[str, ...]]] = {
    "claude": {
        "paths": _KIT_SHARED
        + (
            ":(glob)skills/*/SKILL.md",
            ":(glob)claude/agents/*.md",
            "claude/bin",
            "claude/hooks",
            "claude/configs/settings.template.json",
        ),
        "retired": (),
    },
    "pi": {
        "paths": _KIT_SHARED
        + (
            ":(glob)skills/*/prompt.md",
            ":(glob)claude/bin/b-state*.mjs",
            "claude/bin/b-candidate-snapshot.mjs",
            "claude/bin/b-protected.mjs",
            "claude/bin/b_run.py",
            "claude/bin/b_run_lib.py",
            "claude/bin/b_codegraph_worker.py",
            "claude/hooks/b-alexandria-guard.mjs",
            "claude/hooks/b-codegraph-session.mjs",
            "claude/hooks/b-path-guard.mjs",
            "claude/hooks/b-run-context.mjs",
            "claude/hooks/b-spec-context.mjs",
            "claude/hooks/b-verify-gate.mjs",
            "references/runtimes.yaml",
            "pi/bin",
            "pi/extensions",
            "pi/themes",
            "tooling/generate/registry_sync.py",
            "tooling/install/pi_install.py",
        ),
        # The b-lim launcher, removed by ADR-053.
        "retired": ("claude/bin/b-lim",),
    },
    "opencode": {
        "paths": _KIT_SHARED
        + (
            ":(glob)skills/*/prompt.md",
            ":(glob)claude/bin/b-state*.mjs",
            "claude/bin/b-candidate-snapshot.mjs",
            "claude/bin/b-protected.mjs",
            "claude/bin/b_run.py",
            "claude/bin/b_run_lib.py",
            "claude/bin/b_codegraph_worker.py",
            "claude/hooks/b-alexandria-guard.mjs",
            "claude/hooks/b-codegraph-session.mjs",
            "claude/hooks/b-path-guard.mjs",
            "claude/hooks/b-run-context.mjs",
            "claude/hooks/b-shell-context.mjs",
            "claude/hooks/b-spec-context.mjs",
            "claude/hooks/b-verify-gate.mjs",
            "references/runtimes.yaml",
            "opencode/bin",
            "opencode/plugins",
            # The render validates every runtime's entry, Pi's theme file included.
            "pi/themes",
            "tooling/generate/registry_sync.py",
            "tooling/install/opencode_install.py",
        ),
        "retired": (),
    },
}
KIT_EXCLUDE = ":(exclude,glob)**/README.md"
KIT_GIT_TIMEOUT = 30


def kit_pathspecs(runtime: str) -> list[str]:
    return [*KIT_PATHS[runtime]["paths"], *KIT_PATHS[runtime]["retired"], KIT_EXCLUDE]


def kit_version(source: Path, runtime: str) -> dict[str, Any]:
    """The version of what runs for one runtime, from the source's git history: all four fields, or none.

    Never raises and never fails an install. A source that is not the root of its own full SHA-1 git
    worktree has no version: nothing is guessed.
    """
    # Every GIT_* variable is cleared, so no inherited setting can point git at another repository.
    env = {name: value for name, value in os.environ.items() if not name.startswith("GIT_")}
    env.update({"GIT_NO_LAZY_FETCH": "1", "GIT_OPTIONAL_LOCKS": "0", "TZ": "UTC", "LC_ALL": "C"})

    def git(*args: str, ok: tuple[int, ...] = (0,)) -> tuple[int, str]:
        done = subprocess.run(
            ["git", "--no-replace-objects", "-c", "core.fsmonitor=false", "-C", str(source), *args],
            capture_output=True,
            text=True,
            env=env,
            stdin=subprocess.DEVNULL,
            timeout=KIT_GIT_TIMEOUT,
        )
        if done.returncode not in ok:
            raise ValueError(f"git exited {done.returncode}")
        return done.returncode, done.stdout.strip()

    try:
        paths = kit_pathspecs(runtime)
        if Path(git("rev-parse", "--show-toplevel")[1]).resolve() != source.resolve():
            return {}
        if git("rev-parse", "--is-shallow-repository")[1] != "false":
            return {}
        # A partial clone could fetch missing objects while counting; exit 1 means no such key.
        pattern = r"^(extensions\.partialclone|remote\..*\.promisor)$"
        if git("config", "--get-regexp", pattern, ok=(0, 1))[0] == 0:
            return {}
        commit = git("rev-list", "-1", "HEAD", "--", *paths)[1]
        if not re.fullmatch(r"[0-9a-f]{40}", commit):
            return {}
        # --full-history: a side-branch merge can never hide a commit, so the count never drops downstream.
        count = int(git("rev-list", "--count", "--full-history", "HEAD", "--", *paths)[1])
        date = git("log", "-1", "--no-show-signature", "--date=format-local:%Y-%m-%d", "--format=%cd", commit)[1]
        if count < 1 or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", date):
            return {}
        dirty = bool(git("status", "--porcelain", "--untracked-files=all", "--", *paths)[1])
    except (OSError, subprocess.SubprocessError, ValueError, RuntimeError):  # RuntimeError: a path that loops
        return {}
    return {"kit_seq": count, "kit_date": date, "kit_commit": commit, "kit_dirty": dirty}


def installed_kit(source: Path, runtime: str, read: dict[str, Any], *plans: dict[str, Any]) -> dict[str, Any]:
    """The version an install records, given the one `read` before it read the source.

    A source that changed since then gives no version: the installed files may come from either state. Kept
    user content means the installed runtime may differ from the commit, so the version is not clean.
    """
    kit = kit_version(source, runtime)
    if kit != read:
        return {}
    if kit and any(plan.get("diverged") for plan in plans):
        kit["kit_dirty"] = True
    return kit


def drop_kit(manifest: dict[str, Any]) -> bool:
    """Remove the version from a manifest; True when it held one."""
    held = [name for name in KIT_FIELDS if name in manifest]
    for name in held:
        del manifest[name]
    return bool(held)


class InstallError(Exception):
    """A refusal the user can act on."""


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def home_dir() -> Path:
    return Path.home()


def helper_bin_on_path() -> bool:
    """Whether PATH already holds any runtime's helper folder; all hold the same command names."""
    home = home_dir()
    roots = (".claude", ".pi/agent", ".config/opencode")
    folders = {os.path.realpath(home / root / "b-agentic" / "bin") for root in roots}
    return any(os.path.realpath(entry) in folders for entry in os.environ.get("PATH", "").split(os.pathsep) if entry)


def search_tool_lines() -> list[str]:
    """A printed hint for missing rg or fd; Debian installs fd as `fdfind`, and nothing is installed here."""
    missing = [
        tool
        for tool, names in (("rg", ("rg",)), ("fd", ("fd", "fdfind")))
        if not any(shutil.which(name) for name in names)
    ]
    if not missing:
        return []
    found = f"  Search tools not found on PATH: {', '.join(missing)}"
    if shutil.which("apt-get"):
        return [f"{found}. Install them with: sudo apt install ripgrep fd-find"]
    return [f"{found} (install ripgrep and fd with your system package manager)"]


def helper_path_hint(number: int, folder: str) -> list[str]:
    """The next step that puts the helpers on the PATH of the user's own terminal; no install writes it (ADR-045)."""
    return [
        f"  {number}. To type b-run, b-state, and b-snapshot in your own terminal, add this line to ~/.bashrc "
        "or ~/.zshrc and open a new shell:",
        f'       export PATH="$PATH:{folder}"',
    ]


def resolve_claude_dir_checked() -> tuple[Path, InstallError | None]:
    """Return the default ~/.claude directory and any unsupported-override error."""
    default = home_dir() / ".claude"
    for name in ("CLAUDE_CONFIG_DIR", "B_AGENTIC_CLAUDE_DIR"):
        value = os.environ.get(name)
        if not value:
            continue
        expanded = Path(os.path.expanduser(value))
        if expanded == default:
            continue
        try:
            same = os.path.realpath(expanded) == os.path.realpath(default)
        except (OSError, RecursionError) as exc:
            return default, InstallError(f"{name}={value}: cannot resolve directory ({exc})")
        if not same:
            return default, InstallError(
                f"{name}={value} is not supported: the managed hooks, agents, and instructions refer to "
                f"{default}. Unset it to install into {default}."
            )
    return default, None


def resolve_claude_dir() -> Path:
    """The default ~/.claude directory; any other configured directory is refused."""
    default, error = resolve_claude_dir_checked()
    if error is not None:
        raise error
    return default


# What this installer never touches: the OpenCode and Pi runtime directories, which only their own
# `--runtime=opencode` (ADR-059) and `--runtime=pi` (ADR-030) installers write.
CLAUDE_INSTALL_PROTECTED = (
    (".config/opencode", "the OpenCode runtime directory (managed only by --runtime=opencode)"),
    (".pi", "the Pi runtime directory (managed only by --runtime=pi)"),
)


def guard_destination(path: Path, protected: tuple[tuple[str, str], ...] = CLAUDE_INSTALL_PROTECTED) -> None:
    """Refuse to touch the other runtime's files, the home directory itself, or the filesystem root."""
    try:
        resolved = Path(os.path.realpath(path))
        home = home_dir()
        home_resolved = Path(os.path.realpath(home))
        protected_roots = [
            (description, {home / name, Path(os.path.realpath(home / name))}) for name, description in protected
        ]
    except RecursionError as exc:
        raise InstallError(f"cannot inspect {path}: {exc}") from exc
    if resolved in (Path("/"), home_resolved):
        raise InstallError(f"refusing to manage {path}")
    for description, roots in protected_roots:
        for root in roots:
            if resolved == root or root in resolved.parents:
                raise InstallError(f"refusing to write under {description}: {path}")


def check_directory_chain(
    path: Path, base: Path, protected: tuple[tuple[str, str], ...] = CLAUDE_INSTALL_PROTECTED
) -> None:
    """Every existing component from `base` down to `path` must be a real directory."""
    current = base
    for part in path.relative_to(base).parts:
        current = current / part
        if current.is_symlink():
            raise InstallError(f"{current} is a symlink; remove or replace it")
        if current.exists() and not current.is_dir():
            raise InstallError(f"{current} exists but is not a directory")
    guard_destination(path, protected)


def safe_manifest_status(
    path: Path,
    root: Path,
    protected: tuple[tuple[str, str], ...],
    config_destinations: list[tuple[str, Path]] | tuple[tuple[str, Path], ...] = (),
) -> tuple[bool, InstallError | None]:
    """Validate runtime root, protected roots, config disjointness, and regular-file status without opening path."""
    try:
        guard_destination(root, protected)
        guard_destination(path, protected)
    except (InstallError, RecursionError) as exc:
        return False, exc if isinstance(exc, InstallError) else InstallError(f"cannot inspect {path}: {exc}")
    try:
        if root.exists() and not root.is_dir():
            return False, InstallError(f"{root} exists but is not a directory")
        relative = path.relative_to(root)
        current = root
        for part in relative.parts[:-1]:
            current = current / part
            if current.is_symlink():
                return False, InstallError(f"{current} is a symlink; remove or replace it")
            if current.exists() and not current.is_dir():
                return False, InstallError(f"{current} exists but is not a directory")
        status = os.lstat(path)
    except (FileNotFoundError, NotADirectoryError):
        return False, None
    except (OSError, RecursionError) as exc:
        return False, InstallError(f"cannot inspect {path}: {exc}")
    except ValueError:
        return False, None
    if not stat.S_ISREG(status.st_mode):
        return False, InstallError(f"{path} must be a regular file")
    try:
        manifest_key = destination_identity(path)
    except (OSError, ValueError, RecursionError) as exc:
        return False, InstallError(f"cannot inspect {path}: {exc}")
    for cfg_label, cfg_path in config_destinations:
        try:
            if destination_identity(cfg_path) == manifest_key:
                return False, InstallError(
                    f"the install manifest ({path}) and {cfg_label} ({cfg_path}) resolve to the same file; "
                    "give each its own file before installing or uninstalling"
                )
        except (OSError, ValueError, RecursionError):
            continue
    return True, None


def extract_manifest_for_cross_check(
    raw: dict[str, Any],
    safe_rel_fn: Any,
    validate_fn: Any,
) -> tuple[dict[str, Any], list[str], InstallError | None]:
    """Extract valid ownership paths even when sibling manifest fields or keys are malformed."""
    validation_error: InstallError | None = None
    try:
        validate_fn(raw)
    except InstallError as exc:
        validation_error = exc
    valid_files: dict[str, Any] = {}
    files_obj = raw.get("files")
    if isinstance(files_obj, dict):
        for key, value in files_obj.items():
            try:
                valid_files[safe_rel_fn(key)] = value
            except InstallError:
                continue
    valid_pending_files: dict[str, Any] = {}
    pending_obj = raw.get("pending")
    if isinstance(pending_obj, dict):
        pending_files = pending_obj.get("files")
        if isinstance(pending_files, dict):
            for key, value in pending_files.items():
                try:
                    valid_pending_files[safe_rel_fn(key)] = value
                except InstallError:
                    continue
    sanitized: dict[str, Any] = {"files": valid_files, "pending": {"files": valid_pending_files}}
    if isinstance(raw.get("optional_components"), dict):
        sanitized["optional_components"] = raw["optional_components"]
    if isinstance(raw.get("mcp"), dict) and isinstance(raw["mcp"].get("servers"), dict):
        sanitized["mcp"] = {"servers": raw["mcp"]["servers"]}
    if isinstance(pending_obj, dict) and isinstance(pending_obj.get("mcp_servers"), dict):
        sanitized["pending"]["mcp_servers"] = pending_obj["mcp_servers"]
    return sanitized, merge_unique(list(valid_files), list(valid_pending_files)), validation_error


def destination_identity(path: Path) -> tuple[Any, ...]:
    """What a destination really is: its inode when it exists (catches hard links and symlink
    aliases), else its resolved path (catches two names that would create the same file)."""
    try:
        status = os.stat(path)
    except (FileNotFoundError, NotADirectoryError):
        return ("path", os.path.realpath(path))
    return ("inode", status.st_dev, status.st_ino)


def check_disjoint(destinations: list[tuple[str, Path]]) -> None:
    """No two destinations may be the same file: each is planned and written independently,
    so an alias would let one write silently undo another."""
    seen: dict[tuple[Any, ...], tuple[str, Path]] = {}
    for label, path in destinations:
        key = destination_identity(path)
        if key in seen:
            other_label, other_path = seen[key]
            raise InstallError(
                f"{label} ({path}) and {other_label} ({other_path}) resolve to the same file; "
                "give each its own file before installing or uninstalling"
            )
        seen[key] = (label, path)


def safe_relative(relative: Any) -> str:
    if not isinstance(relative, str) or "\x00" in relative:
        raise InstallError(f"unsafe managed path: {relative!r}")
    parts = Path(relative).parts
    if Path(relative).is_absolute() or not parts or ".." in parts or parts[0] not in MANAGED_ROOTS:
        raise InstallError(f"unsafe managed path: {relative!r}")
    return relative


def validate_manifest_containers(manifest: dict[str, Any], path: Path) -> None:
    for key in ("files", "pending", "mcp"):
        if key in manifest and not isinstance(manifest[key], dict):
            raise InstallError(f"{path}: {key} must be an object")
    pending = manifest.get("pending", {})
    if "files" in pending and not isinstance(pending["files"], dict):
        raise InstallError(f"{path}: pending.files must be an object")
    if "mcp_servers" in pending and not isinstance(pending["mcp_servers"], dict):
        raise InstallError(f"{path}: pending.mcp_servers must be an object")
    mcp = manifest.get("mcp", {})
    if "servers" in mcp and not isinstance(mcp["servers"], dict):
        raise InstallError(f"{path}: mcp.servers must be an object")


def read_json(path: Path) -> dict[str, Any]:
    if not path.exists():
        return {}
    try:
        value = json.loads(path.read_text())
    except (UnicodeDecodeError, ValueError, RecursionError) as exc:
        raise InstallError(f"{path} is not valid JSON ({exc}); fix or move it, then retry") from exc
    if not isinstance(value, dict):
        raise InstallError(f"{path} must contain a JSON object")
    return value


def json_text(value: dict[str, Any]) -> str:
    return json.dumps(value, indent=2, ensure_ascii=False) + "\n"


def find_block(text: str, label: str) -> tuple[int, int] | None:
    """Span of the one managed kernel block, None when absent; malformed markers refuse."""
    starts = [m.start() for m in re.finditer(re.escape(KERNEL_BLOCK_START), text)]
    ends = [m.start() for m in re.finditer(re.escape(KERNEL_BLOCK_END), text)]
    if not starts and not ends:
        return None
    if len(starts) != 1 or len(ends) != 1 or ends[0] < starts[0]:
        raise InstallError(
            f"{label} has duplicate, orphaned, or reversed b-agentic markers; repair or remove them manually, then retry"
        )
    return starts[0], ends[0] + len(KERNEL_BLOCK_END)


def validate_settings_shape(settings: dict[str, Any], label: str) -> None:
    permissions = settings.get("permissions", {})
    if not isinstance(permissions, dict):
        raise InstallError(f"{label}: permissions must be an object")
    for kind in ("allow", "ask", "deny"):
        if not isinstance(permissions.get(kind, []), list):
            raise InstallError(f"{label}: permissions.{kind} must be an array")
    if not isinstance(settings.get("statusLine", {}), dict):
        raise InstallError(f"{label}: statusLine must be an object")
    hooks = settings.get("hooks", {})
    if not isinstance(hooks, dict):
        raise InstallError(f"{label}: hooks must be an object")
    for event, entries in hooks.items():
        if not isinstance(entries, list):
            raise InstallError(f"{label}: hooks.{event} must be an array")
        for entry in entries:
            if not isinstance(entry, dict) or not isinstance(entry.get("hooks", []), list):
                raise InstallError(f"{label}: every hooks.{event} entry must be an object with a hooks array")
            if not all(isinstance(hook, dict) for hook in entry.get("hooks", [])):
                raise InstallError(f"{label}: every hook in hooks.{event} must be an object")


def validate_mcp_shape(config: dict[str, Any], label: str) -> None:
    if not isinstance(config.get("mcpServers", {}), dict):
        raise InstallError(f"{label}: mcpServers must be an object")


def merge_unique(*groups: list[Any]) -> list[Any]:
    merged: list[Any] = []
    for group in groups:
        for item in group:
            if item not in merged:
                merged.append(item)
    return merged


def remove_hook_items(hooks: dict[str, Any], items: list[dict[str, Any]]) -> bool:
    """Remove exactly the recorded hook dicts from `hooks`; return whether anything changed.

    An item matches only a hook dict equal to the recorded one inside a group with the recorded
    matcher, so a hook the user edited is never removed. Only groups and events this removal
    emptied are dropped; a group the user left empty stays.
    """
    changed = False
    for item in items:
        if not isinstance(item, dict) or not {"event", "matcher", "hook"} <= item.keys():
            continue  # a malformed record never matches anything
        entries = hooks.get(item["event"], [])
        emptied = []
        for entry in entries:
            if entry.get("matcher") == item["matcher"] and item["hook"] in entry.get("hooks", []):
                entry["hooks"].remove(item["hook"])
                changed = True
                if entry["hooks"] == []:
                    emptied.append(entry)
        if emptied:
            hooks[item["event"]] = [entry for entry in entries if not any(entry is gone for gone in emptied)]
            if hooks[item["event"]] == []:
                del hooks[item["event"]]
    return changed


class Installer:
    def __init__(
        self,
        source: Path,
        dry_run: bool,
        force: bool,
        ui: Ui | None = None,
        with_ids: list[str] | None = None,
        without_ids: list[str] | None = None,
        statusline_only: bool = False,
        *,
        defer_guards: bool = False,
    ) -> None:
        self.source = source
        # Sampled before the first source file is read: installed_kit records a version only when it still holds.
        self.kit_read = {} if dry_run or statusline_only else kit_version(source, "claude")
        self.statusline_only = statusline_only
        self.components = self.load_components()
        self.with_ids = with_ids or []
        self.without_ids = without_ids or []
        self.selection: dict[str, bool] = {key: False for key in self.components}
        self.ui = ui if ui is not None else Ui(enabled=False)
        if defer_guards:
            self.claude_dir, self.override_error = resolve_claude_dir_checked()
        else:
            self.claude_dir = resolve_claude_dir()
            self.override_error = None
        self.assets_dir = self.claude_dir / "b-agentic"
        self.manifest_path = self.assets_dir / "install.json"
        self.mcp_path = home_dir() / ".claude.json"
        self.dry_run = dry_run
        self.force = force
        self.stamp = f"{time.strftime('%Y%m%d%H%M%S')}-{uuid.uuid4().hex[:6]}"
        self.messages: list[str] = []
        self.warnings: list[str] = []
        self.counts = {"written": 0, "unchanged": 0, "kept": 0, "removed": 0}
        self.backed_up: set[Path] = set()
        self._bun: str | None = None
        self.checked_destinations: list[tuple[str, Path]] = []
        if not defer_guards:
            guard_destination(self.claude_dir)
            guard_destination(self.mcp_path)

    # -- optional components --------------------------------------------------
    def load_components(self) -> dict[str, dict[str, Any]]:
        try:
            return optional_components.load(self.source)
        except ValueError as exc:
            raise InstallError(str(exc)) from exc

    def select_components(self, manifest: dict[str, Any], *, label: str | None = None) -> None:
        """Fix the optional-component selection before any planning: flags, then a checkbox on a
        terminal when no flag was given, over the recorded (or inferred) state."""
        if self.statusline_only:
            return  # nothing optional is installed in this mode; every component stays deselected
        try:
            self.selection = optional_components.resolve(self.components, manifest, self.with_ids, self.without_ids)
        except ValueError as exc:
            raise InstallError(str(exc)) from exc
        if self.components and not (self.with_ids or self.without_ids) and self.ui.interactive:
            options = [(key, component["label"]) for key, component in self.components.items()]
            prefix = f"Optional components for {label}" if label else "Optional components"
            picked = self.ui.checklist(
                f"{prefix} (unchecked ones are not installed; installed ones that are unchecked are removed)",
                options,
                {key for key, on in self.selection.items() if on},
            )
            self.selection = {key: key in picked for key in self.components}

    def excluded_skills(self) -> set[str]:
        return optional_components.excluded_skills(self.components, self.selection)

    def excluded_servers(self) -> set[str]:
        return optional_components.excluded_servers(self.components, self.selection)

    # -- output ---------------------------------------------------------------
    def say(self, text: str) -> None:
        self.messages.append(("[dry-run] " if self.dry_run else "") + text)

    def warn(self, text: str) -> None:
        self.warnings.append(text)

    @staticmethod
    def display_text(text: str) -> str:
        return text.replace(str(home_dir()), "~")

    def display(self, path: Path | str) -> str:
        text = str(path)
        home = str(home_dir())
        return "~" + text[len(home) :] if text == home or text.startswith(home + os.sep) else text

    def plan_summary(
        self,
        files: dict[str, Any],
        kernel: dict[str, Any],
        settings: dict[str, Any],
        mcp: dict[str, Any],
    ) -> list[str]:
        def verb(text: Any, changed: str) -> str:
            return changed if text is not None else "unchanged"

        file_parts = [f"{len(files['writes'])} to write", f"{self.counts['unchanged']} unchanged"]
        if files["removals"]:
            file_parts.append(f"{len(files['removals'])} to remove")
        if self.counts["kept"]:
            file_parts.append(f"{self.counts['kept']} kept")
        if self.statusline_only:
            return [
                self.ui.style(self.display(self.claude_dir), "cyan"),
                f"  {self.ui.style('files', 'green')}: {', '.join(file_parts)}",
                f"  {self.ui.style('settings', 'green')}: settings.json status line {verb(settings['text'], 'merged')}",
                "  only the status line is installed (--statusline-only)",
            ]
        return [
            self.ui.style(self.display(self.claude_dir), "cyan"),
            f"  {self.ui.style('files', 'green')}: {', '.join(file_parts)}",
            f"  {self.ui.style('kernel', 'green')}: CLAUDE.md block "
            f"{verb(kernel['text'], 'updated' if kernel['existed'] else 'written')}",
            f"  {self.ui.style('settings', 'green')}: settings.json {verb(settings['text'], 'merged')}",
            f"  {self.ui.style('mcp', 'green')}: {self.display(self.mcp_path)} {verb(mcp['text'], 'merged')}",
            f"  {self.ui.style('optional', 'green')}: {optional_components.summary(self.components, self.selection)}",
        ]

    # -- destinations -------------------------------------------------------------
    def managed_path(self, relative: str) -> Path:
        """A payload destination: only real directories may sit between ~/.claude and the file."""
        path = self.claude_dir / safe_relative(relative)
        check_directory_chain(path.parent, self.claude_dir)
        if path.is_dir() and not path.is_symlink():
            raise InstallError(f"{path} is a directory; expected a file")
        guard_destination(path)
        return path

    def config_target(self, path: Path) -> Path:
        """A user-owned config file; a symlinked file is written through, never replaced."""
        target = Path(os.path.realpath(path)) if path.is_symlink() else path
        guard_destination(target)
        if target.exists() and not target.is_file():
            raise InstallError(f"{target} exists but is not a regular file")
        # The nearest existing ancestor must be a directory, so a symlink that resolves
        # beneath a regular file is refused now rather than after the payload is written.
        for ancestor in target.parents:
            if ancestor.exists():
                if not ancestor.is_dir():
                    raise InstallError(f"{ancestor} exists but is not a directory (needed for {target})")
                break
        return target

    def check_aliases(self, relatives: list[str]) -> None:
        """Config files, the manifest, and every payload destination must be pairwise distinct."""
        destinations: list[tuple[str, Path]] = [
            ("CLAUDE.md", self.config_target(self.claude_dir / "CLAUDE.md")),
            ("settings.json", self.config_target(self.claude_dir / "settings.json")),
            (".claude.json", self.config_target(self.mcp_path)),
            ("the install manifest", self.manifest_path),
        ]
        for relative in relatives:
            path = self.claude_dir / safe_relative(relative)
            if not path.is_symlink():  # a user-owned symlinked payload file is left alone
                destinations.append((relative, path))
        self.checked_destinations = destinations
        check_disjoint(destinations)

    def preflight(self) -> None:
        """Validate every directory the run may create or write into, before the first write."""
        if self.override_error is not None:
            raise self.override_error
        guard_destination(self.claude_dir)
        guard_destination(self.mcp_path)
        if self.claude_dir.exists() and not self.claude_dir.is_dir():
            raise InstallError(f"{self.claude_dir} exists but is not a directory")
        check_directory_chain(self.assets_dir, self.claude_dir)
        manifest = self.manifest_path
        if manifest.is_symlink() or (manifest.exists() and not manifest.is_file()):
            raise InstallError(f"{manifest} must be a regular file")
        guard_destination(manifest)
        backups = self.assets_dir / "backups"
        check_directory_chain(backups, self.claude_dir)
        for path in (self.claude_dir / "CLAUDE.md", self.claude_dir / "settings.json", self.mcp_path):
            self.config_target(path)
        self.check_aliases([])

    # -- writes (only called after planning) ----------------------------------------
    def is_wrapper(self, path: Path) -> bool:
        return path.parent == self.assets_dir / "bin" and path.name in WRAPPERS

    def require_wrapper_slot(self, path: Path, digest: str, owners: set[str]) -> None:
        """Skills call the wrappers by path, so refuse, before anything is written, a link or a file that
        b-agentic does not own there instead of keeping it and publishing skills that would run it."""
        if path.is_symlink() or (path.exists() and not path.is_file()):
            raise InstallError(f"{path} is not a regular file, but skills call it; remove it and re-run")
        if not path.exists() or self.force:
            return
        current = sha256(path.read_bytes())
        if current != digest and current not in owners:
            raise InstallError(
                f"{path} was not installed by b-agentic and differs from the wrapper skills call; "
                "move it aside, or pass --force to replace it after a backup"
            )
        if current == digest and not owners and not os.access(path, os.X_OK):
            raise InstallError(f"{path} is not executable, but skills call it; run chmod u+x on it, or pass --force")

    def bun_path(self) -> str:
        """The absolute Bun path, found once and only when an install needs it (an uninstall never does)."""
        if self._bun is None:
            self._bun = find_bun()
        return self._bun

    def write_bytes(self, path: Path, data: bytes) -> None:
        guard_destination(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        handle, temporary = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
        try:
            with os.fdopen(handle, "wb") as stream:
                stream.write(data)
            if path.exists():
                os.chmod(temporary, path.stat().st_mode & 0o777)
            if self.is_wrapper(path):
                os.chmod(temporary, WRAPPER_MODE)
            os.replace(temporary, path)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)

    def backup(self, path: Path) -> None:
        if path in self.backed_up or not path.is_file():
            return
        self.backed_up.add(path)
        relative = str(path).lstrip("/").replace("/", "__")
        target = self.assets_dir / "backups" / self.stamp / relative
        guard_destination(target)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target)

    def remove_file(self, path: Path) -> None:
        guard_destination(path)
        path.unlink(missing_ok=True)
        directory = path.parent
        while directory != self.claude_dir and directory.is_dir() and not any(directory.iterdir()):
            guard_destination(directory)
            directory.rmdir()
            directory = directory.parent

    # -- payload --------------------------------------------------------------
    def payload(self) -> dict[str, bytes]:
        files: dict[str, bytes] = {}
        if self.statusline_only:
            files[f"b-agentic/bin/{STATUSLINE_SCRIPT}"] = (
                self.source / "claude" / "bin" / STATUSLINE_SCRIPT
            ).read_bytes()
            return files
        registry = json.loads((self.source / "skills" / "registry.yaml").read_text())
        excluded = self.excluded_skills()
        # Skills call the agents, helpers, and wrappers below, so they are written last: an interrupted upgrade
        # then never publishes a skill that points at a command that was not installed yet.
        skills: dict[str, bytes] = {}
        for skill in registry["skills"]:
            name = skill["name"]
            if not isinstance(name, str) or not SKILL_NAME.fullmatch(name):
                raise InstallError(f"registry skill name is not a safe b-* name: {name!r}")
            if name in excluded:
                continue
            try:
                body = optional_components.filter_skill(
                    (self.source / "skills" / name / "SKILL.md").read_bytes().decode(),
                    excluded,
                    optional_components.optional_skills(self.components),
                )
            except ValueError as exc:
                raise InstallError(f"skills/{name}/SKILL.md: {exc}") from exc
            skills[f"skills/{name}/SKILL.md"] = body.encode()
        for path in sorted((self.source / "claude" / "agents").glob("b-*.md")):
            files[f"agents/{path.name}"] = path.read_bytes()
        for folder, patterns in (("bin", ("*.mjs", "*.py")), ("hooks", ("*.mjs",))):
            for pattern in patterns:
                for path in sorted((self.source / "claude" / folder).glob(pattern)):
                    files[f"b-agentic/{folder}/{path.name}"] = path.read_bytes()
        for name in WRAPPERS:
            files[f"b-agentic/bin/{name}"] = (self.source / "claude" / "bin" / name).read_bytes()
        for name in ("capabilities.yaml", "mcp_operations.yaml", "kernel.template.md", "artifacts.yaml"):
            files[f"b-agentic/references/{name}"] = (self.source / "references" / name).read_bytes()
        files = run_cli_payload(files, "b-agentic/bin/")
        files.update(skills)
        return files

    def kernel_block(self) -> str:
        kernel = (self.source / "references" / "kernel.template.md").read_text().strip("\n")
        try:
            kernel = optional_components.filter_kernel(kernel, self.excluded_skills())
        except ValueError as exc:
            raise InstallError(str(exc)) from exc
        return f"{KERNEL_BLOCK_START}\n{kernel}\n{KERNEL_BLOCK_END}"

    # -- manifest -------------------------------------------------------------
    def validate_manifest(self, manifest: dict[str, Any]) -> None:
        if manifest and manifest.get("schema") != MANIFEST_SCHEMA:
            raise InstallError(f"{self.manifest_path} has an unsupported schema; uninstall with the matching version")
        validate_manifest_containers(manifest, self.manifest_path)
        for relative in [*manifest.get("files", {}), *manifest.get("pending", {}).get("files", {})]:
            safe_relative(relative)

    def read_manifest(self) -> dict[str, Any]:
        manifest = read_json(self.manifest_path)
        self.validate_manifest(manifest)
        return manifest

    def write_manifest(self, manifest: dict[str, Any]) -> None:
        if self.dry_run:
            return
        text = json_text(manifest)
        if not self.manifest_path.exists() or self.manifest_path.read_text() != text:
            self.write_bytes(self.manifest_path, text.encode())

    # Ownership lookups: the last committed value and every value a run may have
    # written before it was interrupted.
    @staticmethod
    def file_owners(manifest: dict[str, Any], relative: str) -> set[str]:
        committed = manifest.get("files", {}).get(relative)
        return {d for d in [committed, *manifest.get("pending", {}).get("files", {}).get(relative, [])] if d}

    @staticmethod
    def kernel_owners(manifest: dict[str, Any]) -> set[str]:
        committed = manifest.get("kernel_sha256")
        return {d for d in [committed, *manifest.get("pending", {}).get("kernel", [])] if d}

    @staticmethod
    def mcp_candidates(manifest: dict[str, Any], name: str) -> list[Any]:
        committed = manifest.get("mcp", {}).get("servers", {}).get(name)
        pending = manifest.get("pending", {}).get("mcp_servers", {}).get(name, [])
        return [entry for entry in [committed, *pending] if entry is not None]

    @staticmethod
    def mcp_names(manifest: dict[str, Any]) -> list[str]:
        return merge_unique(
            list(manifest.get("mcp", {}).get("servers", {})),
            list(manifest.get("pending", {}).get("mcp_servers", {})),
        )

    # -- planning -----------------------------------------------------------------
    def plan_all(
        self, previous: dict[str, Any]
    ) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any], dict[str, Any]]:
        self.counts = {name: 0 for name in self.counts}
        self.warnings.clear()
        files = self.plan_files(previous)
        kernel = self.plan_kernel(previous)
        settings = self.plan_settings(previous.get("settings", {}))
        mcp = self.plan_mcp(previous)
        # A retired script that settings.json still names (an edited or unrecorded hook) stays,
        # still owned, so a hook never points at a script this run deleted; a later run removes
        # it once that hook entry is gone.
        hooks_dir = self.assets_dir / "hooks"
        # A hook this source no longer ships that settings still run, whoever owns the script: not this version.
        shipped = {script.name for script in (self.source / "claude" / "hooks").glob("*.mjs")}
        if any(os.path.lexists(hooks_dir / name) for name in settings["named_scripts"] - shipped):
            files["diverged"] = True
        removals: list[Path] = []
        for path in files["removals"]:
            if path.parent == hooks_dir and path.name in settings["named_scripts"]:
                relative = path.relative_to(self.claude_dir).as_posix()
                files["recorded"][relative] = sha256(path.read_bytes())
                self.warn(f"kept {path}: settings.json still runs it; remove that hook entry and re-run to delete it")
            else:
                removals.append(path)
        files["removals"] = removals
        return files, kernel, settings, mcp

    def plan_files(self, manifest: dict[str, Any]) -> dict[str, Any]:
        recorded: dict[str, str] = {}
        writes: list[tuple[Path, bytes, bool]] = []
        removals: list[Path] = []
        committed = manifest.get("files", {})
        desired = self.payload()
        for name in WRAPPERS:
            if f"b-agentic/bin/{name}" in desired:
                desired[f"b-agentic/bin/{name}"] = wrapper_bytes(
                    name, desired[f"b-agentic/bin/{name}"], self.bun_path()
                )
        diverged = False  # something user-owned stays in place of what this source ships
        for relative, data in desired.items():
            path = self.managed_path(relative)
            digest = sha256(data)
            owners = self.file_owners(manifest, relative)
            if self.is_wrapper(path):
                self.require_wrapper_slot(path, digest, owners)
            if path.is_symlink():
                self.warn(f"left user-owned symlink: {path}")
                self.counts["kept"] += 1
                diverged = True
                if relative in committed:
                    recorded[relative] = committed[relative]
            elif not path.exists():
                writes.append((path, data, False))
                recorded[relative] = digest
            else:
                current = sha256(path.read_bytes())
                if current == digest:
                    lost_exec_bit = (
                        (owners or self.force) and self.is_wrapper(path) and path.stat().st_mode & 0o777 != WRAPPER_MODE
                    )
                    if lost_exec_bit:
                        writes.append((path, data, True))  # same bytes, but the exec bit was lost
                        recorded[relative] = digest
                    else:
                        self.counts["unchanged"] += 1
                        # Byte equality is not ownership: only a file a previous run recorded is ours.
                        if owners:
                            recorded[relative] = digest
                elif current in owners or self.force:
                    writes.append((path, data, True))
                    recorded[relative] = digest
                else:
                    reason = "modified since install" if owners else "not installed by b-agentic"
                    self.warn(f"kept {path} ({reason}); pass --force to replace it after a backup")
                    self.counts["kept"] += 1
                    diverged = True
                    if relative in committed:
                        recorded[relative] = committed[relative]
        for relative in merge_unique(list(committed), list(manifest.get("pending", {}).get("files", {}))):
            if relative in desired:
                continue
            path = self.managed_path(relative)
            if path.is_symlink():
                diverged = True  # a link left where a retired file was may still be loaded
                continue
            if not path.exists():
                continue
            owners = self.file_owners(manifest, relative)
            if sha256(path.read_bytes()) in owners:
                removals.append(path)
            else:
                self.warn(f"kept retired file {path} (modified since install)")
                diverged = True
                if relative in committed:
                    recorded[relative] = committed[relative]
        return {"recorded": recorded, "writes": writes, "removals": removals, "diverged": diverged}

    def plan_kernel(self, manifest: dict[str, Any]) -> dict[str, Any]:
        path = self.claude_dir / "CLAUDE.md"
        target = self.config_target(path)
        if self.statusline_only:
            return {"target": target, "text": None, "existed": target.exists(), "sha256": None, "created": False}
        existed = target.exists()
        text = target.read_text() if existed else ""
        span = find_block(text, str(path))
        block = self.kernel_block()
        digest = sha256(block.encode())
        owners = self.kernel_owners(manifest)
        committed = manifest.get("kernel_sha256")
        created = bool(manifest.get("claude_md_created", False)) or not existed
        new_text: str | None
        diverged = False
        if span is None:
            new_text = text.rstrip("\n") + "\n\n" + block + "\n" if text.strip() else block + "\n"
            owned: str | None = digest
        else:
            current_digest = sha256(text[span[0] : span[1]].encode())
            if current_digest == digest:
                # Identical content is not ownership: only a block a previous run recorded is ours.
                new_text, owned = None, digest if digest in owners else None
            elif current_digest in owners or self.force:
                new_text, owned = text[: span[0]] + block + text[span[1] :], digest
            else:
                reason = "modified since install" if owners else "not installed by b-agentic"
                self.warn(f"kept the kernel block in {path} ({reason}); pass --force to replace it after a backup")
                self.counts["kept"] += 1
                diverged = True
                new_text, owned = None, committed
        return {
            "target": target,
            "text": new_text,
            "existed": existed,
            "sha256": owned,
            "created": created,
            "diverged": diverged,
        }

    def plan_settings(self, previous: dict[str, Any]) -> dict[str, Any]:
        path = self.claude_dir / "settings.json"
        target = self.config_target(path)
        settings = read_json(target)
        validate_settings_shape(settings, str(path))
        template = json.loads((self.source / "claude" / "configs" / "settings.template.json").read_text())
        # Resolved here, not in the constructor, so an uninstall never needs Bun.
        apply_bun_path(template, self.bun_path())
        record: dict[str, Any] = {"permissions": {}, "hooks": [], "statusLine": []}
        if self.statusline_only:
            record["statusLine"] = self.merge_status_line(settings, template, previous.get("statusLine", []), path)
            text = json_text(settings)
            return {
                "target": target,
                "text": text if not target.exists() or target.read_text() != text else None,
                "record": record,
                "named_scripts": set(),
            }
        permissions = settings.setdefault("permissions", {})
        for kind in ("allow", "ask", "deny"):
            existing = permissions.setdefault(kind, [])
            wanted = optional_components.filter_claude_rules(
                template["permissions"][kind], self.excluded_servers(), kind
            )
            recorded = previous.get("permissions", {}).get(kind, [])
            # A rule an earlier version added and this version no longer ships is retired,
            # but only if the manifest says it was ours.
            for rule in (rule for rule in recorded if rule not in wanted):
                while rule in existing:
                    existing.remove(rule)
            added = [rule for rule in recorded if rule in wanted]
            for rule in wanted:
                if rule not in existing:
                    existing.append(rule)
                    added.append(rule)
            record["permissions"][kind] = [rule for rule in dict.fromkeys(added) if rule in existing]
        hooks = settings.setdefault("hooks", {})
        recorded_hooks = previous.get("hooks", [])
        wanted_hooks = [
            {"event": event, "matcher": entry.get("matcher"), "hook": hook}
            for event, entries in template["hooks"].items()
            for entry in entries
            for hook in entry["hooks"]
        ]
        # A hook an earlier version recorded and this version no longer ships is retired, but only
        # if it is still exactly the recorded hook; an edited one stays and is reported below.
        remove_hook_items(hooks, [item for item in recorded_hooks if item not in wanted_hooks])
        for event, entries in template["hooks"].items():
            event_entries = hooks.setdefault(event, [])
            for entry in entries:
                matcher = entry.get("matcher")
                for hook in entry["hooks"]:
                    item = {"event": event, "matcher": matcher, "hook": hook}
                    matching = [e for e in event_entries if e.get("matcher") == matcher]
                    if any(hook in e.get("hooks", []) for e in matching):
                        # An identical hook is ours only if a prior run inserted it.
                        if item in recorded_hooks:
                            record["hooks"].append(item)
                    elif any(h.get("command") == hook["command"] for e in event_entries for h in e.get("hooks", [])):
                        self.warn(
                            f"the managed hook {hook['command']} already exists in {path} with a different matcher or "
                            "fields; left as is, so its safety coverage may be incomplete"
                        )
                    else:
                        if matcher is not None and matching:
                            matching[0].setdefault("hooks", []).append(dict(hook))
                        else:
                            event_entries.append(
                                {**({"matcher": matcher} if matcher is not None else {}), "hooks": [dict(hook)]}
                            )
                        record["hooks"].append(item)
        for event in [name for name, value in hooks.items() if value == []]:
            del hooks[event]
        if not hooks:
            del settings["hooks"]
        record["statusLine"] = self.merge_status_line(settings, template, previous.get("statusLine", []), path)
        shipped = {script.name for script in (self.source / "claude" / "hooks").glob("*.mjs")}
        named_scripts: set[str] = set()
        node_hooks: list[str] = []
        for entries in hooks.values():
            for entry in entries:
                for hook in entry.get("hooks", []) if isinstance(entry, dict) else []:
                    command = hook.get("command") if isinstance(hook, dict) else None
                    if isinstance(command, str):
                        found = re.findall(r"\.claude/b-agentic/hooks/([\w.-]+\.mjs)", command)
                        named_scripts.update(found)
                        # An entry b-agentic did not record (so it was left in place) that starts the hook
                        # with node: Node is no longer a supported runtime, and without it this hook would fail.
                        if found and (command.startswith("node ") or "exec node " in command):
                            node_hooks.append(found[0])
        for script in sorted(set(node_hooks)):
            self.warn(
                f"{path} still runs b-agentic/hooks/{script} with node, which b-agentic no longer supports "
                "(it was edited or never recorded, so it was left in place); remove that hook entry and install again"
            )
        for script in sorted(named_scripts - shipped):
            self.warn(
                f"{path} still runs b-agentic/hooks/{script}, which b-agentic no longer ships; "
                "remove that hook entry (it was edited or never recorded, so it was left in place)"
            )
        text = json_text(settings)
        return {
            "target": target,
            "text": text if not target.exists() or target.read_text() != text else None,
            "record": record,
            "named_scripts": named_scripts,
        }

    def merge_status_line(
        self, settings: dict[str, Any], template: dict[str, Any], recorded: list[Any], path: Path
    ) -> list[dict[str, Any]]:
        """Set the template's status line only when none is configured or the one present is exactly
        what an earlier run recorded; a status line the user owns is left as is. Returns the owned items."""
        wanted = template.get("statusLine")
        existing = settings.get("statusLine")
        if wanted is None:
            if existing is not None and existing in recorded:
                del settings["statusLine"]  # retired: still exactly the recorded one
            return []
        if existing is None or (existing != wanted and existing in recorded):
            settings["statusLine"] = dict(wanted)
            return [wanted]
        if existing == wanted:
            return [wanted] if wanted in recorded else []
        self.warn(
            f"{path} already sets a status line; left as is. Remove its statusLine entry and install again "
            "to use b-agentic/bin/b-statusline.mjs"
        )
        return []

    def plan_mcp(self, manifest: dict[str, Any]) -> dict[str, Any]:
        target = self.config_target(self.mcp_path)
        if self.statusline_only:
            return {"target": target, "text": None, "recorded": {}}
        config = read_json(target)
        validate_mcp_shape(config, str(self.mcp_path))
        servers = config.setdefault("mcpServers", {})
        excluded = self.excluded_servers()
        desired = {
            name: entry
            for name, entry in json.loads((self.source / "claude" / "configs" / "mcp.base.json").read_text())[
                "mcpServers"
            ].items()
            if name not in excluded
        }
        recorded: dict[str, Any] = {}
        for name, entry in desired.items():
            candidates = self.mcp_candidates(manifest, name)
            if name not in servers:
                servers[name] = entry
                recorded[name] = entry
            elif servers[name] == entry:
                if candidates:
                    recorded[name] = entry
            elif servers[name] in candidates:
                servers[name] = entry
                recorded[name] = entry
            else:
                self.warn(f"kept your existing MCP server '{name}' (differs from the managed entry)")
        for name in self.mcp_names(manifest):
            if name in recorded or name not in servers:
                continue
            if servers[name] in self.mcp_candidates(manifest, name):
                del servers[name]
            elif name in excluded:
                self.warn(f"kept your edited MCP server '{name}' although its optional component is not selected")
        text = json_text(config)
        return {
            "target": target,
            "text": text if not target.exists() or target.read_text() != text else None,
            "recorded": recorded,
        }

    # -- operations -----------------------------------------------------------
    def payload_relatives(self) -> list[str]:
        """Relative payload paths for the current selection without reading skill or agent bodies."""
        if self.statusline_only:
            return [f"b-agentic/bin/{STATUSLINE_SCRIPT}"]
        registry = json.loads((self.source / "skills" / "registry.yaml").read_text())
        excluded = self.excluded_skills()
        files: list[str] = []
        for path in sorted((self.source / "claude" / "agents").glob("b-*.md")):
            files.append(f"agents/{path.name}")
        for folder, patterns in (("bin", ("*.mjs", "*.py")), ("hooks", ("*.mjs",))):
            for pattern in patterns:
                for path in sorted((self.source / "claude" / folder).glob(pattern)):
                    files.append(f"b-agentic/{folder}/{path.name}")
        for name in WRAPPERS:
            files.append(f"b-agentic/bin/{name}")
        for name in ("capabilities.yaml", "mcp_operations.yaml", "kernel.template.md", "artifacts.yaml"):
            files.append(f"b-agentic/references/{name}")
        files = run_cli_order(files, "b-agentic/bin/")
        for skill in registry["skills"]:
            name = skill["name"]
            if not isinstance(name, str) or not SKILL_NAME.fullmatch(name):
                raise InstallError(f"registry skill name is not a safe b-* name: {name!r}")
            if name not in excluded:
                files.append(f"skills/{name}/SKILL.md")
        return files

    def cross_runtime_destinations(
        self,
        *,
        for_uninstall: bool,
        use_current_selection: bool = False,
        include_unforced_optional: bool = True,
    ) -> tuple[list[tuple[str, Path]], InstallError | None, dict[str, Any]]:
        """Collect (label, resolved_target) pairs for cross-runtime comparison without local guards."""

        def raw_target(path: Path) -> Path:
            try:
                return Path(os.path.realpath(path)) if path.is_symlink() else path
            except (OSError, RecursionError):
                return path

        config_destinations: list[tuple[str, Path]] = [
            ("CLAUDE.md", raw_target(self.claude_dir / "CLAUDE.md")),
            ("settings.json", raw_target(self.claude_dir / "settings.json")),
            (".claude.json", raw_target(self.mcp_path)),
        ]
        destinations: list[tuple[str, Path]] = [
            *config_destinations,
            ("the install manifest", raw_target(self.manifest_path)),
        ]
        manifest: dict[str, Any] = {}
        relatives: list[str] = []
        should_read, manifest_error = safe_manifest_status(
            self.manifest_path, self.claude_dir, CLAUDE_INSTALL_PROTECTED, config_destinations
        )
        if should_read:
            try:
                raw_manifest = read_json(self.manifest_path)
            except (InstallError, OSError, RecursionError) as exc:
                manifest_error = (
                    exc if isinstance(exc, InstallError) else InstallError(f"cannot read {self.manifest_path}: {exc}")
                )
            else:
                manifest, relatives, manifest_error = extract_manifest_for_cross_check(
                    raw_manifest, safe_relative, self.validate_manifest
                )
        if not for_uninstall:
            if use_current_selection or self.statusline_only:
                payload_relatives = self.payload_relatives()
            else:
                saved = self.selection
                try:
                    manifest_for_selection = manifest if include_unforced_optional else {}
                    self.selection = optional_components.resolve(
                        self.components, manifest_for_selection, self.with_ids, self.without_ids
                    )
                    payload_relatives = self.payload_relatives()
                except ValueError as exc:
                    payload_relatives = []
                    if manifest_error is None:
                        manifest_error = InstallError(str(exc))
                finally:
                    self.selection = saved
            relatives = merge_unique(relatives, payload_relatives)
        for relative in relatives:
            path = self.claude_dir / safe_relative(relative)
            try:
                is_link = path.is_symlink()
            except OSError as exc:
                if manifest_error is None:
                    manifest_error = InstallError(f"cannot inspect {path}: {exc}")
                continue
            if not is_link:
                destinations.append((relative, path))
        return destinations, manifest_error, manifest

    def validate_destinations(self) -> tuple[dict[str, Any], list[str]]:
        """Preflight the destinations and read the manifest; repeated after a prompt, so a change
        made while it was open (an alias, a symlink) is refused rather than planned around."""
        self.preflight()
        previous = self.read_manifest()
        if self.statusline_only and previous and previous.get("scope") != STATUSLINE_SCOPE:
            raise InstallError(
                f"{self.manifest_path} records a full b-agentic install, which already includes the status line; "
                "run install.sh without --statusline-only, or uninstall first"
            )
        payload = list(self.payload())
        self.check_aliases(
            merge_unique(
                payload,
                list(previous.get("files", {})),
                list(previous.get("pending", {}).get("files", {})),
            )
        )
        return previous, payload

    def prepare_component_selection(
        self,
        *,
        emit_notes: bool = True,
        checklist_label: str | None = None,
        defer_preflight: bool = False,
        manifest: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        if defer_preflight:
            if manifest is None:
                should_read, _ = safe_manifest_status(self.manifest_path, self.claude_dir, CLAUDE_INSTALL_PROTECTED)
                manifest = self.read_manifest() if should_read else {}
        else:
            self.preflight()
            manifest = self.read_manifest()
        if emit_notes:
            notes = [line for line in os.environ.get("B_AGENTIC_NOTES", "").splitlines() if line]
            for note in notes:
                if self.ui.fancy:
                    self.ui.step(self.display_text(note))
                else:
                    print(note)
            self.ui.step(f"Source: {self.display(self.source)}")
        self.select_components(manifest, label=checklist_label)
        return manifest

    def announce_install_counts(self, payload: list[str], *, checklist_label: str | None = None) -> None:
        skill_count = len({relative.split("/")[1] for relative in payload if relative.startswith("skills/")})
        agent_count = sum(1 for relative in payload if relative.startswith("agents/"))
        if self.statusline_only:
            self.ui.step("Status line only: 1 managed file, no skills, agents, hooks, kernel, or MCP servers")
        else:
            label = f"Claude Code: {skill_count} skills" if checklist_label else f"Found {skill_count} skills"
            self.ui.step(f"{label}, {agent_count} agents, {len(payload)} managed files")

    def prepare_install_destinations(
        self, *, emit_notes: bool = True, checklist_label: str | None = None
    ) -> dict[str, Any]:
        self.prepare_component_selection(emit_notes=emit_notes, checklist_label=checklist_label)
        previous, payload = self.validate_destinations()
        self.announce_install_counts(payload, checklist_label=checklist_label)
        return previous

    def prepare_install(
        self, *, emit_notes: bool = True, checklist_label: str | None = None
    ) -> tuple[dict[str, Any], tuple[dict[str, Any], dict[str, Any], dict[str, Any], dict[str, Any]]]:
        previous = self.prepare_install_destinations(emit_notes=emit_notes, checklist_label=checklist_label)
        # Plan everything first: any structural refusal happens before the first write.
        return previous, self.plan_all(previous)

    def replan_install(
        self,
    ) -> tuple[dict[str, Any], tuple[dict[str, Any], dict[str, Any], dict[str, Any], dict[str, Any]]]:
        previous, _ = self.validate_destinations()
        return previous, self.plan_all(previous)

    def apply_install(
        self,
        previous: dict[str, Any],
        planned: tuple[dict[str, Any], dict[str, Any], dict[str, Any], dict[str, Any]],
    ) -> None:
        files, kernel, settings, mcp = planned
        final = {
            "schema": MANIFEST_SCHEMA,
            "target": "claude",
            "claude_md_created": kernel["created"],
            "kernel_sha256": kernel["sha256"],
            "files": dict(sorted(files["recorded"].items())),
            "settings": settings["record"],
            "mcp": {"file": str(self.mcp_path), "servers": mcp["recorded"]},
            "optional_components": dict(self.selection),
        }
        if self.statusline_only:
            final["scope"] = STATUSLINE_SCOPE
        elif not self.dry_run:
            final.update(installed_kit(self.source, "claude", self.kit_read, files, kernel))
        # Intent: keep the last committed ownership and list what this run may write as `pending`,
        # so an interruption leaves a manifest that recognizes both the old and the new state.
        old_pending = previous.get("pending", {})
        intent: dict[str, Any] = (
            json.loads(json.dumps(previous)) if previous else {"schema": MANIFEST_SCHEMA, "target": "claude"}
        )
        intent.update({"claude_md_created": kernel["created"], "optional_components": dict(self.selection)})
        drop_kit(intent)  # an interrupted run leaves a mix of two versions, so it claims neither
        if self.statusline_only:
            intent["scope"] = STATUSLINE_SCOPE
        else:
            intent.pop("scope", None)  # a full install replaces a status-line-only one
        intent.setdefault("kernel_sha256", None)
        intent.setdefault("files", {})
        intent.setdefault("mcp", {"file": str(self.mcp_path), "servers": {}})
        old_settings = intent.setdefault("settings", {"permissions": {}, "hooks": [], "statusLine": []})
        old_settings["permissions"] = {
            kind: merge_unique(old_settings.get("permissions", {}).get(kind, []), rules)
            for kind, rules in settings["record"]["permissions"].items()
        }
        old_settings["hooks"] = merge_unique(old_settings.get("hooks", []), settings["record"]["hooks"])
        old_settings["statusLine"] = merge_unique(old_settings.get("statusLine", []), settings["record"]["statusLine"])
        # Keep every older pending key (a retired file or a dropped server may still be scheduled
        # for cleanup) and add this run's planned values, so a second interruption loses nothing.
        pending_files = {relative: list(digests) for relative, digests in old_pending.get("files", {}).items()}
        for relative, digest in files["recorded"].items():
            pending_files[relative] = merge_unique(pending_files.get(relative, []), [digest])
        pending_servers = {name: list(entries) for name, entries in old_pending.get("mcp_servers", {}).items()}
        for name, entry in mcp["recorded"].items():
            pending_servers[name] = merge_unique(pending_servers.get(name, []), [entry])
        intent["pending"] = {
            "files": pending_files,
            "kernel": merge_unique(old_pending.get("kernel", []), [kernel["sha256"]] if kernel["sha256"] else []),
            "mcp_servers": pending_servers,
        }
        self.write_manifest(intent)
        for path, data, replace in files["writes"]:
            if not self.dry_run:
                if replace:
                    self.backup(path)
                self.write_bytes(path, data)
            self.counts["written"] += 1
        if kernel["text"] is not None:
            if not self.dry_run:
                self.backup(kernel["target"])
                self.write_bytes(kernel["target"], kernel["text"].encode())
            self.say(f"kernel block {'updated' if kernel['existed'] else 'written'} in {self.claude_dir / 'CLAUDE.md'}")
        if settings["text"] is not None:
            if not self.dry_run:
                self.backup(settings["target"])
                self.write_bytes(settings["target"], settings["text"].encode())
            self.say(f"settings merged in {self.claude_dir / 'settings.json'}")
        if mcp["text"] is not None:
            if not self.dry_run:
                self.backup(mcp["target"])
                self.write_bytes(mcp["target"], mcp["text"].encode())
            self.say(f"MCP servers merged in {self.mcp_path}; restart Claude Code to load them")
        # Retired files go last: new scripts exist before settings name them, and settings stop
        # naming a retired script before it is deleted. A retired script that settings still name
        # (an edited or unrecorded hook) was already dropped from `removals` by `plan_all`.
        for path in files["removals"]:
            if not self.dry_run:
                self.remove_file(path)
            self.counts["removed"] += 1
        self.write_manifest(final)

    def install(self) -> None:
        previous, planned = self.prepare_install()
        if self.ui.fancy:
            self.ui.box("Installation Summary", self.plan_summary(*planned))
            if self.ui.interactive:
                if not self.ui.confirm("Proceed with installation?", default=True):
                    raise InstallError(
                        f"installation cancelled; nothing under {self.claude_dir} or {self.mcp_path} was changed"
                    )
                # The prompt may stay open for minutes: plan again from the files as they are now, so
                # edits made meanwhile are merged rather than overwritten by the earlier snapshot.
                previous, planned = self.replan_install()
        self.apply_install(previous, planned)

    def prepare_uninstall_destinations(self) -> tuple[dict[str, Any], list[str]] | None:
        self.preflight()
        manifest = self.read_manifest()
        if not manifest:
            self.say("nothing to uninstall: no b-agentic manifest found")
            return None
        keys = merge_unique(list(manifest.get("files", {})), list(manifest.get("pending", {}).get("files", {})))
        self.check_aliases(keys)
        return manifest, keys

    def plan_uninstall(
        self, state: tuple[dict[str, Any], list[str]] | None
    ) -> tuple[list[Path], tuple[tuple[dict[str, Any] | None, str], ...]] | None:
        if state is None:
            return None
        manifest, keys = state
        # Plan: parse every user file first so a malformed one refuses before any removal.
        removals: list[Path] = []
        for relative in keys:
            path = self.managed_path(relative)
            if path.is_symlink() or not path.exists():
                continue
            if sha256(path.read_bytes()) in self.file_owners(manifest, relative):
                removals.append(path)
            else:
                self.warn(f"kept {path} (modified since install)")
        kernel_plan = self.plan_kernel_removal(manifest)
        settings_plan = self.plan_settings_removal(manifest.get("settings", {}))
        mcp_plan = self.plan_mcp_removal(manifest)
        plans = (
            (kernel_plan, f"kernel block removed from {self.claude_dir / 'CLAUDE.md'}"),
            (settings_plan, f"settings entries removed from {self.claude_dir / 'settings.json'}"),
            (mcp_plan, f"MCP servers removed from {self.mcp_path}"),
        )
        return removals, plans

    def prepare_uninstall(
        self,
    ) -> tuple[list[Path], tuple[tuple[dict[str, Any] | None, str], ...]] | None:
        return self.plan_uninstall(self.prepare_uninstall_destinations())

    def apply_uninstall(
        self,
        prepared: tuple[list[Path], tuple[tuple[dict[str, Any] | None, str], ...]] | None,
    ) -> None:
        if prepared is None:
            return
        removals, plans = prepared
        if not self.dry_run:
            # Before the first removal: a half-removed kit has no version.
            manifest = self.read_manifest()
            if drop_kit(manifest):
                self.write_manifest(manifest)
        for plan, message in plans:
            if plan is None:
                continue
            if not self.dry_run:
                self.backup(plan["target"])
                if plan.get("delete"):
                    self.remove_file(plan["target"])
                else:
                    self.write_bytes(plan["target"], plan["text"].encode())
            self.say(message)
        # Scripts are removed after the recorded hooks stop naming them. A hook the user edited, or
        # one the manifest never recorded, stays in settings.json and may name a removed script.
        for path in removals:
            if not self.dry_run:
                self.remove_file(path)
            self.counts["removed"] += 1
        if not self.dry_run:
            guard_destination(self.manifest_path)
            self.manifest_path.unlink(missing_ok=True)
            for folder in ("bin", "hooks", "references"):
                directory = self.assets_dir / folder
                if directory.is_dir() and not any(directory.iterdir()):
                    guard_destination(directory)
                    directory.rmdir()
            if self.assets_dir.is_dir() and not any(self.assets_dir.iterdir()):
                guard_destination(self.assets_dir)
                self.assets_dir.rmdir()
            elif (self.assets_dir / "backups").is_dir():
                self.say(f"backups kept in {self.assets_dir / 'backups'}")

    def uninstall(self) -> None:
        self.apply_uninstall(self.prepare_uninstall())

    def plan_kernel_removal(self, manifest: dict[str, Any]) -> dict[str, Any] | None:
        owners = self.kernel_owners(manifest)
        if not owners:
            return None  # the block was never ours
        path = self.claude_dir / "CLAUDE.md"
        target = self.config_target(path)
        if not target.exists():
            return None
        text = target.read_text()
        span = find_block(text, str(path))
        if span is None:
            return None
        if sha256(text[span[0] : span[1]].encode()) not in owners:
            self.warn(f"kept the modified kernel block in {path}")
            return None
        remaining = (text[: span[0]].rstrip("\n") + "\n\n" + text[span[1] :].lstrip("\n")).strip("\n")
        if manifest.get("claude_md_created") and not remaining:
            return {"target": target, "delete": True}
        return {"target": target, "text": remaining + "\n" if remaining else ""}

    def plan_settings_removal(self, record: dict[str, Any]) -> dict[str, Any] | None:
        path = self.claude_dir / "settings.json"
        target = self.config_target(path)
        if not target.exists():
            return None
        settings = read_json(target)
        validate_settings_shape(settings, str(path))
        changed = False
        permissions = settings.get("permissions", {})
        for kind, rules in record.get("permissions", {}).items():
            existing = permissions.get(kind)
            if isinstance(existing, list):
                kept = [rule for rule in existing if rule not in rules]
                if kept != existing:
                    changed = True
                    permissions[kind] = kept
                    if kept == []:
                        del permissions[kind]
        if permissions == {} and "permissions" in settings and changed:
            del settings["permissions"]
        hooks = settings.get("hooks", {})
        if remove_hook_items(hooks, record.get("hooks", [])):
            changed = True
        if hooks == {} and "hooks" in settings and changed:
            del settings["hooks"]
        if settings.get("statusLine") is not None and settings["statusLine"] in record.get("statusLine", []):
            del settings["statusLine"]
            changed = True
        return {"target": target, "text": json_text(settings)} if changed else None

    def plan_mcp_removal(self, manifest: dict[str, Any]) -> dict[str, Any] | None:
        names = self.mcp_names(manifest)
        target = self.config_target(self.mcp_path)
        if not target.exists() or not names:
            return None
        config = read_json(target)
        validate_mcp_shape(config, str(self.mcp_path))
        servers = config.get("mcpServers", {})
        removed = [name for name in names if servers.get(name) in self.mcp_candidates(manifest, name)]
        for name in removed:
            del servers[name]
        if not removed:
            return None
        if servers == {}:
            del config["mcpServers"]
        return {"target": target, "text": json_text(config)}

    def next_steps(self) -> list[str]:
        if self.statusline_only:
            return [
                "Next steps:",
                "  1. Restart Claude Code so the status line loads.",
                "  Only the status line is installed; run install.sh without --statusline-only for the full setup.",
            ]
        missing = [tool for tool in PREREQUISITES if shutil.which(tool) is None]
        lines = [
            "Next steps:",
            "  1. Restart Claude Code so skills, agents, hooks, settings, and MCP servers load.",
        ]
        if not helper_bin_on_path():
            lines += helper_path_hint(2, "$HOME/.claude/b-agentic/bin")
        if self.components:
            lines.append(
                "  Optional components ("
                + optional_components.summary(self.components, self.selection)
                + "): re-run with --with=<id> or --without=<id>, or use the checkbox, to change them."
            )
        if missing:
            lines.append(
                f"  Tools not found on PATH (install them to enable the affected workflows): {', '.join(missing)}"
            )
        return lines + search_tool_lines()

    def report_fancy(self, operation: str) -> None:
        verb = "Uninstalled" if operation == "uninstall" else "Installed"
        summary = ", ".join(f"{count} {name}" for name, count in self.counts.items() if count)
        label = "[dry-run] " if self.dry_run else ""
        ok = self.ui.glyph["ok"]
        self.ui.step(f"{label}{'Uninstall' if operation == 'uninstall' else 'Installation'} complete", done=True)
        lines = [f"{self.ui.style(ok, 'green')} {self.display(self.claude_dir)}", f"  {summary or 'no changes'}"]
        lines += [f"  {self.display_text(message)}" for message in self.messages]
        self.ui.box(f"{label}{verb}", lines, tone="green")
        if self.warnings:
            self.ui.box(
                "Warnings", [f"{self.ui.style('!', 'yellow')} {warning}" for warning in self.warnings], tone="yellow"
            )
        if operation != "uninstall" and not self.dry_run:
            self.ui.box("Next steps", [line[2:] if line.startswith("  ") else line for line in self.next_steps()[1:]])
        self.ui.emit()

    def report(self, operation: str) -> None:
        if self.ui.fancy:
            self.report_fancy(operation)
            return
        for message in self.messages:
            print(message)
        for warning in self.warnings:
            print(f"warning: {warning}", file=sys.stderr)
        summary = ", ".join(f"{count} {name}" for name, count in self.counts.items() if count)
        label = "[dry-run] " if self.dry_run else ""
        print(f"{label}b-agentic {operation} for Claude Code ({self.claude_dir}): {summary or 'no changes'}")
        if operation != "uninstall" and not self.dry_run:
            print("\n".join(self.next_steps()))


def source_revision(source: Path) -> str | None:
    try:
        return subprocess.run(
            ["git", "-C", str(source), "rev-parse", "--short", "HEAD"], capture_output=True, text=True, check=True
        ).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return None


def add_optional_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--with",
        dest="with_ids",
        action="append",
        default=[],
        metavar="ID[,ID]",
        help="install these optional components (repeatable); see skills/registry.yaml optional_components",
    )
    parser.add_argument(
        "--without",
        dest="without_ids",
        action="append",
        default=[],
        metavar="ID[,ID]",
        help="remove or skip these optional components (repeatable)",
    )


def parse_optional_arguments(source: Path, args: argparse.Namespace) -> tuple[list[str], list[str]]:
    try:
        known = optional_components.load(source)
        with_ids = optional_components.parse_ids(args.with_ids, known, "--with")
        without_ids = optional_components.parse_ids(args.without_ids, known, "--without")
        if set(with_ids) & set(without_ids):
            raise ValueError(f"--with and --without both name: {', '.join(sorted(set(with_ids) & set(without_ids)))}")
    except ValueError as exc:
        raise InstallError(str(exc)) from exc
    return with_ids, without_ids


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--uninstall", action="store_true", help="remove what the manifest recorded")
    parser.add_argument("--dry-run", action="store_true", help="print the plan and change nothing")
    parser.add_argument("--force", action="store_true", help="replace modified or unmanaged files after a backup")
    parser.add_argument("-y", "--yes", action="store_true", help="skip interactive questions and use defaults")
    parser.add_argument("--source", default=str(ROOT), help="b-agentic source checkout (default: this repository)")
    parser.add_argument(
        "--statusline-only",
        action="store_true",
        help="install only the status line (b-statusline.mjs and its settings.json entry)",
    )
    add_optional_arguments(parser)
    args = parser.parse_args(argv)
    try:
        if args.uninstall and (args.with_ids or args.without_ids):
            raise InstallError("--with and --without cannot be combined with --uninstall")
        if args.statusline_only and (args.uninstall or args.with_ids or args.without_ids):
            raise InstallError(
                "--statusline-only cannot be combined with --uninstall, --with, or --without "
                "(a plain --uninstall removes a status-line-only install)"
            )
        source = Path(args.source).resolve()
        if not (source / "skills" / "registry.yaml").is_file() or not (source / "claude" / "agents").is_dir():
            raise InstallError(f"{source} is not a b-agentic Claude Code source checkout")
        ui = Ui(enabled=not (args.yes or args.dry_run or args.uninstall))
        ui.header()
        installer = Installer(
            source,
            args.dry_run,
            args.force,
            ui,
            *parse_optional_arguments(source, args),
            args.statusline_only,
        )
        try:
            if args.uninstall:
                installer.uninstall()
                installer.report("uninstall")
            else:
                installer.install()
                if ui.interactive and not args.dry_run and not args.statusline_only:
                    vendor_warnings, _ = vendor_tools.offer("claude", ui)
                    installer.warnings.extend(vendor_warnings)
                installer.report(f"install ({source_revision(source) or 'unversioned source'})")
        finally:
            ui.close()
    except InstallError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    except OSError as exc:
        print(
            f"error: {exc}; the manifest records the interrupted run, so fix the cause and rerun the same command "
            "(or --uninstall)",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
