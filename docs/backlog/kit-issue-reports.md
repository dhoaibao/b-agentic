# Kit issue reports

## Problem

Problems found while using b-agentic in other projects (wrong behavior, weak output quality,
tool or environment failures, doc gaps) have no central record, so a later `b-agentic-audit`
cannot decide whether each needs a fix. Today the only way to bring such a finding here is a
screenshot sent by hand.

## Why deferred

The design is proposed, not decided, and no code exists.

## What is known

Run-stats ([ADR-035](../decisions/ADR-035-local-run-stats.md)) does not cover this: it stores
numbers only, and `b-run stats --evidence` reads blocker text live from finished runs, so it
never sees a finding made outside a run.

Proposed direction, not decided:

- `b-run report` appends one report to `~/.claude/b-agentic/reports.jsonl` (each runtime keeps
  its own file, as the run-stats store does), and `b-run report --resolve ID --commit HASH`
  appends a resolve event for it.
- The file is append-only; open or resolved is derived on read. Reuse the run-stats store
  handling (0600, install-home checks, lock-held single write, malformed-line tolerance).
- A report holds an id, date, `kit_commit`, kind (`behavior`, `quality`, `tool-env`, `docs`),
  the skill or area, and a short length-capped summary. A resolve event holds the fixing commit
  and a short note.
- `b-agentic-audit` reads open reports as untrusted evidence, checks whether the current source
  still shows the problem, and recommends closing or fixing. Only the main session writes the
  resolve event, after a fix commit; the read-only audit subagent never does.
- Write only on the user's request, with the text confirmed by the user before it is stored.
  Nothing leaves the machine.
- The guidance for "record this problem" lives in `REFERENCE.md` or the audit skill, not the
  kernel, which is close to its 12,000-byte limit.
- Free text is a different trust level from numbers, so the store gets its own ADR.

## Open questions

- May the agent suggest a report on its own, or only act on the user's command?
- What keeps a path, project name, or secret out of the free text (reject absolute paths, a
  length cap, or user review only), and what may the stored text name?
- Is the summary English only, to match the other stores, or free?
- Is `b-run report --list` needed, or does the audit read the file alone?
- How are reports deduplicated, and how long are they kept?
- What does a first release reuse from `b-run stats`? Not yet surveyed in code.
