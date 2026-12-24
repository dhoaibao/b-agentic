# ADR-060: Claude Code, Pi, and OpenCode are all supported

- Status: Accepted
- Date: 2026-12-14
- Supersedes: in part [ADR-059](ADR-059-opencode-replaces-pi.md) (OpenCode replacing Pi, the removal of Pi and of
  `--runtime=pi`, and `--runtime=all` pairing Claude Code with OpenCode once Pi is gone) and
  [ADR-034](ADR-034-all-runtimes-install.md) (`--runtime=all` covering two runtimes). The rest of both stays in effect.
- Superseded in part by [ADR-068](ADR-068-opencode-runtime-removed.md): OpenCode is removed, `--runtime=all` covers only
  Claude Code and Pi, and the OpenCode-only decisions below no longer apply.

## Context

[ADR-059](ADR-059-opencode-replaces-pi.md) replaced Pi with OpenCode, because `pi-subagents` 0.90.0 on Pi 1.10.0 cannot
start agents that select MCP tools ([ADR-030](ADR-030-pi-runtime-rendered-at-install.md#acceptance)) and the user wanted
to stop depending on third-party extensions. OpenCode passed acceptance and reached installer parity with Claude Code.
On 2026-12-14, before the run that would remove Pi, the user decided to keep Pi and support all three runtimes, and to
wait for the extension's upstream to fix the Pi main flow instead of working around it.

## Decision

- Claude Code stays the default `./install.sh` runtime. Pi (`--runtime=pi`) and OpenCode (`--runtime=opencode`) are
  both supported, each rendered at install time. Nothing is removed.
- The three-tier parity model of [ADR-032](ADR-032-equal-runtimes-three-tier-support.md) applies to all three runtimes:
  a main-flow feature is shared or adapted, and an exclusive extra needs no parity.
- Pi main-flow parity stays not claimed while `pi-subagents` cannot start agents that select MCP tools. b-agentic adds
  no workaround; the claim returns only after the maintenance gate passes again. It passed on 2026-12-22 with
  `pi-subagents` 0.91.0, so parity is claimed again
  ([ADR-030](ADR-030-pi-runtime-rendered-at-install.md#acceptance)).
- `--runtime=all` installs, syncs, or uninstalls Claude Code, Pi, and OpenCode, from a local checkout with the
  `--runtime=pi` flag restrictions. All three are constructed, checked against each other for destinations that are the
  same file, preflighted, and planned before any of them writes or removes anything, and a refusal in one leaves all
  unchanged. A terminal asks once to proceed, plans again, then applies Claude Code, Pi, and OpenCode.
- OpenCode loads `~/.claude/skills`, so under `--runtime=all` it installs each optional component with skills that
  Claude Code selects in the same run, and each one whose skill stays under `~/.claude/skills` after it.
- The vendor prompts offer each missing tool once and each RTK hook or plugin only when missing, and the Claude Code
  next steps give the one helper `PATH` hint.

## Consequences

- A change to the guard, the helpers, the installers, or a shared prompt now has to be made and checked for three
  runtimes.
- A Pi install still completes and reports no problem of its own, while its specialists and `b-worker` do not start
  until upstream is fixed (fixed in `pi-subagents` 0.91.0; an install that keeps 0.90.0 still has the problem).
- An I/O error while applying leaves the runtimes applied so far; rerunning `--runtime=all`, or `--uninstall`, recovers
  through each manifest's `pending` record.
- The run that would have removed Pi is cancelled.

## Rejected

- Removing Pi as ADR-059 planned: the user wants all three.
- A b-agentic subagent extension or another workaround for the Pi main flow: the user chose to wait for upstream.

Evidence: [`tooling/install/all_install.py`](../../tooling/install/all_install.py) and
[`tests/install/all-install-probe.sh`](../../tests/install/all-install-probe.sh). The OpenCode installer was deleted
with the runtime by [ADR-068](ADR-068-opencode-runtime-removed.md).
