# ADR-043: The Codex review gate is removed

- Status: Accepted
- Date: 2026-11-29
- Supersedes: [ADR-007](ADR-007-codex-first-review-gate.md);
  [ADR-021](ADR-021-codex-gate-without-repo-approval.md);
  [ADR-001](ADR-001-b-agentic-design-record.md) in part (the Codex review gate);
  [ADR-028](ADR-028-short-helper-wrappers.md) in part (the two Codex wrappers); and
  [ADR-032](ADR-032-equal-runtimes-three-tier-support.md) in part (the Codex gate as a
  Claude Code extra)

## Context

[ADR-007](ADR-007-codex-first-review-gate.md) made OpenAI Codex, through the
`openai/codex-plugin-cc` plugin, the first independent reviewer on Claude Code, with
the read-only `b-reviewer` subagent as the fallback. Pi has only used `b-reviewer`.
On 2026-11-29, after reading the run history, the user chose to remove the Codex gate
and use `b-reviewer` alone. [ADR-003](ADR-003-subagent-review-gate.md) had removed
the same gate once before.

The change is not expected to make reviews converge faster. The three recent runs
reviewed by `b-reviewer` also had long `NEEDS FIXES` chains (6, 8, and 1 rounds);
they ran on Pi with a different model, so they prove nothing either way.

## Decision

- On both runtimes `b-review` delegates to the read-only `b-reviewer` subagent. The
  risk triggers, candidate freeze, blocker classes, round cap, re-review limit, and
  the reviewer's model and effort do not change.
- When `b-reviewer` is unavailable, fails, or returns no verdict, the main session
  reports the gap and asks. It never reviews its own candidate.
- Removed: the `b-codex-review` and `b-codex-guard` wrappers, the review wrapper,
  verdict mapper, and guard hook, the guard-only parts of the snapshot CLI
  (including `--check-protected`), the registry's `primary_gate` field, the
  `plugin.codex-review` capability, and the installer's `codex` prerequisite and
  plugin instructions.
- The `PreToolUse` Bash tripwire goes with the gate. A direct `/codex:*` call is no
  longer checked for likely-secret paths. Kernel rule 5 has no Codex exception, so
  sending code to Codex needs explicit approval like any external transmission.
- `record review` takes only `--gate reviewer --gate-reason R`. `--gate codex` is
  refused without changing state.
- Older data stays readable: a state or artifact naming the `codex` gate, a gate
  reason, or a retired `consent.codex` still validates and renders, and run stats
  keep the `codex` gate key.

On upgrade, the installer retires what it recorded and no longer ships: settings stop naming the
guard before its script is deleted, and unmodified files are removed. An edited file,
or an edited hook entry with its script, is kept with a warning. Restart Claude Code
after reinstalling. A Codex verdict not yet recorded cannot be recorded by the new
helper, so that review round is run again with `b-reviewer`. b-agentic does not
uninstall or edit the Codex CLI, the plugin, or anything under `~/.codex`, and leaves
any old Codex approval file in place.

## Consequences

- Claude Code needs no second subscription, plugin, or login for review, and sends no
  candidate to another provider.
- A reviewer from the same model family as the implementer may share its blind spots.
- Both runtimes now share one review path.

Evidence: [`skills/b-review/prompt.md`](../../skills/b-review/prompt.md),
[`claude/bin/b-state-record.mjs`](../../claude/bin/b-state-record.mjs),
[`tooling/install/claude_install.py`](../../tooling/install/claude_install.py), and
[`tests/install/claude-install-probe.sh`](../../tests/install/claude-install-probe.sh).
