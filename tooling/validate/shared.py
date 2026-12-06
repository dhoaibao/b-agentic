#!/usr/bin/env python3
"""Shared static checks for the Claude Code b-agentic delivery surface."""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SETTINGS_HOOKS = (
    "b-path-guard.mjs",
    "b-alexandria-guard.mjs",
    "b-verify-gate.mjs",
    "b-spec-context.mjs",
    "b-run-context.mjs",
    "b-helper-path.mjs",
    "b-shell-context.mjs",
    "b-codegraph-session.mjs",
)
# The short wrappers skills and the kernel name (ADR-028), each with the exact line that runs its target. The bun
# ones carry the hardening flags of ADR-018; the installer swaps the bare bun for the absolute path it found.
BUN_PREFIX = 'exec bun --no-env-file --config=/dev/null "${0%/*}/'
WRAPPER_LINES = {
    "b-state": BUN_PREFIX + 'b-state.mjs" "$@"',
    "b-snapshot": BUN_PREFIX + 'b-candidate-snapshot.mjs" "$@"',
    "b-run": 'exec python3 -I -B "${0%/*}/b_run.py" "$@"',
}


def main() -> int:
    errors: list[str] = []
    for path in (
        ROOT / "skills" / "registry.yaml",
        ROOT / "references" / "mcp_operations.yaml",
        ROOT / "references" / "capabilities.yaml",
        ROOT / "claude" / "configs" / "mcp.base.json",
        ROOT / "claude" / "configs" / "settings.template.json",
    ):
        try:
            json.loads(path.read_text())
        except (OSError, json.JSONDecodeError) as exc:
            errors.append(f"{path.relative_to(ROOT)}: invalid JSON-compatible source: {exc}")

    kernel = ROOT / "references" / "kernel.template.md"
    text = kernel.read_text() if kernel.exists() else ""
    for marker in (
        "Claude Code Workflow Kernel",
        "reads the installed `skills/<name>/SKILL.md`",
        "`Agent` subagent type",
        "`AskUserQuestion`",
        "`mcp__<server>__<tool>`",
    ):
        if marker not in text:
            errors.append(f"references/kernel.template.md: missing Claude Code marker {marker!r}")

    registry = json.loads((ROOT / "skills" / "registry.yaml").read_text())
    for skill in registry.get("skills", []):
        name = skill.get("name") if isinstance(skill, dict) else None
        if not isinstance(name, str):
            errors.append("skills/registry.yaml: invalid skill name")
            continue
        generated = ROOT / "skills" / name / "SKILL.md"
        if not generated.exists() or "Generated from skills/registry.yaml" not in generated.read_text():
            errors.append(f"{generated.relative_to(ROOT)}: missing or not generated")

    bindings: dict[str, list[str]] = {}
    for skill in registry.get("skills", []):
        execution = skill.get("execution", {}) if isinstance(skill, dict) else {}
        if execution.get("mode") == "subagent":
            bindings.setdefault(execution.get("agent", ""), []).append(skill.get("name", ""))

    for name, skill_names in bindings.items():
        path = ROOT / "claude" / "agents" / f"{name}.md"
        body = path.read_text() if path.exists() else ""
        front_matter = body.split("\n---\n", 1)[0] if body.startswith("---\n") else ""
        tools_line = next((line for line in front_matter.splitlines() if line.startswith("tools: ")), "")
        tools = [tool.strip() for tool in tools_line.removeprefix("tools: ").split(",") if tool.strip()]
        if not tools:
            errors.append(f"{path.relative_to(ROOT)}: missing explicit tools allowlist")
        for tool in ("Read", "Grep", "Glob", "Bash"):
            if tool not in tools:
                errors.append(f"{path.relative_to(ROOT)}: tools must include {tool}")
        for tool in ("Edit", "Write", "NotebookEdit", "Agent", "Task"):
            if tool in tools:
                errors.append(f"{path.relative_to(ROOT)}: read-only specialist must not list {tool}")
        if f"name: {name}\n" not in front_matter:
            errors.append(f"{path.relative_to(ROOT)}: front matter name must be {name}")
        for marker in (
            "Remain read-only.",
            "Do not edit, write, commit, stage",
            "If the harness warns about your turn budget",
        ):
            if marker not in body:
                errors.append(f"{path.relative_to(ROOT)}: missing {marker!r}")
        if "Generated from skills/registry.yaml" not in body:
            errors.append(f"{path.relative_to(ROOT)}: missing generated marker")
        if "Managed by b-agentic" not in body:
            errors.append(f"{path.relative_to(ROOT)}: missing installer-managed marker")
        if "Read and execute the named skill" not in body or "Return that skill's own Output format" not in body:
            errors.append(f"{path.relative_to(ROOT)}: missing named-skill output contract")
        if "Do not execute external/shared mutation, local upload, lifecycle, or authentication actions" not in body:
            errors.append(f"{path.relative_to(ROOT)}: missing consequential-operation boundary")
        for skill_name in skill_names:
            if f"`{skill_name}`" not in body:
                errors.append(f"{path.relative_to(ROOT)}: missing binding for {skill_name}")

    hooks = json.loads((ROOT / "claude" / "configs" / "settings.template.json").read_text()).get("hooks", {})
    commands = {
        hook.get("command", "") for entries in hooks.values() for entry in entries for hook in entry.get("hooks", [])
    }
    for script in SETTINGS_HOOKS:
        if not (ROOT / "claude" / "hooks" / script).is_file():
            errors.append(f"claude/hooks/{script}: missing hook script")
        if not any(command.endswith(f'/{script}"') for command in commands):
            errors.append(f"claude/configs/settings.template.json: no hook runs {script}")
    for script in ("b-candidate-snapshot.mjs", "b-protected.mjs"):
        if not (ROOT / "claude" / "bin" / script).is_file():
            errors.append(f"claude/bin/{script}: missing CLI")
    for name, line in WRAPPER_LINES.items():
        wrapper = ROOT / "claude" / "bin" / name
        if not wrapper.is_file():
            errors.append(f"claude/bin/{name}: missing wrapper")
            continue
        if not os.access(wrapper, os.X_OK):
            errors.append(f"claude/bin/{name}: wrapper is not executable")
        lines = wrapper.read_text().splitlines()
        if not lines or lines[0] != "#!/bin/sh" or line not in lines:
            errors.append(f"claude/bin/{name}: wrapper must start with #!/bin/sh and carry the line: {line}")
    # b-lim is no short wrapper: it is a whole script, installed as it is (ADR-049).
    launcher = ROOT / "claude" / "bin" / "b-lim"
    if not launcher.is_file():
        errors.append("claude/bin/b-lim: missing launcher")
    else:
        if not os.access(launcher, os.X_OK):
            errors.append("claude/bin/b-lim: launcher is not executable")
        body = launcher.read_text()
        if not body.startswith("#!/bin/sh\n"):
            errors.append("claude/bin/b-lim: launcher must start with #!/bin/sh")
        for marker in ("claude | pi) agent=$1 ;;", "slice=blim.slice\n", "systemctl --user set-property --runtime"):
            if marker not in body:
                errors.append(f"claude/bin/b-lim: missing {marker.strip()!r}")
    if not (ROOT / "claude" / "bin" / "b-statusline.mjs").is_file():
        errors.append("claude/bin/b-statusline.mjs: missing CLI")
    status_line = json.loads((ROOT / "claude" / "configs" / "settings.template.json").read_text()).get("statusLine", {})
    if not str(status_line.get("command", "")).endswith('/b-statusline.mjs"'):
        errors.append("claude/configs/settings.template.json: statusLine does not run b-statusline.mjs")

    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print("Claude Code shared validation passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
