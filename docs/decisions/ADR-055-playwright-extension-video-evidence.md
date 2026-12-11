# ADR-055: An optional Playwright extension server and video QA evidence

- Status: Accepted
- Date: 2026-12-11
- Supersedes: none

## Context

The shipped `playwright` server is isolated and headless: the user cannot watch it, it starts
without the user's browser profile, and it has no video tools. The user wants to test a change
in their own browser, watch the run, and send a video of it to other people. Playwright MCP
offers `--extension` (a running Chrome or Edge through the Playwright MCP Bridge extension)
and the `devtools` capability, which adds video recording.

## Decision

- Ship a second server, `playwright_ext` (`--extension --caps=testing,devtools`), as the
  optional component `playwright-ext`, off by default. The `playwright` server is unchanged.
- Classify its tools shared with `playwright` the same way. The video tools are
  `trusted-mutation`; tracing, highlight, annotate, resume, and recorded-user-action tools ask.
  `browser_file_upload`, `browser_drop`, and `browser_run_code_unsafe` ask as before.
- The template stores no `PLAYWRIGHT_MCP_EXTENSION_TOKEN`, so the extension asks the user to
  approve each connection. A user may add the token to their own entry.
- No specialist or `b-worker` profile may receive a tool of any Playwright server.
- Video evidence is a requested-only mode of `b-browser`, not a new skill: one chapter per
  acceptance criterion, artifacts under the approved evidence root, a summary file, no secrets
  or customer data on screen, and no upload by b-agentic. `b-qa` only cites the paths.

## Consequences

Accepted risks, by the user's decision:

- The auto-allowed navigate, click, type, evaluate, tab, and network tools run in a real
  signed-in profile, which can reach intranet sites, and a prompt-injected page could steer
  them. ADR-001's note that the isolated headless profile limits stored-credential exposure
  does not hold here. The mitigation is a dedicated profile with test accounts only, which
  b-browser confirms with the user; nothing enforces it.
- `browser_start_video` writes its `filename` without a prompt; only prompt guidance keeps it
  under the approved root.
- On Pi, a permission classifier may answer an ask rule without a prompt (ADR-032).
- The live MCP probe of `b-agentic-audit` starts this server too.

Live behavior in a browser, including the extension connection and the recorded video, is
verified only by the user.

Evidence: [`references/mcp_operations.yaml`](../../references/mcp_operations.yaml),
[`skills/b-browser/prompt.md`](../../skills/b-browser/prompt.md), and
[`tooling/validate/mcp_policy.py`](../../tooling/validate/mcp_policy.py).
