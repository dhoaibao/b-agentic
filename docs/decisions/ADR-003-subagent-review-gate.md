# ADR-003: Read-only subagent as the independent review gate

- Status: Accepted
- Date: 2026-11-04
- Note: [ADR-008](ADR-008-claude-code-only.md) removed OpenCode, [ADR-019](ADR-019-opencode-second-runtime.md) restored it, and [ADR-020](ADR-020-claude-code-only-again.md) removed it again. [ADR-030](ADR-030-pi-runtime-rendered-at-install.md) later brought Pi back.
- Note: [ADR-043](ADR-043-remove-codex-review-gate.md) removed the Codex gate that ADR-007 had restored; `b-reviewer` reviews on both Claude Code and Pi.
- Supersedes: ADR-001 (the Codex review-gate passages in Context and under "Workflow and skill design", "Safety and approval design", and "Verification and change discipline") and ADR-002 (the Codex gate on OpenCode)

Superseded in part by [ADR-007](ADR-007-codex-first-review-gate.md) until
[ADR-043](ADR-043-remove-codex-review-gate.md): in that period Claude Code ran
Codex first again and kept `b-reviewer` as the fallback. This ADR governs
`b-reviewer` (and, while OpenCode existed, its gate).

## Context

ADR-001 moved the independent changed-code gate from a cross-vendor Pi
`b-reviewer` to Codex, run through the `openai/codex-plugin-cc` plugin and a
wrapper, because Claude Code specialists are Anthropic-only. That bought a
different model family, a sandbox-enforced read-only reviewer, and a mechanical
snapshot check, at the cost of a second Codex subscription, a usage limit, a
disclosure to OpenAI that needs per-repository approval, and about 1,200 lines of
guard, wrapper, and verdict-mapper code plus roughly 530 lines of hook tests.

The user reported that the Codex gate needs a separate subscription. In practice
the gate also failed at its usage limit with no verdict (the `b-codex-review`
wrapper exit 2, "You've hit your usage limit"), so a required gate was unavailable when
the kernel required it. Two read-only Opus subagent reviews run through the
`b-planner` profile as a stand-in found no blockers on a kernel change and one
real wording ambiguity, which the main session then fixed. They were not compared
against Codex, so no claim is made that the subagent finds more or fewer defects.

Claude Code documents that a named, non-fork subagent starts with a fresh context
and uses its own `model` field, while a fork inherits the full conversation
(`code.claude.com/docs/en/sub-agents`). That is the property that matters most
for independence from the implementer.

## Decision

`b-review` is a delegated skill again, run only by a new read-only `b-reviewer`
specialist (`opus`, effort `high`; OpenCode `openai/gpt-6.1-sol#high` as of
2026-11-08), generated
from `skills/registry.yaml` like the other four specialists. The main session
freezes the candidate with `b-candidate-snapshot` (F0), calls the reviewer by its
named type with the baseline, target, acceptance, check results, candidate paths,
F0, and relevant ignored paths, and never the implementer's rationale. The
reviewer recomputes the snapshot at start and end, classifies findings against the
unchanged blocker taxonomy, and ends with one `Verdict:` line; the main session
recomputes the fingerprint after it returns and voids the review on any
difference. A missing or failing reviewer is reported and asked about, never
replaced by a self-review. The 3-round `NEEDS FIXES` stop, same-class sweeps, and
follow-up dispositions are unchanged.

The Codex wrapper (`b-codex-review`) and verdict mapper (`b-codex-verdict`)
are removed, as is the `plugin.codex-review` capability and the installer's Codex
prerequisite and plugin instructions. Upgrades delete unmodified copies of the
removed CLIs and keep modified ones with a warning, through the existing manifest
logic.

Refined 2026-11-04: the `b-codex-guard` hook, its OpenCode shell `ask` rules, the
Codex branch of the OpenCode plugin, their tests, and the guard-only code in the
snapshot CLI (`--check-protected` and the review-range scan) were removed in a
second step. That step first made the installer retire a recorded hook entry that
the template no longer ships: `plan_settings` previously retired permission rules
but not hooks, so deleting the script would have left every Bash call running a
missing file. `~/.claude/settings.json` now stops naming a script before the script is
deleted; a hook the user edited, or one the manifest never recorded, is kept and
reported together with its script until the entry is gone; such a kept guard
cannot work any more (the snapshot CLI exports it imported were removed), so it
errors without blocking on each Bash call until the user removes the entry. The
user-owned
`~/.claude/b-agentic/codex-approved-repos.json` is left in place with a note, never deleted. A direct
`/codex:*` call is no longer checked by b-agentic.

## Consequences

- No review plugin is required. Reviewer availability depends on its configured model.
- The reviewer may share the main session's model family, so some blind spots
  can correlate. For a high-risk change
  (security, permissions, secrets) the user can still run the Codex plugin by hand
  as an extra opinion; it is not part of the gate.
- Read-only is instructed on Claude Code (the tool list omits `Edit`, `Write`,
  `NotebookEdit`, and nested delegation) and partly enforced by `permissions` on
  OpenCode (`edit`, `subagent`, and `question` denied, no shell rule). Shell access
  can still mutate state. The fingerprint recomputation catches any
  change to tracked or named files, not a change to an ignored or
  outside-repository file that was never named.
- Whether PreToolUse hooks such as the path guard fire for subagent tool calls was
  not verified live; hook input carries an `agent_id` for subagent calls
  (ADR-001), so the path guard and deny rules are expected to apply.
- Existing installs keep working: the installer retires the removed CLIs and adds
  `~/.claude/agents/b-reviewer.md`. The retired OpenCode install really shipped an agent
  named `b-reviewer`, and the migration fixtures that modeled it now use a
  different retired name, so a real legacy `b-reviewer` migration is untested
  (a recorded follow-up).
- Effort (refined 2026-11-04): the reviewer first shipped at `xhigh` and was
  lowered to `high`, together with `b-planner`, on public benchmark and
  documentation evidence (Anthropic reserves `xhigh` for measured gains; a vendor
  code-review benchmark and Artificial Analysis favor `high` on quality per cost;
  the same benchmark found `xhigh` caught the most hard bugs at lower precision,
  which matters for a gate that exists to catch blockers), without a replay on
  this repository. The OpenCode Sol `#high` pin (since removed) was never evaluated
  on this repository's reviews. Revisit with measured wall-clock, tokens, rounds per change,
  and real versus disputed blockers; return to `xhigh` if `high` misses blockers.
  2026-11-17 research note: an independent code-review benchmark (IronBee,
  50 PRs, Opus 5.5 at `low`, default, and `xhigh`; no `high`, no Fable 5.2)
  found `low` the most precise (46.3% against 33.3% at `xhigh`) and the best
  F2, so a precision-first gate may do better below `high`. That one benchmark
  did not reproduce the vendor review benchmark cited above, which that
  research could not locate; neither was replayed here. `b-reviewer` stays at
  `high` until a replay of `low`, `medium`, and `high` on real diffs.
- Revisit if review quality proves worse than the Codex gate, or if a cheap
  cross-vendor reviewer becomes available without a second subscription.

Evidence: [`skills/registry.yaml`](../../skills/registry.yaml),
[`skills/b-review/prompt.md`](../../skills/b-review/prompt.md),
[`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py),
[`tooling/validate/behavior.py`](../../tooling/validate/behavior.py),
[`claude/bin/b-candidate-snapshot.mjs`](../../claude/bin/b-candidate-snapshot.mjs),
[`tooling/install/claude_install.py`](../../tooling/install/claude_install.py),
[`tests/install/claude-install-probe.sh`](../../tests/install/claude-install-probe.sh), and
[`REFERENCE.md`](../../REFERENCE.md).
