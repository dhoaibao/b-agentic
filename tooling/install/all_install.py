#!/usr/bin/env python3
"""Install, sync, or remove b-agentic across every supported runtime (Claude Code, Pi, and OpenCode)."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Any

import claude_install
import opencode_install
import optional_components
import pi_install
import vendor_tools
from claude_install import InstallError
from claude_install_ui import Ui

ROOT = claude_install.ROOT


def safe_destination_identity(path: Path) -> tuple[tuple[Any, ...] | None, Exception | None]:
    try:
        return claude_install.destination_identity(path), None
    except (OSError, ValueError, RecursionError) as exc:
        return None, exc


def check_cross_runtime_pairs(destinations: list[tuple[str, list[tuple[str, Path]]]], roots: list[Path]) -> None:
    """Refuse before any local guard or write if two runtimes' destinations are the same file."""
    lookup_error: Exception | None = None
    seen: dict[tuple[Any, ...], tuple[str, str, Path]] = {}
    for runtime, entries in destinations:
        found: dict[tuple[Any, ...], tuple[str, str, Path]] = {}
        for label, path in entries:
            key, error = safe_destination_identity(path)
            if error is not None:
                if lookup_error is None:
                    lookup_error = error
                continue
            assert key is not None
            if key in seen:
                other_runtime, other_label, other_path = seen[key]
                unchanged = ", ".join(str(root) for root in roots[:-1])
                raise InstallError(
                    f"{other_runtime} {other_label} ({other_path}) and {runtime} {label} ({path}) "
                    "resolve to the same file; give each its own file before installing or uninstalling; "
                    f"nothing under {unchanged}, or {roots[-1]} was changed"
                )
            found.setdefault(key, (runtime, label, path))
        seen.update(found)
    if lookup_error is not None:
        raise InstallError(f"cannot inspect destination: {lookup_error}") from lookup_error


def unchanged_roots(
    claude: claude_install.Installer, pi: pi_install.Installer, opencode: opencode_install.Installer
) -> list[Path]:
    return [claude.claude_dir, claude.mcp_path, pi.agent_dir, opencode.dir]


def precheck_cross_runtime_destinations(
    claude: claude_install.Installer,
    pi: pi_install.Installer,
    opencode: opencode_install.Installer,
    *,
    for_uninstall: bool,
    use_current_selection: bool = False,
    include_unforced_optional: bool = True,
) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
    """Check cross-runtime destination identities before local preflights, manifest errors, or config parsing."""
    collected = [
        installer.cross_runtime_destinations(
            for_uninstall=for_uninstall,
            use_current_selection=use_current_selection,
            include_unforced_optional=include_unforced_optional,
        )
        for installer in (claude, pi, opencode)
    ]
    check_cross_runtime_pairs(
        [(name, result[0]) for name, result in zip(("Claude Code", "Pi", "OpenCode"), collected, strict=True)],
        unchanged_roots(claude, pi, opencode),
    )
    for override_error in (claude.override_error, pi.override_error, opencode.override_error):
        if override_error is not None:
            raise override_error
    for _, manifest_error, _ in collected:
        if manifest_error is not None:
            raise manifest_error
    return collected[0][2], collected[1][2], collected[2][2]


def claude_removes(claude: claude_install.Installer, manifest: dict[str, Any]) -> frozenset[str]:
    """The optional skills under ~/.claude/skills that this run's Claude Code sync removes, so they no longer make
    OpenCode install its own copy."""
    removed: set[str] = set()
    for name in optional_components.excluded_skills(claude.components, claude.selection):
        relative = f"skills/{name}/SKILL.md"
        path = claude.claude_dir / relative
        ours = claude.file_owners(manifest, relative)
        if not path.is_symlink() and path.is_file() and claude_install.sha256(path.read_bytes()) in ours:
            removed.add(name)
    return frozenset(removed)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--uninstall", action="store_true", help="remove what the manifests recorded")
    parser.add_argument("--dry-run", action="store_true", help="print the plans and change nothing")
    parser.add_argument("--force", action="store_true", help="replace modified or unmanaged files after a backup")
    parser.add_argument("-y", "--yes", action="store_true", help="skip interactive questions and use defaults")
    parser.add_argument("--source", default=str(ROOT), help="b-agentic source checkout (default: this repository)")
    claude_install.add_optional_arguments(parser)
    args = parser.parse_args(argv)
    try:
        if args.uninstall and (args.with_ids or args.without_ids):
            raise InstallError("--with and --without cannot be combined with --uninstall")
        source = Path(args.source).resolve()
        if not (source / "skills" / "registry.yaml").is_file() or not (source / "claude" / "agents").is_dir():
            raise InstallError(f"{source} is not a b-agentic Claude Code source checkout")
        if not (source / "pi" / "extensions" / "b-agentic").is_dir():
            raise InstallError(f"{source} is not a b-agentic source checkout with the Pi runtime")
        if not (source / "opencode" / "plugins").is_dir():
            raise InstallError(f"{source} is not a b-agentic source checkout with the OpenCode runtime")
        with_ids, without_ids = claude_install.parse_optional_arguments(source, args)
        ui = Ui(enabled=not (args.yes or args.dry_run or args.uninstall))
        ui.header()
        claude = claude_install.Installer(
            source, args.dry_run, args.force, ui, with_ids, without_ids, False, defer_guards=True
        )
        pi = pi_install.Installer(source, args.dry_run, args.force, with_ids, without_ids, ui=ui, defer_guards=True)
        opencode = opencode_install.Installer(
            source, args.dry_run, args.force, with_ids, without_ids, ui, defer_guards=True
        )
        # The helper folders hold the same names, so the Claude Code next steps give the one PATH hint.
        pi.path_hint = False
        opencode.path_hint = False
        runtimes = (claude, pi, opencode)
        try:
            if args.uninstall:
                precheck_cross_runtime_destinations(*runtimes, for_uninstall=True)
                claude_prepared = claude.prepare_uninstall()
                pi_prepared = pi.prepare_uninstall()
                opencode_prepared = opencode.prepare_uninstall()
                claude.apply_uninstall(claude_prepared)
                pi.apply_uninstall(pi_prepared)
                opencode.apply_uninstall(opencode_prepared)
                claude.report("uninstall")
                pi.report("uninstall")
                opencode.report("uninstall")
            else:
                interactive_checklists = ui.interactive and not (with_ids or without_ids)
                claude_manifest, pi_manifest, opencode_manifest = precheck_cross_runtime_destinations(
                    *runtimes,
                    for_uninstall=False,
                    include_unforced_optional=not interactive_checklists,
                )
                claude.prepare_component_selection(
                    emit_notes=True, checklist_label="Claude Code", defer_preflight=True, manifest=claude_manifest
                )
                pi_warning = pi.prepare_component_selection(
                    emit_notes=False, checklist_label="Pi", defer_preflight=True, manifest=pi_manifest
                )
                opencode.select_components(
                    opencode_manifest,
                    label="OpenCode",
                    claude_selection=claude.selection,
                    claude_removes=claude_removes(claude, claude_manifest),
                )
                precheck_cross_runtime_destinations(*runtimes, for_uninstall=False, use_current_selection=True)
                claude_previous, claude_payload = claude.validate_destinations()
                claude.announce_install_counts(claude_payload, checklist_label="Claude Code")
                pi_previous, pi_payload = pi.validate_destinations()
                pi.announce_install_counts(pi_payload, checklist_label="Pi")
                opencode_previous = opencode.validate_destinations()
                opencode.announce_install_counts()
                claude_plan = claude.plan_all(claude_previous)
                pi_plan = pi.plan_install(pi_previous, pi_warning)
                opencode_plan = opencode.plan_install(opencode_previous)
                if ui.fancy:
                    ui.box("Installation Summary (Claude Code)", claude.plan_summary(*claude_plan))
                    ui.box("Installation Summary (Pi)", pi.plan_summary(pi_plan))
                    ui.box("Installation Summary (OpenCode)", opencode.plan_summary(opencode_plan))
                    if ui.interactive:
                        if not ui.confirm("Proceed with installation?", default=True):
                            raise InstallError(
                                f"installation cancelled; nothing under {claude.claude_dir}, {claude.mcp_path}, "
                                f"{pi.agent_dir}, or {opencode.dir} was changed"
                            )
                        precheck_cross_runtime_destinations(*runtimes, for_uninstall=False, use_current_selection=True)
                        claude_previous, _ = claude.validate_destinations()
                        pi_previous, _ = pi.validate_destinations()
                        opencode_previous = opencode.validate_destinations()
                        claude_plan = claude.plan_all(claude_previous)
                        pi_plan = pi.plan_install(pi_previous, pi_warning)
                        opencode_plan = opencode.plan_install(opencode_previous)
                claude.apply_install(claude_previous, claude_plan)
                pi.apply_install(pi_previous, pi_plan)
                opencode.apply_install(opencode_previous, opencode_plan)
                if ui.interactive and not args.dry_run:
                    vendor_warnings, installed_vendor = vendor_tools.offer("all", ui)
                    pi.refresh_pi_warning(installed_vendor)
                    pi.warnings.extend(vendor_warnings)
                    if "opencode" in installed_vendor:
                        opencode.warnings = [text for text in opencode.warnings if text != opencode_install.NOT_ON_PATH]
                operation = f"install ({claude_install.source_revision(source) or 'unversioned source'})"
                claude.report(operation)
                pi.report(operation)
                opencode.report(operation)
        finally:
            ui.close()
    except InstallError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    except OSError as exc:
        print(
            f"error: {exc}; the manifests record the interrupted run, so fix the cause and rerun the same command "
            "(or --uninstall)",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
