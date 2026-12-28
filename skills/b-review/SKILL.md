---
name: b-review
description: >
  Pre-PR changed-code review for architect-style reads of working-tree
  changes or changes since a base ref after implementation. Do NOT invoke
  for another author's open pull request (b-peer-review), PR-prose review,
  b-agentic repository or design-conformance audits, UI/design review,
  plan review, or research synthesis review.
argument-hint: "[working tree or changes since a base ref]"
metadata:
  phase: Validate
  execution_mode: subagent
  agent: b-reviewer
---

<!-- Generated from skills/registry.yaml and skills/b-review/prompt.md. Edit those sources, not this file. -->

# b-review

Independently review a frozen changed-code candidate for blockers, regressions, security risk, and missing evidence. Findings first.
The main session runs the `b-reviewer` subagent. The subagent is a fresh, read-only context that does not share the implementer's reasoning and is prohibited from editing.

## Delegation boundary

`b-review` runs only in the `b-reviewer` subagent.

- Main session: reading this file prepares the handoff; it never authorizes running the steps below yourself. Gather the parent-owned evidence and run `b-run specialist-profile b-reviewer`, which reads every file that may be the `b-reviewer` profile (project `.claude/agents/` and `~/.claude/agents/`) and refuses one that could grant `Edit`, `Write`, `NotebookEdit` (a missing or empty `tools` grants every tool); continue only on exit 0 with `ok` true, and treat a not-ok result, any other exit, or a missing `b-run` as the subagent being unavailable; then call the `Agent` tool with `subagent_type` `b-reviewer` and a bounded task naming `b-review`. Do not do this skill's work with your own tools, even for a quick, small, or single-lookup request. If the subagent is unavailable or fails, or its result notes an unknown agent type or `general-purpose` fallback (discard that result), report the gap and ask the user; never fall back to self-execution. Evaluate the returned result before any user-facing or worktree action.
- `b-reviewer` child: execute the steps below read-only, return this skill's Output format to the main session, and do not delegate again.

Parent-owned evidence to gather and pass to the child (or state what is unavailable):

- baseline (branch, HEAD, ahead/behind, git status) and the review target: the working tree, or a base ref the main session resolved to a commit id
- the review round number (1 for a first review; it prefixes finding IDs), acceptance criteria, each fresh required-check result with the `b-snapshot` fingerprint of the tree it ran on, the kernel risk triggers that apply, and the exact candidate paths
- when a plan was approved, its approach and quality criteria: the approved steps, invariants, and non-goals as approved
- the user's original request in their own words and their answers to clarifying questions, when the session or the run has them
- the frozen candidate fingerprint F0 from `b-snapshot` and every relevant ignored/derived path to pass as `--include-ignored`; never the implementer's rationale or a verdict to confirm
- for a re-review: prior finding IDs, dispositions, correction paths, the main session's sibling-sweep scope, and regression-check results, plus each fixed blocker's violated invariant and listed ways

User arguments for the bounded task: $ARGUMENTS

## When to use

- The user requests changed-code review.
- The kernel's risk-triggered review rule requires the independent gate for a frozen candidate.

## When NOT to use

- A b-agentic repository/design-conformance audit -> **b-agentic-audit**.
- A whole-project audit -> **b-audit**.
- Root-cause diagnosis -> **b-debug**.
- Writing or fixing tests -> **b-test**.
- Acceptance QA of a reviewed candidate -> **b-qa**.
- Peer review of another author's open GitHub PR -> **b-peer-review**.

## Rules

- Do not claim `READY FOR PR` without baseline, unchanged candidate, acceptance, fresh passing required checks, no blockers/material gaps, and a valid independent review.
- Self-review or generic review cannot substitute for this loaded skill's review gate.
- Main session, every review round (standalone or in a `b-flow` run): from round 2, before fixing a new blocker that shares a root cause with a blocker fixed in an earlier round, state your judgment, patch or change the design, with its reason; on a patch continue, and stop and ask the user before a design change. When 3 consecutive `NEEDS FIXES` rounds stop the review, before asking, summarize those rounds' blockers grouped by root cause, name the groups that recurred across rounds, and offer these choices: change the design, narrow the scope, defer with a recorded known limit, or keep patching. A deferral records the known limit and pauses delivery: the finding stays a blocker, and work moves toward a ready verdict again only after a fix, a user-approved scope change that removes it, or evidence that it no longer blocks; no deferral waives a failed required check or required safety evidence.
- Main session, every fixed blocker (standalone or in a `b-flow` run): state the invariant it violated, list the ways that invariant can be broken, looking at least for another input or environment form, another entry or exit path, state changing midway, and old data or configuration, and check each; the search for similar code sites stays. A simple blocker may list only one or two ways. In a `b-flow` run the invariant goes in the follow-up's `reason` line and the ways, very briefly, in its `sweep` line. A re-review also checks the list: a missing way is a blocker only with evidence and only within the blocker classes and the limit on new blockers in already-reviewed code; verdict rules do not change.

## Tool guidance

- Reviewer (`b-reviewer`): use the handoff's baseline, acceptance, check results with their fingerprints, candidate paths, F0, and, when handed off, the user's original request and clarify answers and the approved plan steps, invariants, and non-goals. Verify the candidate yourself with native `Read` and `Grep` (or `rg` where `Grep` is absent) and read-only shell commands such as `git diff`, `git status`, and `git show`; never run a mutating command, generator, or fixer. If `rtk` elides output you need, recover it with `rtk recall <hash> --full` or run `rtk bypass <read-only command>`; never infer from a truncated view. Use `b-snapshot` for the candidate identity.
- In an indexed project, use `codegraph_explore` (read-only) on changed symbols to find callers or tests the candidate did not update. Bounded read-only research may substantiate a specific finding only.
- Main session: never replace the independent review with a self-review. The `b-reviewer` subagent runs the review; call it with the named `b-reviewer` subagent type, never a forked context, and pass only the evidence listed in the delegation boundary, never the implementer's rationale or a verdict to confirm. If `b-reviewer` is unavailable, fails, or returns no verdict, report the gap and ask the user.

## Steps

Exception, only in a `b-flow` run whose review packet names exactly one `No passing result yet` check: it runs beside this review, so report it as pending, do not run it, and do not count it missing or failed; the verdict counts only after it passes on F0.

Main session, before the handoff: confirm the baseline, acceptance, exact candidate paths, and fresh passing required checks. Freeze the candidate with the snapshot CLI and record its `fingerprint` as F0; pass each check result with the fingerprint of the tree it ran on, and a check run before the last change is not fresh. Pass every relevant ignored/derived artifact with `--include-ignored <path>` at every checkpoint. Step 1's snapshot blocks (an ignored artifact that cannot be named, `complete: false`, uncheckable protected content, a missing CLI) apply to this freeze too: block the handoff with no verdict and report the gap.

Reviewer steps (`b-reviewer` child):

1. Confirm the baseline, acceptance, exact candidate paths, fresh passing required-check results, and the F0 fingerprint from the handoff. A check result that does not name F0 as the fingerprint it ran on is a stale required check. Recompute the identity with the snapshot CLI at the start, passing every relevant ignored/derived artifact the handoff names with `--include-ignored <path>`, and compare only its `fingerprint` with F0: HEAD, SHA-256 digests of staged and unstaged binary diffs, and sorted relevant untracked paths, types, and content digests. The CLI omits git-ignored files unless they are named: block the review, reporting the uncovered paths, when a relevant ignored artifact cannot be named. Treat `complete: false` (exit 3) or a mismatch as blocking, and block when protected content's identity cannot safely be checked. If the CLI is unavailable, block the review (no verdict) and report the gap; never fall back to a hand-computed identity. Do not claim requirements coverage without a baseline.
2. Inspect the candidate's path list and the targeted diff for non-protected paths only; for a base review, use the commit id the handoff resolved. Read repository context only when it materially affects a finding. Never read likely-secret files (`.env`, `*.pem`, `credentials.*`, `secrets.*`); report them as a coverage gap.
3. Independently assess the actual diff, acceptance, required check outcomes and freshness, edge cases, security, operability, and residual risk. Check that the solution choice is proportionate to the handed-off approach and quality criteria (the approved steps, invariants, and non-goals), or to acceptance and project conventions when no plan was handed off; flag speculative abstractions, duplicated existing helpers, and new dependencies a repository, standard-library, or native alternative would cover, only with evidence; do not turn every review into an architecture report. When the handoff carries the user's original request and clarify answers, also judge whether the acceptance criteria and the candidate together solve that request: the criteria are a planner's reading of it and can be wrong. A skipped or failed required check, changed snapshot, or blocker cannot be ready.
4. Keep the repository read-only: do not edit, patch, run generators or fixers, ask the user questions, message peers, or implement a correction. Return the structured findings and verdict to the main session.
5. Classify every finding and give each an ID `R<round>-<n>`, using the round number from the handoff. A blocker needs location and evidence and is one of: violated acceptance, correctness regression, security/privacy/permission/secret exposure, data-integrity loss, broken external contract, missing/failed/stale required check, changed or unverifiable snapshot, unexpected path, or hand-edited generated output. Everything else (maintainability, style, optional tests, speculative edge cases without evidence) is a follow-up unless it falls in a blocker class with evidence, and issues that predate the diff are out-of-scope notes that never block. A part of the request or of a clarify answer that the criteria miss or contradict is a follow-up whose summary starts `Request gap:`, never a blocker: only the user can change approved acceptance. A candidate that fails an approved criterion is still a blocker. Be exhaustive for blockers in one pass: for each, sweep every location of the same defect class, including generated outputs, validators, tests, docs, and size budgets, rather than stopping at the first example. Report each blocker with its class, the earlier stage that should have caught it (spec, plan, implement, or verify, or `unknown` when not known), location, evidence, impact, violated baseline, minimal correction, and regression check. For `NEEDS FIXES`, name the next skill (`b-frontend`, `b-implement`, `b-test`, or `b-refactor`) where applicable.
6. For a re-review, the handoff carries prior finding IDs, dispositions, correction paths, and the main session's sibling-sweep scope and regression-check results; verify the sweep covered each class you listed. Also check each fixed blocker's stated invariant and listed ways (in a `b-flow` packet, its `Reason` and `Sweep` lines) for a missing way, which blocks only as the Rules and this step allow. Confirm each earlier blocker is resolved, review the correction delta with its callers and tests, and raise a new blocker in already-reviewed code only for the security, data-integrity, contract, or correctness-regression classes above with evidence; anything else there is a follow-up.
7. Recompute the snapshot before returning as F1 with the same `--include-ignored` paths and confirm it equals F0; report a mismatch as a void review with no verdict, using the `Review void` line below.
8. Main session, after the reviewer returns: recompute the snapshot yourself as F1 and confirm it equals F0 and the reviewer's reported F1; otherwise the review is void, so refresh the checks and run a new review. Verify each blocker against the candidate with `Read` and `Grep` before acting; dispute one only through a fresh round, and do not edit while a review is pending. This evaluates the returned result; it does not redo the review. A `Request gap:` follow-up is the user's to settle: report it and ask before acting on the verdict, in a `b-flow` run before `advance qa`. A `Review void` line is not a verdict: report its reason and ask the user. Review does not authorize staging or committing; `b-commit` separately inspects the exact staged paths and commit plan without repeating validation. Main fixes blockers as a batch, sweeping the whole defect class (canonical source, generated outputs, validators, fixtures, docs, size budgets) in one minimal diff limited to the finding's paths, and reports each follow-up as fixed, deferred, or rejected with a reason; deferred or rejected follow-ups need no new review. On `READY WITH FOLLOW-UPS`, defer every follow-up but a `Request gap:`, list each in the final report, and fix one only when the user asks. Corrections must return as a reverified, frozen candidate for another review. After 3 consecutive `NEEDS FIXES` rounds, stop and ask the user.

## Output format

Findings, checked-and-clean areas, snapshot and verification coverage (F0 and F1, review target, resolved base, round, and which gate ran: `b-reviewer`), and residual risk first. The response must end with exactly one standalone final line, with no text after it, which is one of:
- `Verdict: READY FOR PR`
- `Verdict: READY WITH FOLLOW-UPS`
- `Verdict: NEEDS FIXES`
- `Review void: <reason>` for a blocked or void review (missing CLI, incomplete snapshot, F0/F1 mismatch, or an unnameable ignored artifact), with no `Verdict:` line.

`NEEDS FIXES` requires at least one blocker; follow-ups alone yield `READY WITH FOLLOW-UPS`, which requires explicit disposition and never waives required safety evidence. A verdict is not task acceptance, commit creation, or shipping.
