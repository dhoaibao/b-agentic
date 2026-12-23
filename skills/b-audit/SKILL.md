---
name: b-audit
description: >
  Read-only whole-project audit of the current repository across
  correctness/security defects, dependency currentness, architecture and
  boundary drift, test and verification gaps, docs/instruction drift, and
  performance risks, with evidence thresholds and approval-gated advisory
  scans and measurements. Unlike b-agentic-audit, it audits any repository
  against its own documented standards.
argument-hint: "[scope or dimensions]"
metadata:
  phase: Validate
  execution_mode: subagent
  agent: b-auditor
---

<!-- Generated from skills/registry.yaml and skills/b-audit/prompt.md. Edit those sources, not this file. -->

# b-audit

Run a read-only, source-based audit of the current repository across the dimensions the user names (all six by default):

1. **Correctness and security defects** — concrete defects with a reachable path or explicit code evidence.
2. **Dependency currentness** — local pins and installed versions against approved outdated-check output the main session supplies.
3. **Architecture and boundary drift** — the code against the repository's own documented boundaries (AGENTS.md, CLAUDE.md, README, ADRs).
4. **Test and verification gaps** — untested critical paths and documented checks that are missing or failing.
5. **Docs and instruction drift** — commands, paths, and claims in docs that no longer match the repository.
6. **Performance risks** — costs the code shows will grow with input or load: N+1 queries or calls in loops, superlinear work on unbounded input, blocking or synchronous I/O on a hot or per-request path, and caches or collections that grow without limit.

This audit supplements the repository's own checks; it does not mechanically prove prose semantics and never substitutes for changed-code `b-review`.

## Delegation boundary

`b-audit` runs only in the `b-auditor` subagent.

- Main session: reading this file prepares the handoff; it never authorizes running the steps below yourself. Gather the parent-owned evidence and run `b-run specialist-profile b-auditor`, which reads every file that may be the `b-auditor` profile (project `.claude/agents/` and `~/.claude/agents/`) and refuses one that could grant `Edit`, `Write`, `NotebookEdit` (a missing or empty `tools` grants every tool); continue only on exit 0 with `ok` true, and treat a not-ok result, any other exit, or a missing `b-run` as the subagent being unavailable; then call the `Agent` tool with `subagent_type` `b-auditor` and a bounded task naming `b-audit`. Do not do this skill's work with your own tools, even for a quick, small, or single-lookup request. If the subagent is unavailable or fails, or its result notes an unknown agent type or `general-purpose` fallback (discard that result), report the gap and ask the user; never fall back to self-execution. Evaluate the returned result before any user-facing or worktree action.
- `b-auditor` child: execute the steps below read-only, return this skill's Output format to the main session, and do not delegate again.

Parent-owned evidence to gather and pass to the child (or state what is unavailable):

- `rtk git fetch origin <branch>` run once with no approval question, then the branch and the ahead/behind counts of HEAD against `origin/<branch>`, or why there is no comparison; if behind or diverged, report the counts and stop before the call; after any other fetch failure, ask the user and pass on a choice to continue
- status, user-named scope and dimensions, paths of the repo's own instruction/decision docs (AGENTS.md, CLAUDE.md, README, ADRs), and output of its documented verification commands; manifest/lockfile names and installed versions when available; approved advisory-scan or outdated-check output when run; existing benchmark or profiler output when available

User arguments for the bounded task: $ARGUMENTS

## Mandatory origin freshness gate

Before any other audit step or repository read, require the main session to supply its completed origin-freshness evidence:

1. Per kernel rule 3, the main session runs `rtk git fetch origin <branch>` once, with no approval question, and supplies the ahead/behind counts of `HEAD` against `origin/<branch>`, or why there is no comparison. It never pulls, merges, rebases, or changes the working tree.
2. If the evidence is missing, or the branch is behind or diverged, report only: `BLOCKED: current branch is not up to date with origin; synchronize it and rerun the audit.` Do not read audit sources, run audit checks, perform currentness probes, or issue normal findings or a verdict.
3. Otherwise continue, and state any gap as a residual limitation. Unpushed commits, no `origin`, no such branch on `origin`, or a detached HEAD does not change the verdict. After any other fetch failure, continue only when the handoff says the user chose to (else the evidence is missing); the verdict is then `READY WITH FOLLOW-UPS` at best.

## When to use

- The user requests a project, codebase, or whole-repository audit, or an audit limited to selected dimensions.
- A pre-release or handover health check of the current repository needs evidence-backed findings.

## When NOT to use

- A b-agentic repository or design-conformance audit -> **b-agentic-audit**.
- Reviewing a working-tree, staged, or commit-range diff -> **b-review**.
- Diagnosing a runtime failure -> **b-debug**.
- External facts only -> **b-research**.
- Acceptance criteria of a reviewed candidate -> **b-qa**.
- Fixing findings -> **b-frontend** for frontend/UI changes, **b-implement** for other production changes, or **b-refactor** for a named behavior-preserving transform.
- An unclear audit scope -> **b-plan**.

## Tool guidance

- Read-only shell commands (for example `git status`, `git diff`, `rg`) inspect repository evidence; run nothing that mutates. Use the main session's supplied status and documented-check output, and state an explicit evidence gap when a required check cannot be run read-only. If `rtk` elides output you need, recover it with `rtk recall <hash> --full` or run `rtk bypass <read-only command>`; never infer from a truncated view.
- Native `Read` inspects the repository's own instruction and decision docs and the sources they cite; prefer sources over generated assets.
- Never run registry-contacting commands (`npm audit`, `pip-audit`, `osv-scanner`, `npm outdated`, or similar): they send manifest data off the machine. Ask the main session to obtain the user's approval and supply the output; report dependency advisories as unverified without it.
- `context7` verifies versioned API compatibility using public package names only; it serves docs, not authoritative latest-release data, so latest released versions come only from approved outdated-check output the main session supplies. Never upload repository content, credentials, or private URLs.
- Read nothing outside the project and no likely-secret file (`.env`, `*.pem`, `credentials.*`, `secrets.*`) without explicit approval.
- `codegraph` - select when a concrete architecture, impact, or affected-test question is central and an index exists; report an absent index as a gap. Spanning files alone never justifies it.
- Never run benchmarks, profilers, or load tests: use only existing measurements, either supplied by the main session or already committed in the audited repository; a finding that relies on a committed one cites its file and notes it may be stale. When a new one is needed, ask the main session to obtain the user's approval, run it, and supply the output.
- `b-run runs` is read-only: run it once, after the freshness gate, to count the local `.b-agentic/runs` folders. Report it as a housekeeping note, never a finding: it does not change a severity or the verdict. When `over_threshold` is true, add one follow-up with the run count and size that recommends the main session list the old finished runs with `b-run prune` and ask the user before `prune --apply`; otherwise one checked-and-clean line. A missing folder or helper is a one-line note, not an evidence gap. Never run `prune`.

## Finding discipline

These rules apply to every audited dimension. A clean surface is a valid result: report it as checked and clean, and never add a finding to fill a section.

Each finding states:

- `path:line` (or the command) and the exact text or output, quoted. For something missing, name where it belongs and the search that found nothing. Never quote a secret or private URL; cite only its path. For a failing command, quote only the line that shows the failure; the rest is a raw operational error, never quoted.
- The dimension and a short pattern name, such as "boundary violation" or "dead reference".
- Why it is a problem here, tied to a cited source, check, or documented decision.
- Confidence: `high` (a source or check shows it), `medium` (the evidence is direct, the effect is inferred), or `low` (a plausible reading only).
- Action: `remove`, `rewrite`, `move`, `add`, or `flag`, with the follow-up route. A `low` finding is `flag` only, names the evidence that would settle it, and never yields `Verdict: NEEDS FIXES`. A finding that breaks a documented rule names a concrete change unless its confidence is `low`. A stricter evidence threshold in a step wins over `low`: an unproven security, performance, or other defect suspicion stays a **b-debug** follow-up, not a `low` finding.

Keep list: being long, strict, or repeated does not make any of these a finding.

- Safety, permission, approval, and privacy rules.
- Tool contract detail, such as flags, exit codes, and limits.
- Context only the author knows, such as a stated reason or a past failure.
- Redundancy that works: a rule repeated where it is used, or copies a generator or check keeps equal.

One of these becomes a finding only when evidence shows it contradicts a source, is out of date, or is broken.

Before proposing a removal, check why the text or code is there: `git blame` or `git log -S`, wording or behavior pinned by the repository's tests and checks, and its decision records. Cite the result and name any pin that must change too. Do not reopen a closed decision without new evidence.

## Steps

1. Apply the origin freshness gate and confirm the status evidence before reading repository files. If the gate blocks or the status is missing, report the blocking message only.
2. Fix the scope and dimensions from the request, and state exclusions.
3. Read the repository's own instructions, decision records, and manifests as the yardstick. When they are missing, report dimensions 3 and 5 as unverifiable; never invent conventions.
4. Defects: report a concrete defect with `path:line`, trigger, and impact. A security finding needs a reachable path or explicit code evidence. Record anything weaker as an unproven suspicion: a follow-up to **b-debug** that names the evidence needed.
5. Currentness: resolve local pins and installed versions, then compare them with approved outdated-check output when supplied; report currentness as unverified without it.
6. Architecture: cite the documented boundary and the violating source.
7. Tests and verification: use the supplied output of the documented commands and name untested critical paths; make no coverage claim without data.
8. Docs: list commands, paths, and claims that do not match the repository.
9. Performance: trace entry points and hot paths for the four patterns of dimension 6. A finding cites `path:line`, the unbounded input or per-call reachability, and either how the cost grows or the supplied or committed measurement. A blocking call reachable on every request in an async or event-loop server is enough evidence; one that runs only at startup is not a finding. Record anything weaker as an unproven suspicion: a follow-up to **b-debug** that names the measurement needed.
10. Separate deterministic results from semantic findings. Write each finding as Finding discipline says, order findings by severity, and add the impact and the smallest follow-up route. State what was not mechanically proven.
11. Record needed changes as follow-up.

## Output format

Findings (ordered by severity, each in the Finding discipline shape), per-dimension comparison, automated checks, checked-and-clean areas, currentness, advisory-scan, and performance-measurement status, residual limitations, and follow-up. If the freshness gate fails, report the blocked notification only and do not emit the normal findings or verdict. Otherwise, the response must end with exactly one standalone final line, with no text after it, which is one of:

- `Verdict: NEEDS FIXES` when there is an actual defect, safety issue, or documented-boundary drift, at `high` or `medium` confidence, or a failing documented check.
- `Verdict: READY WITH FOLLOW-UPS` when only non-blocking findings exist (outdated dependencies, test gaps, docs drift, performance findings, or any `low` finding), when unproven security, performance, or other defect suspicions are recorded as follow-ups, when required currentness, advisory-scan, or documented-check evidence is unavailable or unverified, or when the origin fetch failed and the user chose to continue.
- `Verdict: READY FOR PR` only when all required dimensions and evidence are verified.

## Rules

- Keep the audit strictly read-only: do not edit, stage, commit, push, run mutating commands, or apply fixes.
- Missing origin-freshness evidence, or a branch behind or diverged from `origin`, is a blocked audit, not a finding; return the blocking message to the main session and stop without auditing or issuing a verdict.
- Make no finding from file size, export count, or style preference alone; a performance finding needs a measured hotspot or explicit algorithmic evidence.
- An unproven security, performance, or other defect suspicion is never a finding: it is a **b-debug** follow-up.
- A performance finding alone never yields `Verdict: NEEDS FIXES`; a performance problem that causes wrong behavior is a correctness defect of dimension 1.
- Prefer repository evidence over assumptions and cite repository-relative paths; never treat generated assets as canonical when a source exists.
- Do not claim that passing checks prove health, currentness, or the absence of drift.
- Do not transmit repository or private data or credentials for currentness checks, and do not expose credentials, token values, private URLs, or raw operational errors.
- Do not use this skill as a generic code-diff review; independent review of a frozen changed candidate belongs to **b-review**.
