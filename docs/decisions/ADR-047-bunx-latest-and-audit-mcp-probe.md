# ADR-047: `@latest` on every `bunx` MCP server, and a default live tool-list probe in `b-agentic-audit`

- Status: Accepted
- Date: 2026-12-01
- Supersedes: none; refines [ADR-001](ADR-001-b-agentic-design-record.md) (MCP configuration and its verification) and
  [ADR-046](ADR-046-firecrawl-browser-actions-accepted-risk.md) (how a new upstream argument is noticed)

## Context

The managed template ran four `bunx` servers by bare package name. On a machine with a Bun global install, a bare
`bunx firecrawl-mcp` ran 3.24.0 while `bunx firecrawl-mcp@latest` ran 3.42.0, seen in a tool listing on 2026-12-01.
The MCP policy and ADR-046 had been checked against 3.42.0, and nothing reported the version that ran.

`b-agentic-audit` treated a live schema probe as a step that needed its own approval, and the repository had no tool
for it: `tooling/validate/mcp_probe.py` printed a pass without starting anything. So policy drift was found only by
hand.

## Decision

- Every `bunx` server in the managed template names its package with `@latest`, and `mcp_policy.py` fails on one that
  does not. Versions stay unpinned.
- `tooling/validate/mcp_probe.py --live` sends only `initialize`, `notifications/initialized`, and `tools/list`. It
  compares live tool names with the MCP policy and the agent allowlists, and prints argument names of auto-allowed and
  unclassified tools for the ADR-046 check. It stores no baseline and prints no server description, raw error, or URL.
- A stdio server gets `PATH`, `HOME`, `LANG`, `TMPDIR`, and only the variables its own template entry declares; an HTTP
  server gets only its own header values. A server with an unset variable is not started or contacted. Stored logins are
  never read, so an OAuth server is skipped. CodeGraph is never started. Only one same-origin `307` or `308` redirect is
  followed.
- Running `b-agentic-audit` authorizes the main session to run that probe once, after the freshness gate, with no
  separate approval question. The read-only `b-auditor` child only assesses the output. A tool call, a stored login, or
  any other live check still needs approval.
- An `unverified` server limits the verdict to `READY WITH FOLLOW-UPS`. A server skipped by design does not block
  `READY FOR PR`.
- The default validation suite runs only the probe's self-test, against fake servers and loopback fixtures.

## Consequences

- A start of a `bunx` server may run a release published moments earlier, with that server's API key and without review.
  The user accepts this risk.
- Each audit runs those releases with real keys. The environment filter limits the variables a server is handed, not
  what its process can read: it runs as the user, with `HOME`, so it can read the user's files.
- The audit also downloads the packages of optional servers that the user did not select.
- A reinstall moves an entry the installer still records as its own to `@latest`. An edited or unrecorded entry is kept
  with a warning, so its owner changes it by hand.
- The probe ignores a user's own entry settings, such as a self-hosted endpoint, and does not follow HTTP proxy
  variables. It checks names, not behaviour: an argument with new effects still needs a person to notice it.
- Rejected: updating or removing a user's global installs (they drift again, or break other uses); pinning exact
  versions (every upgrade becomes a repository change); keeping the per-run approval question; placeholder keys only
  (a listing may differ by key); reading stored logins (the audit would handle a credential file); prose instructions
  without a script (each audit would write its own probe); letting the `b-auditor` child run it (the child is read-only
  and runs no lifecycle or authentication action); a stored schema baseline (not requested, and one more file to keep
  current).

Evidence: [`claude/configs/mcp.base.json`](../../claude/configs/mcp.base.json),
[`tooling/validate/mcp_probe.py`](../../tooling/validate/mcp_probe.py),
[`tooling/validate/mcp_policy.py`](../../tooling/validate/mcp_policy.py),
[`skills/b-agentic-audit/prompt.md`](../../skills/b-agentic-audit/prompt.md), and
[`skills/registry.yaml`](../../skills/registry.yaml).
