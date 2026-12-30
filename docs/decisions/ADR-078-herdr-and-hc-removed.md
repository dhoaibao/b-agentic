# ADR-078: Herdr install prompts and `hc`/Herdr guidance are removed

- Status: Accepted
- Date: 2026-12-30
- Supersedes: [ADR-051](ADR-051-herdr-install-prompts.md); in part [ADR-001](ADR-001-b-agentic-design-record.md) (the peer agent messaging section and the Herdr install prompts)

## Context

The kernel told the agent which of two tools, the `herdr` skill or `hc`, to use when the user asked agents to talk to
each other. An interactive install offered the Herdr desktop app and `herdr-mods`. The user asked to remove both. They
were last present at commit `840eba5f`.

## Decision

- The kernel's "Peer agent messaging" section is deleted, on Claude Code and Pi. Nothing replaces it.
- The installer offers only the missing `claude`, `pi`, and `codegraph`. It asks and warns nothing about Herdr and no
  longer reads `HERDR_APP_HOME`.
- As in [ADR-069](ADR-069-datagrip-tablepro-excalidraw-removed.md), nothing warns about what stays on a machine.

## Consequences

- Nothing is uninstalled: an installed Herdr, `herdr-mods`, or `hc` stays the user's to keep or remove.
- The next sync replaces the managed kernel block, which drops the section. Text the user wrote stays.
- An agent gets no hint about messaging other sessions, so a user who wants it names the tool.

Rejected: a generic messaging section without tool names, which would name no way to act; and a leftover warning like
the RTK one, since a Herdr install does not change how b-agentic behaves.

Evidence: [`references/kernel.template.md`](../../references/kernel.template.md),
[`tooling/install/vendor_tools.py`](../../tooling/install/vendor_tools.py), and
[`tests/install/claude-install-probe.sh`](../../tests/install/claude-install-probe.sh).
