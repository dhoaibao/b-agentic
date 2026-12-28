# Run-stats phase 2 and follow-ups

## Problem

The run-stats extension ([ADR-035](../decisions/ADR-035-local-run-stats.md) to
[ADR-038](../decisions/ADR-038-required-blocker-analytics.md)) has three unbuilt parts, a
sweep rule whose effect is unproven, and open follow-ups.

## Why deferred

- **Part A:** advice of 2026-11-27, not a user decision: wait on `mechanism`, and take
  `caused_by` first if fix-caused blockers must be measured.
- **Part B:** storage and the effect of `prune` are not designed.
- **Part C:** pick it up if a run takes long and the cause is unclear.
- The follow-ups were deferred as limits or rare cases.

## What is known

### Part A: failure mechanism and fix-caused blockers

The user approved this design on 2026-11-26 for a run that was never merged. Start a new run.

- Follow-up items gain `mechanism`, on blockers only: `check-bypass`, `unhandled-case`,
  `lifetime`, `state-race`, `wrong-logic`, `docs-mismatch`, `test-gap`, or `other` (no free-text
  note). It is separate from `blocker_class`.
- They gain an optional `caused_by`, on blockers only: the `R` or `Q` id of another blocker the run
  had already recorded, whose fix caused this one. It is set only on the first write and never
  added, changed, or dropped later.
- A new blocker must carry `mechanism`. Recorded blockers are exempt, may gain it once, and are
  never backfilled. An older kept `artifacts.yaml` without the field keeps the old rules.
- `followups.md` shows both lines only when present, so older runs render byte for byte.
- A stats line gains `blockers.by_mechanism` and `blockers.caused_by_fix` when the loaded
  `run_stats` block declares them; the line version stays 1. `stats --summary` gains matching
  counts and missing keys, and `stats --evidence` gains both keys per blocker. No line is skipped
  for the new fields, and each output stays within its size limit.
- Prompt changes are limited to what a fix or review must record.

Review of that unmerged code found points to test again:

- Validate recorded follow-ups before using them as the earlier version.
- Do not check `caused_by` only when the schema also has `mechanism`.
- Prompts and `next` hints must follow the loaded schema, which can be older.
- Two more `null` keys can push a near-limit blocker over the per-blocker byte cap of
  `stats --evidence`, so a printable old blocker stops printing.
- Recording and summary must both use the count keys the loaded schema declares.

With it, add the ways checked to the sweep rule text in
[`references/artifacts.yaml`](../../references/artifacts.yaml), which still describes the older
sweep line.

### Part B: run grouping with planned items

Decided by the user on 2026-11-26: keep a list of planned items per group, and `init` a run only
when its item starts. Child runs created up front would mean several unfinished runs in one
worktree, a stale baseline and kit version, and inflated clarify time.

Proposed, not decided: list the remaining items at `done` and in the session reminder (never an
automatic run); a dropped item needs a reason and the user's approval; stats count real runs only.
It does not help find recurring defects.

### Part C: agent time and waiting time

Added by the user; the design is proposed, not decided. Today a phase duration includes waiting,
and blocked time appears only in the run total. The time stop of
[ADR-039](../decisions/ADR-039-run-time-budget-stop.md) is not this feature.

- Four classes per phase: agent working, waiting on background work, waiting on the human,
  unknown. Agent or background activity wins over human wait.
- Capture from runtime hooks or events into a separate timing file, not `state.json`: wall-clock
  time with no double counting, plus a coverage figure.

### Judging the sweep rule

Commit `efc5a3aa` added the rule: for every fixed blocker, name the violated invariant, check the
ways it can be broken, and have a re-review look for a missing way.

Baseline: a manual reading on 2026-11-27 of 75 blockers in finished runs of five repositories, 45
read on 2026-11-26 and 30 newer.

- Of the 30 newer blockers, 29 came from this repository, and 17 appeared in review round 2 or
  later.
- Of 11 runs (from two repositories) with blockers in two or more rounds, in 10 a later blocker
  broke the same invariant by another route although the earlier fix recorded a sweep. This is one
  reader's judgement.
- The 30 by mechanism, also by judgement: `unhandled-case` 11, `check-bypass` 9, `wrong-logic` 4,
  `state-race` 2, `docs-mismatch` 2, `test-gap` 1, `other` 1, `lifetime` 0. The line between the
  first two is unclear, so recorded labels may not be consistent.
- Of the 27 that carried an escape stage (model-reported): plan 11, implement 10, spec 5, verify 1.
- A re-review concentrates on the fix, so some recurrence is expected, and most cases were guard,
  permission, or process code.
- The store holds finished runs only, so its numbers carry survivorship bias; keeping abandoned
  runs needs its own ADR.

To judge it, read runs on a kit at or after `efc5a3aa` (`b-run stats --summary --section kit`).
Proposed, not decided: wait for at least 5 runs with blockers in two or more rounds, then compare
the share of blockers in round 2 or later and, by reading them, the recurrence. That shows a
direction at most. `stats --evidence` sends blocker text to the agent's model provider, so ask the
user before reading another repository's (`--repo`).

Not approved: have `b-plan` list failure states for guard-like code, only after the sweep rule has
been judged. Raise the 300-character limit of a `sweep` line only if real runs do not fit.

### Use in `b-agentic-audit`

Not now: the finding above came from reading blocker text, not from the counts, and an audit would
read other repositories' text each time. Proposed test first: the data shows an actionable
improvement that single runs hide, in at least two repositories. If added, report it as a signal,
never as a finding or a verdict input.

### Open follow-ups

Not re-verified unless the item gives a date, so confirm each in the code before fixing it.

Kit version ([ADR-036](../decisions/ADR-036-run-stats-kit-version.md)):

- The installers take no lock (still so on 2026-12-26).
- The first version sample is taken after module import and the registry read; the docs overstate
  how early it is.
- The version is also sampled on uninstall, where git filters can run.
- `tooling/validate/kit_paths.py` has no exemption for a match that only a retired path uses. One
  path was retired since (`claude/bin/b-lim`) without trouble. Inferred: the exemption matters
  only when one runtime retires a file that another still installs.

Store and run key ([ADR-035](../decisions/ADR-035-local-run-stats.md)):

- A line stored under the older repository-based key, followed by a change of root commits, can be
  written again.
- Runs with the same id and the same init millisecond, or with no history, share a key, also across
  repositories. The same-id case is untested.
- After a helper downgrade rows can repeat, and a root change followed by `prune` can lower this
  repository's line count.

Summary and evidence:

- The shared store reader keeps the first store's lines while it parses the second.
- Offset paging of `--evidence` can skip blockers if a run folder is removed between pages.
- A forged scope pattern may stall validation, and with it every evidence page. Read from code, not
  reproduced.

Repository registry ([ADR-037](../decisions/ADR-037-run-stats-repo-registry.md)):

- `repo_root` still runs git without the hardening (still so on 2026-12-26).
- Under `--repo`, same-named runs with missing or malformed start data merge. This needs
  hand-damaged state, and the reference text on damaged start times says more than the code does.
- A stall in the git search or in spawning git is not bounded.
- `claude/configs/README.md` does not mention `--repo` (still so on 2026-12-26).

Workflow friction seen in run state:

- **Test-only scope blocks.** From 2026-11-27 to 2026-12-07 (about 73 finished runs, 4
  repositories), six blocks in five runs needed one path outside the approved scope: two tests of a
  changed file, two tests that already failed before the change, and two source files. Among 33
  finished runs dated 2026-12-08 or later there were at least two more test-only blocks, both on
  kits that held the `b-plan` scope guidance (`0ba8a4b6`).
  - Chosen on 2026-12-11: `lint spec` and `write spec` warn about a test beside a literal scope file
    that the scope leaves out (`af5a2f7b`). The warning misses `__tests__` folders, separate test
    trees, glob scope entries, and tests of unchanged files. That it would have caught those two
    blocks is inferred from their block reasons.
  - Still deferred: a test-only in-run scope amendment (a literal path matching a fixed test-pattern
    list, with the user's recorded answer, kept in state beside the spec scope, a few per run). It
    adds a second source for an approval boundary and needs an ADR. Revisit if such blocks still
    come about twice per 70 runs.
  - On 2026-12-28 this repository's 51 local run folders held two such blocks, both in one run on
    a kit with the warning, and neither test sat beside its source file, a case the warning misses.
    That rate meets the revisit condition on a small sample.
  - To judge the warning, compare such blocks in runs on a kit at or after `af5a2f7b` with the two
    in 33. That needs the block reasons; ask the user before reading another repository's.
- **Carried-over follow-ups.** `record review` refuses a re-review's `READY WITH FOLLOW-UPS` when the
  round has no new finding, though an earlier deferred one is still open. It happened on 2026-11-27
  and 2026-12-07; both times a labelled carry-over entry was written. Still so on 2026-12-26.

## Open questions

- Part B: where is the group list stored, and what does `prune` do to it?
- Part C: do Claude Code and Pi expose the needed events, permission waits included? Not checked.
- When does the sample count as enough to judge the sweep rule?
