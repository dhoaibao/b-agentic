# ADR-054: A separate skill for peer review of another author's PR

- Status: Accepted
- Date: 2026-12-11
- Supersedes: none

## Context

`b-review` is the pre-PR gate on the user's own changes. It freezes a local tree, needs
fresh passing required checks, has the main session fix blockers, and ends with verdicts
such as `READY FOR PR` that `b-flow` reads. Reviewing someone else's open pull request
fits none of that: the PR is already open, its checks ran in CI, the author fixes it, and
running its code locally can execute hostile code. `gh pr review` and `gh pr comment`
also ran without a permission prompt, while `gh pr merge` was already denied.

## Decision

- Add `b-peer-review` rather than a peer mode in `b-review`, so the gate and the verdict
  lines `b-flow` reads stay unchanged. The name avoids `b-pr-review`, which contains the
  name of `b-pr`, the skill that pushes and opens a PR.
- It runs on the existing `b-reviewer` profile, as `b-auditor` already serves two skills.
- The PR is identified by its head commit id. Invoking the skill authorizes the main
  session one `git fetch --no-tags origin pull/<N>/head`; the reviewer reads that commit
  with `git show`, `git grep`, and `git diff`, never fetches, and never checks the code
  out, builds it, tests it, installs it, or runs it.
- It ends with `Verdict: APPROVE`, `Verdict: REQUEST CHANGES`, `Verdict: COMMENT`, or
  `Review void: <reason>`.
- The user sees the review before anything is posted and then chooses the pull request,
  the ticket, or nowhere. A moved head makes the review stale. The skill never merges.
- `gh pr review` and `gh pr comment` ask on Claude Code and Pi.
- A pull request authored by the user stays with `b-review` against its base ref.

## Consequences

- The no-execution and no-posting limits on the reviewer child are prompt-enforced, as for
  every read-only child. The prompts for `gh` commands that post, `gh issue comment`
  included, are a second check only: tracker writes through a shell, and wrappers or
  scripts are not matched, so the kernel's approval rule is what stops them.
- Every use of `gh pr review` or `gh pr comment` now prompts, also outside this skill.
- A PR whose base repository is not `origin` is reviewed through the API, with less
  surrounding context.
- Only GitHub pull requests are covered.

Evidence: [`skills/b-peer-review/prompt.md`](../../skills/b-peer-review/prompt.md),
[`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py) (the asked
`gh` commands), and
[`tooling/validate/mcp_policy.py`](../../tooling/validate/mcp_policy.py) (their decisions
on both runtimes).
