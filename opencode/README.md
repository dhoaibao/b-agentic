# OpenCode runtime

The hand-written parts of the OpenCode runtime, one of three supported runtimes beside Claude Code and Pi
([ADR-059](../docs/decisions/ADR-059-opencode-replaces-pi.md),
[ADR-060](../docs/decisions/ADR-060-three-supported-runtimes.md)). `./install.sh --runtime=opencode` installs it under
`~/.config/opencode`. It passed its live check with two items checked in part (see the record's acceptance table). The
local MCP servers start `bunx`, so start OpenCode from a shell that has it on `PATH`.

The managed subagents require the `anthropic` provider in OpenCode
([ADR-061](../docs/decisions/ADR-061-opencode-anthropic-subagent-models.md),
[ADR-067](../docs/decisions/ADR-067-anthropic-5-6-subagent-models.md)). The installer does not set up the provider.

| Subagents | OpenCode model and thinking variant |
| --- | --- |
| `b-planner`, `b-debugger`, `b-auditor`, `b-reviewer` | `anthropic/claude-opus-5-6#high` |
| `b-researcher`, `b-worker` | `anthropic/claude-sonnet-5-6#medium` |

The installer adds its own permission rules, policies, and MCP servers to `opencode.json`, its kernel block to
`AGENTS.md`, and its files beside them; `--uninstall` removes only what `b-agentic/install.json` records. It regroups
your permission rules so that deny wins over ask and ask over allow, keeps an MCP server of yours that differs from the
managed one, and stops before writing on a commented `opencode.json` or an `opencode.jsonc`. It also sets
`experimental.subagent_depth` to 1, so a subagent cannot start another (OpenCode 2.5.1 has that default, 2.6.7 allows one
level more). To choose another depth, set your own value: every sync and uninstall keeps it, and a sync warns about any
value but 1. A project with its own `experimental` object replaces yours, this value included. The installer refuses before writing
when a file the plugin runs or reads as policy, `b-agentic/auto-mode-rules.json` included, was edited or is not its
own, unless `--force` replaces it after a backup. The manifest records the OpenCode kit version
([REFERENCE.md](../REFERENCE.md)), and the next steps print the helper `PATH` line and any missing tools, as for
Claude Code.

After the sync, on a terminal only (never with `-y`, `--dry-run` or `--uninstall`), it asks `[y/N]` before each of
these, the same way the Claude Code installer does:

- `curl -fsSL https://opencode.ai/v2/install | bash`, and the `rtk`, `codegraph` and Herdr app scripts, each only when
  the tool is missing;
- `rtk init -g --opencode --hook-only --no-patch`, when `rtk` is found and nothing is at `~/.config/opencode/plugins/rtk.ts`. It writes
  only that file, which is RTK's and yours: `--uninstall` leaves it, and `rtk init -g --opencode --uninstall` also
  touches the Claude Code hook, so delete the file to remove the OpenCode plugin alone;
- `herdr-mods`, once the Herdr app and its config home exist.

The RTK plugin rewrites a shell command before OpenCode asks for permission, so auto mode decides on the command that
runs. The cost: `grep`, `cat -n`, `head` and `tail -n` become `rtk grep` or `rtk read` with an option, which auto mode
always sends to a judge, while the form as typed can pass as read-only inspection. A `cat` with no option becomes
`rtk read`, which passes as inspection under the same path checks: a likely-secret file goes to you, and a path outside
the project to a judge.

No status line is installed; b-agentic's is Claude Code only.

A repository's own configuration can remove the plugin. To lock it, add `b-agentic` to `plugins` in
`/etc/opencode/opencode.json` yourself, with sudo; if the plugin then fails to load, OpenCode may treat that name as a
package and install it.

- `bin/` holds the helper wrappers. They set `B_AGENTIC_HELPER_DIR`, so `b-state`, `b-run` and `b-snapshot` take
  `OPENCODE_SESSION_ID` as the lock owner and never an inherited Claude Code or Pi session id. Run stats go to
  `~/.config/opencode/b-agentic/run-stats.jsonl`. The plugin puts this folder first on the shell tool's `PATH`.
- `plugins/b-agentic/` is the guard plugin: likely-secret paths and `.b-agentic` run artifacts on the file tools, an
  ask for worktree removal and for a billed `alexandria` lookup, the verify reminder, and run, spec and shell context.
  It reuses the hook modules of `claude/hooks`, which it loads from `b-agentic/hooks/` beside the `plugins/` folder.
  With OpenCode's `machines` flag on, it refuses `cd`, the machine copy and move tools, and any path that names a
  computer, since it cannot check what they reach.
  A write to an OpenCode or git configuration asks the user. OpenCode runs without a plugin that fails to load, and a
  project configuration can remove it; the rendered `permissions` then ask for every shell command.
- `plugins/b-agentic/plugin-auto-mode.mjs` is auto mode. First, a line that is exactly one listed helper call by bare
  name (`b-run`, `b-state`, `b-snapshot`), with at most one quoted heredoc, is allowed without a judge, so `/b-flow`
  does not stop on its own helpers ([ADR-059](../docs/decisions/ADR-059-opencode-replaces-pi.md#decision) lists what is
  left out). Every other permission ask is decided in this order:
  1. The managed ask and deny lists, also inside `bash -c`, `env`, `rtk` or `git -C`, and any command naming `push` or
     `publish`, go to the user. So do asks of a managed `ask` MCP tool and of anything but `shell`, `webfetch` and
     `websearch`. A read-only specialist asking for anything but `shell` is denied. So do `b-run stats --repos` and
     `b-run stats --evidence --repo`, which print other checkouts' paths or run text: no judge is asked, and a saved
     "Always allow" is raised back to an ask. A listed bare `bash` or `sh` is skipped only when the whole line is one
     script call, such as `bash script.sh`, with plain arguments and optionally `2>&1` and a pipe to `head` or `tail`.
  2. Plain read-only inspection inside the project, run from a folder of the project, is allowed.
  3. Jev answers, then the LLM judge, which also sees the user's own messages. An uncertain answer, an error or a
     timeout ends with the user. A judge's denial tells the agent not to retry the call or reach the same outcome
     another way. Once 3 denials in a row, or 20 in all, have happened in one turn, every later judge denial in that
     turn goes to the user instead. Before that, a judge's allow restarts the run of denials; after it, only the end of
     the turn (idle or abort) clears the count.

  Any project-level OpenCode configuration pauses the judges, because it can send their requests elsewhere or widen
  the permissions. A `b-agentic auto mode:` context line says whether it is active. `b-agentic/auto-mode.json` sets the
  judges, for example `{"jev": {"model": "typesafe/jev-latest", "timeout_ms": 5000}, "judge": null}`; without the file
  the defaults are `typesafe/jev-latest` and `openai/gpt-6-luna`. `b-agentic/auto-mode-rules.json` is rendered; without
  it auto mode is paused.
- Checks: `node tests/opencode/guard-cases.mjs` and `node tests/opencode/auto-mode-cases.mjs` need only node, git and
  ripgrep; `bash tests/opencode/plugin-probe.sh` runs the installed `opencode` against a scripted local model and mock
  judges under throwaway folders, and skips without it.
- The kernel, skills, commands, agents and permissions are rendered from the canonical sources:
  `python3 tooling/generate/registry_sync.py --render opencode --out DIR`. The rendered tree is never committed.
