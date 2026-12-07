# ADR-048: One approval covers a program of runs

- Status: Accepted
- Date: 2026-12-02
- Supersedes: none; refines [ADR-009](ADR-009-b-flow-automatic-run.md) (one approval
  per run), [ADR-022](ADR-022-discussion-first-entry.md) (the split of oversized
  requests), and [ADR-039](ADR-039-run-time-budget-stop.md) (what the agent does at a
  time stop; since 2026-12-07 nothing beyond it)

## Context

A split request becomes several runs, and each one asks its own clarify questions and
needs its own approval round. The user sometimes accepts the risk of deciding blind: one
approval for the whole set, the recommended option for every later question, and a
record of what was chosen. Prose in a prompt could not carry that across sessions: after
a `/clear`, a repository file saying "approved" would have to be believed, and
[ADR-009](ADR-009-b-flow-automatic-run.md) lets no run file or document grant approval.

## Decision

- **Opt-in.** Program mode starts only from the user: the split question offers the
  scaffold run now with the later runs automatic, and `/b-flow auto <goal>` asks for it
  directly. Run 1 is clarified and approved as any full run. Its spec carries a
  `program` field: an `id`, the later run slugs (at most 10), and a `scope_paths`
  envelope. That approval is the only program approval.
- **Commit and branch.** A program needs full runs with commit consent. Every run commits
  on the branch target run 1 was approved with; later runs use `current` on that branch.
  Push and PR stay excluded.
- **Automatic choices.** From run 2 on, the main session answers each clarify and
  worker-step question with the one option the source marks as recommended. A question
  with no single recommendation is a stop.
- **Chain approval.** A later run is approved with
  `b-state approve --program-from <previous run>`. The helper requires the previous run
  to be `done`, with commits, its approved spec and plan unchanged, and a program field;
  the new run to be its next slug and to carry the rest of its list; the same id and
  envelope; commit `yes` on `current`; the branch the previous run was approved for,
  with its last commit in `HEAD`; every scope path equal to an envelope entry or under
  an envelope `dir/**`; and the program document in scope. `state.json` records
  `spec.approved_by` as `program:<previous run>`, and `user` for an ordinary approval.
- **Record.** Each automatic choice goes into the run spec's `answers` as
  `auto: <chosen> (recommended by <source>); rejected: <others>`, and into the
  `Decisions` table of `docs/specs/<id>.md` (Run, Phase, Question, Chosen, Alternatives,
  Basis), which the run commits. The document keeps `Status: draft` until the last run
  marks it `implemented`, so the spec-context hook never injects it. Only the main
  session writes it, and it grants no approval.
- **Hard stops.** The program stops and asks on: a protected or secret path; a
  destructive, external, or permission-prompted action, a push, or a PR; a path outside
  the run scope or the envelope; a run not in the list, or a later run that needs a
  split; a change to an approved criterion or to an earlier run's behavior; any helper
  block or refusal, `--program-from` included; a question with no single recommended
  option; a dirty tree, or `HEAD` behind or diverged from its remote; an unfinished run
  at start; and any time stop, the first one included.
- **Time stop.** A program run asks the user at every time stop, as any run does. Until
  the 2026-12-07 refinement of ADR-039 (a 90-minute window instead of 45) the first one
  was continued with `unblock continue` and logged; with the longer window that would
  leave a program run unasked for 180 minutes. A decision made after the run's last tree
  edit is written to the document by the next edit, since editing then would void the
  evidence.

The user's answers behind this decision: automatic choices only from run 2; the branch
chosen for run 1 for the whole program; the envelope enforced by the helper; one
automatic continue per run at the time stop (withdrawn on 2026-12-07); and both the run spec and the program
document as the record.

## Consequences

- Later runs' acceptance criteria are written by the planner and approved with nobody
  reading them, so QA verifies against unread criteria.
- A read-only child's recommendation becomes a decision. The envelope, the
  single-recommendation rule, the hard stops, and the committed record limit this and do
  not remove it.
- The helper cannot prove that run 1's approval came from the user, as before. It also
  does not stop two runs from being approved from the same previous run; the prompt
  starts one.
- The chain reads the previous run folder, so pruning it mid-program stops the program.
- An install that keeps an older edited `artifacts.yaml` refuses the `program` field.
- Rejected: a prompt-only mode (a repository file or run file would become the
  authority); a program store with its own artifact kinds (much more machinery for at
  most 10 runs); a hook or setting that answers `AskUserQuestion` (global, unrecorded,
  and without a stop boundary); one oversized run instead of a split (against
  [ADR-022](ADR-022-discussion-first-entry.md)); a configurable time budget (against
  [ADR-039](ADR-039-run-time-budget-stop.md): the agent could lift its own stop).

Evidence: [`claude/bin/b-state-commands.mjs`](../../claude/bin/b-state-commands.mjs),
[`claude/bin/b-state-next.mjs`](../../claude/bin/b-state-next.mjs),
[`skills/b-flow/prompt.md`](../../skills/b-flow/prompt.md),
[`tests/state/cases/program.sh`](../../tests/state/cases/program.sh).
