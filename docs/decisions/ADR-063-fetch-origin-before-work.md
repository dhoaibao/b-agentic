# ADR-063: Fetch origin before a run or an edit task

- Status: Accepted
- Date: 2026-12-16
- Supersedes: none. Refines [ADR-001](ADR-001-b-agentic-design-record.md) (kernel rule 3, branch freshness).

## Context

Kernel rule 3 compared `HEAD` with the cached `origin/<branch>` ref. A cached ref only moves on a fetch or push, so a
branch that had moved on the remote looked current, and an agent could start a run or edit outdated code.

The rule originally included a fetch and a validator check for it (commit b72b4d94). Both were dropped in fdae54f8
without a recorded decision.

## Decision

Before the main session starts a run or an edit task on a branch, it runs `git fetch origin <branch>` once and compares
`HEAD` with `origin/<branch>`:

- Behind or diverged: report the counts, stop, and tell the user to pull. The agent never pulls.
- Equal or ahead only: continue.
- No `origin`, no remote branch of that name, or a detached HEAD: say so and continue.
- Any other fetch failure (network, auth, timeout): report it and ask.

Read-only questions, a standalone `b-commit`, `/b-flow resume`, and individual edits after the start need no fetch. A
child such as `b-worker` never fetches. `b-flow` applies the rule before `b-state init`, so later runs of a program
inherit it.

## Consequences

- Each run or edit task costs one network round trip, and offline work needs an answer from the user.
- A branch can still become outdated after the fetch.
- `b-pr` keeps its comparison with the cached ref; a push that is not a fast-forward already fails.
- Rejected: a hook that enforces the fetch (network access in a hook, on three runtimes), and fetching all of `origin`
  (more than the current branch needs).
- An existing install changes only after `./install.sh` is run again.

Evidence: [`references/kernel.template.md`](../../references/kernel.template.md) and `BRANCH_FRESHNESS_REGRESSION` in
[`tooling/validate/behavior.py`](../../tooling/validate/behavior.py).
