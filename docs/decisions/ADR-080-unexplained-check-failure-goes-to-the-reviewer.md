# ADR-080: A check failure with nothing to fix goes to the reviewer

- Status: Accepted
- Date: 2026-12-31
- Supersedes: in part [ADR-073](ADR-073-review-beside-last-check.md): a report no longer lapses
  with every failed check

## Context

A check that runs beside the review can fail for a reason outside the change, such as a test that
depends on timing. ADR-073 gave that report no verdict and asked for a fix and a new review,
although there was nothing to fix. The helper already accepts a later pass on the same
fingerprint; only the prompt forbade keeping the report.

## Decision

When the report is ready, the check failed, nothing needs an edit, and the fingerprint is
unchanged, the whole check runs once more beside the same reviewer, resumed. The reviewer judges
the failure from its raw output, without the main session's reading of the cause. After a pass,
the last report's verdict is recorded. A second failure is an ordinary failed check. A first
review that starts after the check already failed gets that output too.

## Consequences

- A verdict still needs every plan check passed in full on the reviewed candidate.
- The main session never decides that a failure is unrelated.
- The failed run stays in the run history and counts as one verify attempt.
- A test the reviewer clears becomes a follow-up; it stays unstable until someone fixes it.
- Where a resume is unavailable or needs permission, a fresh reviewer runs a full review, told
  only the first report's last finding id, so ids stay unique.
- Revisit if such reruns often fail again.

## Rejected

- Keeping the report unasked when the failure looks unrelated: no cheap objective test settles
  that, so the implementer would clear its own change.
- Running the failing test on the baseline: a rare failure can need many runs.
- A helper gate: it cannot see whether a reviewer was resumed or what it read.
- Accepting a narrow rerun: it does not cover the other tests.

Evidence: [`skills/b-flow/prompt.md`](../../skills/b-flow/prompt.md),
[`skills/b-review/prompt.md`](../../skills/b-review/prompt.md), and
[`tests/state/cases/checks.sh`](../../tests/state/cases/checks.sh).
