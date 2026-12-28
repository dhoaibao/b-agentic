# ADR-067: Anthropic 5.6 models for Pi and OpenCode subagents

- Status: Accepted
- Date: 2026-12-23
- Supersedes: in part [ADR-061](ADR-061-opencode-anthropic-subagent-models.md) (the OpenCode model ids, and Pi keeping
  its own models) and [ADR-062](ADR-062-pi-subagents-off-antigravity.md) (the `openai` models of the managed Pi
  subagents).
- Superseded in part by [ADR-068](ADR-068-opencode-runtime-removed.md): the OpenCode subagent model defaults are removed
  with the runtime; the Pi defaults stay.
- Superseded in part by [ADR-071](ADR-071-pi-subagents-on-openai-codex.md): the Pi subagent models.

## Context

ADR-061 gave the managed OpenCode subagents the model families and thinking levels that Claude Code assigns to the same
roles, on Opus 5.5 and Sonnet 5.5. The managed Pi subagents ran on `openai` models under ADR-062. On 2026-12-23 the user
asked for Pi to match OpenCode and for both to move to the 5.6 models.

The Pi 1.11.0 catalog and the OpenCode 2.6.7 model list both contain the two model ids below. No subagent was run on
them for this decision.

## Decision

Set the same defaults for both runtimes in [`references/runtimes.yaml`](../../references/runtimes.yaml):

| Subagents                                            | Model                         | Thinking |
| ---------------------------------------------------- | ----------------------------- | -------- |
| `b-planner`, `b-debugger`, `b-auditor`, `b-reviewer` | `anthropic/claude-opus-5-6`   | `high`   |
| `b-researcher`, `b-worker`                           | `anthropic/claude-sonnet-5-6` | `medium` |

Pi keeps the level in its `thinking` key and OpenCode in the `#variant` suffix. The levels do not change.

## Consequences

- The managed Pi subagents need the `anthropic` provider in Pi instead of `openai`. Without it, the read-only agents can
  take a model override as the [operational reference](../../REFERENCE.md) describes; `b-worker` cannot.
- Pi bills a Claude Pro or Max login as extra usage, and its billing and terms are still unverified
  ([ADR-030](ADR-030-pi-runtime-rendered-at-install.md)). The user accepted this.
- On Pi, `b-reviewer` and `b-auditor` share a model again, so they can share its blind spots. `b-worker` now uses a
  different model from the reviewer, from the same vendor.
- The rest of ADR-062 stands: the managed Pi subagents stay off the Antigravity provider.
- An older Pi or OpenCode version may not know the 5.6 ids.
- An existing install changes only after `./install.sh --runtime=pi` is run again.

Evidence: [`references/runtimes.yaml`](../../references/runtimes.yaml) and
[`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py).
