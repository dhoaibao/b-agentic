# Review and QA evidence follow-ups

Status: draft

## Goal

Close what [ADR-065](../decisions/ADR-065-enforced-red-evidence-and-request-fit-review.md)
left open, if use shows that it matters.

## Requirements

Undecided. Open questions:

- Whether a change to the behavior of code that runs should always get an
  independent review. Today the main session, which wrote the code, classifies
  the candidate as low-risk itself and QA reconfirms in the same session. The
  cost is a review round on many more runs.
- Whether `ci` criteria should carry red evidence, and where its failing run
  would come from.
- Whether a misused `red` exemption needs more than the approval round and QA
  judgment, for example a check against the changed paths.
- Whether a `Request gap:` follow-up needs a helper gate. Today only the prompts
  make the main session ask before `advance qa`.

## Acceptance criteria

- AC-1: To be written once one of the questions above is decided.

## Out of scope

- Having `b-state` run a criterion's command itself (rejected in ADR-065).
