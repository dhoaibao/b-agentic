# ADR-071: Pi subagents on the `openai-codex` provider

- Status: Accepted
- Date: 2026-12-28
- Supersedes: in part [ADR-067](ADR-067-anthropic-5-6-subagent-models.md) (the Pi subagent models).

## Context

ADR-067 put the managed Pi subagents on `anthropic` models. On 2026-12-28 the user asked for `openai-codex` with Sol 6.2
and Terra 6.1 at the same thinking levels. `pi --list-models` listed both ids; no subagent was run on them.

## Decision

Set these defaults in [`references/runtimes.yaml`](../../references/runtimes.yaml):

| Subagents                                            | Model                        | Thinking |
| ---------------------------------------------------- | ---------------------------- | -------- |
| `b-planner`, `b-debugger`, `b-auditor`, `b-reviewer` | `openai-codex/gpt-6.2-sol`   | `high`   |
| `b-researcher`, `b-worker`                           | `openai-codex/gpt-6.1-terra` | `medium` |

## Consequences

- The managed Pi subagents need the `openai-codex` provider in Pi. Without it, the read-only agents can take a model
  override as the [operational reference](../../REFERENCE.md) describes; `b-worker` cannot.
- `b-reviewer` and `b-auditor` share a model, so they can share its blind spots. `b-worker` uses another model from the
  same vendor.
- The rest of [ADR-062](ADR-062-pi-subagents-off-antigravity.md) stands: the subagents stay off the Antigravity
  provider.
- An existing install changes only after `./install.sh --runtime=pi` is run again.

## Rejected

- The same models through the `openai` provider: the user named `openai-codex`.

Evidence: [`references/runtimes.yaml`](../../references/runtimes.yaml).
