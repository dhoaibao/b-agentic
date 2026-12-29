# ADR-070: draw.io is removed, and skills are never optional

- Status: Accepted
- Date: 2026-12-25
- Supersedes: in part [ADR-069](ADR-069-datagrip-tablepro-excalidraw-removed.md) (`b-drawio` taking every diagram
  request, and the list of optional components) and [ADR-001](ADR-001-b-agentic-design-record.md) (the draw.io
  component, and optional components that own a skill)
- Superseded in part by [ADR-075](ADR-075-repository-only-skills.md): a skill listed under `repository_skills` is
  never installed; every skill under `skills` still is.

## Context

`drawio` was an optional component: the `b-drawio` skill, its kernel routing line, permission rules, and an MCP entry
that ran `@drawio/mcp`. [ADR-069](ADR-069-datagrip-tablepro-excalidraw-removed.md) had just made it the only diagram
skill. The user asked to remove the MCP server and the skill. They were last present at commit `ddb11d83`.

It was also the last optional component with a skill. Both installers, the generator, and `skill-doctor` held code
that dropped an unselected component's skill and routing line, and the `--runtime=all` alias check passed two
parameters through only because the installed file list depended on the selection.

## Decision

- The `b-drawio` skill is deleted with its registry entry, capability, MCP policy, template, generated rules,
  validator clauses, and fixtures. The optional components are now `notion` and `playwright-ext`; eight MCP servers
  ship, two of them optional.
- No skill replaces it (user decision). A diagram in `docs/architecture/` is a Mermaid block inside the area's
  Markdown file, here and in the README text that `b-init` writes to other repositories.
- The optional-skill code is deleted (user decision): the skill and routing-line filters, the selection parameters of
  the alias check, and the "optional" note of the README skills table. Every registry skill is always installed.
- A component in the registry may hold only `label` and `mcp_servers`. Another field, such as `skills`, is refused,
  because ignoring it would install that skill for everyone.
- As in ADR-069, the server's `ask` rules go too, nothing warns about an entry that stays, and `--with` or
  `--without` naming `drawio` is refused as an unknown component before any write.
- `skill-doctor` reports a `b-drawio` skill that a sync kept because the user edited it as `extra` and exits 1, as it
  does for the skills ADR-069 removed (user decision).

## Consequences

- The next sync over an install that recorded `drawio`, as selected or not, removes its recorded, unmodified skill,
  Pi prompt, MCP entry, and permission rules, on Claude Code and Pi. An edited skill or prompt is kept with a
  warning, and an edited MCP entry is kept silently. Installer merge code did not change.
- A draw.io entry the user keeps has no managed prompts. Its `get_page` and `list_pages` tools read any `.drawio` or
  `.xml` path. On Claude Code its tools follow the permission mode: Manual mode prompts, the auto mode classifier may
  run a call without asking, and `bypassPermissions` skips the prompt. On Pi they fall back to the `mcp` `ask`
  catch-all, which an active permission classifier may resolve. Such a user can remove the entry or, after the sync,
  add an `ask` rule of their own, such as `mcp__drawio__*`.
- Every sync repeats the warning for an edited `b-drawio` file until the user deletes it: the skill folder under
  `~/.claude/skills/` on Claude Code, which also makes `skill-doctor` pass again, and the skill folder and
  the `b-drawio` prompt file under `~/.pi/agent/` on Pi. The skill has no managed server behind it any more.
- A diagram request has no routing line. Writing a Mermaid block is an ordinary documentation change.
- `b-init` changes the architecture README text of another repository at its next refresh. Existing `.drawio` files
  are neither converted nor removed.
- A future optional skill needs the filters back from git history.

Rejected: keeping the filters with synthetic tests only; keeping `skills` as an empty registry field, which looks
supported; keeping `.drawio` files as the naming convention without a tool that writes them; and making
`skill-doctor` ignore kept retired skills, which is new code and changes the ADR-069 behavior too.

Evidence: [`skills/registry.yaml`](../../skills/registry.yaml),
[`references/mcp_operations.yaml`](../../references/mcp_operations.yaml),
[`claude/configs/mcp.base.json`](../../claude/configs/mcp.base.json),
[`tooling/install/optional_components.py`](../../tooling/install/optional_components.py),
[`tooling/install/all_install.py`](../../tooling/install/all_install.py),
[`tooling/validate/skill_doctor.py`](../../tooling/validate/skill_doctor.py),
[`tests/install/claude-install-probe.sh`](../../tests/install/claude-install-probe.sh),
[`tests/install/pi-install-probe.sh`](../../tests/install/pi-install-probe.sh), and
[`tests/install/all-install-probe.sh`](../../tests/install/all-install-probe.sh).
