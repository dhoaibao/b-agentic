# ADR-074: A NEEDS FIXES needs no result from a stopped last check

- Status: Accepted
- Date: 2026-12-29
- Supersedes: in part [ADR-073](ADR-073-review-beside-last-check.md): its unchanged helper gates
  and its full runs only

## Context

A review beside the last plan check still waited for that check when the reviewer returned
`NEEDS FIXES`, although the fix was about to void its result. With a slow suite every such round
cost a whole run of it. The same suite also ran again when a step's `done_when` named it, or
when it had already passed on the unchanged tree.

## Decision

- When the reviewer returns `NEEDS FIXES` while the last check runs, the main session stops its
  own task and records the round with `advance review --stopped-check`. The helper allows this
  only for the one plan check with no result, and then only `NEEDS FIXES`.
- Quick runs with an ordinary review trigger may start the review beside the last check too.
- `done_when` stays narrow, and a check that ran after the last edit is recorded with `--from`
  instead of run again.

## Consequences

- A ready verdict, the low-risk exception, QA, and commit still need every plan check.
- The round counts toward the three `NEEDS FIXES`; failed verify attempts are not reset.
- A failure only the suite finds shows later, and may cost another review round.
- A killed check can leave processes, containers, or files; a new file voids the review.
- Pi returns both calls together, so it saves nothing there.
- The time budget does not stop a run between that `advance` and the verdict.

## Rejected

- Allowing any missing check: cheap checks could be skipped.
- Recording the killed check as failed: it spends a verify attempt on no evidence.
- Running the suite only after a ready verdict: a first-round pass would cost both in turn.
- Input paths per check: docs can be test inputs.

Evidence: [`claude/bin/b-state-commands.mjs`](../../claude/bin/b-state-commands.mjs),
[`claude/bin/b-state-record.mjs`](../../claude/bin/b-state-record.mjs),
[`skills/b-flow/prompt.md`](../../skills/b-flow/prompt.md), and
[`tests/state/cases/checks.sh`](../../tests/state/cases/checks.sh).
