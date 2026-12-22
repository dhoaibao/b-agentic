#!/usr/bin/env python3
"""Install, sync, or remove b-agentic's OpenCode assets (--runtime=opencode; ADR-059).

The installer owns only what it records in `~/.config/opencode/b-agentic/install.json`: the skills, commands,
agents, plugin, hooks, helper CLIs, wrappers, and references it copies (by sha256), the kernel block in AGENTS.md
(by sha256), the permission rules, policies, subagent depth, and MCP servers it adds to opencode.json, and the judge
configuration when it creates it. Everything else is the user's and is preserved; byte equality is never ownership.

The OpenCode tree is rendered at install time by `registry_sync.py --render opencode` into a fresh folder outside
the checkout. Every operation plans in memory and refuses on a problem before the first write; it then records its
intent in the manifest as `pending`, applies the plan, and commits, so a retry or an uninstall still recognizes an
interrupted run. opencode.json is written before the plugin, and removed after it.

The sync itself runs no `opencode`, npm, curl, or sudo, contacts no network, and writes nothing outside
`~/.config/opencode`. After it, on a terminal only, `vendor_tools.py` asks before running a vendor installer or
`rtk init` for the RTK plugin.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from collections import Counter
from pathlib import Path
from typing import Any

import claude_install as base
import optional_components
import vendor_tools
from claude_install import InstallError, find_block, json_text, merge_unique, read_json, sha256
from claude_install_ui import Ui

ROOT = base.ROOT
MANIFEST_SCHEMA = 2
FLOOR = "2.5.1"
CONFIG = "opencode.json"
AUTO_MODE_CONFIG = "b-agentic/auto-mode.json"
DEPTH_KEY = "subagent_depth"  # under `experimental` in opencode.json
# DEFAULT_JUDGES in plugin-auto-mode.mjs: written only when the user has no configuration of their own.
JUDGE_DEFAULTS = {
    "jev": {"model": "typesafe/jev-latest", "timeout_ms": 5000},
    "judge": {"model": "openai/gpt-6-luna", "timeout_ms": 15000},
}
MANAGED_ROOTS = ("skills", "commands", "agents", "plugins", "b-agentic")
# Folders and files that the wrappers, the plugin, and the hooks execute or read as policy.
EXECUTED_ROOTS = (
    "b-agentic/bin/",
    "b-agentic/hooks/",
    "b-agentic/references/",
    "b-agentic/auto-mode-rules.json",
    "plugins/b-agentic/",
)
WRAPPERS = ("b-run", "b-snapshot", "b-state")
WRAPPER_MODE = 0o700
PLUGIN_FILES = ("index.ts", "plugin-guard.mjs", "plugin-auto-mode.mjs")
# The claude/hooks files the plugin imports (HOOK_FILES and CODEGRAPH_HOOK_FILE in plugin-guard.mjs).
HOOK_FILES = (
    "b-path-guard.mjs",
    "b-verify-gate.mjs",
    "b-spec-context.mjs",
    "b-run-context.mjs",
    "b-shell-context.mjs",
    "b-alexandria-guard.mjs",
    "b-codegraph-session.mjs",
)
HELPER_FILE = re.compile(
    r"^(?:b-state(?:-[a-z]+)?\.mjs|b-candidate-snapshot\.mjs|b-protected\.mjs|b_run(?:_lib)?\.py|b_codegraph_worker\.py)$"
)
REFERENCES = ("capabilities.yaml", "mcp_operations.yaml", "artifacts.yaml")
# Files OpenCode itself reads and writes in its folder: never a config target, even through a link.
OPENCODE_OWNED_FILES = ("auth.json", "cli.json", "service.json")
PROTECTED = (
    (".claude", "the Claude Code directory"),
    (".claude.json", "the Claude Code configuration"),
    (".pi", "the Pi directory"),
)
EFFECTS = ("allow", "ask", "deny")

Rule = dict[str, Any]


NOT_ON_PATH = f"opencode is not on PATH; install OpenCode {FLOOR} or newer before you use these files"


def guard(path: Path) -> None:
    base.guard_destination(path, PROTECTED)


def safe_relative(relative: Any) -> str:
    if not isinstance(relative, str) or "\x00" in relative:
        raise InstallError(f"unsafe managed path: {relative!r}")
    parts = Path(relative).parts
    if Path(relative).is_absolute() or len(parts) < 2 or ".." in parts or parts[0] not in MANAGED_ROOTS:
        raise InstallError(f"unsafe managed path: {relative!r}")
    if parts[0] == "plugins" and parts[1] != "b-agentic":
        raise InstallError(f"unsafe managed path: {relative!r}")
    return relative


def among(value: Any, candidates: list[Any]) -> bool:
    """Whether the value is one of these, types included: in Python `True == 1`, and a user's `true` is not our 1."""
    return any(type(value) is type(item) and value == item for item in candidates)


def rule_key(rule: Rule) -> str:
    return json.dumps(rule, sort_keys=True)


def owned_rules(manifest: dict[str, Any], section: str) -> Counter[str]:
    """The entries this installer may remove, committed or pending, each as often as it recorded it."""
    committed = Counter(rule_key(rule) for rule in manifest.get(section, []))
    pending = Counter(rule_key(rule) for rule in manifest.get("pending", {}).get(section, []))
    return committed | pending


def without_owned(rules: list[Rule], owned: Counter[str]) -> list[Rule]:
    left = Counter(owned)
    kept: list[Rule] = []
    for rule in rules:
        key = rule_key(rule)
        if left[key] > 0:
            left[key] -= 1
        else:
            kept.append(rule)
    return kept


def union_rules(first: list[Rule], second: list[Rule]) -> list[Rule]:
    """Both lists, each entry as often as the list that holds it most."""
    have = Counter(rule_key(rule) for rule in first)
    extra: list[Rule] = []
    for rule in second:
        key = rule_key(rule)
        if have[key] > 0:
            have[key] -= 1
        else:
            extra.append(rule)
    return [*first, *extra]


def catch_all(rule: Rule) -> bool:
    return rule["action"] == "*" and rule.get("resource", "*") == "*"


def ordered_permissions(managed: list[Rule], user: list[Rule]) -> list[Rule]:
    """One list in which the last matching rule gives Claude Code's precedence.

    The user's catch-all allow or ask is only a default, so it goes first. Then the managed catch-all ask, then every
    allow, every ask, and every deny, managed before the user's: a user allow never beats a managed ask, and a user
    deny always wins."""
    result = [rule for rule in user if catch_all(rule) and rule["effect"] != "deny"]
    result += [rule for rule in managed if catch_all(rule)]
    for effect in EFFECTS:
        result += [rule for rule in managed if not catch_all(rule) and rule["effect"] == effect]
        result += [rule for rule in user if rule["effect"] == effect and not (catch_all(rule) and effect != "deny")]
    return result


class Installer:
    def __init__(
        self,
        source: Path,
        dry_run: bool,
        force: bool,
        with_ids: list[str],
        without_ids: list[str],
        ui: Ui,
        *,
        defer_guards: bool = False,
    ) -> None:
        self.source = source
        self.dry_run = dry_run
        self.force = force
        self.ui = ui
        # Sampled before the first source file is read: installed_kit records a version only when it still holds.
        self.kit_read = {} if dry_run else base.kit_version(source, "opencode")
        try:
            self.components = optional_components.load(source)
        except ValueError as exc:
            raise InstallError(str(exc)) from exc
        self.with_ids = with_ids
        self.without_ids = without_ids
        self.selection: dict[str, bool] = {key: False for key in self.components}
        self.forced_notes: list[str] = []
        self.dir = base.home_dir() / ".config" / "opencode"
        self.assets_dir = self.dir / "b-agentic"
        self.manifest_path = self.assets_dir / "install.json"
        self.stamp = f"{time.strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:6]}"
        self.backed_up: set[Path] = set()
        self.rendered: dict[str, str] | None = None
        self.warnings: list[str] = []
        self.messages: list[str] = []
        self.counts = {"written": 0, "unchanged": 0, "kept": 0, "removed": 0}
        self.path_hint = True
        # --runtime=all reports a same-file conflict across runtimes before this refusal.
        self.override_error: InstallError | None = None
        if defer_guards:
            try:
                self.check_location()
            except InstallError as exc:
                self.override_error = exc

    def display(self, path: Path | str) -> str:
        text, home = str(path), str(base.home_dir())
        return "~" + text[len(home) :] if text == home or text.startswith(home + os.sep) else text

    def plan_summary(self, plan: dict[str, Any]) -> list[str]:
        def verb(text: Any, changed: str) -> str:
            return changed if text is not None else "unchanged"

        files, kernel = plan["files"], plan["kernel"]
        file_parts = [f"{len(files['writes'])} to write", f"{self.counts['unchanged']} unchanged"]
        if files["removals"]:
            file_parts.append(f"{len(files['removals'])} to remove")
        if self.counts["kept"]:
            file_parts.append(f"{self.counts['kept']} kept")
        return [
            self.ui.style(self.display(self.dir), "cyan"),
            f"  {self.ui.style('files', 'green')}: {', '.join(file_parts)}",
            f"  {self.ui.style('kernel', 'green')}: AGENTS.md block "
            f"{verb(kernel['text'], 'updated' if kernel['existed'] else 'written')}",
            f"  {self.ui.style('config', 'green')}: {CONFIG} {verb(plan['config']['text'], 'merged')}",
            f"  {self.ui.style('judges', 'green')}: {AUTO_MODE_CONFIG} {verb(plan['judges']['text'], 'created')}",
            f"  {self.ui.style('optional', 'green')}: {optional_components.summary(self.components, self.selection)}",
        ]

    def say(self, text: str) -> None:
        self.messages.append(("[dry-run] " if self.dry_run else "") + text)

    def warn(self, text: str) -> None:
        self.warnings.append(text)

    # -- destinations -------------------------------------------------------------
    def check_location(self) -> None:
        xdg = os.environ.get("XDG_CONFIG_HOME")
        if xdg and os.path.realpath(xdg) != os.path.realpath(base.home_dir() / ".config"):
            raise InstallError(
                f"XDG_CONFIG_HOME={xdg} is not supported: the managed files name ~/.config/opencode. "
                "Unset it to install there."
            )

    def managed_path(self, relative: str) -> Path:
        path = self.dir / safe_relative(relative)
        base.check_directory_chain(path.parent, self.dir, PROTECTED)
        if path.is_dir() and not path.is_symlink():
            raise InstallError(f"{path} is a directory; expected a file")
        guard(path)
        return path

    def config_target(self, path: Path) -> Path:
        """A user-owned config file; a symlinked file is written through, never replaced."""
        target = Path(os.path.realpath(path)) if path.is_symlink() else path
        guard(target)
        if path.is_symlink():
            inside = Path(os.path.realpath(self.dir)) in target.parents
            if inside or target.name in OPENCODE_OWNED_FILES:
                raise InstallError(
                    f"{path} is a link to {target}, which is OpenCode's own state or sits inside {self.dir}; "
                    "link it to a file of its own, or remove the link"
                )
        if target.exists() and not target.is_file():
            raise InstallError(f"{target} exists but is not a regular file")
        for ancestor in target.parents:
            if ancestor.exists():
                if not ancestor.is_dir():
                    raise InstallError(f"{ancestor} exists but is not a directory (needed for {target})")
                break
        return target

    def preflight(self) -> None:
        """Validate every directory and config file the run may write, before the first write."""
        self.check_location()
        guard(self.dir)
        if self.dir.exists() and not self.dir.is_dir():
            raise InstallError(f"{self.dir} exists but is not a directory")
        for folder in (self.assets_dir, self.assets_dir / "backups"):
            base.check_directory_chain(folder, self.dir, PROTECTED)
        if self.manifest_path.is_symlink() or (self.manifest_path.exists() and not self.manifest_path.is_file()):
            raise InstallError(f"{self.manifest_path} must be a regular file")
        guard(self.manifest_path)
        self.check_aliases([])

    def check_aliases(self, relatives: list[str]) -> None:
        destinations = [(name, self.config_target(self.dir / name)) for name in ("AGENTS.md", CONFIG, AUTO_MODE_CONFIG)]
        destinations.append(("the install manifest", self.manifest_path))
        for relative in relatives:
            path = self.dir / safe_relative(relative)
            if not path.is_symlink():  # a user-owned symlinked payload file is left alone
                destinations.append((relative, path))
        base.check_disjoint(destinations)

    # -- rendering and payload ----------------------------------------------------
    def render(self) -> dict[str, str]:
        """The rendered OpenCode tree, read from a fresh folder outside the checkout that is then deleted."""
        if self.rendered is not None:
            return self.rendered
        script = self.source / "tooling" / "generate" / "registry_sync.py"
        staging = Path(tempfile.mkdtemp(prefix="b-agentic-opencode-render-"))
        try:
            out = staging / "opencode"
            result = subprocess.run(
                [sys.executable, "-I", "-B", str(script), "--render", "opencode", "--out", str(out)],
                capture_output=True,
                text=True,
                stdin=subprocess.DEVNULL,
                cwd=str(self.source),
            )
            if result.returncode != 0:
                raise InstallError(f"rendering the OpenCode tree failed: {(result.stderr or result.stdout).strip()}")
            self.rendered = {
                path.relative_to(out).as_posix(): path.read_text() for path in sorted(out.rglob("*")) if path.is_file()
            }
        finally:
            shutil.rmtree(staging, ignore_errors=True)
        for required in ("kernel.md", "config/opencode.json", "b-agentic/auto-mode-rules.json"):
            if required not in self.rendered:
                raise InstallError(f"the rendered OpenCode tree has no {required}")
        return self.rendered

    def payload(self) -> dict[str, bytes]:
        rendered = self.render()
        excluded = optional_components.excluded_skills(self.components, self.selection)
        optional = optional_components.optional_skills(self.components)
        files: dict[str, bytes] = {}
        plugin = self.source / "opencode" / "plugins" / "b-agentic"
        guard_text = (plugin / "plugin-guard.mjs").read_text()
        for name in HOOK_FILES:
            if f'"{name}"' not in guard_text:
                raise InstallError(f"plugin-guard.mjs no longer names the hook {name}")
            files[f"b-agentic/hooks/{name}"] = (self.source / "claude" / "hooks" / name).read_bytes()
        helpers = sorted(
            path for path in (self.source / "claude" / "bin").iterdir() if HELPER_FILE.fullmatch(path.name)
        )
        if not any(path.name == "b-protected.mjs" for path in helpers):
            raise InstallError("claude/bin/b-protected.mjs is missing")
        for path in helpers:
            files[f"b-agentic/bin/{path.name}"] = path.read_bytes()
        for name in REFERENCES:
            files[f"b-agentic/references/{name}"] = (self.source / "references" / name).read_bytes()
        bun = base.find_bun()
        for name in WRAPPERS:
            data = (self.source / "opencode" / "bin" / name).read_bytes()
            files[f"b-agentic/bin/{name}"] = base.wrapper_bytes(name, data, bun)
        files["b-agentic/auto-mode-rules.json"] = rendered["b-agentic/auto-mode-rules.json"].encode()
        files = base.run_cli_payload(files, "b-agentic/bin/")
        # The plugin, agents, skills, and commands name everything above, so they are written after it.
        for name in PLUGIN_FILES:
            files[f"plugins/b-agentic/{name}"] = (plugin / name).read_bytes()
        for relative, text in sorted(rendered.items()):
            if relative.startswith("agents/"):
                files[relative] = text.encode()
        registry = json.loads((self.source / "skills" / "registry.yaml").read_text())
        for skill in registry["skills"]:
            name = skill["name"]
            if not isinstance(name, str) or not base.SKILL_NAME.fullmatch(name):
                raise InstallError(f"registry skill name is not a safe b-* name: {name!r}")
            if name in excluded:
                continue
            for relative in (f"skills/{name}/SKILL.md", f"commands/{name}.md"):
                if relative not in rendered:
                    raise InstallError(f"the rendered OpenCode tree has no {relative}")
                try:
                    files[relative] = optional_components.filter_skill(rendered[relative], excluded, optional).encode()
                except ValueError as exc:
                    raise InstallError(f"{relative}: {exc}") from exc
        return files

    def payload_relatives(self) -> list[str]:
        """The payload paths for the current selection, without rendering the tree."""
        excluded = optional_components.excluded_skills(self.components, self.selection)
        registry = json.loads((self.source / "skills" / "registry.yaml").read_text())
        files = [f"b-agentic/hooks/{name}" for name in HOOK_FILES]
        files.extend(
            f"b-agentic/bin/{path.name}"
            for path in sorted((self.source / "claude" / "bin").iterdir())
            if HELPER_FILE.fullmatch(path.name)
        )
        files.extend(f"b-agentic/references/{name}" for name in REFERENCES)
        files.extend(f"b-agentic/bin/{name}" for name in WRAPPERS)
        files.append("b-agentic/auto-mode-rules.json")
        files = base.run_cli_order(files, "b-agentic/bin/")
        files.extend(f"plugins/b-agentic/{name}" for name in PLUGIN_FILES)
        for name in sorted([*registry.get("agents", {}), *registry.get("workers", {})]):
            files.append(f"agents/{name}.md")
        for skill in registry["skills"]:
            name = skill["name"]
            if not isinstance(name, str) or not base.SKILL_NAME.fullmatch(name):
                raise InstallError(f"registry skill name is not a safe b-* name: {name!r}")
            if name not in excluded:
                files.extend((f"skills/{name}/SKILL.md", f"commands/{name}.md"))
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
            (name, raw_target(self.dir / name)) for name in ("AGENTS.md", CONFIG, AUTO_MODE_CONFIG)
        ]
        destinations: list[tuple[str, Path]] = [
            *config_destinations,
            ("the install manifest", raw_target(self.manifest_path)),
        ]
        manifest: dict[str, Any] = {}
        relatives: list[str] = []
        should_read, manifest_error = base.safe_manifest_status(
            self.manifest_path, self.dir, PROTECTED, config_destinations
        )
        if should_read:
            try:
                raw_manifest = read_json(self.manifest_path)
            except (InstallError, OSError, RecursionError) as exc:
                manifest_error = (
                    exc if isinstance(exc, InstallError) else InstallError(f"cannot read {self.manifest_path}: {exc}")
                )
            else:
                manifest, relatives, manifest_error = base.extract_manifest_for_cross_check(
                    raw_manifest, safe_relative, self.validate_manifest
                )
        if not for_uninstall:
            if use_current_selection:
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
            path = self.dir / safe_relative(relative)
            try:
                is_link = path.is_symlink()
            except OSError as exc:
                if manifest_error is None:
                    manifest_error = InstallError(f"cannot inspect {path}: {exc}")
                continue
            if not is_link:
                destinations.append((relative, path))
        return destinations, manifest_error, manifest

    def kernel_block(self) -> str:
        kernel = self.render()["kernel.md"].strip("\n")
        try:
            kernel = optional_components.filter_kernel(
                kernel, optional_components.excluded_skills(self.components, self.selection)
            )
        except ValueError as exc:
            raise InstallError(str(exc)) from exc
        return f"{base.KERNEL_BLOCK_START}\n{kernel}\n{base.KERNEL_BLOCK_END}"

    # -- writes (only called after planning) ----------------------------------------
    def write_bytes(self, path: Path, data: bytes) -> None:
        guard(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        handle, temporary = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
        try:
            with os.fdopen(handle, "wb") as stream:
                stream.write(data)
            if path.exists():
                os.chmod(temporary, path.stat().st_mode & 0o777)
            if path.parent == self.assets_dir / "bin" and path.name in WRAPPERS:
                os.chmod(temporary, WRAPPER_MODE)
            os.replace(temporary, path)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)

    def backup(self, path: Path) -> None:
        if path in self.backed_up or not path.is_file():
            return
        self.backed_up.add(path)
        target = self.assets_dir / "backups" / self.stamp / str(path).lstrip("/").replace("/", "__")
        guard(target)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target)

    def remove_file(self, path: Path) -> None:
        guard(path)
        path.unlink(missing_ok=True)
        directory = path.parent
        # Only folders inside the OpenCode directory are pruned: a config symlink can put a target anywhere.
        while (
            directory != self.dir
            and self.dir in directory.parents
            and directory.is_dir()
            and not any(directory.iterdir())
        ):
            guard(directory)
            directory.rmdir()
            directory = directory.parent

    def apply_config(self, plan: dict[str, Any] | None, message: str) -> None:
        if plan is None or (not plan.get("delete") and plan["text"] is None):
            return
        if not self.dry_run:
            self.backup(plan["target"])
            if plan.get("delete"):
                self.remove_file(plan["target"])
            else:
                self.write_bytes(plan["target"], plan["text"].encode())
        self.say(message)

    # -- manifest -------------------------------------------------------------
    def validate_manifest(self, manifest: dict[str, Any]) -> None:
        if not manifest:
            return
        if manifest.get("schema") == 1:
            raise InstallError(
                f"{self.manifest_path} is from the OpenCode runtime removed earlier; uninstall it with "
                "`git checkout f80281b7 && ./install.sh --runtime=opencode --uninstall`, then retry"
            )
        if manifest.get("schema") != MANIFEST_SCHEMA or manifest.get("target") != "opencode":
            raise InstallError(f"{self.manifest_path} is not an OpenCode manifest this version understands")
        base.validate_manifest_containers(manifest, self.manifest_path)
        for holder in (manifest, manifest.get("pending", {})):
            for section in ("permissions", "policies"):
                rules = holder.get(section, [])
                if not isinstance(rules, list) or not all(isinstance(rule, dict) for rule in rules):
                    raise InstallError(f"{self.manifest_path}: {section} must be a list of objects")
            for relative in holder.get("files", {}):
                safe_relative(relative)
        if not isinstance(manifest.get("experimental", {}), dict):
            raise InstallError(f"{self.manifest_path}: experimental must be an object")
        if not isinstance(manifest.get("pending", {}).get(DEPTH_KEY, []), list):
            raise InstallError(f"{self.manifest_path}: pending.{DEPTH_KEY} must be a list")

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

    @staticmethod
    def depth_owners(manifest: dict[str, Any]) -> list[Any]:
        committed = manifest.get("experimental", {}).get(DEPTH_KEY)
        pending = manifest.get("pending", {}).get(DEPTH_KEY, [])
        return [value for value in [committed, *pending] if value is not None]

    # -- opencode.json ------------------------------------------------------------
    def read_config(self, target: Path) -> tuple[dict[str, Any], list[Rule], list[Rule], dict[str, Any]]:
        """The user's configuration with its rules, policies, and MCP servers, each checked for shape."""
        if not target.exists():
            return {}, [], [], {}
        try:
            config = json.loads(target.read_text(encoding="utf-8"))
        except (UnicodeDecodeError, ValueError, RecursionError) as exc:
            raise InstallError(
                f"{target} is not plain JSON ({exc}). Comments and trailing commas are not supported yet; remove them "
                "and retry. Nothing was changed."
            ) from exc
        if not isinstance(config, dict):
            raise InstallError(f"{target} must contain a JSON object")
        permissions = config.get("permissions", [])
        if not isinstance(permissions, list) or not all(
            isinstance(rule, dict)
            and isinstance(rule.get("action"), str)
            and isinstance(rule.get("resource", "*"), str)
            and rule.get("effect") in EFFECTS
            for rule in permissions
        ):
            raise InstallError(f"{target}: permissions must be a list of action, resource, and effect rules")
        policies = config.get("policies", [])
        if not isinstance(policies, list) or not all(isinstance(rule, dict) for rule in policies):
            raise InstallError(f"{target}: policies must be a list of objects")
        mcp = config.get("mcp", {})
        servers = mcp.get("servers", {}) if isinstance(mcp, dict) else None
        if not isinstance(servers, dict):
            raise InstallError(f"{target}: mcp and mcp.servers must be objects")
        return config, permissions, policies, servers

    def managed_config(self) -> tuple[list[Rule], list[Rule], dict[str, Any], int]:
        """The rendered rules, policies, servers, and subagent depth for the selected components: a server left out
        loses its entry and its `allow` rules, and keeps its `ask` rules so a server still configured keeps prompting."""
        rendered = json.loads(self.render()["config/opencode.json"])
        excluded = optional_components.excluded_servers(self.components, self.selection)
        known = json.loads((self.source / "references" / "mcp_operations.yaml").read_text())["servers"]
        longest_first: list[str] = sorted([str(name) for name in known], key=len, reverse=True)

        def server_of(action: str) -> str | None:
            return next((name for name in longest_first if action.startswith(f"{name}_")), None)

        permissions = [
            rule
            for rule in rendered["permissions"]
            if rule["effect"] != "allow" or server_of(rule["action"]) not in excluded
        ]
        servers = {name: entry for name, entry in rendered["mcp"]["servers"].items() if name not in excluded}
        return permissions, rendered["policies"], servers, rendered["experimental"][DEPTH_KEY]

    def plan_depth(self, config: dict[str, Any], manifest: dict[str, Any], wanted: int) -> dict[str, Any]:
        """Set the subagent depth in `config` unless the user chose one, which even --force keeps."""
        present = "experimental" in config
        experimental = config.get("experimental", {})
        if not isinstance(experimental, dict):
            raise InstallError(f"{self.dir / CONFIG}: experimental must be an object. Nothing was changed.")
        current = experimental.get(DEPTH_KEY)
        ours = among(current, self.depth_owners(manifest))
        # An object without our value is the user's own, even when an earlier install created one.
        created = not present or (bool(manifest.get("created", {}).get("experimental", False)) and ours)
        owned = ours or DEPTH_KEY not in experimental
        if owned:
            config["experimental"] = {**experimental, DEPTH_KEY: wanted}
        elif not among(current, [wanted]):
            self.warn(
                f"kept your experimental.{DEPTH_KEY} {json.dumps(current)} instead of b-agentic's {wanted}: a higher "
                "value lets subagents start others, and 0 stops the main session from starting b-agentic's"
            )
        return {"owned": {DEPTH_KEY: wanted} if owned else {}, "created": created and owned}

    def plan_config(self, manifest: dict[str, Any]) -> dict[str, Any]:
        other = self.dir / "opencode.jsonc"
        if os.path.lexists(other):
            raise InstallError(
                f"{other} exists, and OpenCode lets it override {CONFIG}; merging beside it is not supported yet. "
                f"Move its settings into {CONFIG} and remove it, then retry. Nothing was changed."
            )
        path = self.dir / CONFIG
        target = self.config_target(path)
        existed = target.exists()
        config, permissions, policies, servers = self.read_config(target)
        if "permission" in config:
            raise InstallError(
                f"{path} has a legacy `permission` key; rewrite it as `permissions` rules, then retry. "
                "Nothing was changed."
            )
        wanted_permissions, wanted_policies, wanted_servers, wanted_depth = self.managed_config()

        user = without_owned(permissions, owned_rules(manifest, "permissions"))
        merged = ordered_permissions(wanted_permissions, user)
        self.warn_permissions(user)
        user_policies = without_owned(policies, owned_rules(manifest, "policies"))

        recorded: dict[str, Any] = {}
        servers = dict(servers)
        for name, entry in wanted_servers.items():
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
                self.warn(
                    f"kept your existing MCP server '{name}' (differs from the managed entry); unless it sets "
                    "codemode false, auto mode cannot read its arguments"
                )
        for name in self.mcp_names(manifest):
            if name in wanted_servers or name not in servers:
                continue
            if servers[name] in self.mcp_candidates(manifest, name):
                del servers[name]
            else:
                self.warn(f"kept your edited MCP server '{name}' although b-agentic no longer installs it")

        config["permissions"] = merged
        config["policies"] = [*user_policies, *wanted_policies]
        depth = self.plan_depth(config, manifest, wanted_depth)
        config.setdefault("mcp", {})["servers"] = servers
        text = json_text(config)
        return {
            "target": target,
            "text": text if not existed or target.read_text(encoding="utf-8") != text else None,
            "permissions": wanted_permissions,
            "policies": wanted_policies,
            "servers": recorded,
            "depth": depth,
            "existed": existed,
            "created": bool(manifest.get("created", {}).get("config", False)) or not existed,
        }

    def warn_permissions(self, user: list[Rule]) -> None:
        if any(catch_all(rule) and rule["effect"] == "allow" for rule in user):
            self.warn("your allow-everything permission rule no longer applies: b-agentic's ask follows it")
        if any(
            rule["action"] == "shell" and rule.get("resource", "*") == "*" and rule["effect"] == "allow"
            for rule in user
        ):
            self.warn("your `shell` allow rule runs commands outside auto mode, except those b-agentic asks about")
        rest = [rule for rule in user if not (catch_all(rule) and rule["effect"] != "deny")]
        if rest != sorted(rest, key=lambda rule: EFFECTS.index(rule["effect"])):
            self.warn(
                "your permission rules are regrouped so that deny wins over ask and ask over allow, as in Claude Code; "
                "the backup keeps your order"
            )

    def plan_config_removal(self, manifest: dict[str, Any]) -> dict[str, Any] | None:
        path = self.dir / CONFIG
        target = self.config_target(path)
        if not target.exists():
            return None
        config, permissions, policies, servers = self.read_config(target)
        before = json.dumps(config, sort_keys=True)
        for section, rules in (("permissions", permissions), ("policies", policies)):
            owned = owned_rules(manifest, section)
            if not owned or section not in config:
                continue
            kept = without_owned(rules, owned)
            if kept:
                config[section] = kept
            else:
                del config[section]
        experimental = config.get("experimental")
        if isinstance(experimental, dict) and among(experimental.get(DEPTH_KEY), self.depth_owners(manifest)):
            del experimental[DEPTH_KEY]
            if not experimental and manifest.get("created", {}).get("experimental"):
                del config["experimental"]
        names = [
            name
            for name in self.mcp_names(manifest)
            if name in servers and servers[name] in self.mcp_candidates(manifest, name)
        ]
        if names:
            for name in names:
                del servers[name]
            if not servers:
                del config["mcp"]["servers"]
                if not config["mcp"]:
                    del config["mcp"]
        if json.dumps(config, sort_keys=True) == before:
            return None
        if manifest.get("created", {}).get("config") and not config:
            return {"target": target, "delete": True}
        return {"target": target, "text": json_text(config)}

    # -- planning -----------------------------------------------------------------
    def select_components(
        self,
        manifest: dict[str, Any],
        *,
        label: str | None = None,
        claude_selection: dict[str, bool] | None = None,
        claude_removes: frozenset[str] = frozenset(),
    ) -> None:
        """--runtime=all passes what Claude Code is about to do: the components it selects, and the skills under
        ~/.claude/skills that this same run removes."""
        try:
            self.selection = optional_components.resolve(self.components, manifest, self.with_ids, self.without_ids)
        except ValueError as exc:
            raise InstallError(str(exc)) from exc
        if self.components and not (self.with_ids or self.without_ids) and self.ui.interactive:
            prefix = f"Optional components for {label}" if label else "Optional components"
            picked = self.ui.checklist(
                f"{prefix} (unchecked ones are not installed; installed ones that are unchecked are removed)",
                [(key, component["label"]) for key, component in self.components.items()],
                {key for key, on in self.selection.items() if on},
            )
            self.selection = {key: key in picked for key in self.components}
        # OpenCode also loads ~/.claude/skills, so a skill held there must be OpenCode's own copy (ADR-059).
        claude_skills = base.home_dir() / ".claude" / "skills"
        self.forced_notes = []
        for key, component in self.components.items():
            skills = component.get("skills", [])
            held = [
                name for name in skills if name not in claude_removes and (claude_skills / name / "SKILL.md").is_file()
            ]
            planned = bool(skills and claude_selection and claude_selection.get(key))
            if self.selection.get(key) or not (held or planned):
                continue
            self.selection[key] = True
            reason = (
                f"{', '.join(held)} under ~/.claude/skills would otherwise load in OpenCode as Claude Code wrote it"
                if held
                else "Claude Code installs it in this run, and OpenCode would load its skills as Claude Code wrote them"
            )
            self.forced_notes.append(f"installed optional component '{key}': {reason}")

    def plan_files(self, manifest: dict[str, Any]) -> dict[str, Any]:
        recorded: dict[str, str] = {}
        writes: list[tuple[str, Path, bytes, bool]] = []
        removals: list[Path] = []
        committed = manifest.get("files", {})
        desired = self.payload()
        diverged = False  # something user-owned stays in place of what this source ships
        for relative, data in desired.items():
            path = self.managed_path(relative)
            digest = sha256(data)
            owners = self.file_owners(manifest, relative)
            if relative.startswith(EXECUTED_ROOTS):
                self.require_executed_slot(path, digest, owners)
            if path.is_symlink():
                self.warn(f"left user-owned symlink: {path}")
                self.counts["kept"] += 1
                diverged = True
                if relative in committed:
                    recorded[relative] = committed[relative]
            elif not path.exists():
                writes.append((relative, path, data, False))
                recorded[relative] = digest
            else:
                current = sha256(path.read_bytes())
                if current == digest:
                    wrapper = path.parent == self.assets_dir / "bin" and path.name in WRAPPERS
                    if wrapper and (owners or self.force) and path.stat().st_mode & 0o777 != WRAPPER_MODE:
                        writes.append((relative, path, data, True))
                        recorded[relative] = digest
                    else:
                        self.counts["unchanged"] += 1
                        if owners:  # byte equality is not ownership: only a recorded file is ours
                            recorded[relative] = digest
                elif current in owners or self.force:
                    writes.append((relative, path, data, True))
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
            if sha256(path.read_bytes()) in self.file_owners(manifest, relative):
                removals.append(path)
            else:
                self.warn(f"kept retired file {path} (modified since install)")
                diverged = True
                if relative in committed:
                    recorded[relative] = committed[relative]
        return {"recorded": recorded, "writes": writes, "removals": removals, "diverged": diverged}

    def require_executed_slot(self, path: Path, digest: str, owners: set[str]) -> None:
        """The wrappers, helpers, hooks, and plugin run each other, so refuse, before anything is written, a link or
        a file that b-agentic does not own there, instead of publishing skills that would run stale code."""
        if path.is_symlink() or (path.exists() and not path.is_file()):
            raise InstallError(f"{path} is not a regular file, but the installed commands run it; remove it and re-run")
        if not path.exists() or self.force:
            return
        current = sha256(path.read_bytes())
        if current != digest and current not in owners:
            reason = "was edited since install" if owners else "was not installed by b-agentic"
            raise InstallError(
                f"{path} {reason} and differs from the file the installed commands run; "
                "move it aside, or pass --force to replace it after a backup"
            )

    def plan_kernel(self, manifest: dict[str, Any]) -> dict[str, Any]:
        path = self.dir / "AGENTS.md"
        target = self.config_target(path)
        existed = target.exists()
        text = target.read_text() if existed else ""
        span = find_block(text, str(path))
        block = self.kernel_block()
        digest = sha256(block.encode())
        owners = self.kernel_owners(manifest)
        new_text: str | None = None
        owned: str | None = manifest.get("kernel_sha256")
        diverged = False
        if span is None:
            new_text = text.rstrip("\n") + "\n\n" + block + "\n" if text.strip() else block + "\n"
            owned = digest
        else:
            current = sha256(text[span[0] : span[1]].encode())
            if current == digest:
                owned = digest if digest in owners else None
            elif current in owners or self.force:
                new_text, owned = text[: span[0]] + block + text[span[1] :], digest
            else:
                reason = "modified since install" if owners else "not installed by b-agentic"
                self.warn(f"kept the kernel block in {path} ({reason}); pass --force to replace it after a backup")
                self.counts["kept"] += 1
                diverged = True
        return {
            "target": target,
            "text": new_text,
            "existed": existed,
            "diverged": diverged,
            "sha256": owned,
            "created": bool(manifest.get("created", {}).get("agents_md", False)) or not existed,
        }

    @staticmethod
    def judge_owners(manifest: dict[str, Any]) -> set[str]:
        committed = manifest.get("auto_mode_sha256")
        return {d for d in [committed, *manifest.get("pending", {}).get("auto_mode", [])] if d}

    def plan_judges(self, manifest: dict[str, Any]) -> dict[str, Any]:
        """The judge configuration is created only when there is none, and never overwritten, even with --force."""
        path = self.dir / AUTO_MODE_CONFIG
        data = json_text(JUDGE_DEFAULTS).encode()
        if not os.path.lexists(path):
            return {"target": path, "text": data.decode(), "sha256": sha256(data)}
        current = sha256(path.read_bytes()) if path.is_file() else None
        return {"target": path, "text": None, "sha256": current if current in self.judge_owners(manifest) else None}

    def plan_install(self, previous: dict[str, Any]) -> dict[str, Any]:
        self.counts = {name: 0 for name in self.counts}
        self.warnings = list(self.forced_notes)
        plan = {
            "config": self.plan_config(previous),
            "files": self.plan_files(previous),
            "kernel": self.plan_kernel(previous),
            "judges": self.plan_judges(previous),
        }
        if vendor_tools.find_tool("opencode") is None:
            self.warn(NOT_ON_PATH)
        for name in ("OPENCODE_CONFIG", "OPENCODE_CONFIG_DIR", "OPENCODE_CONFIG_CONTENT"):
            if os.environ.get(name):
                self.warn(f"{name} is set, so OpenCode may read configuration this install did not check")
        return plan

    def validate_destinations(self) -> dict[str, Any]:
        self.preflight()
        previous = self.read_manifest()
        self.check_aliases(
            merge_unique(
                list(self.payload()),
                list(previous.get("files", {})),
                list(previous.get("pending", {}).get("files", {})),
            )
        )
        return previous

    # -- operations -----------------------------------------------------------
    def announce_install_counts(self) -> None:
        payload = list(self.payload())
        skills = sum(1 for relative in payload if relative.startswith("skills/"))
        agents = sum(1 for relative in payload if relative.startswith("agents/"))
        self.ui.step(f"OpenCode: {skills} skills, {agents} agents, {len(payload)} managed files")

    @staticmethod
    def has_changes(plan: dict[str, Any]) -> bool:
        return bool(
            plan["files"]["writes"]
            or plan["files"]["removals"]
            or any(plan[key]["text"] is not None for key in ("config", "kernel", "judges"))
        )

    def apply_install(self, previous: dict[str, Any], plan: dict[str, Any]) -> None:
        config, files, kernel, judges = (plan[key] for key in ("config", "files", "kernel", "judges"))
        depth = config["depth"]
        created = {"agents_md": kernel["created"], "config": config["created"], "experimental": depth["created"]}
        final = {
            "schema": MANIFEST_SCHEMA,
            "target": "opencode",
            "created": created,
            "kernel_sha256": kernel["sha256"],
            "auto_mode_sha256": judges["sha256"],
            "files": dict(sorted(files["recorded"].items())),
            "permissions": config["permissions"],
            "policies": config["policies"],
            "experimental": depth["owned"],
            "mcp": {"servers": config["servers"]},
            "optional_components": dict(self.selection),
        }
        final.update(base.installed_kit(self.source, "opencode", self.kit_read, files, kernel))
        # Intent: keep the last committed ownership and list what this run may write as `pending`, so an
        # interruption leaves a manifest that recognizes both the old and the new state.
        old = previous.get("pending", {})
        intent: dict[str, Any] = (
            json.loads(json.dumps(previous)) if previous else {"schema": MANIFEST_SCHEMA, "target": "opencode"}
        )
        intent.update({"created": created, "optional_components": dict(self.selection)})
        base.drop_kit(intent)  # an interrupted run leaves a mix of two versions, so it claims neither
        pending_files = {relative: list(digests) for relative, digests in old.get("files", {}).items()}
        for relative, digest in files["recorded"].items():
            pending_files[relative] = merge_unique(pending_files.get(relative, []), [digest])
        pending_servers = {name: list(entries) for name, entries in old.get("mcp_servers", {}).items()}
        for name, entry in config["servers"].items():
            pending_servers[name] = merge_unique(pending_servers.get(name, []), [entry])
        intent["pending"] = {
            "files": pending_files,
            "kernel": merge_unique(old.get("kernel", []), [kernel["sha256"]] if kernel["sha256"] else []),
            "mcp_servers": pending_servers,
            "permissions": union_rules(old.get("permissions", []), config["permissions"]),
            "policies": union_rules(old.get("policies", []), config["policies"]),
            DEPTH_KEY: merge_unique(old.get(DEPTH_KEY, []), list(depth["owned"].values())),
            "auto_mode": merge_unique(old.get("auto_mode", []), [judges["sha256"]] if judges["sha256"] else []),
        }
        if not self.dry_run and self.has_changes(plan):
            self.write_manifest(intent)

        def write(entries: list[tuple[str, Path, bytes, bool]]) -> None:
            for _relative, path, data, replace in entries:
                if not self.dry_run:
                    if replace:
                        self.backup(path)
                    self.write_bytes(path, data)
                self.counts["written"] += 1

        write([entry for entry in files["writes"] if entry[0].startswith("b-agentic/")])
        self.apply_config(judges if judges["text"] is not None else None, f"judge config written to {judges['target']}")
        # The rules go in before the plugin and skills, so neither is ever active without them.
        self.apply_config(
            config, f"permissions, policies, subagent depth, and MCP servers merged in {self.dir / CONFIG}"
        )
        self.apply_config(kernel, f"kernel block written in {self.dir / 'AGENTS.md'}")
        write([entry for entry in files["writes"] if not entry[0].startswith("b-agentic/")])
        for path in files["removals"]:
            if not self.dry_run:
                self.remove_file(path)
            self.counts["removed"] += 1
        if not self.dry_run and (self.has_changes(plan) or previous != final):
            self.write_manifest(final)

    def install(self) -> None:
        self.preflight()
        self.select_components(self.read_manifest())
        previous = self.validate_destinations()
        plan = self.plan_install(previous)
        if self.ui.fancy:
            self.ui.box("Installation Summary", self.plan_summary(plan))
        if self.ui.interactive:
            if not self.ui.confirm("Proceed with installation?", default=True):
                raise InstallError(f"installation cancelled; nothing under {self.dir} was changed")
            # Re-validate and re-plan after the prompt so concurrent edits or new aliases are caught.
            previous = self.validate_destinations()
            plan = self.plan_install(previous)
        self.apply_install(previous, plan)

    def prepare_uninstall(self) -> dict[str, Any] | None:
        """Plan the whole removal without changing anything."""
        self.preflight()
        manifest = self.read_manifest()
        if not manifest:
            self.say("nothing to uninstall: no b-agentic OpenCode manifest found")
            return None
        keys = merge_unique(list(manifest.get("files", {})), list(manifest.get("pending", {}).get("files", {})))
        self.check_aliases(keys)
        # Plan first: a user file that cannot be read refuses before any removal.
        removals: list[Path] = []
        for relative in keys:
            path = self.managed_path(relative)
            if path.is_symlink() or not path.exists():
                continue
            if sha256(path.read_bytes()) in self.file_owners(manifest, relative):
                removals.append(path)
            else:
                self.warn(f"kept {path} (modified since install)")
        config = self.plan_config_removal(manifest)
        kernel = self.plan_kernel_removal(manifest)
        judges = self.plan_judges_removal(manifest)
        # Files go first, so the plugin is never active after its rules are gone.
        removals.sort(key=lambda path: not path.is_relative_to(self.dir / "plugins"))
        return {"manifest": manifest, "removals": removals, "config": config, "kernel": kernel, "judges": judges}

    def apply_uninstall(self, prepared: dict[str, Any] | None) -> None:
        if prepared is None:
            return
        manifest, removals = prepared["manifest"], prepared["removals"]
        config, kernel, judges = (prepared[key] for key in ("config", "kernel", "judges"))
        # Before the first removal: a half-removed kit has no version.
        if not self.dry_run and base.drop_kit(manifest):
            self.write_manifest(manifest)
        for path in removals:
            if not self.dry_run:
                self.remove_file(path)
            self.counts["removed"] += 1
        self.apply_config(judges, "judge config removed")
        self.apply_config(config, f"b-agentic entries removed from {self.dir / CONFIG}")
        self.apply_config(kernel, f"kernel block removed from {self.dir / 'AGENTS.md'}")
        if not self.dry_run:
            guard(self.manifest_path)
            self.manifest_path.unlink(missing_ok=True)
            for folder in ("bin", "hooks", "references"):
                directory = self.assets_dir / folder
                if directory.is_dir() and not any(directory.iterdir()):
                    guard(directory)
                    directory.rmdir()
            if self.assets_dir.is_dir() and not any(self.assets_dir.iterdir()):
                guard(self.assets_dir)
                self.assets_dir.rmdir()
            elif (self.assets_dir / "backups").is_dir():
                self.say(f"backups kept in {self.assets_dir / 'backups'}")

    def uninstall(self) -> None:
        self.apply_uninstall(self.prepare_uninstall())

    def plan_kernel_removal(self, manifest: dict[str, Any]) -> dict[str, Any] | None:
        owners = self.kernel_owners(manifest)
        path = self.dir / "AGENTS.md"
        target = self.config_target(path)
        if not owners or not target.exists():
            return None
        text = target.read_text()
        span = find_block(text, str(path))
        if span is None:
            return None
        if sha256(text[span[0] : span[1]].encode()) not in owners:
            self.warn(f"kept the modified kernel block in {path}")
            return None
        remaining = (text[: span[0]].rstrip("\n") + "\n\n" + text[span[1] :].lstrip("\n")).strip("\n")
        if manifest.get("created", {}).get("agents_md") and not remaining:
            return {"target": target, "delete": True}
        return {"target": target, "text": remaining + "\n" if remaining else ""}

    def plan_judges_removal(self, manifest: dict[str, Any]) -> dict[str, Any] | None:
        """The judge config this installer wrote, only while it is still exactly that."""
        owners = self.judge_owners(manifest)
        path = self.dir / AUTO_MODE_CONFIG
        if not owners or path.is_symlink() or not path.is_file():
            return None
        if sha256(path.read_bytes()) not in owners:
            self.warn(f"kept {path} (modified since install)")
            return None
        return {"target": path, "delete": True}

    # -- report -------------------------------------------------------------------
    def next_steps(self) -> list[str]:
        lines = [
            "Next steps:",
            f"  1. Restart OpenCode ({FLOOR} or newer). Its context must show a `b-agentic auto mode:` line; without "
            "it auto mode is not running.",
        ]
        number = 2
        if self.path_hint and not base.helper_bin_on_path():
            lines += base.helper_path_hint(number, "$HOME/.config/opencode/b-agentic/bin")
            number += 1
        lines += [
            f"  {number}. Set the keys your MCP servers need (for example CONTEXT7_API_KEY) where OpenCode starts.",
            f"  {number + 1}. The judge models are in {self.dir / AUTO_MODE_CONFIG}. Do not run OpenCode with --auto.",
            f'  {number + 2}. Known limit: a repository\'s own configuration can remove the plugin (`plugins: ["-b-agentic"]`). '
            "To lock it, add b-agentic to `plugins` in /etc/opencode/opencode.json yourself, with sudo. Hazard: if the "
            "plugin then fails to load, OpenCode may treat that name as a package and install it.",
        ]
        if self.components:
            lines.append(
                "  Optional components ("
                + optional_components.summary(self.components, self.selection)
                + "): re-run with --with=<id> or --without=<id> to change them."
            )
        # Claude Code's list without `claude`; a missing opencode has its own warning.
        missing = [tool for tool in base.PREREQUISITES if tool != "claude" and shutil.which(tool) is None]
        if missing:
            lines.append(
                f"  Tools not found on PATH (install them to enable the affected workflows): {', '.join(missing)}"
            )
        return lines + base.search_tool_lines()

    def report_fancy(self, operation: str) -> None:
        verb = "Uninstalled" if operation == "uninstall" else "Installed"
        summary = ", ".join(f"{count} {name}" for name, count in self.counts.items() if count)
        label = "[dry-run] " if self.dry_run else ""
        ok = self.ui.glyph["ok"]
        self.ui.step(f"{label}{'Uninstall' if operation == 'uninstall' else 'Installation'} complete", done=True)
        lines = [f"{self.ui.style(ok, 'green')} {self.display(self.dir)}", f"  {summary or 'no changes'}"]
        lines += [f"  {base.Installer.display_text(message)}" for message in self.messages]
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
        if not self.messages and not self.counts["written"] and not self.counts["removed"]:
            summary = f"no changes ({summary})" if summary else "no changes"
        label = "[dry-run] " if self.dry_run else ""
        print(f"{label}b-agentic {operation} for OpenCode ({self.dir}): {summary}")
        if operation.startswith("install") and not self.dry_run:
            print("\n".join(self.next_steps()))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--uninstall", action="store_true", help="remove what the manifest recorded")
    parser.add_argument("--dry-run", action="store_true", help="print the plan and change nothing")
    parser.add_argument("--force", action="store_true", help="replace modified or unmanaged files after a backup")
    parser.add_argument("-y", "--yes", action="store_true", help="skip interactive questions and use defaults")
    parser.add_argument("--source", default=str(ROOT), help="b-agentic source checkout (default: this repository)")
    base.add_optional_arguments(parser)
    args = parser.parse_args(argv)
    try:
        if args.uninstall and (args.with_ids or args.without_ids):
            raise InstallError("--with and --without cannot be combined with --uninstall")
        source = Path(args.source).resolve()
        if not (source / "skills" / "registry.yaml").is_file() or not (source / "opencode" / "plugins").is_dir():
            raise InstallError(f"{source} is not a b-agentic source checkout with the OpenCode runtime")
        with_ids, without_ids = base.parse_optional_arguments(source, args)
        ui = Ui(enabled=not (args.yes or args.dry_run or args.uninstall))
        ui.header()
        installer = Installer(source, args.dry_run, args.force, with_ids, without_ids, ui)
        try:
            if args.uninstall:
                installer.uninstall()
                installer.report("uninstall")
            else:
                installer.install()
                if ui.interactive and not args.dry_run:
                    vendor_warnings, installed = vendor_tools.offer("opencode", ui)
                    if "opencode" in installed:
                        installer.warnings = [text for text in installer.warnings if text != NOT_ON_PATH]
                    installer.warnings.extend(vendor_warnings)
                installer.report(f"install ({base.source_revision(source) or 'unversioned source'})")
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
