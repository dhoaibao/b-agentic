# ADR-077: The shadcn MCP server is removed

- Status: Accepted
- Date: 2026-12-29
- Supersedes: in part [ADR-001](ADR-001-b-agentic-design-record.md) (the shadcn server among the base servers)

## Context

Every install added a `shadcn` MCP server that ran `shadcn@latest`, on Claude Code and Pi. Its seven tools were all
classed `read-only`, and only `b-frontend` named them, for a project that already has a shadcn stack. The user asked to
remove the server. It was last present at commit `b42402be`.

## Decision

- The server is deleted with its capability, MCP policy, template, generated rules, and doctor entry. Seven MCP
  servers ship, two of them optional.
- `b-frontend` keeps its component guidance without the MCP (user decision): in a project with a shadcn stack it
  prefers installed, then registry components, and adds one only through the project's package runner with manifest
  review.
- As in [ADR-069](ADR-069-datagrip-tablepro-excalidraw-removed.md), nothing warns about an entry that stays.

## Consequences

- The next sync over an install that recorded the server removes its unmodified MCP entry and its recorded
  permission rules, on Claude Code and Pi. An edited entry is kept silently, and an entry or rule the user added is
  never touched. Installer merge code did not change.
- A shadcn entry the user keeps has no managed rules. On Claude Code its tools follow the permission mode. On Pi they
  fall back to the `mcp` `ask` catch-all, which an active permission classifier may resolve.
- No tool looks up a shadcn registry. `b-frontend` works from the components the project already has and from what
  its package runner reports.

Rejected: dropping the component guidance, which invites hand-rolled copies of registry components; and pointing the
skill at shadcn CLI lookup commands, which were not checked.

Evidence: [`claude/configs/mcp.base.json`](../../claude/configs/mcp.base.json),
[`references/mcp_operations.yaml`](../../references/mcp_operations.yaml),
[`skills/b-frontend/prompt.md`](../../skills/b-frontend/prompt.md),
[`tests/install/claude-install-probe.sh`](../../tests/install/claude-install-probe.sh), and
[`tests/install/pi-install-probe.sh`](../../tests/install/pi-install-probe.sh).
