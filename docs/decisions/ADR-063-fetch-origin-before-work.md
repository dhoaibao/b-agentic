# ADR-063: Fetch origin before a run or an edit task

- Status: Accepted
- Date: 2026-12-16
- Supersedes: none. Refines [ADR-001](ADR-001-b-agentic-design-record.md) (kernel rule 3, branch freshness).
- Note: [ADR-068](ADR-068-opencode-runtime-removed.md) removed the OpenCode runtime; "three runtimes" below now means Claude Code and Pi.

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

**Audits (refined 2026-12-22).** `b-audit` and `b-agentic-audit` are read-only but judge the whole branch, so the main
session fetches once before either, with no approval question. Their handoffs asked for an "approved" fetch
(`b-agentic-audit` since 765548f4, `b-audit` since 494efe91), with no recorded reason. Behind or diverged blocks both.

- `b-audit` runs on any repository, so it follows the states above: with unpushed commits, no `origin`, no remote branch
  of that name, or a detached HEAD it continues and states the gap, which does not change the verdict. After any other
  fetch failure it continues only when the user chooses to, with `READY WITH FOLLOW-UPS` at best, because the branch may
  be outdated.
- `b-agentic-audit` audits this repository, which has an `origin`, before a release. It proceeds only when the fetch
  succeeds and `HEAD` equals `origin/<branch>`.

## Consequences

- Each run or edit task costs one network round trip, and offline work needs an answer from the user.
- A branch can still become outdated after the fetch.
- `b-pr` keeps its comparison with the cached ref; a push that is not a fast-forward already fails.
- Rejected: a hook that enforces the fetch (network access in a hook, on three runtimes), and fetching all of `origin`
  (more than the current branch needs).
- A `b-audit` report can describe commits that are not on `origin`; it says so.
- An existing install changes only after `./install.sh` is run again.

Evidence: [`references/kernel.template.md`](../../references/kernel.template.md),
[`skills/b-audit/prompt.md`](../../skills/b-audit/prompt.md),
[`skills/b-agentic-audit/prompt.md`](../../skills/b-agentic-audit/prompt.md), and `BRANCH_FRESHNESS_REGRESSION` in
[`tooling/validate/behavior.py`](../../tooling/validate/behavior.py).
