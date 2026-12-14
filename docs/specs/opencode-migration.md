# OpenCode migration: what is done and what remains

Status: draft

Pi is being replaced by OpenCode under [ADR-059](../decisions/ADR-059-opencode-replaces-pi.md), accepted on 2026-12-14.
This spec keeps the order of the work and everything the runs left open, so it does not depend on one machine's run
folders. None of the remaining items is approved for work yet, and the criteria below are proposals.

## Goal

Remove Pi, and keep every known limit of the OpenCode runtime visible until it is fixed or accepted for good.

## Runs

| Run | Work                                                    | Commits                            | State       |
| --- | ------------------------------------------------------- | ---------------------------------- | ----------- |
| 1   | Stop claiming Pi main-flow parity                       | `8bd23714`, `88b4b2f0`             | Done        |
| 2   | Auto-mode spike and ADR-059                             | `87b85ab3`, `7c2b0cfb`             | Done        |
| 3   | Render the OpenCode tree                                | `5a70a102`, `7419445d`             | Done        |
| 4   | Helpers on OpenCode                                     | `1123b522`, `ff2b9ddd`, `99ab17cd` | Done        |
| 5   | Guard plugin                                            | `85a56d1e`, `23783337`             | Done        |
| 6   | Auto mode                                               | `92a05c4a`, `4f4be2bf`             | Done        |
| 7   | `--runtime=opencode` installer                          | `beb0ab3c`, `aea12cdd`             | Done        |
| 8   | Live acceptance, the judge fixes, and accepting ADR-059 | `7aba5980`, `84125740`             | Done        |
| 9a  | Installer parity with Claude Code                       | the commit that adds this row      | Done        |
| 9b  | Remove Pi                                               |                                    | Not started |

The commit that accepts ADR-059 also adds this spec.

## Requirements

### Run 9a: installer parity

The user split run 9 on 2026-12-14 and asked for OpenCode to be on par with Claude Code. The OpenCode installer now
offers the vendor tools and RTK's OpenCode plugin, records the kit version, prints the same next-step hints and result
boxes, and owns its auto mode rules and judge configuration across an interrupted run
([ADR-059](../decisions/ADR-059-opencode-replaces-pi.md#decision)). Still open against Claude Code:

- A commented `opencode.json` or an `opencode.jsonc` stops the install; merging them needs its own run (user decision).
- The RTK plugin makes auto mode judge `grep` and `cat`, which it could allow as inspection when typed plain.
- Not tried live: the vendor scripts themselves, and the RTK plugin in the TUI.

### Run 9b: remove Pi

ADR-059's Decision and the user decisions of 2026-12-14 set this work.

- Delete `pi/`, its installer, guard and tests, and the Pi entry of `references/runtimes.yaml` with its render and
  parity checks.
- `--runtime=all` installs Claude Code and OpenCode, which needs `opencode_install.py` to offer `all_install.py` the
  interface the other two installers do. `--runtime=pi` is refused with a message naming the last commit that has Pi,
  which ADR-059 also records.
- Move `pi/themes` and the other Pi-only entries of the kit path lists to `retired`, and reword the labels that call
  OpenCode retired or removed (`claude_install.py`, `pi_install.py`, `claude/configs/README.md`).
- Leave a `~/.pi/agent` install untouched. Say how to uninstall it, from that commit or by hand from its manifest.
- Update the text that still names Claude Code and Pi as the two runtimes: `AGENTS.md`, `README.md`, `REFERENCE.md`,
  and the "until it is removed" notes in the older decision records.
- Decide whether the run-stats reports keep reading the Pi store, which holds the lines of earlier runs.

### Open after acceptance

- A fixed rule now allows `/b-flow`'s own helper calls without a judge
  ([ADR-059](../decisions/ADR-059-opencode-replaces-pi.md#decision)). A full run with real models has not been repeated
  since, and plan checks and `git` commands are still judged, so a run without a user can still stop.
- Auto mode now sends `b-run stats --repos` and `b-run stats --evidence --repo` to the user without a judge, and the
  judge's instructions name the exception. The new sentence was not tried against a live judge (user decision). Claude
  Code still runs both without a prompt, as [ADR-037](../decisions/ADR-037-run-stats-repo-registry.md) accepts (user
  decision, 2026-12-14).
- The end of a timed-out judge request was not observed, only that the command went to the user.
- `b-reviewer` and `b-auditor` made no MCP call in the live check.
- The `tablepro` MCP server failed to connect (cause not checked), and whether the background service's `PATH` has
  `bunx` is not checked.
- The main session on `gpt-6-luna` recorded a `b-worker` step without `--by`, and the helper accepted it.
- Judge accuracy is not measured, with real commands or on a second model.

The limits of auto mode and of the guard plugin that were known before acceptance are listed in
[ADR-059, Open](../decisions/ADR-059-opencode-replaces-pi.md#open), and the installer's in
[installer and hook input follow-ups](installer-and-hook-follow-ups.md#opencode-installer-follow-ups).

### Older deferred items not listed elsewhere

Recorded by the run reviews on 2026-12-13 and not re-checked since.

- The guard plugin does not check a `glob` pattern or a `grep` `include` for a machine prefix. No evidence that OpenCode
  reads either as a machine path, and neither can write.
- OpenCode's fallback frontmatter parser may rewrite a top-level agent value that holds a colon. No permission impact
  was shown, and rule lines are never rewritten.
- The Claude Code and Pi specialist profile checks trim leading blank lines; whether those loaders do is not checked.
- `tooling/validate/mcp_policy.py` reads list lines in an OpenCode agent body as permission rules. No agent body has
  such a line, and it would fail loudly.

## Acceptance criteria

- AC-1: WHEN `./install.sh --runtime=pi` runs after run 9b THEN it writes nothing and names the last commit that has Pi.
- AC-2: WHEN `./install.sh --runtime=all` runs after run 9b THEN it preflights and installs Claude Code and OpenCode, and
  a refusal in either leaves both unchanged.
- AC-3: WHEN the repository is searched after run 9b THEN no current document or check names Pi as a supported runtime.

## Out of scope

- Fixing the open items above; each needs its own approval.
- Removing a Pi install from a user's machine.
