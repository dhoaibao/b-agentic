# ADR-076: RTK is removed

- Status: Accepted
- Date: 2026-12-29
- Supersedes: [ADR-056](ADR-056-pi-rtk-hook-prompt.md), and [ADR-033](ADR-033-opt-in-vendor-tool-installs.md) and
  [ADR-030](ADR-030-pi-runtime-rendered-at-install.md) in part (RTK and its hook among the offered tools)

## Context

RTK shortened shell output, and the kernel made it the prefix for every command it supports. One machine's usage
history (2026-12-12 to 2026-12-29, about 21,000 commands) gave:

- a saving of roughly 2% of new context tokens (inferred from transcript totals), mostly from truncating search,
  listing, and file output that the agent had asked for;
- truncation that loses evidence: a `git show` came back without part of its diff and with no way to recall it;
- about 29% of recorded calls opting out with `rtk bypass`, which no managed rule matched (read from the rules, not
  run);
- 966 of 2,185 Claude Code template rules that existed only as `rtk` twins of a plain rule.

## Decision

b-agentic drops RTK on both runtimes. The kernel and skills name plain commands, the managed rules keep only plain
forms, and the installer neither offers RTK nor its hook. A sync removes the `rtk` rules it recorded. When it finds an
RTK hook, it prints the command that removes it and changes nothing of the user's.

## Consequences

- No managed rule covers `rtk <command>`, so a kept hook's rewritten commands get no managed `ask` or `deny`. On Pi
  they match the catch-all allow and the classifier never sees them. On Claude Code only auto mode judges them; other
  modes allow them through the bare `Bash` rule. The warning is the only mitigation.
- The verify gate no longer treats `rtk rg` or `rtk read` as inspection: with a kept hook, a rewritten search counts as
  a check attempt and silences the reminder.
- Long output now reaches the context in full, up to the runtime's own limit.
- `tooling/validate/mcp_policy.py` refuses an `rtk` rule.
- Reopen this for a tool that shortens output without losing evidence and without a second set of rules.

## Rejected

- Keeping RTK without the hook: the prefix mandate and the twin rules stay.
- Keeping RTK only for chosen commands: the agent must still learn when output is partial.
- Removing the user's hook during sync: the installer never recorded it.

Evidence: [`tooling/validate/mcp_policy.py`](../../tooling/validate/mcp_policy.py),
[`tooling/install/claude_install.py`](../../tooling/install/claude_install.py),
[`tooling/install/pi_install.py`](../../tooling/install/pi_install.py),
[`tests/install/claude-install-probe.sh`](../../tests/install/claude-install-probe.sh), and
[`tests/install/pi-install-probe.sh`](../../tests/install/pi-install-probe.sh).
