# ADR-062: Pi subagents off the Antigravity provider

- Status: Accepted
- Date: 2026-12-16
- Supersedes: none. Refines [ADR-030](ADR-030-pi-runtime-rendered-at-install.md) (model selection for the managed Pi
  subagents).
- Superseded in part by [ADR-067](ADR-067-anthropic-5-6-subagent-models.md): the `openai` models of the managed Pi
  subagents.

## Context

The five read-only Pi subagents used `antigravity/*` models. That provider comes from the user-installed
[`pi-antigravity`](https://pi.dev/packages/pi-antigravity) package, which from 0.17.0 drives Google's `agy` CLI over
ACP. Reading the published 0.17.0 source on 2026-12-16 showed:

- `agy` keeps its own shell, file, and web tools and runs them in its own process. They do not pass through Pi's
  active tool list, Pi's `tool_call` hooks, the permission system, or the b-agentic guard, so an agent profile without
  edit tools is not read-only. What `agy` then allows depends on its own mode and permission rules.
- The provider does not forward Pi's system prompt, so the agent profile's instructions do not reach the model.
- MCP servers registered in Pi are forwarded to `agy` without filtering by the subagent's tool list.

This comes from source reading; the failure was not reproduced with a live subagent.

## Decision

Set all five read-only Pi subagents to `openai/gpt-6.2-sol`, the model `b-worker` already uses, and keep their thinking
levels. The user chose one model for all six.

On 2026-12-17 the user moved `b-auditor` alone to `openai/gpt-6.3-astra`, at the same `high` thinking level.

## Consequences

- Managed Pi subagents no longer need the `antigravity` provider. They need the `openai` provider, or a model override
  for the read-only agents as described in the [operational reference](../../REFERENCE.md).
- The independent reviewer and the worker now share a model, so they can share its blind spots. `b-auditor` no longer
  shares it, so an audit's blind spots differ from the ones the review gate and the worker share.
- An existing install changes only after `./install.sh --runtime=pi` is run again.
- A user who selects an `antigravity/*` model for the Pi session itself, or in an agent override, is still exposed to
  the behavior above. b-agentic does not block that choice.

Evidence: [`references/runtimes.yaml`](../../references/runtimes.yaml) and the published
[`pi-antigravity` 0.17.0 ACP source](https://cdn.jsdelivr.net/npm/pi-antigravity@0.17.0/src/acp/provider.ts).
