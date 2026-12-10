# Audit follow-ups program

Status: implemented

## Goal

Fix the follow-ups of the 2026-12-08 `b-agentic-audit` (verdict READY WITH FOLLOW-UPS): the
reviewer handoff, the audit's evidence of current tool versions, duplicated fix-loop guidance, the
b-test lookup rule, the worker profile, and the Playwright exclusion for specialist agents.

## Requirements

### Runs

| Run                            | Goal                                                            | State              |
| ------------------------------ | --------------------------------------------------------------- | ------------------ |
| audit-followups-review-handoff | M1 plan criteria for the reviewer; L6 check fingerprints        | done (e76d45d)     |
| audit-parent-evidence          | M2 latest released tool versions as audit parent evidence       | done (84d7dd6)     |
| dedupe-fix-loop-align-b-test   | L3 one home for the fix loop; L1 b-test routes to b-research    | done (a7ba6c7)     |
| worker-profile-playwright      | L4 worker profile gaps; L5 Playwright exclusion for specialists | done (this commit) |

### Findings for the later runs

- **M2 (audit-parent-evidence).** `skills/b-agentic-audit/prompt.md` (step 6) and
  `skills/b-audit/prompt.md` ask for Context7 "or bounded primary upstream documentation/release
  metadata", but `b-auditor` gets only Context7 for that, which serves docs, not the latest
  released version. Chosen fix: the main session gathers the latest released versions of the
  installed tools through `b-research` and passes them as parent-owned evidence in the
  `b-agentic-audit` handoff (and `b-audit` where it applies); no new `b-auditor` tool grant.
- **L3 (dedupe-fix-loop-align-b-test).** The `NEEDS FIXES` fix loop is restated in
  `references/kernel.template.md`, `skills/b-review/prompt.md` (twice), `skills/b-implement/prompt.md`
  (step 7 and Rules), and `skills/b-flow/prompt.md` (twice). Point b-implement's copies at
  b-review's Rules and steps instead, keeping the kernel line; the kernel is at its 12,000-byte and
  100-line limit, so any kernel edit must not grow it.
- **L1 (dedupe-fix-loop-align-b-test).** `skills/b-test/prompt.md` allows one main-session Context7
  lookup, while b-implement and b-frontend send every external fact to `b-research`. Chosen fix:
  align b-test so external framework facts go to `b-research`.
- **L4 (worker-profile-playwright).** `b-worker` has codegraph and Context7 only, while
  `skills/b-frontend/prompt.md` names the `mcp__shadcn__*` lookup; the worker body's list of parts
  that do not apply leaves out that lookup. The worker body also lacks the read-only profiles' line
  "If a required tool is absent, tell the main session". Fix in the generator source for the worker
  body.
- **L5 (worker-profile-playwright).** `validate_agent_tools` in
  `tooling/generate/registry_sync.py` accepts any `conditional-read` tool in a specialist's
  `conditional_tools`, and the self-test bans only `browser_find`, though `browser_snapshot`,
  `browser_console_messages`, `browser_network_requests`, and `browser_network_request` also take
  a `filename` argument. ADR-001 accepts that risk only under b-browser's main-session prompt.
  Exclude `mcp__playwright__*` from specialist lists in `tooling/validate/mcp_policy.py`, with a
  self-test.

### Run 1 review follow-ups

- R1-2: the b-review reviewer Tool guidance line omits the handed-off plan criteria, and
  `REFERENCE.md` says the review and QA packets print `Checks ran on fingerprint:` though the line
  prints only when a check is recorded. Fixed in `audit-parent-evidence`.
- R1-3: keep the runs table current; each run's first step updates it.

### Run 2 review follow-ups

- R2-1: no validator pins `tests/behavior/subagents.json` scenario ids. Deferred, optional.
- R2-2: `skills/b-audit/prompt.md` still lets the child query Context7 with public package names
  and no user approval, beside the new `REFERENCE.md` note that dependency names are manifest
  data. It predates this program; recorded as a known limit.

### Run 3 review follow-ups

- R3-1: no validator ties b-implement's pointer to b-review steps 6 and 8 by number. Deferred, an
  accepted risk.
- R3-2: a `b-worker` on a b-test step cannot take the route to `b-research`. Decided in
  `worker-profile-playwright`: the worker body names that route as not applicable, so the worker
  answers `NEEDS INPUT`; its Context7 grant stays. That grant was dropped later, on 2026-12-09 in
  38327092; see [ADR-023](../decisions/ADR-023-per-agent-mcp-tool-scope.md).

### Standing approval

- Date: 2026-12-08, by the user, for all four runs; later criteria are approved unread.
- Consent: each run commits its QA-passed candidate on `main`; never push or open a PR.
- Envelope: `skills/**`, `claude/bin/**`, `claude/agents/**`, `claude/configs/**`,
  `references/**`, `tooling/**`, `tests/**`, `pi/**`, `scripts/**`, `README.md`, `REFERENCE.md`,
  `AGENTS.md`, `docs/decisions/**`, `docs/runbooks/**`, `docs/specs/**`.
- Hard stops: push or PR; a path outside the envelope; an unlisted run or a needed split; a change
  to an approved criterion or an earlier run's behavior; a refused program approval; a question
  without one recommended option; a dirty tree, or a branch behind or diverged from `origin`; any
  time stop.

## Acceptance criteria

- AC-1: every run reaches `done` with its checks, review, and QA passing.
- AC-2: each finding above is fixed as its chosen fix states, or reported as a stop.

## Out of scope

A new plan schema field for the approach, new `b-auditor` tool grants, push, and pull requests.

## Decisions

| Run                            | Phase   | Question                                              | Chosen (recommended)                                          | Alternatives                                                      | Basis                        |
| ------------------------------ | ------- | ----------------------------------------------------- | ------------------------------------------------------------- | ----------------------------------------------------------------- | ---------------------------- |
| audit-followups-review-handoff | clarify | How to split the seven follow-ups                     | Program, four runs                                            | Separate runs asked each; one full run; M1 and L6 only            | User answer                  |
| audit-followups-review-handoff | clarify | M1: what the reviewer gets                            | Approved plan steps, invariants, and non-goals as criteria    | Reword step 3 to acceptance and conventions only                  | User answer                  |
| audit-followups-review-handoff | clarify | L1: which lookup rule wins                            | b-test sends external facts to `b-research`                   | Allow one lookup everywhere; keep b-test's exception              | User answer                  |
| audit-followups-review-handoff | clarify | M2: how audits learn tool versions                    | Main session passes them as evidence through `b-research`     | Grant `b-auditor` a search tool; report as unverified             | User answer                  |
| audit-followups-review-handoff | clarify | Approach source for M1                                | Existing plan data, no schema change                          | New optional plan `approach` field                                | User answer                  |
| audit-followups-review-handoff | clarify | Commit branch                                         | `main`                                                        | New branch                                                        | User answer                  |
| audit-followups-review-handoff | clarify | Later runs' approval                                  | Standing approval with the envelope above                     | Narrower envelope; ask per run                                    | User answer                  |
| audit-parent-evidence          | clarify | M2: b-audit gets the same `b-research` item           | No; latest versions only from approved outdated-check output  | Same item bounded to flagged direct pins; leave b-audit unchanged | auto: planner recommendation |
| audit-parent-evidence          | clarify | M2: which tools get latest-version evidence           | Each installed tool the main session supplies, by public name | A fixed tool list in the prompt                                   | auto: planner recommendation |
| audit-parent-evidence          | clarify | R1-2: this run or run 3                               | This run                                                      | Defer to `dedupe-fix-loop-align-b-test`                           | auto: planner recommendation |
| audit-parent-evidence          | clarify | Worker steps                                          | None                                                          | Hand a step to a worker                                           | auto: planner recommendation |
| dedupe-fix-loop-align-b-test   | clarify | L3: what replaces b-implement's fix-loop copies       | A pointer in step 7 to b-review; Rules bullet deleted         | Shortened restatement in both; Rules bullet as the pointer        | auto: planner recommendation |
| dedupe-fix-loop-align-b-test   | clarify | L3: does the kernel fix-loop line change              | No                                                            | Shrink it to a pointer                                            | auto: planner recommendation |
| dedupe-fix-loop-align-b-test   | clarify | L3: do b-flow's fix-loop passages change              | No; they are run-specific                                     | Drop the restated batch and whole-class wording                   | auto: planner recommendation |
| dedupe-fix-loop-align-b-test   | clarify | L1: do b-test's registry or capability entries change | No                                                            | Add a `b-research` note to the registry entry                     | auto: planner recommendation |
| dedupe-fix-loop-align-b-test   | clarify | R2-2: fix b-audit's Context7 line in this run         | No; recorded known limit                                      | Fix it now; leave it unrecorded                                   | auto: planner recommendation |
| dedupe-fix-loop-align-b-test   | clarify | Worker steps                                          | None                                                          | Hand a step to a worker                                           | auto: planner recommendation |
| worker-profile-playwright      | clarify | L4: shadcn lookup in a worker step                    | Not applicable in a child; `NEEDS INPUT`                      | Grant shadcn tools                                                | auto: planner recommendation |
| worker-profile-playwright      | clarify | L4: missing-tool line                                 | Tell the main session with `NEEDS INPUT`                      | Copy the read-only profiles' line verbatim                        | auto: planner recommendation |
| worker-profile-playwright      | clarify | R3-2: routes to `b-research` in a worker              | Not applicable; `NEEDS INPUT`; Context7 kept                  | Leave implicit; drop Context7                                     | auto: planner recommendation |
| worker-profile-playwright      | clarify | L5: where to refuse Playwright                        | Registry check and `mcp_policy.py`, each with a regression    | Only one; reclassify                                              | auto: planner recommendation |
| worker-profile-playwright      | clarify | L5: run CLI's worker-profile check                    | Unchanged                                                     | Also refuse read-only Playwright tools there                      | auto: planner recommendation |
| worker-profile-playwright      | clarify | Decision record                                       | One Consequences bullet in ADR-023                            | New ADR; no note                                                  | auto: planner recommendation |
| worker-profile-playwright      | clarify | This run's state                                      | `done (this commit)`                                          | `running`; a hash                                                 | auto: planner recommendation |
| worker-profile-playwright      | clarify | Worker steps                                          | None                                                          | Hand a step to a worker                                           | auto: planner recommendation |
