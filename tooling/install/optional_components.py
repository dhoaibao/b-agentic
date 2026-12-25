"""Optional b-agentic components: MCP servers installed only after an explicit choice.

`skills/registry.yaml` owns the `optional_components` object. The generated MCP template and permission rules
stay complete; the installers filter them with the helpers here. Skills are never optional: every registry
skill is installed (ADR-070). Standard library only.

Deselecting removes a component's MCP server entry and `allow` permission rules. Its `ask` and `deny` rules
stay, so a server that is still configured never loses its approval prompts.

Selection precedence per component: an explicit `--with`/`--without` flag, then the value recorded in the
install manifest, then (for a manifest with no recorded value for that component, such as one that predates
the component) what the manifest already owns, then unselected. A component added later therefore never
removes an entry an existing install already owns.
"""

from __future__ import annotations

import json
import re
from pathlib import Path
from typing import Any

COMPONENT_ID = re.compile(r"^[a-z][a-z0-9-]*$")
COMPONENT_FIELDS = {"label", "mcp_servers"}


def load(source: Path) -> dict[str, dict[str, Any]]:
    """The registry's optional components, validated for shape; empty when the registry declares none."""
    registry = json.loads((source / "skills" / "registry.yaml").read_text())
    return checked(registry.get("optional_components", {}))


def checked(components: Any) -> dict[str, dict[str, Any]]:
    if not isinstance(components, dict):
        raise ValueError("registry optional_components must be an object")
    for key, value in components.items():
        if not COMPONENT_ID.fullmatch(key) or not isinstance(value, dict):
            raise ValueError(f"registry optional component {key!r} is malformed")
        # An ignored field, such as a skill list, would install what it names for everyone.
        unknown = sorted(set(value) - COMPONENT_FIELDS)
        if unknown:
            raise ValueError(f"registry optional component {key!r} has unsupported fields: {', '.join(unknown)}")
        if not isinstance(value.get("label"), str):
            raise ValueError(f"registry optional component {key!r} needs a string label")
        names = value.get("mcp_servers", [])
        if not isinstance(names, list) or not all(isinstance(name, str) for name in names):
            raise ValueError(f"registry optional component {key!r}: mcp_servers must be a list of strings")
    return components


def parse_ids(values: list[str], known: dict[str, Any], flag: str) -> list[str]:
    """Split repeated comma-separated flag values and reject unknown ids."""
    ids: list[str] = []
    for value in values:
        for item in value.split(","):
            item = item.strip()
            if not item:
                raise ValueError(f"{flag} has an empty component id")
            if item not in known:
                valid = ", ".join(sorted(known)) or "none defined"
                raise ValueError(f"unknown optional component {item!r} for {flag}; valid ids: {valid}")
            if item not in ids:
                ids.append(item)
    return ids


def infer_legacy(manifest: dict[str, Any], components: dict[str, dict[str, Any]]) -> dict[str, bool]:
    """For a manifest without a recorded choice: a component counts as selected when it already owns its server."""
    owned_servers = set(manifest.get("mcp", {}).get("servers", {})) | set(
        manifest.get("pending", {}).get("mcp_servers", {})
    )
    return {
        key: any(name in owned_servers for name in component.get("mcp_servers", []))
        for key, component in components.items()
    }


def resolve(
    components: dict[str, dict[str, Any]],
    manifest: dict[str, Any],
    with_ids: list[str],
    without_ids: list[str],
) -> dict[str, bool]:
    overlap = sorted(set(with_ids) & set(without_ids))
    if overlap:
        raise ValueError(f"--with and --without both name: {', '.join(overlap)}")
    recorded = manifest.get("optional_components")
    recorded = recorded if isinstance(recorded, dict) else {}
    owned = infer_legacy(manifest, components)
    selection: dict[str, bool] = {}
    for key in components:
        if key in with_ids:
            selection[key] = True
        elif key in without_ids:
            selection[key] = False
        elif key in recorded:
            selection[key] = bool(recorded[key])
        else:
            selection[key] = owned[key]
    return selection


def excluded_servers(components: dict[str, dict[str, Any]], selection: dict[str, bool]) -> set[str]:
    return {name for key, c in components.items() if not selection.get(key) for name in c.get("mcp_servers", [])}


def summary(components: dict[str, dict[str, Any]], selection: dict[str, bool]) -> str:
    return ", ".join(f"{key} {'on' if selection.get(key) else 'off'}" for key in components)


def filter_claude_rules(rules: list[str], servers: set[str], kind: str) -> list[str]:
    """Drop only the `allow` rules of excluded servers. `ask` and `deny` rules stay: a server the
    user added or edited, which b-agentic keeps, must keep prompting for its writes."""
    if kind != "allow":
        return list(rules)
    prefixes = tuple(f"mcp__{name}__" for name in servers)
    return [rule for rule in rules if not (isinstance(rule, str) and rule.startswith(prefixes))]
