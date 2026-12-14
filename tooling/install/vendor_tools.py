"""Opt-in interactive installation of external runtime and workflow tools via native curl installers.

Beyond the runtime and workflow tools, the Herdr desktop app is offered like any missing tool, and herdr-mods
(its git-panel mod and themes) is offered on every interactive run once the app and its config home exist.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from claude_install_ui import Ui

CLAUDE_INSTALL_CMD = "curl -fsSL https://claude.ai/install.sh | bash"
OPENCODE_INSTALL_CMD = "curl -fsSL https://opencode.ai/v2/install | bash"
PI_INSTALL_CMD = "curl -fsSL https://pi.dev/install.sh | sh"
RTK_INSTALL_CMD = "curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh"
CODEGRAPH_INSTALL_CMD = "curl -fsSL https://raw.githubusercontent.com/colbymchenry/codegraph/main/install.sh | sh"
HERDR_APP_INSTALL_CMD = "curl -fsSL https://releases.herdr.dev/app/install.sh | sh"
HERDR_MODS_INSTALL_CMD = "curl -fsSL https://raw.githubusercontent.com/dhoaibao/herdr-mods/main/install.sh | sh"
RTK_HOOK_CMD = "rtk init -g --hook-only --auto-patch"
RTK_PI_HOOK_CMD = "rtk init -g --agent pi --hook-only --auto-patch"
# --no-patch: without it rtk also writes under ~/.claude, which this runtime's install never touches.
RTK_OPENCODE_HOOK_CMD = "rtk init -g --opencode --hook-only --no-patch"

RUNTIME_TOOLS: dict[str, tuple[tuple[str, str], ...]] = {
    "claude": (
        ("claude", CLAUDE_INSTALL_CMD),
        ("rtk", RTK_INSTALL_CMD),
        ("codegraph", CODEGRAPH_INSTALL_CMD),
        ("herdr-app", HERDR_APP_INSTALL_CMD),
    ),
    "pi": (
        ("pi", PI_INSTALL_CMD),
        ("rtk", RTK_INSTALL_CMD),
        ("codegraph", CODEGRAPH_INSTALL_CMD),
        ("herdr-app", HERDR_APP_INSTALL_CMD),
    ),
    "opencode": (
        ("opencode", OPENCODE_INSTALL_CMD),
        ("rtk", RTK_INSTALL_CMD),
        ("codegraph", CODEGRAPH_INSTALL_CMD),
        ("herdr-app", HERDR_APP_INSTALL_CMD),
    ),
    "all": (
        ("claude", CLAUDE_INSTALL_CMD),
        ("pi", PI_INSTALL_CMD),
        ("opencode", OPENCODE_INSTALL_CMD),
        ("rtk", RTK_INSTALL_CMD),
        ("codegraph", CODEGRAPH_INSTALL_CMD),
        ("herdr-app", HERDR_APP_INSTALL_CMD),
    ),
}


def local_bin_dir() -> Path:
    return Path.home() / ".local" / "bin"


def opencode_bin_dir() -> Path:
    """Where OpenCode's own install script puts `opencode`."""
    return Path.home() / ".opencode" / "bin"


def herdr_config_home() -> Path:
    """The folder the herdr-mods installer needs: HERDR_APP_HOME when non-empty, else ~/.config/herdr-app."""
    override = os.environ.get("HERDR_APP_HOME")
    return Path(override) if override else Path.home() / ".config" / "herdr-app"


def find_tool(name: str) -> str | None:
    """Locate a tool on PATH first, then in the folder its native script installs into."""
    found = shutil.which(name)
    if found is not None:
        return found
    candidate = (opencode_bin_dir() if name == "opencode" else local_bin_dir()) / name
    try:
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return str(candidate)
    except OSError:
        # An inaccessible path (or one reached through a directory we cannot traverse) is "not found", never a
        # failure: offer() runs after the sync has already committed.
        return None
    return None


def rtk_hook_configured(rtk_path: str) -> bool:
    """Return True when `rtk init --show` reports the Claude settings.json PreToolUse hook is configured."""
    try:
        result = subprocess.run(
            [rtk_path, "init", "--show"],
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=15,
            stdin=subprocess.DEVNULL,
            check=False,
        )
    except (OSError, subprocess.SubprocessError, UnicodeError):
        return False
    if result.returncode != 0:
        return False
    output = result.stdout + "\n" + result.stderr
    return any(
        "[ok]" in line and "settings.json" in line and "RTK hooks configured" in line for line in output.splitlines()
    )


def pi_rtk_hook_path() -> Path:
    """The extension `rtk init -g --agent pi` writes. The Pi installer refuses any other Pi agent folder."""
    return Path.home() / ".pi" / "agent" / "extensions" / "rtk.ts"


def pi_rtk_hook_present() -> bool:
    """Whether anything sits at the hook path: `rtk init --show` does not report the Pi hook.

    A path that cannot be checked reads as absent on Python 3.14; older versions may raise PermissionError, which the
    caller reports as a warning.
    """
    path = pi_rtk_hook_path()
    return path.is_symlink() or path.exists()


def opencode_rtk_plugin_path() -> Path:
    """The plugin `rtk init -g --opencode` writes. rtk ignores XDG_CONFIG_HOME, which the OpenCode installer
    refuses when it names another folder."""
    return Path.home() / ".config" / "opencode" / "plugins" / "rtk.ts"


def opencode_rtk_plugin_present() -> bool:
    """Whether anything sits at the plugin path, a dangling link included."""
    path = opencode_rtk_plugin_path()
    return path.is_symlink() or path.exists()


def _run_shell(command: str) -> int:
    result = subprocess.run(
        ["bash", "-o", "pipefail", "-c", command],
        stdin=subprocess.DEVNULL,
        check=False,
    )
    return result.returncode


def _run_hook(rtk_path: str) -> int:
    result = subprocess.run(
        [rtk_path, "init", "-g", "--hook-only", "--auto-patch"],
        stdin=subprocess.DEVNULL,
        check=False,
    )
    return result.returncode


def _run_pi_hook(rtk_path: str) -> int:
    # With PI_CODING_AGENT_DIR set, rtk treats the folder as shared with OMP: it warns and keeps an extra state
    # file. The only folder the Pi installer accepts is rtk's default, so the target is the same without it.
    env = {key: value for key, value in os.environ.items() if key != "PI_CODING_AGENT_DIR"}
    result = subprocess.run(
        [rtk_path, *RTK_PI_HOOK_CMD.split()[1:]],
        stdin=subprocess.DEVNULL,
        env=env,
        check=False,
    )
    return result.returncode


def _run_opencode_hook(rtk_path: str) -> int:
    result = subprocess.run(
        [rtk_path, *RTK_OPENCODE_HOOK_CMD.split()[1:]],
        stdin=subprocess.DEVNULL,
        check=False,
    )
    return result.returncode


def _ask_and_run(name: str, command: str, ui: Ui, warnings: list[str], question: str | None = None) -> str:
    """Confirm and run one curl install. Returns "ok", "declined", "failed", or "cancelled"; failures only warn."""
    try:
        if not ui.confirm(question or f"Install {name} ({command})?", default=False):
            return "declined"
        ui.step(f"Installing {name}", command)
        rc = _run_shell(command)
    except KeyboardInterrupt:
        warnings.append(f"{name} install cancelled")
        return "cancelled"
    except OSError as exc:
        warnings.append(f"could not run {name} install: {exc}")
        return "failed"
    if rc != 0:
        warnings.append(f"{name} install exited with status {rc}")
        return "failed"
    return "ok"


def _warn_local_bin_if_needed(tools: list[str], warnings: list[str]) -> None:
    path_entries = {os.path.realpath(entry) for entry in os.environ.get("PATH", "").split(os.pathsep) if entry}
    off_path: dict[Path, list[str]] = {}
    for name in tools:
        found = find_tool(name) if shutil.which(name) is None else None
        if found is not None and os.path.realpath(Path(found).parent) not in path_entries:
            off_path.setdefault(Path(found).parent, []).append(name)
    for folder, names in off_path.items():
        warnings.append(f"installed {', '.join(names)} into {folder}, which is not on PATH; add {folder} to PATH")


def offer(runtime: str, ui: Ui) -> tuple[list[str], set[str]]:
    """Interactively offer native curl installs for missing tools, the RTK hook per runtime, and herdr-mods.

    herdr-mods is offered on every run once herdr-app is found and its config home exists; with the app but
    no config home, a warning says to open Herdr once and re-run. Returns (warnings, installed_names).
    Never raises on declined, skipped, or failed vendor commands.
    """
    if runtime not in RUNTIME_TOOLS:
        raise ValueError(f"unsupported runtime for vendor tool prompts: {runtime!r}")
    if not ui.interactive:
        return [], set()

    warnings: list[str] = []
    installed: set[str] = set()
    missing_curl_tools = [(name, cmd) for name, cmd in RUNTIME_TOOLS[runtime] if find_tool(name) is None]
    skipped_for_curl: list[str] = []
    curl_path = shutil.which("curl") if missing_curl_tools else None

    if missing_curl_tools and curl_path is None:
        skipped_for_curl = [name for name, _ in missing_curl_tools]
        warnings.append(f"curl is not on PATH; skipped offering {', '.join(skipped_for_curl)}")
    else:
        for name, command in missing_curl_tools:
            outcome = _ask_and_run(name, command, ui, warnings)
            if outcome == "cancelled":
                return warnings, installed
            if outcome == "ok" and find_tool(name) is not None:
                installed.add(name)

    if runtime in ("claude", "all"):
        rtk_path = find_tool("rtk")
        if rtk_path is not None:
            try:
                if not rtk_hook_configured(rtk_path) and ui.confirm(
                    f"Configure RTK Claude Code hook ({RTK_HOOK_CMD})?", default=False
                ):
                    ui.step("Configuring RTK hook", RTK_HOOK_CMD)
                    rc = _run_hook(rtk_path)
                    if rc != 0:
                        warnings.append(f"rtk hook init exited with status {rc}")
                    else:
                        installed.add("rtk-hook")
            except KeyboardInterrupt:
                warnings.append("rtk hook init cancelled")
            except OSError as exc:
                warnings.append(f"could not run rtk hook init: {exc}")

    if runtime in ("pi", "all"):
        rtk_path = find_tool("rtk")
        if rtk_path is not None:
            try:
                if not pi_rtk_hook_present() and ui.confirm(
                    f"Configure RTK Pi hook ({RTK_PI_HOOK_CMD})?", default=False
                ):
                    ui.step("Configuring RTK Pi hook", RTK_PI_HOOK_CMD)
                    rc = _run_pi_hook(rtk_path)
                    if rc != 0:
                        warnings.append(f"rtk Pi hook init exited with status {rc}")
                    else:
                        installed.add("rtk-pi-hook")
            except KeyboardInterrupt:
                warnings.append("rtk Pi hook init cancelled")
            except OSError as exc:
                warnings.append(f"could not set up the rtk Pi hook: {exc}")

    if runtime in ("opencode", "all"):
        rtk_path = find_tool("rtk")
        if rtk_path is not None:
            try:
                if not opencode_rtk_plugin_present() and ui.confirm(
                    f"Configure RTK OpenCode plugin ({RTK_OPENCODE_HOOK_CMD})?", default=False
                ):
                    ui.step("Configuring RTK OpenCode plugin", RTK_OPENCODE_HOOK_CMD)
                    rc = _run_opencode_hook(rtk_path)
                    if rc != 0:
                        warnings.append(f"rtk OpenCode plugin init exited with status {rc}")
                    else:
                        installed.add("rtk-opencode-plugin")
            except KeyboardInterrupt:
                warnings.append("rtk OpenCode plugin init cancelled")
            except OSError as exc:
                warnings.append(f"could not set up the rtk OpenCode plugin: {exc}")

    if find_tool("herdr-app") is not None:
        config_home = herdr_config_home()
        try:
            config_home_is_dir: bool | None = config_home.is_dir()
        except OSError as exc:
            # An unreadable config home (for example a non-executable parent directory) is a warning-only skip:
            # the install already succeeded, so letting this raise would fail it.
            config_home_is_dir = None
            warnings.append(f"could not check Herdr config home {config_home}: {exc}; skipped offering herdr-mods")
        if config_home_is_dir is not None:
            if not config_home_is_dir:
                warnings.append(
                    f"Herdr config home {config_home} not found; open Herdr once, then re-run install.sh to offer herdr-mods"
                )
            elif shutil.which("curl") is None:
                warnings.append("curl is not on PATH; skipped offering herdr-mods")
            else:
                outcome = _ask_and_run(
                    "herdr-mods",
                    HERDR_MODS_INSTALL_CMD,
                    ui,
                    warnings,
                    f"Install or update herdr-mods ({HERDR_MODS_INSTALL_CMD})?",
                )
                if outcome == "ok":
                    installed.add("herdr-mods")

    _warn_local_bin_if_needed([name for name, _ in RUNTIME_TOOLS[runtime] if name in installed], warnings)
    return warnings, installed
