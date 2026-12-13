# Pi runtime

b-agentic installs Claude Code by default (`./install.sh`) and treats Pi (`./install.sh --runtime=pi`) as an equal
first-class runtime across every main flow under the three-tier feature model
([ADR-030](../docs/decisions/ADR-030-pi-runtime-rendered-at-install.md),
[ADR-032](../docs/decisions/ADR-032-equal-runtimes-three-tier-support.md)). This folder holds the hand-written parts
of the Pi runtime: the helper wrappers, two owned extensions, and the vendored Dracula theme (a Pi-only Tier 3 extra).
Everything else Pi needs (kernel, skills, prompt templates, agents, permission, `b-subagent`, and MCP configuration) is
rendered from the same sources as the Claude Code files when you install, and the rendered tree is never committed.

## Install and remove

Install Pi yourself (`@earendil-works/pi-coding-agent`, 1.6.0 or newer; nothing is pinned) or accept the post-sync
`[y/N]` prompt (`curl -fsSL https://pi.dev/install.sh | sh`). Without an explicit `y` on an interactive terminal
(skipped under `-y`, `--dry-run`, `--uninstall`, non-terminal stdout, or no `/dev/tty`), the installer never installs Pi
or contacts the network, and runs `pi --version` only, to warn below the floor; it never installs npm packages itself
(Pi installs the packages named in `settings.json` on its next start). b-agentic's own sync writes only under
`~/.pi/agent`; interactively after sync, `[y/N]` prompts offer missing `pi` (`curl -fsSL https://pi.dev/install.sh | sh`),
`rtk` (`curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh`), `codegraph`
(`curl -fsSL https://raw.githubusercontent.com/colbymchenry/codegraph/main/install.sh | sh`), and the Herdr desktop
app (`curl -fsSL https://releases.herdr.dev/app/install.sh | sh`), then—every interactive run, once the app and its
config home (`~/.config/herdr-app`, or a non-empty `HERDR_APP_HOME`) exist—`herdr-mods`
(`curl -fsSL https://raw.githubusercontent.com/dhoaibao/herdr-mods/main/install.sh | sh`); a missing
config home only warns to open Herdr once and re-run, and approved vendor installers write outside `~/.pi/agent`.
When `rtk` is found and `~/.pi/agent/extensions/rtk.ts` is absent, a `[y/N]` prompt before `herdr-mods` also offers
RTK's Pi hook (`rtk init -g --agent pi --hook-only --auto-patch`). That extension rewrites `bash` commands to their
`rtk` form and is yours: b-agentic never records or removes it; `rtk init -g --agent pi --uninstall` does
([ADR-056](../docs/decisions/ADR-056-pi-rtk-hook-prompt.md)).

```bash
./install.sh --runtime=pi [--dry-run] [--force] [-y] [--with=ID[,ID]] [--without=ID[,ID]]
./install.sh --runtime=pi --uninstall
./install.sh --runtime=all [--dry-run] [--force] [-y] [--with=ID[,ID]] [--without=ID[,ID]]
./install.sh --runtime=all --uninstall
```

`--runtime=pi` installs only from a local checkout (no `--update`, `--ref` or clone) and writes under `~/.pi/agent`; `--runtime=all` syncs both Claude Code and Pi from a local checkout (preflighting both before writing either, and deduplicating post-sync vendor prompts; see [ADR-034](../docs/decisions/ADR-034-all-runtimes-install.md)). On a terminal without `-y`, `--dry-run`, or `--uninstall` it shows the timeline, optional-component checklist, summary, and confirm prompt (declining leaves `~/.pi/agent` untouched, and non-terminal or plain flags keep plain output); a config file there that is a symlink is written through to its target, wherever that is. See the [operational reference](../REFERENCE.md#pi-runtime) for the layout, ownership rules and refusals.

## What ships from this folder

- `bin/b-state`, `bin/b-run`, `bin/b-snapshot`: wrappers that set `B_AGENTIC_HELPER_DIR` to `~/.pi/agent/b-agentic/bin`, so the
  shared run helpers take the Pi rules (`b-worker` steps per
  [ADR-031](../docs/decisions/ADR-031-pi-worker-steps.md), review gate `reviewer` only), and
  run the Node helpers with bare `node`. `PI_SESSION_ID` is the lock owner.
- The shared helpers from `claude/bin`, with the run CLI's checked-hash bytecode that the installer builds into
  `bin/__pycache__/` ([ADR-040](../docs/decisions/ADR-040-precompiled-run-cli.md)). A bytecode file edited since install is
  refused like every file the wrappers run.
- The agent calls the three wrappers by name: at load the extension puts `~/.pi/agent/b-agentic/bin` first on `PATH`, which
  the shell and child sessions inherit ([ADR-045](../docs/decisions/ADR-045-helpers-on-agent-path.md)). Restart Pi after an
  install; on `command not found` the agent stops and reports. To type the names in your own terminal, see the
  [operational reference](../REFERENCE.md) for the one `PATH` line, which no install writes.
- `extensions/b-agentic/`: the guard (`guard.mjs`) and its Pi entry point (`index.ts`). The guard reuses the Claude Code hook
  modules, so both runtimes judge secret paths, `.b-agentic` writes and shell inspection the same way. It also gates the
  user's `!` shell commands for `.b-agentic` and secret paths, refuses every third-party `subagent*` tool and a
  `b-subagent` call whose child cannot be gated, injects the run context, injects a one-shot Bash tool shell advisory on `session_start` (`startup`,
  `resume`, `new`) and `session_compact` via `context` (using Pi's `getShellConfig` and effective
  `pi.getSettings().shellPath`, noting a different `SHELL`, and failing open without copying Claude's `b-shell-context.mjs`),
  schedules the shared detached CodeGraph session worker (`b-codegraph-session.mjs` + `b_codegraph_worker.py`) on
  `session_start` (`startup`, `resume`, `new`) and `session_compact` inside safe Git worktrees (pinning
  `CODEGRAPH_DIR=.codegraph`, per-job `CODEGRAPH_TELEMETRY=0` / `DO_NOT_TRACK=1`, `CODEGRAPH_FORCE_WATCH=1`, and child
  `core.fsmonitor=false`, proving a valid local index and a confined, filter-free checkout first and otherwise skipping
  silently, then running only incremental `codegraph sync -q <root>` without stopping any daemon or ever running `init`,
  dropping overlapping triggers under a per-worktree Git metadata `flock`, and failing open when `codegraph` is
  missing without changing the prohibition on agents running lifecycle commands),
  and reminds once to verify. It throws, so Pi runs nothing, when the extension API it
  needs is missing. It does not enforce the main session's shell rules: the permission package does, and nothing automated
  proves that package is active, so after an upgrade confirm by hand: ask the model to run `sudo true` with its `bash`
  tool and expect a tool result that reports the permission denial, not a shell error (a `!` or RPC shell command does not
  exercise that package).
- `extensions/b-subagent/`: the `b-subagent` tool (`core.mjs`, its Pi entry `index.ts`, and the rendered `config.json`).

- `themes/dracula.json`: vendored byte-for-byte from `dracula/pi-coding-agent` (MIT License) and installed to
  `~/.pi/agent/themes/dracula.json` as a sha256-tracked managed file. `settings.json` sets `"theme": "dracula"` only
  when `"theme"` is absent (existing user themes stay silently untouched; `--uninstall` removes `"theme"` only while
  it still matches the recorded value).

## Packages

Settings name these npm packages without versions, in this order: `pi-permission-classifier` (judges the asks of the
permission system, so it loads first), `@gotgenes/pi-permission-system` (the permission rules), and
`@juicesharp/rpiv-ask-user-question`. The list lives in
[`references/runtimes.yaml`](../references/runtimes.yaml).

The classifier enables itself in neither place, so the installer does both: it adds `permission-judge` to the
`authorizerChain` of the permission config (after your own links) and creates the classifier's `config.json` as `{}` when
that file is absent. It never replaces an existing one, even with `--force`. With `{}`, by the package's documentation,
the session's chat model judges each ask; run `/permission-model` in Pi to choose another judge. Pi takes the
classifier's allow as final, so the model may approve asks that Claude Code puts to you (a push to a named branch, a
pull request, a tool that changes something outside the project). To switch the judge off, remove every link that names
it from the effective `authorizerChain`: `permission-judge` and the legacy alias `classifier`; that holds until the next
install adds the managed link again, and an uninstall removes it for good. A project-level permission config switches
the judge off for that project only when it sets its own `authorizerChain` (an empty array) and the project is trusted,
since Pi ignores a project config until then. If your settings give the permission system or the classifier any version
spec (a pin, a range or a tag), the installer leaves both alone and warns.
Standalone classifier verdicts were not itemized separately in the 2026-11-23 acceptance confirmation (see [ADR-030](../docs/decisions/ADR-030-pi-runtime-rendered-at-install.md)).

## Delegation: `b-subagent`

The read-only specialists, the `b-reviewer` gate, and `b-worker` run through b-agentic's own tool,
`b-subagent` (`agent`, `task`; [ADR-058](../docs/decisions/ADR-058-owned-pi-subagent-extension.md)). Each call starts
one `pi` process:

```text
pi --mode json -p --no-session -ne -e <guard> -e <permission system> [-e builtin:mcp] [-e <provider>]
   --tools ... --model ... --thinking ... --system-prompt <profile body> --approve|--no-approve
```

The task goes through stdin. `-ne` drops every discovered, configured, and built-in extension, so a child has only what
is named; a missing file refuses the call before a child starts, and Pi exits when a named one fails to load. Built-in
MCP is loaded only for a profile that names an MCP tool, because Pi's `--tools` filters MCP tools only then. The call
waits and returns the child's final text (the start and end are kept past 50 KB). Several calls in one message run at
the same time, at most four children at once. Aborting the call stops the child.

- Profiles come from a trusted project's `.pi/agents/`, else `~/.pi/agent/agents/`. An unknown agent or profile key, a
  blank `tools` list, `allowNestedSubagents` other than `false`, or a read-only agent with `edit` or `write` is refused.
- A provider that an extension registers is declared in [`references/runtimes.yaml`](../references/runtimes.yaml)
  (`b_subagent.providers`; `antigravity` needs `pi-antigravity`, which you install). An unmapped installed package is
  never loaded into a child, so RTK's `rtk.ts` does not rewrite a child's commands.
- To change a read-only agent's model, set it in `~/.pi/agent/settings.json`; `b-worker` takes no override:
  `{"b-subagent": {"agentOverrides": {"b-planner": {"model": "openai/gpt-6.2-sol", "thinking": "high"}}}}`.
- A child's permission `ask` is passed to the parent session and refused when no parent can answer. Whether it reaches a
  live interactive parent is checked by hand, not by a test.
- An MCP server slower than Pi's 10-second first-prompt wait is missing from that child.

### Background runs and resume

- `background: true` returns the child's id at once. It works only for a profile without `edit` or `write` (so never
  `b-worker`) and only in an interactive or RPC session: under `pi -p` or JSON mode no later turn could receive the
  answer. When the child ends, one `b-subagent` message with its answer or failure reaches the session as a follow-up,
  and starts a turn when the session is idle. Background children share the cap of four. Pi hands that message to the
  model as user text, so the child's words are fenced and labelled as its output, not as an instruction.
- `resume: <id>` continues a finished background or resumed child. The tool refuses it unless the id belongs to this
  session, the child succeeded, the agent, profile, override, model, thinking, trust, and folder are the same, its
  session file is still there, and the repository snapshot matches the one taken when it ran (outside a Git repository,
  nothing is resumable). Protected paths are compared by name only and ignored files not at all. That the follow-up is
  the same work and scope stays a kernel rule, as does keeping the id and waiting for a result that gates an action.
- Only these children keep a Pi session, under `~/.pi/agent/b-subagent/sessions/<parent>/<child>/` (mode 0700). It
  holds the task and tool results, like Pi's own session files. It is deleted when the parent session shuts down, which
  also stops children still running; folders a killed parent left are removed after 7 days untouched. Uninstall leaves
  `~/.pi/agent/b-subagent/`.

An install over an earlier `pi-subagents` setup removes the `npm:pi-subagents` entry only when b-agentic added it, and
removes only its unchanged keys from `extensions/subagent/config.json`. If you installed `pi-subagents` yourself it
stays, but the guard refuses its `subagent*` tools.

## Run stats

A finished `b-flow` run appends one numbers-only line to `~/.pi/agent/b-agentic/run-stats.jsonl` when that folder already exists; `~/.pi/agent/b-agentic/run-stats.off` turns it off. The store is separate from Claude Code's, and the install and uninstall leave both files alone ([ADR-035](../docs/decisions/ADR-035-local-run-stats.md), [operational reference](../REFERENCE.md)). `b-run stats --summary` reads this store and Claude Code's, writes nothing, and prints their numbers as one compact JSON line, over all runs and by runtime; `--section repo` or `--section kit` gives them by repository key or kit version instead, and `--since YYYY-MM-DD` keeps the runs from that day on. Each output is bounded so the shell tool shows it whole. `b-run stats --evidence` prints the text of the blockers recorded in the current repository's finished runs, read live and never stored, one bounded page at a time; `--skip N` starts at the `next_skip` of the page before.

Recording stats also remembers this checkout's path in `~/.pi/agent/b-agentic/run-stats-repos.jsonl` ([ADR-037](../docs/decisions/ADR-037-run-stats-repo-registry.md)). `b-run stats --evidence --repo KEY` reads the blockers of another repository registered by either runtime, only when you name its key and only from checkouts that are still yours and still have that key. Forks and template copies that share root commits share a key and are read together. `b-run stats --repos` lists the keys with their paths and is the only command that adds a registered path to its output; printed paths reach the model provider. Blocker text is printed as written and can itself hold paths or project names. `run-stats.off` stops new entries; to forget a checkout, delete its line or the file.

## Checks

- `python3 tooling/generate/registry_sync.py --check` renders Pi in memory and fails on a Claude-only token, an over-budget
  kernel or an agent with an editing tool.
- `tests/pi/guard-cases.mjs` runs the guard cases without Pi; `tests/pi/guard-probe.sh` drives real Pi with a scripted
  offline model (`PI_PROBE_REQUIRE=1` turns a skip into a failure; `PI_PROBE_NPM_DIR` points at a folder whose
  `node_modules` hold the packages).
- `tests/install/pi-install-probe.sh` runs under `scripts/validate-skills.sh --release` against a temporary home.
- `PI_PROBE_NPM_DIR=DIR tests/pi/spike.sh` is the manual spike: run it by hand after every Pi or package upgrade, never in CI.
  `PI_SPIKE_CLASSIFIER=1 PI_SPIKE_MODEL=PROVIDER/MODEL` adds the classifier check with a real model; it prints the verdicts
  for a person to judge.

## Maintenance gate

Because Pi and its three npm packages stay unpinned, run `tests/pi/spike.sh` by hand after every Pi or package upgrade
([ADR-032](../docs/decisions/ADR-032-equal-runtimes-three-tier-support.md)). Any failure blocks claiming Pi main-flow
parity until fixed; demoting or removing Pi requires a new ADR. Known limits and accepted Pi safety divergences are
recorded in [ADR-030](../docs/decisions/ADR-030-pi-runtime-rendered-at-install.md#consequences) and
[ADR-032](../docs/decisions/ADR-032-equal-runtimes-three-tier-support.md#consequences).
