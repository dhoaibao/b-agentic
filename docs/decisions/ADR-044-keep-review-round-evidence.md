# ADR-044: A run keeps the evidence of each review round

- Status: Accepted
- Date: 2026-11-29
- Supersedes: [ADR-009](ADR-009-b-flow-automatic-run.md) and
  [ADR-010](ADR-010-run-artifact-cli.md) in part (that a run holds no file contents:
  the kept reviewer reports may quote code, and review snapshots are git trees); refines
  [ADR-024](ADR-024-prune-old-runs.md) (prune also removes review refs)

## Context

To ask why a run needed many review rounds, an audit on 2026-11-29 had only the verdict
and the findings the main session had classified. It could not see whether a finding
had been dropped, demoted, or promoted without the reviewer's own log, could not tell
whether a later blocker sat in code an earlier fix had added, because no reviewed
candidate was kept, and found review rounds that no record counted: an edit during a
review voids the evidence without a verdict. Model-written labels such as the escaped
stage were the only other source.

## Decision

This captures evidence only. No command reads or analyses it, and the review rules,
round count, and caps do not change.

- **Reports.** `b-run write review` keeps one reviewer report from stdin, byte for byte,
  as a numbered review file (review-N.md) in the run folder, in phase `review` before the verdict. It takes at
  most 256 KiB of UTF-8 with no control character other than tab and newline, and at
  most 50 reports a run. `artifacts.json` records each one's round, candidate
  fingerprint, last-line kind, hash, and size; `validate` refuses an edited or
  unrecorded report. The report is never copied into a packet, a hint, or a summary.
- **Required.** `record review --verdict` is refused without a report for the round and
  the current candidate; a low-risk exception needs none. The main session is the party
  whose filtering the report shows, so it cannot skip it. That the text was passed on
  verbatim is an instruction, which no helper can check.
- **Snapshots.** A verdict keeps the candidate's tree, with its included ignored paths,
  in the state and points `refs/b-agentic/reviews/<worktree>/<run>-<key>/r<round>` at
  it. A changed likely-secret path refuses the tree, as for the commit plan. The tree or
  ref failing refuses the verdict before the state is written. A ref keeps the objects
  from `git gc`; an unreferenced tree could be pruned before anyone read it.
  `refs/worktree/` was rejected: gc run from another worktree drops those objects.
- **Hooks.** The ref is written and deleted with the repository's git hooks off, so a
  hook cannot publish candidate code or veto a verdict.
- **Voids.** `check` counts each void that takes a run from `review` back to `verify`,
  with or without a verdict, and its history entry names the round and the voided
  candidate.
- **Cleanup.** `prune --apply` deletes the refs of the runs it removes, and this
  worktree's refs whose run folder is gone. Refs of other runs and other worktrees stay;
  `runs` and `prune` report their counts.

## Consequences

- Two rounds can be compared with `git diff` on their refs or recorded trees.
- b-agentic now writes into a repository's refs. `git push --mirror`, an explicit
  `refs/*` refspec, and `git clone --mirror` carry these refs, including candidate
  states never committed; an ordinary branch push, fetch, and clone do not.
- Objects a ref holds, large ones included, stay until the run is pruned. Refs of a
  removed worktree or a moved checkout are only reported: delete them by hand with
  `git for-each-ref refs/b-agentic` and `git update-ref -d`. Uninstall does not touch
  repository refs.
- An older `b-run` reports a kept report as an unknown file, so a run that has one is
  blocked after a downgrade, and an older `prune` leaves its refs behind. A run already
  in review at upgrade time needs its report before the verdict, which can mean
  running the reviewer again.

Evidence: [`claude/bin/b_run_lib.py`](../../claude/bin/b_run_lib.py),
[`claude/bin/b-state-record.mjs`](../../claude/bin/b-state-record.mjs),
[`claude/bin/b-state-git.mjs`](../../claude/bin/b-state-git.mjs),
[`skills/b-flow/prompt.md`](../../skills/b-flow/prompt.md), and
[`tests/state/cases/artifacts.sh`](../../tests/state/cases/artifacts.sh).
