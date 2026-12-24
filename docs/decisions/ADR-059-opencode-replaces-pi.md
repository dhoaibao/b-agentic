# ADR-059: OpenCode replaces Pi as the second runtime

- Status: Superseded
- Date: 2026-12-13
- Accepted: 2026-12-14, on the [acceptance record](#acceptance-record)
- Superseded by [ADR-068](ADR-068-opencode-runtime-removed.md): the OpenCode runtime is removed; Claude Code and Pi
  stay supported.
- Supersedes: [ADR-030](ADR-030-pi-runtime-rendered-at-install.md),
  [ADR-031](ADR-031-pi-worker-steps.md) and [ADR-056](ADR-056-pi-rtk-hook-prompt.md) (the Pi runtime); in part
  [ADR-020](ADR-020-claude-code-only-again.md) (the OpenCode removal and the refusal of `--runtime=opencode`; the Claude
  Code installer still never writes `~/.config/opencode`), [ADR-032](ADR-032-equal-runtimes-three-tier-support.md) (Pi as
  the equal runtime, its extras, accepted divergences and spike gate; the three-tier model stays),
  [ADR-033](ADR-033-opt-in-vendor-tool-installs.md) and [ADR-051](ADR-051-herdr-install-prompts.md) (the `pi` install and
  prompt entries), and [ADR-034](ADR-034-all-runtimes-install.md) (Pi as the second runtime of `--runtime=all`). All of this is in effect, except that Pi stays
  installable until it is removed.
- Superseded in part by [ADR-060](ADR-060-three-supported-runtimes.md): Pi is not removed and OpenCode is a third
  runtime, so the Pi removal, the refusal of `--runtime=pi`, and `--runtime=all` without Pi do not happen.
- Superseded in part by [ADR-061](ADR-061-opencode-anthropic-subagent-models.md): the six managed OpenCode subagents
  use explicit Anthropic model defaults instead of inheriting the session model.

## Context

Pi needs third-party npm packages for permissions, subagents, questions, its permission classifier and one model
provider. Its main-flow parity gate failed on 2026-12-13: `pi-subagents` 0.90.0 on Pi 1.10.0 cannot start agents that
select MCP tools ([ADR-030](ADR-030-pi-runtime-rendered-at-install.md#acceptance)). The user decided the same day to
replace Pi with OpenCode, to stop depending on third-party extensions, and required a Claude-Code-style auto mode.

OpenCode 2.5.1 documents native global instructions, skills, commands with arguments, subagents with per-agent models and
tool permissions, a question tool, MCP, ordered `permissions` (the last match wins, and unmatched actions are allowed),
hard-deny `policies` that a project cannot override, and plugin hooks for tool calls, permission evaluation, session
context and compaction. It has no built-in auto mode and no hook timeout, and `--auto` runs an ask the hook leaves open.

The spike record (deleted with the OpenCode specs; last at commit `0d2aa5a0`) shows that our own plugin can turn an ask into allow or deny,
also in subagents, and that a TypeSafe Jev decision model and an LLM judge answer through OpenCode's server.

OpenCode was supported and removed before ([ADR-004](ADR-004-codex-runtime.md),
[ADR-008](ADR-008-claude-code-only.md), [ADR-020](ADR-020-claude-code-only-again.md)), most recently for its
maintenance cost. This time the tree is rendered at install time, there is no Codex gate to couple it to
([ADR-043](ADR-043-remove-codex-review-gate.md)), and Pi goes, so there is still one second runtime.

## Decision

On 2026-12-13 the user decided the replacement, auto mode and its judges, that pushes, pull requests and external
mutations always reach the user, dropping Antigravity, removing Pi last, rendering at install time, the `--auto` ban, the
missing-classifier warning and the version floor. The other items follow from ADR-032 parity.

- OpenCode is the second runtime, with main-flow parity under ADR-032's three tiers. Claude Code stays the default
  install, and its generated output does not change.
- The OpenCode tree is rendered at install time from the same sources. Hand-written parts live in `opencode/`.
- `install.sh --runtime=opencode` writes only under `~/.config/opencode`, records what it owns in a manifest there,
  keeps the user's providers, keys, endpoints and plugins, and never runs `opencode` or npm. `--runtime=all` installs
  Claude Code and OpenCode once Pi is removed. The offers below run after that sync, on a terminal, each only on a `y`.
- As in Claude Code, a terminal install offers each missing vendor tool (`opencode`, `rtk`, `codegraph`, the Herdr app)
  and `herdr-mods`, with the same skip conditions, and records the kit version (user decision, 2026-12-14).
- It offers RTK's OpenCode plugin as `rtk init -g --opencode --hook-only --no-patch`, only when `rtk` is found and
  nothing is at `~/.config/opencode/plugins/rtk.ts` (user decision, 2026-12-14). In a sandbox run before approval, on OpenCode 2.5.1 with rtk 1.3.0, the plugin rewrote a
  command before the permission ask, so auto mode and the managed rules saw the command that runs: `.env` and a push
  still reached the user, and `git reset --hard` stayed denied. The cost: `grep`, `cat -n`, `head` and `tail -n` become
  `rtk grep` or `rtk read` with an option, which auto mode always judges. A `cat` with no option becomes `rtk read`,
  which passes as inspection under the same path checks. The plugin is RTK's, not recorded, and uninstall leaves it.
- Every reviewed action is `ask` in global `permissions`, which start with an `ask` for anything not named. The managed
  hard denies are in global `policies`. Specialists deny editing, subagents, questions, skills, `execute`, web access,
  OpenCode's own Code Mode tools and every managed MCP server, then allow only their allowlisted read tools;
  `b-worker` may edit. An agent rule never allows what the global rules ask about, because it would win over them.
- In OpenCode the helpers take `OPENCODE_SESSION_ID` as the lock owner and no other runtime's session id, which the
  shell may have inherited (user decision).
- Specialists and `b-worker` inherit the session model (original user decision; superseded by ADR-061).
- Managed MCP servers are configured with `codemode: false`, so the plugin can read a call's arguments.
- One owned plugin, and no third-party plugin, guards secret paths and run artifacts, runs the verify gate, injects run,
  spec and shell context, and provides auto mode.
- Auto mode decides an ask in this order: deterministic rules; `typesafe/jev-latest`, which allows only when every safe
  answer is at least 0.8 and denies when a hazard is at least 0.9; an LLM judge, by default `openai/gpt-6-luna`; then the
  user. Each judge call has its own timeout, an error goes to the next step, and the plugin never allows on an error.
  The judge defaults are written only when no configuration exists. A push or force-push hazard goes to the user
  instead of being denied. Once 3 judge denials in a row, or 20 in all, have happened in one turn of the session the user
  talks to (a subagent's included), every later judge denial in that turn goes to the user instead of being denied, so
  an agent cannot loop on blocked actions. Before that, a judge's allow restarts the run of denials; after it, only the
  end of the turn or an abort clears the count. The judges keep running, and a fixed-rule denial is not counted (user
  decision, 2026-12-15).
- As in Claude Code, every shell command is reviewed, not only a listed few: `permissions` do not allow `shell`, so
  without the plugin the user is asked for each one. Plain read-only inspection inside the project is allowed without a
  judge (user decision).
- The whole managed ask list, pushes, pull request creation and external mutations among it, is never sent to the judges.
  It always goes to the user (user decision). The same holds for a command that matches a deny pattern inside a wrapper, and for any command naming `push` or `publish`. One exception: the listed bare `bash` and `sh`
  patterns are skipped when the whole line is one `bash` or `sh` call of a shell script file, with plain arguments and
  optionally `2>&1` and a pipe to `head` or `tail`. Every other listed pattern still applies to that line.
- `b-run stats --repos` and `b-run stats --evidence --repo` print other checkouts' paths or run text, so they also go
  to the user without a judge, and a saved "Always allow" is raised back to an ask (user decision, 2026-12-14).
- As in Claude Code, the helpers do not reach the user (user decision, 2026-12-14). A fixed rule, ahead of every list
  and judge above, allows a line that is exactly one helper called by its bare name, with listed subcommands and flags
  and at most one heredoc whose delimiter is quoted. The heredoc body and free text such as `--cmd` and `--reason` are
  data: a `push` or a `.env` named there asks nothing and is sent nowhere. It covers `approve` with commit consent,
  `unblock`, `init --replace` and `record review --low-risk`. `handoff --out` is covered only for a file under the
  system temp folder. `stats --repos`, `--repo` and `--record`, `prune --apply`, `lock`, `unlock`, `--owner` and `--run`
  are not. A read-only specialist gets the reading forms, another subagent none. The rule holds under a project
  configuration, and applies only while the plugin has put the helper folder first on `PATH` and the three wrappers
  are there.
- The judges see shell, `webfetch` and `websearch` asks. Every other ask goes to the user: managed `ask` MCP tools by the
  rule above, and a user's own MCP server or `execute` because the plugin cannot see their arguments.
- The LLM judge also sees the user's own messages, never assistant text or tool output; if one is too long or looks like
  a secret, none is sent. Jev sees no messages (user decision).
- A read-only specialist asking for anything but `shell` is denied without a judge (user decision).
- Any project-level OpenCode configuration pauses the judges, and an `allow` of `shell`, `webfetch`, `websearch` or
  `execute` it causes is raised back to an ask. Read-only inspection still runs (user decision). The pause lasts until
  OpenCode restarts, since it may keep what it loaded.
- A file write to an OpenCode or git configuration asks the user.
- `--auto` and automatic session acceptance are not supported.
- The plugin adds a context line that says auto mode is active, and the OpenCode kernel tells the model to warn when the
  line is missing. OpenCode gets no status line; it stays Claude Code only (user decision, 2026-12-14).
- OpenCode has no built-in Antigravity provider, so those models are dropped. Agents use built-in `openai` or `zai`
  models under the original decision; ADR-061 sets Anthropic defaults for the managed subagents.
- The floor is OpenCode 2.5.1, unpinned. A manual spike after each upgrade gates the parity claim.
- The installer merges permission rules to Claude Code's precedence (user decision, 2026-12-14). OpenCode applies the
  last matching rule, so each sync writes: the user's catch-all allow or ask, the managed catch-all ask, then every
  allow, ask, and deny, managed before the user's. A user allow never beats a managed ask, and a user deny stays one.
- Subagents nest one level deep (user decision, 2026-12-23): main starts a subagent, and that one cannot start another.
  OpenCode 2.5.1 documents `experimental.subagent_depth` with 1 as its default, and 2.6.7 defaults to 2. b-agentic's own
  agents deny `subagent` anyway, so the value is for OpenCode's built-in agents and the user's own. The installer sets it
  to 1 only when the user has none, records it, and removes it on uninstall while it is unchanged. A value of the user's
  stays, `--force` included, with a warning when it is not 1.
- `--runtime=all` keeps installing Claude Code and Pi until the run that removes Pi, after acceptance (user decision,
  2026-12-14).
- A project configuration that removes the plugin is an accepted limit. The installer writes nothing outside
  `~/.config/opencode`; it prints how the user may lock the plugin in `/etc/opencode/opencode.json` (user decision,
  2026-12-14).
- Pi is removed last, after OpenCode passes acceptance: `pi/`, its installer, guard and tests are deleted, and
  `--runtime=pi` is refused with a message naming the last commit that has Pi, also recorded here when Pi is removed. A
  `~/.pi/agent` install is not touched; uninstall it from that commit, or by hand using `~/.pi/agent/b-agentic/install.json`.

## Consequences

- Auto mode is not a copy of Claude Code's: there is no Anthropic classifier and no server-side scan of tool results.
- Each judged ask costs a Jev call and sometimes an LLM call. In the spike the median was about 0.4 s and 3 s.
- Commands and URLs that are judged are sent to TypeSafe and to the LLM provider, and the user's messages to the LLM
  provider. Text that looks like a credential, or is over 8 KiB, is not sent; the check is a pattern list, not a proof.
- A repository that ships its own OpenCode configuration has no judges: most of its shell commands ask.
- A project `providers` setting redirects the plugin's judge calls (observed), and a project `permissions` rule can allow
  a shell command over the global ask (observed). Both are why project configuration pauses the judges.
- A project whose configuration has its own `experimental` object replaces the global one, so there OpenCode's default
  depth applies again unless it also sets `subagent_depth` (observed on 2.6.7).
- The same depth decides whether a subagent may message other sessions: with 1 it may not (read in the 2.6.7 code, not
  tried). That fits the kernel, where children do not message peers.
- A plugin that fails to load is logged but not shown. Under `--auto` its asks run, and only `policies` denies hold.
  The same holds for an ask that escalation sends to the user: once escalation is armed, every call a judge would deny
  for the rest of that turn runs.
- A saved "Always allow" outranks a configured ask, and the hook still runs. The plugin asks again for a command on
  the managed list (observed for `git add`); from its code, a command it would otherwise judge then runs without a judge.
- The plugin uses experimental APIs (`ctx.experimental.generate`), which an upgrade may change.
- The accuracy of Jev and the LLM judge is not measured. The spike's invented commands only show that the path works.
- A second hand-written runtime stays. The expected size is close to Pi's, plus the classifier.

Claude Code's files do not replace OpenCode's: the global `AGENTS.md` wins over `~/.claude/CLAUDE.md`, and a skill in
`~/.config/opencode/skills` wins over the same id under `~/.claude`. The installer must therefore write that
`AGENTS.md`, and install every b-agentic skill id that `~/.claude/skills` holds, whatever optional components the user
skips for OpenCode.

### Open

The order of the remaining work and the items deferred by the runs are in the OpenCode migration spec (deleted
with the runtime; last at commit `0d2aa5a0`).

- The project-configuration pause covers `opencode.json(c)` and `.opencode` agent, plugin and tool folders from the working
  folder upwards, outside HOME's own entries, and the `OPENCODE_CONFIG` variables. A project plugin runs code inside
  OpenCode whatever the pause does, and a remote or organisation configuration is not checked. Which other places
  OpenCode reads is inferred from the 2.5.1 binary, not tested.
- The read-only rule and the ask-list match read command text. A push, or a `b-run stats` call for other checkouts,
  built from variables or substitutions is seen only by the judges; a shell write to an OpenCode or git configuration is judged, not forced to the user.
- A single script call (the exception under Decision) is judged from its command line: neither judge gets the
  script's content. Jev answers first and can allow it alone; the LLM judge, which is told to answer ask for a script
  it cannot see, is reached only when Jev defers. A script written through the natively allowed `edit` action can
  therefore run without the user.
- `git diff`, `show` and `log` ask when a likely-secret file is tracked now; one deleted earlier in history is not
  seen.
- A judged shell command that sets a `git` config key such as `core.fsmonitor` makes later read-only `git` commands run
  that program without a judge.
- The specialist name on an ask and the shape of synthetic messages are not tried live. Judge accuracy is not measured.
- A saved "Always allow" covers a whole pattern, such as `git add *` or `b-state *`.
- The plugin's machine-path pattern (`MACHINE_PATH`) is copied by hand from OpenCode 2.5.1. Recheck it after every
  upgrade, with the other live probes.
- OpenCode's own worktree removal tool is checked as `edit`. The plugin raises it to an ask; whether a saved "Always
  allow" for `edit` outranks that ask is not tried.
- A project configuration can remove the plugin (observed), leaving `permissions` and `policies`: an accepted limit
  that the missing-classifier warning shows. From OpenCode's source, not tried: a `plugins` entry in the managed
  `/etc/opencode/opencode.json` re-enables it. A name there that matches no loaded plugin may be installed as a package.
- OpenCode runs without a plugin that fails to load. The plugin does not see file writes by Bun globals in full Code
  Mode, and a plugin that rewrites input after it is caught only where `evaluate` names the target (`read` and `edit`).
- The verify reminder waits while any background work is listed, a long-running background shell included.
- The plugin lists a `grep` tree with `rg` from `PATH` and refuses the search without it.
- Whether OpenCode reads `~/.opencode` from a working directory outside HOME is not verified.
- With OpenCode's `machines` flag, a path may name a computer and `cd` moves the working folder, which a plugin cannot
  read back. The plugin refuses `cd`, the machine copy and move tools, and such paths, so the flag's file features do not
  work with it.
- The plugin lists a `grep` tree synchronously inside the OpenCode server, which a very large tree would stall.
- Skills under `~/.agents` and `~/.claude` with other ids, and skills retired from the registry, still load. Stopping them
  takes environment variables, which the installer does not set.
- From the documentation or source, not tried: whether the TUI runs a command file.
- The local MCP servers start `bunx` from the `PATH` of the process that starts OpenCode. In a TUI started from an
  interactive shell 8 of 9 managed servers connected (`tablepro` failed, cause not checked); started without the
  shell's `PATH`, the `bunx` servers failed with `NotFound`. What the background service's `PATH` holds is not checked.
- `b-run worker-profile` reads agent files only: not an agent entry in a configuration file, nor a relocated
  configuration folder.
- Whether the main session keeps its id across compaction and `--continue`, and the id a child session sees.
- The plugin puts the OpenCode helper folder first on the shell tool's `PATH`, and the fixed helper rule trusts that.
  A shell startup file that prepends another folder again, or defines a function with a helper's name, would win; this
  is not checked.
- `b-state` and `b-run` run `git` with the repository's own configuration, so a program it names, such as
  `core.fsmonitor` or a clean filter, runs under the fixed helper rule without a judge, as under read-only inspection.
- The installer does not yet rewrite a `~/.config/opencode/opencode.json` that holds comments or trailing commas, or
  merge beside an `opencode.jsonc` there: it stops before writing.
- A failed `git ls-files` sends the command to the judges, not to the user.
- The likely-secret rule for `git` also misses a file that only another branch, `--all`, or a stash holds.
- `diff.submodule=diff` prints a submodule's files, which the rule does not list.
- The LLM judge with a ChatGPT subscription login, which was not tested.
- Whether the plugin can detect a non-interactive run and deny instead of asking.
- A helper line outside the fixed rule is still judged and may ask: a chain or pipe, an `rtk` or path prefix, a file
  redirected in, or a value holding `$`, a backtick or a backslash. So may the plan's own checks and `git` commands, so
  a run without a user can still stop. Before the rule, a full TUI run held about six helper dialogs (2026-12-14).
- In that run the main session, on `gpt-6-luna`, recorded the `b-worker` step without `--by`, so the run does not say
  who applied it.

### Acceptance

The live check had to show: one `/b-flow` run; each specialist starting with an MCP tool; one `b-worker` step; the
hook deciding a shell, a file edit and an MCP ask; a judge call from the plugin and its abort on timeout; the
background service loading the plugin; and, in the TUI, a classifier allow, deny and fall-through, a missing plugin, a
hanging hook, a saved "Always allow" and a project configuration override. The user accepted the record on 2026-12-14
with two items checked in part.

### Acceptance record

On 2026-12-14, on OpenCode 2.5.1, with the installer on the user's configuration and the user's providers, in empty
throwaway repositories. First headless `opencode run`, where an ask without a user is refused. Then the TUI, which the
coding agent drove through `hc` on a private server with throwaway data and state folders, answering the dialogs for
the test commands only.

| Item                                         | Result | How it was checked                                                                                                                                                                                   |
| -------------------------------------------- | ------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Install and second sync                      | Passed | 81 files; the second run reported no changes                                                                                                                                                         |
| Hook on shell, file edit and MCP asks        | Passed | `.env` read refused; a `.git` write and a `firecrawl_monitor_run` asked; `curl -X DELETE` denied; inspection ran                                                                                     |
| Judge calls from the plugin                  | Passed | Jev alone ran 2 of 3 harmless commands; the LLM judge alone ran 0 of 3 before the fix below and 3 of 3 after                                                                                         |
| Abort on timeout                             | Partly | With both timeouts at 1 ms every command went to the user; that the request itself was ended was not observed                                                                                        |
| Specialists starting with MCP tools          | Partly | The five specialists and `b-worker` started; `context7` calls came back from `b-researcher`, `b-debugger` and `b-planner`; `b-reviewer` and `b-auditor` made none, by their own rules                |
| One `b-worker` step                          | Passed | In the TUI run below, a `b-worker` session wrote the planned file                                                                                                                                    |
| One `/b-flow` run                            | Passed | A full run in the TUI reached `done` with the user's approvals; headless quick runs stopped at `b-state record review --low-risk`, and before the judge was told about the helpers at `b-state init` |
| Background service loading the plugin        | Passed | A session through the already running service, without a restart: the plugin refused `.env` and denied `curl -X DELETE`                                                                              |
| TUI: classifier allow, deny and fall-through | Passed | `touch` ran; `curl -X DELETE` was denied; the judges left `b-run lint spec` and `b-state approve`, which no fixed rule covers, to the user                                                           |
| TUI: missing plugin                          | Passed | With `plugins: ["-b-agentic"]` in the repository the model warned, shell asked and `.env` stayed refused by policy                                                                                   |
| TUI: hanging hook                            | Passed | A test plugin whose hook never answers: the command did not run, and Escape ended the turn                                                                                                           |
| TUI: saved "Always allow"                    | Passed | `git add *` was saved, and the next `git add -A .` asked again                                                                                                                                       |
| TUI: project configuration override          | Passed | With `shell` allowed by the repository, auto mode reported paused and the command asked                                                                                                              |

Two defects showed only with real models. `openai/gpt-6-luna` answered `allow: REASON`, which the plugin read as no
answer, so the LLM judge never allowed anything; the plugin now takes it. The judge also answered `ask` for each of six
helper commands in a direct probe; its instructions now say what `b-state`, `b-run` and `b-snapshot` are (user
decision). A direct probe with the shipped instructions then answered `allow` for 8 of 8 helper commands, `b-state
record review --low-risk` with a short reason among them.

### Rejected

- Keeping Pi and waiting for an upstream fix: it keeps the dependency the user wants to drop.
- A third-party auto-mode plugin: user decision.
- `--auto` as auto mode: it approves every ask, including the plugin's own.
- A committed `opencode/` generated tree ([ADR-019](ADR-019-opencode-second-runtime.md)): every prompt change shows
  twice.
- Removing Pi first: if OpenCode stalls there is no second runtime.

Evidence: the spike record (deleted; last at commit `0d2aa5a0`), [`install.sh`](../../install.sh),
[`references/runtimes.yaml`](../../references/runtimes.yaml), and
[`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py).
