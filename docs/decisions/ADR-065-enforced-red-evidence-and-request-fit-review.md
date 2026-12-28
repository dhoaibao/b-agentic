# ADR-065: Enforced red evidence and a request-fit review

- Status: Accepted
- Date: 2026-12-18
- Supersedes: none. Refines [ADR-009](ADR-009-b-flow-automatic-run.md) (what QA needs),
  [ADR-010](ADR-010-run-artifact-cli.md) (the spec criterion and the review packet),
  [ADR-012](ADR-012-run-first-entry.md) (the quick limits),
  [ADR-014](ADR-014-checked-plan-steps.md) (what is recorded in `implement`), and
  [ADR-048](ADR-048-b-flow-program-mode.md) (what a chain approval refuses).

## Context

A run could end with `READY FOR PR` and `QA PASS` and still not hold a good change, for two reasons:

- The review packet carried the acceptance criteria but not the request they were written from. When the plan misread
  the request, the reviewer graded the candidate against the same misreading.
- QA accepted any passing command as automated evidence. A suite that was already green before the change passes
  without testing the change at all.

## Decision

1. The `b-run handoff review` packet prints the spec's `request` and `answers`, and `spec.request` holds the user's
   words verbatim. `b-review` judges whether the criteria and the candidate solve that request. A part the criteria miss
   or contradict is a follow-up starting `Request gap:`, and the main session asks the user before acting on the
   verdict. It is never a blocker: a fix round cannot change approved acceptance.
2. An automated criterion carries `red`: `required` when it changes observable behavior, else `unchanged`, `docs`,
   `prompt`, `config`, or `refactor`. `b-run lint` and `write` require the field on new specs, and only when the
   installed schema has it.
3. `b-state record red AC-n --cmd C --exit N` keeps a failing run of that criterion's command. It is accepted only in
   `implement`, with exit 1-123, on the tree the last recorded step left, and while a plan step is owed. The record
   outlives later edits, fix rounds, and a new approval, and counts while the criterion's command is unchanged.
4. `record ac AC-n pass` is refused for a `red: required` criterion without such a record. `gap` and a user-waived row
   still record.
5. An automated criterion may carry `covered_by`: the broader command that runs its test. The plan checks then list it
   in place of `command`, the QA row names it, and `record red` still takes `command`. It is a claim the user approves,
   not one the helper verifies, so approval refuses it in a quick run and in a later program run, where no user reads it.

## Consequences

- A behavior change needs its test written and run before the code that makes it pass, or a waiver from the user.
- Specs and states made before this change validate and finish as before. The reverse does not hold: an older
  `b-state` refuses a `state.json` whose history holds a `record red` entry, so a run that recorded one cannot continue
  after a downgrade.
- Not enforced: the exit code is self-reported, as for `record check`; a test can fail for the wrong reason, such as a
  syntax error or a missing fixture; a criterion can carry an exemption it does not deserve (the approval round shows
  it, and QA treats a wrong one as a gap by instruction only); `ci` criteria carry no red evidence; and an install that
  keeps an older `artifacts.yaml` is asked for nothing. The `Request gap:` question is prompt guidance.
- The review packet grows by the request and at most 20 answers.
- A wrong `covered_by` claim gives a QA pass for a test that never ran on the candidate; the approval round is the only
  safeguard. A run that recorded one cannot continue after a downgrade, and an install that keeps an older
  `artifacts.yaml` refuses the field.

Rejected:

- Prompt guidance alone for red evidence: nothing would hold the failing exit code.
- The helper running the criterion's command itself: it would make `b-state` a command runner outside the runtime's
  permission checks, which auto-allow `b-state record`.
- Running the test in a base worktree at QA: it writes `.git`, dependencies are often absent there, and a test that
  imports a new symbol fails for the wrong reason.
- The broader command as `command`: the failing run would need the whole suite.
- `record red` accepting the broader command: its failure does not show that this criterion's test failed.
- A coverage map in the plan: the claim belongs beside the criterion the user approves.
- A new blocker class for a request gap: it would still end in a question to the user, and a `NEEDS FIXES` verdict would
  spend fix rounds on something a fix cannot change.

Evidence: [`tests/state/cases/steps.sh`](../../tests/state/cases/steps.sh) and
[`tests/artifacts/artifact-probe.sh`](../../tests/artifacts/artifact-probe.sh). Whether either rule reduces bad changes
that pass review and QA is unproven.
