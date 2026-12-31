# ADR-073: A b-flow review may run beside the last plan check

- Status: Accepted
- Date: 2026-12-27
- Supersedes: none (refines the order of checks and review in
  [ADR-009](ADR-009-b-flow-automatic-run.md) and
  [ADR-013](ADR-013-concurrent-plan-checks.md))

- Note: [ADR-074](ADR-074-needs-fixes-without-the-stopped-check.md) lets a `NEEDS FIXES` be
  recorded with the check stopped, and lets quick runs start early too.
- Note: [ADR-080](ADR-080-unexplained-check-failure-goes-to-the-reviewer.md) keeps the report
  when the check fails and there is nothing to fix.

## Context

A `b-flow` run started the review only after every plan check had passed, so a review round cost
the slowest check plus the review. The history of 31 reviewed local runs (61 rounds) showed that
running the two together would save a median 143 s per round, about 4.5 minutes per reviewed run.
This is an upper bound: it includes model turnaround. 3 of 81 recorded full-suite results had
failed.

## Decision

In a full run with a review trigger and exactly one plan check without a passing result, that check
and the reviewer start together, by default. Nothing is recorded until both return. The helper's
gates are unchanged: `record check --from` with the fingerprint frozen for the review, then
`advance review`, the report, and the verdict. The review packet rendered in `verify` names the
pending check, and `b-review` accepts that one check as pending, only there.

## Consequences

- A verdict still counts only after every plan check passed on the reviewed candidate.
- When the check fails or the candidate moved, the run stays in `verify`: that report is not kept
  in the run folder, gets no verdict, and does not count toward the three `NEEDS FIXES`. The three
  failed verify attempts bound the loop.
- An edit before the round is recorded discards both results, so the prompt forbids one.
- The check must write nothing that changes the fingerprint, and ignored artifacts the candidate
  includes must already be recorded, so a plan with one check and such artifacts does not start
  early.
- Blockers fixed from a discarded report are kept as follow-ups, so their invariant and sweep
  reach the next review.
- Pi issues both calls in one message. Whether it runs them at the same time was not tried; if it
  does not, only the saving is lost.
- Revisit if reports lost to failed checks become frequent.

## Rejected

- A plan field that the helper enforces: moves four gates to keep the report of a rare failed round.
- A field the user approves per run: the partner is a read-only reviewer, so there is little to
  approve.
- A copy of the tree in a temporary folder: during a review nothing may be edited anyway.

Evidence: [`skills/b-flow/prompt.md`](../../skills/b-flow/prompt.md),
[`skills/b-review/prompt.md`](../../skills/b-review/prompt.md),
[`claude/bin/b_run_lib.py`](../../claude/bin/b_run_lib.py), and
[`tests/state/cases/checks.sh`](../../tests/state/cases/checks.sh).
