# ADR-069: DataGrip, TablePro, and Excalidraw are removed

- Status: Accepted
- Date: 2026-12-25
- Supersedes: [ADR-041](ADR-041-tablepro-optional-component.md), and in part
  [ADR-001](ADR-001-b-agentic-design-record.md) (the DataGrip, TablePro, and Excalidraw components, and skill
  lines installed only with a sibling skill)
- Superseded in part by [ADR-070](ADR-070-drawio-removed.md): `b-drawio`, which took every diagram request here, is
  removed too, and the optional components are now `notion` and `playwright-ext`.

## Context

`datagrip`, `tablepro`, and `excalidraw` were optional components: a skill, a kernel routing line, permission
rules, and, except for the IDE-managed DataGrip, an MCP entry. The user asked to remove the skills and the MCP
support of all three. They were last present at commit `df696bda`.

Two parts of the design existed only for them. DataGrip was the one classified server without a template, and
TablePro the one HTTP entry allowed without https. The `<!-- requires: b-x -->` marker dropped a skill line when
the sibling it named was not installed; after the removal `b-drawio` is the only optional skill, so no line uses it.

## Decision

- The skills `b-datagrip`, `b-tablepro`, and `b-excalidraw` are deleted with their registry entries, capabilities,
  MCP policy, templates, generated rules, validator clauses, and fixtures. The optional components are now `drawio`,
  `notion`, and `playwright-ext`; nine MCP servers ship, three of them optional.
- `b-drawio` takes every diagram request, small conceptual and whiteboard sketches included (user decision).
- No database skill replaces the two that are gone.
- The `ask` rules of the three servers are removed too, and nothing warns about a server entry that stays (user
  decision). [`REFERENCE.md`](../../REFERENCE.md) says what a user who keeps one can do.
- `--with` or `--without` naming one of the three is refused as an unknown component before any write. There is no
  alias or special message.
- The marker filter and its validator are deleted (user decision). Every HTTP entry must use https, and the template
  must configure exactly the classified servers.
- The `mcp-doctor` rule of ADR-041 stays: it requires every variable a configured entry references as `${NAME}`
  without a default, and no other.

## Consequences

- The next sync over an install that recorded them removes the recorded, unmodified skills, MCP entries, and
  permission rules, on Claude Code and Pi. An edited skill is kept with a warning, and an edited MCP entry is kept
  silently. Installer merge code did not change.
- A server entry the user added or edited stays without managed prompts, and SQL is the case that matters. On
  Claude Code its tools follow the permission mode: Manual mode prompts, the auto mode classifier may run a call
  without asking, and `bypassPermissions` skips the prompt. On Pi they fall back to the `mcp` `ask` catch-all, which
  an active permission classifier may resolve. The kernel still says that unclassified MCP tools need approval, but
  that is guidance and not enforcement.
- Such a user can remove the entry or, after the sync, add an `ask` rule of their own, such as `mcp__datagrip__*`, in
  the user settings. By [the permission documentation](https://code.claude.com/docs/en/permissions) that form covers
  every tool of the server, and an `ask` rule still prompts in auto mode. A read-only database user stays the hard
  control.
- A second optional skill that must point at another one needs a new way to hide the line, or the marker back from
  git history.
- Existing `.excalidraw` files are not converted.

Rejected: keeping the `ask` rules for servers b-agentic no longer supports (three names and their policy would stay
for good); an install warning for a leftover entry (new code and tests in both installers); keeping `b-drawio`
formal-only, which leaves sketches without a skill; and keeping the marker filter with synthetic tests only.

Evidence: [`skills/registry.yaml`](../../skills/registry.yaml),
[`references/mcp_operations.yaml`](../../references/mcp_operations.yaml),
[`claude/configs/mcp.base.json`](../../claude/configs/mcp.base.json),
[`tooling/install/optional_components.py`](../../tooling/install/optional_components.py),
[`tooling/validate/mcp_policy.py`](../../tooling/validate/mcp_policy.py),
[`tests/install/claude-install-probe.sh`](../../tests/install/claude-install-probe.sh), and
[`tests/install/pi-install-probe.sh`](../../tests/install/pi-install-probe.sh).
