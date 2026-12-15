# b-flow quick-run spec warnings

Status: draft

Deferred on 2026-12-11 while fixing the findings of a repository audit, and reported
again by the 2026-12-15 audit. Not approved for work; the criteria below are proposals.

## Goal

A quick `b-flow` run does not silently drop a warning that its spec leaves a test file
out of scope.

## Requirements

- `b-run lint spec` and `b-run write spec` list, under `warnings`, each co-located test
  of a literal scope file that `scope_paths` leaves out. They refuse nothing. See
  [`claude/bin/b_run_lib.py`](../../claude/bin/b_run_lib.py).
- The [`b-flow` prompt](../../skills/b-flow/prompt.md) says what to do with a warning
  only for a full run (step 4): add the test to `scope_paths`, or name it in the
  approval round.
- A quick run (step 2) has no approval round and no stated handling.
- Basis: reading the prompt and the helper. No quick run that lost a warning was
  observed.
- Open design question: whether a quick run adds the test to `scope_paths` when that
  stays within the quick limits, becomes a full run, or only reports the warning.

## Acceptance criteria

- AC-1: WHEN `write spec` lists `warnings` in a quick run THEN the prompt gives one
  action for each named test, and no warning is dropped without the user being told.

## Out of scope

- Changing which tests the helper warns about.
- Making a warning refuse a spec.
