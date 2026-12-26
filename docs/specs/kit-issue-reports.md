# Kit issue reports

Status: draft

## Goal

Problems found while using b-agentic in other projects (wrong behavior, weak
output quality, tool or environment failures, doc gaps) are recorded in one
central place in the install folder, so a later `b-agentic-audit` can decide
whether each needs a fix and mark it resolved. Today the only way to bring
such a finding to this repository is a screenshot sent by hand.

Run-stats ([ADR-035](../decisions/ADR-035-local-run-stats.md)) does not cover
this: it stores numbers only, and `b-run stats --evidence` reads blocker text
live from each repository's finished runs, so it never sees findings made
outside a run.

## Requirements

Direction proposed, not decided:

- A `b-run report` command appends one report to
  `~/.claude/b-agentic/reports.jsonl` (each runtime keeps its own file, as the
  run-stats store does), and `b-run report --resolve ID --commit HASH` appends
  a resolve event for it.
- The file is append-only: a line is a `report` or a `resolve` event, and open
  or resolved is derived on read. Reuse the run-stats store handling (0600,
  install-home checks, lock-held single write, malformed-line tolerance).
- A report holds: id, date, kit version fields (`kit_commit`), kind
  (`behavior`, `quality`, `tool-env`, `docs`), the skill or area, and a short
  length-capped summary. A resolve event holds the fixing commit and a short
  note.
- `b-agentic-audit` reads open reports as untrusted evidence, checks whether
  the current source still shows the problem, and recommends closing or
  fixing. Only the main session writes the resolve event, after a fix commit;
  the read-only audit subagent never does.
- Write only on the user's request. The agent may suggest a report, and the
  user confirms the text before it is stored.
- Agent guidance for "record this problem" lives in `REFERENCE.md` or the
  audit skill, not the kernel, which is close to its 12,000-byte limit.
- The store is a different trust level from run-stats (free text instead of
  numbers), so it gets its own ADR instead of an edit to ADR-035.

Open questions:

- Whether the agent may suggest a report on its own or only on the user's
  command.
- What blocks a path, project name, or secret from the free text (reject
  absolute paths, length cap, or user review only), and what the stored text
  may name.
- Language of the summary: English only to match the other stores, or free.
- Whether `b-run report --list` is needed, or the audit reads the file alone.
- How reports are deduplicated and how long they are kept.
- What the first release reuses from `b-run stats`; not yet surveyed in code.

## Acceptance criteria

- AC-1: To be written once the open questions above are decided.

## Out of scope

- Sending reports outside the machine or to a ticket system.
- Automatic reports without the user's confirmation.
- Changing the run-stats store or `b-run stats --evidence`.
