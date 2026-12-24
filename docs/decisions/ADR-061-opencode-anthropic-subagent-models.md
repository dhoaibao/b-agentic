# ADR-061: Anthropic model defaults for OpenCode subagents

- Status: Accepted
- Date: 2026-12-14
- Supersedes: [ADR-059](ADR-059-opencode-replaces-pi.md) in part (model selection for the managed subagents).
- Superseded in part by [ADR-067](ADR-067-anthropic-5-6-subagent-models.md): the OpenCode model ids, and Pi keeping its
  own models.
- Superseded in part by [ADR-068](ADR-068-opencode-runtime-removed.md): the OpenCode runtime and its subagents are removed.

## Context

The six managed OpenCode subagents inherited the session model under ADR-059. With Anthropic available in OpenCode,
the user wants the same model families and thinking levels that Claude Code assigns to those roles.

## Decision

Set explicit model defaults in [`references/runtimes.yaml`](../../references/runtimes.yaml):

| Subagents                                            | OpenCode model and thinking variant  |
| ---------------------------------------------------- | ------------------------------------ |
| `b-planner`, `b-debugger`, `b-auditor`, `b-reviewer` | `anthropic/claude-opus-5-5#high`     |
| `b-researcher`, `b-worker`                           | `anthropic/claude-sonnet-5-5#medium` |

Use the existing agent frontmatter renderer with OpenCode's
[`provider/model#variant` syntax](https://opencode.ai/docs/agents#model).

## Consequences

- Managed subagents use the same defaults regardless of which model the parent session uses.
- Running these subagents requires access to the selected models through OpenCode's `anthropic` provider. Provider
  setup and the session's own model remain user configuration.
- Pi keeps its own models. The same change (commit `14d3c825`) lowered the Pi `b-researcher` and `b-worker` thinking
  level from `high` to `medium`; the other Pi subagents stay at `high`.

Evidence: [`references/runtimes.yaml`](../../references/runtimes.yaml) and
[`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py).
