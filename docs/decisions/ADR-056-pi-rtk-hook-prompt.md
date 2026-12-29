# ADR-056: Opt-in RTK hook prompt for Pi

- Status: Superseded
- Superseded by [ADR-076](ADR-076-rtk-removed.md): RTK is removed, so no hook is offered.
- Date: 2026-12-12
- Supersedes: [ADR-033](ADR-033-opt-in-vendor-tool-installs.md) in part (the "Pi never runs `rtk init`" rule)
- Refines: [ADR-034](ADR-034-all-runtimes-install.md) (`--runtime=all` may ask two hook prompts)
- Superseded by [ADR-059](ADR-059-opencode-replaces-pi.md): it concerns only the Pi runtime. [ADR-060](ADR-060-three-supported-runtimes.md) reversed that in part: Pi stays supported beside OpenCode, so this record applies to Pi.
- Note: [ADR-068](ADR-068-opencode-runtime-removed.md) removed the OpenCode runtime; Pi stays supported beside Claude Code, so this record still applies to Pi.

## Context

ADR-033 offers the RTK hook on Claude Code only, so a Pi install gets the `rtk` binary but no rewrite hook. RTK now
ships a Pi extension that `rtk init -g --agent pi` writes to `~/.pi/agent/extensions/rtk.ts`. The extension listens to
Pi's `tool_call` event for `bash`, calls `rtk rewrite`, and replaces the command in place.

## Decision

- On `--runtime=pi` and `--runtime=all`, an interactive run asks
  `Configure RTK Pi hook (rtk init -g --agent pi --hook-only --auto-patch)?`, default No, when `rtk` is found and
  nothing exists at `~/.pi/agent/extensions/rtk.ts`. It comes after the Claude Code hook prompt and before
  `herdr-mods`. The other ADR-033 conditions for skipping prompts and handling failures apply.
- The hook is detected by that path, because `rtk init --show` does not report it.
- `rtk` runs without `PI_CODING_AGENT_DIR`. With it set, `rtk` treats the folder as shared with Oh My Pi and keeps an
  extra state file, and the installer refuses any Pi folder but the default, so the target is the same.
- `~/.pi/agent/extensions/rtk.ts` is the user's: b-agentic never records, changes, or removes it. Remove it with
  `rtk init -g --agent pi --uninstall`.

## Consequences

- Pi runs `tool_call` handlers in extension load order and does not check permissions again after a handler changes the
  input. The managed Pi rules give a push, destructive, or commit-identity command the same verdict with and without
  `rtk` in front (checked by `tooling/validate/mcp_policy.py`), so either order applies a rule to one of the two forms.
  The missing second check is accepted. The order of RTK's extension against the permission extension was not
  established.
- The b-agentic guard is unaffected: it does not judge `bash` calls at `tool_call`, and its `!` command checks use the
  separate `user_bash` event.
- Pi's permission rules are not read by `rtk rewrite`, so on a machine without Claude Code settings `rtk` rewrites
  commands that Pi's rules deny or ask about, and the rules still match the `rtk` form.

## Rejected

- Installing the hook without asking: it writes a user-owned extension that changes every `bash` command.
- Detecting with `rtk init --show`: its output has no line for Pi.
- Passing `PI_CODING_AGENT_DIR` through: it only adds a warning and a state file.

Evidence: [`tooling/install/vendor_tools.py`](../../tooling/install/vendor_tools.py),
[`tests/install/claude-install-probe.sh`](../../tests/install/claude-install-probe.sh),
[`tests/install/pi-install-probe.sh`](../../tests/install/pi-install-probe.sh), and
[`tests/install/all-install-probe.sh`](../../tests/install/all-install-probe.sh).
