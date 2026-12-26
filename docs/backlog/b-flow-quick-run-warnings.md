# b-flow quick-run spec warnings

## Problem

A quick `b-flow` run can silently drop a warning that its spec leaves a test file out of
scope: the prompt says what to do with such a warning only for a full run.

## Why deferred

Found on 2026-12-11 while fixing the findings of a repository audit, and reported again by
the 2026-12-15 audit. It was read in the prompt and the helper; no quick run that lost a
warning was observed.

## What is known

- `b-run lint spec` and `b-run write spec` list, under `warnings`, each co-located test of a
  literal scope file that `scope_paths` leaves out. They refuse nothing. See
  [`claude/bin/b_run_lib.py`](../../claude/bin/b_run_lib.py).
- The [`b-flow` prompt](../../skills/b-flow/prompt.md) handles a warning in step 4, for a full
  run: add the test to `scope_paths`, or name it in the approval round. A quick run (step 2)
  has no approval round and no stated handling.
- A fix should give one action for each named test and drop no warning without telling the
  user. Which tests the helper warns about, and that a warning refuses no spec, stay as they are.

## Open questions

- Does a quick run add the test to `scope_paths` when that stays within the quick limits,
  become a full run, or only report the warning?
