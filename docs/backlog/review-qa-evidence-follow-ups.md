# Review and QA evidence follow-ups

## Problem

[ADR-065](../decisions/ADR-065-enforced-red-evidence-and-request-fit-review.md) left some gaps
in how a run proves its behavior change and gets an independent review.

## Why deferred

They are worth closing only if use shows that they matter.

## What is known

- The main session, which wrote the code, classifies the candidate as low-risk itself, and QA
  reconfirms in the same session.
- Only the prompts make the main session ask about a `Request gap:` follow-up before
  `advance qa`.
- Having `b-state` run a criterion's command itself was rejected in ADR-065.

## Open questions

- Should a change to the behavior of code that runs always get an independent review? The cost
  is a review round on many more runs.
- Should `ci` criteria carry red evidence, and where would the failing run come from?
- Does a misused `red` exemption need more than the approval round and QA judgment, for example
  a check against the changed paths?
- Does a `Request gap:` follow-up need a helper gate?
