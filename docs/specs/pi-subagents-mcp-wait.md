# Pi: waiting for `pi-subagents` to start agents that select MCP tools

Status: implemented

The wait ended on 2026-12-22: `pi-subagents` 0.91.0 fixes the defect, the spike passed in two runs on the published
packages with Pi 1.11.0, and Pi main-flow parity is claimed again
([ADR-030, Acceptance](../decisions/ADR-030-pi-runtime-rendered-at-install.md#acceptance) has the versions and limits).
The rest of this spec records the wait as it was.

`pi-subagents` 0.90.0 on Pi 1.10.0 failed to start agents that select MCP tools. Every specialist and `b-worker` selects
one, so Pi main-flow parity was not claimed. The user chose to wait for an upstream fix, with no workaround.

The maintenance gate found it on 2026-12-13 (commit `666907e4`). In the spike run of 2026-12-14 on the published
package, the launch failed with:

```text
Selected built-in MCP tools did not register in the child session
```

According to [pi-subagents PR 3489](https://github.com/nicobailon/pi-subagents/pull/3489), the failure happens while the
MCP server is still connecting: the package waits for a child's servers through a `codemode` call that waits for none on
Pi 1.10.0. That explanation comes from the pull request and was not checked against Pi's source; only a server held back
for 3 seconds was tried here. On 2026-12-14 the pull request was open and 0.90.0 was the newest release.

## Goal

Claim Pi main-flow parity again only when a published release starts such an agent.

## Requirements

- The last section of `tests/pi/spike.sh` starts an agent that selects a tool of the local server
  `tests/pi/mcp-fixture.mjs`, which holds its `initialize` reply for 3 seconds. It needs no model and no network.
- Before judging that agent, the section checks the fixture by itself, a call to its tool from the parent session, and
  an agent without an MCP tool. The same upstream message also appears when a server never connects, so it is read as
  the defect only when all three pass.
- The spike exits non-zero when it sees the defect. It was seen to fail on the published 0.90.0 and to pass on a locally
  patched copy, on Pi 1.10.0 with `@gotgenes/pi-permission-system` 52.0.0.
- A pass can also mean that the child checked after the server had connected, for example on a slow machine, and the
  script cannot tell. So one pass alone does not end the wait.
- A locally patched package does not end the wait. Run the spike against the published releases, for example a folder
  freshly filled with `npm install --prefix DIR` and the four package names, passed as `PI_PROBE_NPM_DIR=DIR`.
- When a newer `pi-subagents` or Pi release appears, or PR 3489 is merged and released, run the whole spike on it.
- The release after 0.90.0 was expected to replace the single `subagent` tool with several tools
  ([changelog](https://github.com/nicobailon/pi-subagents/blob/main/CHANGELOG.md), Unreleased on 2026-12-14). 0.91.0 did,
  and the Pi permission rules follow its tool names.

## Acceptance criteria

- AC-1: WHEN published, unpatched releases say in their notes that they fix the defect THEN `tests/pi/spike.sh` exits 0
  against them in two runs.
- AC-2: WHEN both runs have passed THEN the documents that say parity is not claimed are updated in one change that
  records the versions under test.

## Out of scope

- A workaround in b-agentic: an own subagent extension, a version pin, a copied or patched package.
- Filing or commenting on anything upstream.
