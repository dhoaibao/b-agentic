# Agent friction follow-ups

## Problem

An evaluation on 2026-12-28 of whether the kit helps or blocks the agent left limits open. Its
main gain was the independent review; its costs were repeated rounds and bookkeeping.

## Why deferred

The cheap fixes shipped first. The rest need a user decision, more evidence, or are minor.

## What is known

### Shell edits pass the verify gate as checks

- Kernel rule 6 forbids file I/O through shell scripts, yet at least 109 main-session shell calls
  in this repository's transcripts wrote repository files through a Python heredoc (counted by
  pattern match, so approximate).
- [`b-verify-gate.mjs`](../../claude/hooks/b-verify-gate.mjs) marks the tree dirty only for
  `Edit`, `Write`, and `NotebookEdit`; any other non-inspection shell call counts as a check. A
  script edit therefore never arms the reminder and clears an earlier real edit.
- Inside a `b-flow` run the step gate and fingerprint still see such edits.

### Worker steps are unused

- No finished run in the local stats used a worker step, though the profile gate, prompt text,
  and tests are maintained ([ADR-015](../decisions/ADR-015-step-writer-worker.md),
  [ADR-031](../decisions/ADR-031-pi-worker-steps.md)).
  [ADR-042](../decisions/ADR-042-remove-parallel-worker-steps.md) removed parallel steps for the
  same reason and kept single ones.

### A commit run cannot be approved again

- After `unblock clarify`, `b-state approve --commit yes` refuses a changed tree, even when every
  change is the run's own. Seen once, on 2026-12-28: the run was approved with `commit: no` and
  committed afterwards on request.

### Minor

- `b-run` names every unknown field of a draft, so its refusal line has no bound for a draft with
  very many.
- The artifact probe does not pin the order of combined problems or the over-long list cap.
- `b-state record ac` repeats the result `qa.md` already holds.
- Agents often rerun commands through `rtk bypass` or `rtk proxy`, so the net saving of the
  compression is unmeasured ([measure-token-cost](../runbooks/measure-token-cost.md)).

### Not answered by the evidence

- Whether an agent does better with the kit than without it: no baseline exists. The
  [review eval](../runbooks/review-eval.md) measures only the reviewer.
- Whether `b-planner` repays its cost: two plans for small changes on 2026-12-28 used about
  160,000 and 220,000 tokens each.

## Open questions

- Allow script edits and have the verify gate count them, or keep the rule and record the gap?
- Remove worker steps? That needs a decision record replacing ADR-015 and ADR-031.
- Should a small, clear change skip `b-planner`?
