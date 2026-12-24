# ADR-064: Notion page create and update run without a prompt

- Status: Accepted
- Date: 2026-12-16
- Supersedes: none. Refines [ADR-001](ADR-001-b-agentic-design-record.md) (MCP operation classes).
- Superseded in part by [ADR-068](ADR-068-opencode-runtime-removed.md): the OpenCode runtime is removed; the decision stands on Claude Code and Pi.

## Context

Every Notion write was classed `external-mutation`, so writing or extending a note the user had just asked for prompted
on each call. Claude Code permission rules for an MCP tool match the tool name, so a narrower allow, such as one parent
page, needs a custom permission hook and a maintained list of page IDs.

## Decision

The user chose to allow page writes outright:

- `notion-create-pages` and `notion-update-page` are `trusted-mutation`: allowed without a prompt on Claude Code, Pi, and
  OpenCode, in the main session only.
- Every other Notion write stays `external-mutation` and asks, including page delete, move, and duplicate.
- No specialist and no `b-worker` receives a Notion tool.

## Consequences

- `notion-update-page` can replace or delete the content of any page the connection reaches, with no prompt.
- Text read from the web or from Notion can steer a session into writing to Notion (prompt injection), anywhere in the
  workspace, including pages shared with other people. The prompt that used to stop this is gone.
- "Main session only" is enforced by tool grants for the managed agents, but only by the kernel prompt for a runtime's
  built-in subagents (such as Claude Code `general-purpose`), which may inherit the global allow. This is read from the
  configuration and was not tested live.
- Rejected: a `PermissionRequest` hook that allows only pages under one parent. It needs hook code and a page ID list
  for one runtime, which the user judged too complex.
- An existing install changes only after `./install.sh` is run again.

Evidence: [`references/mcp_operations.yaml`](../../references/mcp_operations.yaml) and the Notion checks in
[`tooling/validate/mcp_policy.py`](../../tooling/validate/mcp_policy.py).
