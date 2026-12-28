# ADR-072: A quick run may be reviewed; only high-risk triggers need a full run

- Status: Accepted
- Date: 2026-12-28
- Supersedes: in part [ADR-012](ADR-012-run-first-entry.md) (a review trigger blocks every quick run).

## Context

A review trigger did two jobs: it required the independent review and it forbade a quick run. A change of six model names
was therefore sent to a planner and an approval round although nothing in it was open.

## Decision

On a quick run the trigger is `CLASS[,CLASS][: note]`, and the state helper acts on the class:

| Needs a full run                             | Stays quick, reviewed by `b-reviewer`                        |
| -------------------------------------------- | ------------------------------------------------------------ |
| `security`, `data`, `policy`, or `installer` | `user-request`, `config`, `subsystem`, `risk`, or `contract` |

Unknown or free text is refused; on an older run it counts as high risk. A class that the review verdict adds counts too.
Full runs keep free text. The quick review packet says that nobody approved the criteria or plan.

## Consequences

- A trigger still stays owed: no low-risk exception, and the run cannot be approved as quick again.
- The session picks the class. A permission change labelled `config` skips the approval round; the reviewer and the rule
  that a quick run never commits limit this but do not prevent it.
- Few full runs change size: most exceed the quick limits. Revisit the limits after reviewed quick runs have been
  compared by their blockers.

## Rejected

- Narrower kernel triggers: they would also remove reviews from full runs.
- A full run without `b-planner` for small work: the approval round would remain.
- Risk paths listed in the helper: not generic (ADR-012).
- Prompt-only enforcement: nothing would stop a high-risk quick run.

Evidence: [`claude/bin/b-state-core.mjs`](../../claude/bin/b-state-core.mjs) and
[`tests/state/cases/quick.sh`](../../tests/state/cases/quick.sh).
