#!/usr/bin/env python3
"""Check shared instruction contracts; these scenarios do not simulate live agent behavior."""

from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
# ADR-030, ADR-032: the canonical prompts carry at most this many runtime marker lines in all, so a
# runtime-adapted overlay stays thin instead of forking the prompts.
MARKER_BUDGET = 10
MARKER_LINE = ("<!-- runtime:", "<!-- /runtime")

# Each scenario names an observable instruction boundary, independent of tool spelling.
SCENARIOS = (
    ("progress notes", "kernel", "On long tasks, say in a line when you find something, change plan, or hit a blocker"),
    ("direct lookup", "kernel", "a user's external fact one primary source settles -> look it up directly and cite it"),
    ("main authority", "kernel", "The main session owns user-facing discussion, material decisions, worktree changes"),
    ("child authority", "kernel", "They do not edit, commit, question users, delegate, or perform mutations"),
    ("protected reads", "kernel", "never read, expose, or commit likely-secret files"),
    (
        "outside approval",
        "kernel",
        "protected/outside-project, or external/shared mutations even without a native prompt",
    ),
    (
        "unclassified MCP approval",
        "kernel",
        "Unclassified MCP tools require user approval even without a native prompt",
    ),
    (
        "repository skill delegation",
        "kernel",
        "except a repository skill whose Delegation boundary names a read-only specialist listed above; it is then a delegated skill",
    ),
    ("review identity", "kernel", "A changed candidate needs fresh checks and a new review"),
    ("commit identity", "kernel", "Commit only as the existing git config identity"),
    ("reload after compaction", "b-flow", "After a compaction, invoke `b-flow` again"),
    ("reviewer authority", "b-review", "is prohibited from editing"),
    (
        "audit latest versions",
        "b-agentic-audit",
        "Take latest released versions only from the main session's supplied `b-research` evidence.",
    ),
    ("audit stats advice", "b-agentic-audit", "run `b-run stats --record` in the runtime that made them"),
    (
        "project audit latest versions",
        "b-audit",
        "latest released versions come only from approved outdated-check output the main session supplies",
    ),
    (
        "peer review runs no PR code",
        "b-peer-review",
        "Never build, test, install, or run the PR's code, and never check it out",
    ),
    (
        "peer review posts only on choice",
        "b-peer-review",
        "Nothing is posted before the user has seen the review and chosen where it goes",
    ),
    (
        "review plan criteria",
        "b-review",
        "the handed-off approach and quality criteria (the approved steps, invariants, and non-goals)",
    ),
    (
        "review request fit",
        "b-review",
        "also judge whether the acceptance criteria and the candidate together solve that request",
    ),
    (
        "review request gap",
        "b-review",
        "A `Request gap:` follow-up is the user's to settle: report it and ask before acting on the verdict",
    ),
    (
        "plan red step",
        "b-plan",
        "Give each automated criterion a `red` value: `required` when it changes observable behavior",
    ),
    (
        "qa red evidence",
        "b-qa",
        "A criterion marked `red: required` passes only with the failing run recorded before the change",
    ),
    (
        "flow red record",
        "b-flow",
        "`record ac AC-n pass` is refused for a `red: required` criterion without that run",
    ),
    (
        "review check fingerprint",
        "b-review",
        "A check result that does not name F0 as the fingerprint it ran on is a stale required check",
    ),
    (
        "recurring root cause",
        "b-review",
        "from round 2, before fixing a new blocker that shares a root cause with a blocker fixed in an earlier round, state your judgment, patch or change the design, with its reason; on a patch continue, and stop and ask the user before a design change",
    ),
    (
        "round cap diagnosis",
        "b-review",
        "When 3 consecutive `NEEDS FIXES` rounds stop the review, before asking, summarize those rounds' blockers grouped by root cause, name the groups that recurred across rounds",
    ),
    (
        "round cap choices",
        "b-review",
        "change the design, narrow the scope, defer with a recorded known limit, or keep patching",
    ),
    (
        "deferral pauses delivery",
        "b-review",
        "A deferral records the known limit and pauses delivery: the finding stays a blocker",
    ),
    (
        "flow round diagnosis",
        "b-flow",
        "At 3 consecutive `NEEDS FIXES`, ask with the round diagnosis and choices `b-review` names; a design change proposed for a blocker that shares a root cause with a fixed one is also a stop",
    ),
    (
        "flow fix-round judgment",
        "b-flow",
        "from round 2, first state `b-review`'s patch-or-design judgment",
    ),
    (
        "flow follow-up default",
        "b-flow",
        "Every other follow-up of a ready verdict is deferred, not fixed: record it with disposition `deferred` and a reason (the write before the verdict may already do so), edit nothing for it, and list it in the final report",
    ),
    (
        "flow follow-up on request",
        "b-flow",
        "Fix one only when the user asks: before the commit and while the run is not `done`, inside the approved scope, after which `check` returns the run to `verify` for fresh checks and a new review; later, as a new request",
    ),
    (
        "flow next-run proposal",
        "b-flow",
        "Then propose a next run for each group of related deferred follow-ups worth one: an observable consequence and a checkable criterion",
    ),
    (
        "flow next-run start",
        "b-flow",
        "Only propose: the next run starts on the user's yes, and after this run's changes are committed",
    ),
    (
        "program next-run timing",
        "b-flow",
        "propose next runs for every run's follow-ups, and offer `/b-pr` and a prune, only then",
    ),
    ("plan line limit", "b-plan", "Keep every `line` value within 300 characters"),
    (
        "review follow-up default",
        "b-review",
        "On `READY WITH FOLLOW-UPS`, defer every follow-up but a `Request gap:`, list each in the final report, and fix one only when the user asks",
    ),
    (
        "flow stop resume",
        "b-flow",
        "`unblock` works only on a `blocked` run: after a stop that left the run in its phase, continue there as the user's answer allows",
    ),
    (
        "plan check overlap",
        "b-plan",
        "Do not list a check whose work another listed check already covers, unless an `AC-n` or a repository rule needs that exact command",
    ),
    (
        "plan covered criterion",
        "b-plan",
        "declare it only after reading that the broader command runs that test, and name that basis in the returned plan",
    ),
    (
        "flow covered approval",
        "b-flow",
        "each `covered_by` claim with its basis (confirm or drop it; a dropped one puts the narrower command back in `checks`, and the helper never verifies the claim)",
    ),
    (
        "qa covered evidence",
        "b-qa",
        "its row names `covered_by`, and its narrower command is not rerun; a `red: required` one still needs its recorded failing run",
    ),
    (
        "flow settled candidate",
        "b-flow",
        "settle the candidate first: every edit, docs included, done and its related checks passed",
    ),
    (
        "early review start",
        "b-flow",
        "Start the review beside the last check when a kernel review trigger applies and exactly one plan check has no passing result",
    ),
    (
        "early review quick run",
        "b-flow",
        "a quick run with a high-risk class runs `advance review` at once instead, which blocks it",
    ),
    (
        "early review stopped check",
        "b-flow",
        "stop that check by its own task id, never by name or pattern",
    ),
    (
        "early review stopped record",
        "b-flow",
        "`advance review --trigger T --stopped-check C --from F0`",
    ),
    (
        "flow check reuse",
        "b-flow",
        "A plan check that already ran verbatim after the last edit, with its fingerprint taken before it started, is recorded with `--from <that fingerprint>` and not run again",
    ),
    (
        "plan narrow done when",
        "b-plan",
        "`Done when` is the narrowest check of its own step: a whole-suite command belongs only in the final checks, so it does not run twice",
    ),
    (
        "early review verdict exception",
        "b-review",
        "only `NEEDS FIXES` counts before it passes on F0",
    ),
    (
        "early review failed check",
        "b-flow",
        "A failed check or `recorded: false` leaves the run in `verify` and that report gets no verdict",
    ),
    (
        "early review conditions",
        "b-flow",
        "That check must write nothing that moves the fingerprint, and every ignored artifact the candidate includes must already be recorded with an earlier check",
    ),
    (
        "early review discarded blockers",
        "b-flow",
        "record each fixed blocker as a `kind: blocker` `F-<n>` follow-up",
    ),
    (
        "early review pending check",
        "b-review",
        "only in a `b-flow` run whose review packet names exactly one `No passing result yet` check",
    ),
    (
        "early review unfixable failure",
        "b-flow",
        "This replaces the failed-check rule above once per candidate, only when the report's verdict is ready",
    ),
    (
        "early review failure rerun",
        "b-flow",
        "start the same check, verbatim and in full, together with the same reviewer, resumed",
    ),
    (
        "early review failure evidence",
        "b-flow",
        "Hand over the packet and the failed run's whole raw output, never your own reading of the cause",
    ),
    (
        "early review failure judged",
        "b-review",
        "a blocker if the failure can reach changed code and no outside cause is shown, else a follow-up naming the test",
    ),
    (
        "early review verdict",
        "kernel",
        "the last plan check may run beside the review; before it passes only `NEEDS FIXES` counts",
    ),
    (
        "flow check order",
        "b-flow",
        "cheapest first and the heaviest last (a batch listed to run together counts as one check; `next` names what is owed, not the order to run it in)",
    ),
    (
        "flow fix invariant",
        "b-flow",
        "then fix the recorded open blockers inside scope as a batch, whole class each, stating each one's violated invariant and checking the ways it can be broken as `b-review`'s Rules say",
    ),
    (
        "flow fix batch checks",
        "b-flow",
        "Fix the whole batch, failed QA criteria included, and pass the checks related to it before `write followups`; that narrow run is no plan check and never full coverage. Then `write followups` again",
    ),
    (
        "flow fix record",
        "b-flow",
        "every blocker gets a disposition and reason (a fixed blocker's reason names its violated invariant), every fixed blocker a `sweep` line (correction paths, sweep scope, the ways checked in brief, regression check)",
    ),
    ("flow fix verify", "b-flow", "and the other findings a disposition and reason; then `advance verify`"),
    (
        "fix invariant ways",
        "b-review",
        "Main session, every fixed blocker (standalone or in a `b-flow` run): state the invariant it violated, list the ways that invariant can be broken, looking at least for another input or environment form, another entry or exit path, state changing midway, and old data or configuration, and check each; the search for similar code sites stays. A simple blocker may list only one or two ways. In a `b-flow` run the invariant goes in the follow-up's `reason` line and the ways, very briefly, in its `sweep` line. A re-review also checks the list: a missing way is a blocker only with evidence and only within the blocker classes and the limit on new blockers in already-reviewed code; verdict rules do not change.",
    ),
    (
        "reviewer missing way",
        "b-review",
        "Also check each fixed blocker's stated invariant and listed ways (in a `b-flow` packet, its `Reason` and `Sweep` lines) for a missing way, which blocks only as the Rules and this step allow",
    ),
    (
        "implement fix loop",
        "b-implement",
        "follow the fix loop in **b-review**'s Rules and steps 6 and 8, correcting only unambiguous in-scope blockers and stopping for ambiguity or scope drift",
    ),
    (
        "test external facts",
        "b-test",
        "Route material external framework/API facts that local tests and contracts do not settle to targeted **b-research**.",
    ),
    ("review trigger", "kernel", "Require independent `b-review` review when requested by the user"),
    ("verification", "kernel", "run applicable required checks, and explain the observable result"),
    ("question answer", "b-implement", "Wait for the answer and re-evaluate"),
    ("commit authorization", "b-commit", "Require an explicit user commit request"),
    ("push authorization", "kernel", "run only on an explicit user PR request"),
    ("branch decision", "b-commit", "If the user declines or does not answer, stop without staging"),
    (
        "commit attribution",
        "b-commit",
        "exactly the attribution trailer lines (such as `Co-Authored-By`) that the runtime or harness instructions ask for",
    ),
    (
        "PR attribution",
        "b-pr",
        "exactly the attribution lines that the runtime or harness instructions ask for on a PR description",
    ),
    (
        "video only on request",
        "b-browser",
        "Record a video only when the user asks for video or screen-recording evidence",
    ),
    ("video records no secrets", "b-browser", "Never record a password, token, other secret, or customer data"),
    ("video is never uploaded", "b-browser", "b-agentic never uploads or shares the video"),
)


# Managed Claude Code settings allow bare Edit/Write/Bash, so docs must not promise a native prompt.
DOC_SURFACES = (
    "REFERENCE.md",
    "README.md",
    "claude/configs/README.md",
    "docs/decisions/ADR-001-b-agentic-design-record.md",
    "docs/decisions/ADR-008-claude-code-only.md",
)
FALSE_PROMPT_CLAIMS = (
    "managed claude code rules ask for outside-project writes",
    "claude code prompts for outside-project writes",
    "outside-project writes prompt",
)


def validate_docs(docs: dict[str, str]) -> list[str]:
    errors = []
    for path, text in docs.items():
        flat = " ".join(text.lower().split())
        errors.extend(
            f"{path}: unsupported native-prompt claim: {claim}" for claim in FALSE_PROMPT_CLAIMS if claim in flat
        )
    return errors


def validate(
    runtime: str, texts: dict[str, str], skills: list[dict], repository: frozenset[str] = frozenset()
) -> list[str]:
    errors = [
        f"{runtime}: {scenario} contract missing from {surface}"
        for scenario, surface, clause in SCENARIOS
        if clause not in texts[surface]
    ]
    for skill in skills:
        name = skill["name"]
        execution = skill["execution"]
        if execution["mode"] != "subagent":
            continue
        agent = execution["agent"]
        # The installed kernel never names a repository skill; behavior.py checks its AGENTS.md route.
        if name not in repository and f"`{name}` -> `{agent}`." not in texts["kernel"]:
            errors.append(f"{runtime}: routing contract missing for {name}")
        for clause in (
            f"`{name}` runs only in the `{agent}` subagent.",
            "never fall back to self-execution",
            "do not delegate again",
            f"run `b-run specialist-profile {agent}`",
            "a not-ok result, any other exit, or a missing `b-run` as the subagent being unavailable",
        ):
            if clause not in texts[name]:
                errors.append(f"{runtime}: delegation contract missing for {name}: {clause}")
        eligibility = ELIGIBILITY[runtime]
        if eligibility not in texts[name]:
            errors.append(f"{runtime}: profile eligibility missing for {name}")
    return errors


ELIGIBILITY = {
    "claude": "refuses one that could grant `Edit`, `Write`, `NotebookEdit`",
    "pi": "refuses one that could grant `edit`, `write`",
}


# Claude Code may keep only the first 5,000 tokens of an invoked skill after compaction
# (https://code.claude.com/docs/en/skills); 15,000 characters assumes a cautious 3 per token.
RELOAD_LIMIT = 15_000


def reload_errors(runtime: str, texts: dict[str, str], skills: list[dict]) -> list[str]:
    """A skill longer than the limit must say, inside the limit, to invoke it again."""
    return [
        f"{runtime}: {name} is over {RELOAD_LIMIT} characters without a reload line before that point"
        for name in (skill["name"] for skill in skills)
        if len(texts[name]) > RELOAD_LIMIT and f"invoke `{name}` again" not in texts[name][:RELOAD_LIMIT]
    ]


def marker_errors(sources: dict[str, str]) -> list[str]:
    """The runtime marker lines of the canonical sources must stay within the budget."""
    count = sum(1 for text in sources.values() for line in text.splitlines() if any(m in line for m in MARKER_LINE))
    if count > MARKER_BUDGET:
        return [f"markers: {count} runtime marker lines exceed the budget of {MARKER_BUDGET} (ADR-030)"]
    return []


def rendered_texts(runtime: str, skills: list[dict]) -> dict[str, str]:
    """A non-Claude runtime's kernel and skills rendered in memory, as --render writes them; nothing is written."""
    sys.path.insert(0, str(ROOT))
    from tooling.generate import registry_sync

    render = {"pi": registry_sync.render_pi_outputs}[runtime]
    outputs, _ = render(registry_sync.load_skills(), registry_sync.load_agents(), registry_sync.load_policy())
    texts = {"kernel": outputs["kernel.md"]}
    texts.update({skill["name"]: outputs[f"skills/{skill['name']}/SKILL.md"] for skill in skills})
    return texts


REPOSITORY_SKILL_DIRS = {"claude": ".claude/skills", "pi": ".pi/skills"}


def main() -> int:
    registry = json.loads((ROOT / "skills/registry.yaml").read_text())
    skills = registry["skills"]
    # Repository skills (ADR-075) are read from the committed project copies of each runtime.
    repository = registry.get("repository_skills", [])
    errors: list[str] = []
    runtimes = (("claude", "references/kernel.template.md", "skills"), ("pi", "", ""))
    for runtime, kernel, directory in runtimes:
        if runtime != "claude":
            texts = rendered_texts(runtime, skills)
        else:
            paths = {"kernel": ROOT / kernel}
            paths.update({skill["name"]: ROOT / directory / skill["name"] / "SKILL.md" for skill in skills})
            missing = [str(path.relative_to(ROOT)) for path in paths.values() if not path.is_file()]
            if missing:
                errors.append(f"{runtime}: missing parity surfaces: {', '.join(missing)}")
                continue
            texts = {name: path.read_text() for name, path in paths.items()}
        copies = {
            skill["name"]: ROOT / REPOSITORY_SKILL_DIRS[runtime] / skill["name"] / "SKILL.md" for skill in repository
        }
        missing = [str(path.relative_to(ROOT)) for path in copies.values() if not path.is_file()]
        if missing:
            errors.append(f"{runtime}: missing parity surfaces: {', '.join(missing)}")
            continue
        texts.update({name: path.read_text() for name, path in copies.items()})
        every = [*skills, *repository]
        errors.extend(validate(runtime, texts, every, frozenset(copies)))
        errors.extend(reload_errors(runtime, texts, every))
        # A reload line that sits past the limit must be reported.
        late = {**texts, "b-flow": texts["b-flow"].replace("invoke `b-flow` again", "removed")}
        late["b-flow"] = late["b-flow"].ljust(RELOAD_LIMIT + 1) + "invoke `b-flow` again"
        if not reload_errors(runtime, late, skills):
            errors.append(f"{runtime}: parity regression did not detect a late reload line")
        # Mutating an instruction boundary must fail the matching scenario on the runtime.
        for scenario, surface, clause in SCENARIOS:
            candidate = {**texts, surface: texts[surface].replace(clause, "removed")}
            if not any(f": {scenario} contract missing" in error for error in validate(runtime, candidate, skills)):
                errors.append(f"{runtime}: parity regression did not detect missing {scenario}")
    sources = {str(path.relative_to(ROOT)): path.read_text() for path in sorted((ROOT / "skills").glob("*/prompt.md"))}
    sources["references/kernel.template.md"] = (ROOT / "references/kernel.template.md").read_text()
    errors.extend(marker_errors(sources))
    # The budget check must fail on one line over: add the missing lines to a copy and expect it to be caught.
    shipped = sum(1 for text in sources.values() for line in text.splitlines() if any(m in line for m in MARKER_LINE))
    over = {**sources, "regression": "\n".join("<!-- runtime: claude -->" for _ in range(MARKER_BUDGET - shipped + 1))}
    if not marker_errors(over):
        errors.append("markers: parity regression did not detect an over-budget marker count")
    doc_paths = [ROOT / path for path in DOC_SURFACES]
    missing_docs = [str(path.relative_to(ROOT)) for path in doc_paths if not path.is_file()]
    if missing_docs:
        errors.append(f"docs: missing parity surfaces: {', '.join(missing_docs)}")
    else:
        docs = {path: (ROOT / path).read_text() for path in DOC_SURFACES}
        errors.extend(validate_docs(docs))
        for claim in FALSE_PROMPT_CLAIMS:
            candidate = {**docs, DOC_SURFACES[0]: docs[DOC_SURFACES[0]] + "\n" + claim.replace(" ", "\n")}
            if not validate_docs(candidate):
                errors.append(f"docs: parity regression accepted unsupported native-prompt claim: {claim}")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print("Runtime instruction parity checks passed (Claude Code and Pi; live behavior unverified).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
