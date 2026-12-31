# b-agentic operational reference

[Back to the public overview](README.md)

How to install, run, and remove b-agentic on Claude Code (the default) and on [Pi](#pi-runtime).
The reasons behind these rules are in the [decision records](docs/decisions/README.md).

OpenCode and Antigravity are no longer supported. The installer does not touch an install that an earlier
release left behind; remove it as [ADR-068](docs/decisions/ADR-068-opencode-runtime-removed.md) (OpenCode) or
[ADR-027](docs/decisions/ADR-027-antigravity-runtime-removed.md) (Antigravity) describes. A leftover
Antigravity hook that fails blocks every tool there.

## Install and lifecycle

```bash
git clone https://github.com/dhoaibao/b-agentic.git && cd b-agentic && ./install.sh
```

Install the tools in [install prerequisites](docs/runbooks/install-prerequisites.md) first; a Claude Code
install refuses to start without Bun. Restart Claude Code after every install. Running the installer again is
safe. It has no `--help`, so these are its options:

| Option                                | Effect                                                                           |
| ------------------------------------- | -------------------------------------------------------------------------------- |
| `--dry-run`                           | Print the plan and change nothing                                                |
| `-y`, `--yes`                         | Ask nothing and use the defaults                                                 |
| `--with=ID[,ID]`, `--without=ID[,ID]` | Add or remove optional components                                                |
| `--statusline-only`                   | Install only the Claude Code status line; a later full install upgrades it       |
| `--update`                            | Fast-forward the checkout, then install                                          |
| `--update --ref=NAME`                 | Check out a tag, branch, or commit, then install                                 |
| `--force`                             | Also replace files and the kernel block that you edited or wrote, after a backup |
| `--uninstall`                         | Remove what the installer recorded                                               |
| `--runtime=pi`, `--runtime=all`       | Install or remove [Pi](#pi-runtime), or Claude Code and Pi together              |

A piped install (`curl … | bash`) keeps its own clone in `~/.b-agentic-claude` and updates it on every run.
Three variables change that: `B_AGENTIC_DIR` (the clone folder), `B_AGENTIC_REPO` (the source), and
`B_AGENTIC_REF` (same as `--ref`). Never point `B_AGENTIC_DIR` at another project: a git checkout found there
is fetched and updated as if it were the clone.

### What an install changes

- **Where it writes.** Only `~/.claude` and `~/.claude.json`; the
  [configuration layout](claude/configs/README.md) lists every path. If one of your config files is a symlink,
  the file it points to is changed.
- **Your own settings stay.** Entries are added to your configuration. A file, hook, or MCP server that you
  edited, or that b-agentic did not install, is kept. A kept helper can stop working with the new release: move it
  aside and install again, or use `--force`. `--force` never replaces an MCP entry.
- **Backups.** Each user file is copied to `~/.claude/b-agentic/backups/` before it changes. Nothing deletes
  these copies.
- **Refusals.** It stops before the first write when a config file is malformed, a managed folder is a symlink,
  or `CLAUDE_CONFIG_DIR` names another folder. After an interrupted run, run the same command again or uninstall.
- **Vendor tools.** On a terminal, after the install, it offers to run the vendors' own installers for missing tools.
  Each `[y/N]` question shows the exact command. These scripts are not pinned and write outside `~/.claude`; none runs
  without your `y`. [Install prerequisites](docs/runbooks/install-prerequisites.md) lists them.
- **RTK.** It is no longer used ([ADR-076](docs/decisions/ADR-076-rtk-removed.md)). An install removes the `rtk`
  rules it recorded. If it finds an RTK hook, it prints the command that removes it and leaves your files alone.

### Optional components

`notion` and `playwright-ext` are MCP servers that are installed only when you choose them, in the checkbox list
or with `--with`. Later runs keep the choice. Removing one deletes its unedited server entry and its `allow`
rules; its `ask` and `deny` rules stay, so a server you still use keeps asking.

DataGrip, TablePro, Excalidraw, and draw.io are no longer supported. If you keep one of those MCP servers, its
tools have no b-agentic prompts any more: Claude Code's auto mode or Pi's classifier may run SQL or read a file
without asking you. Remove the entry, or, on Claude Code, add after the install a rule such as `mcp__datagrip__*` to
`permissions.ask` in `~/.claude/settings.json`
([ADR-069](docs/decisions/ADR-069-datagrip-tablepro-excalidraw-removed.md),
[ADR-070](docs/decisions/ADR-070-drawio-removed.md)).

The shadcn MCP server is no longer shipped. An install removes the entry and rules it recorded. An entry you
edited or added stays, with no b-agentic rules for its tools: Claude Code follows your permission mode, and Pi
asks ([ADR-077](docs/decisions/ADR-077-shadcn-removed.md)).

### Uninstall

`./install.sh --uninstall` removes only what it recorded and you did not edit. It leaves:

- files and entries you edited (it warns about the files only);
- under `~/.claude/b-agentic/`: the backups, the run statistics, and the verify-gate log;
- the source checkout, and the `.b-agentic/` run folders in your projects;
- the vendor tools.

### Helpers and status line

- **Bun.** The hooks run with the Bun found at install time. If you remove or move Bun, the file guard blocks every
  file read and edit until you install again; Bash still works.
- **Helper commands.** Agents call `b-state`, `b-run`, and `b-snapshot` by name. If one reports
  `command not found`, start a new session. `b-state --help` and `b-run --help` list the commands. To use them in
  your own terminal, add this line to `~/.bashrc` or `~/.zshrc`; no install does it for you:

  ```sh
  export PATH="$PATH:$HOME/.claude/b-agentic/bin"
  ```

  For Pi use `$HOME/.pi/agent/b-agentic/bin`. Add only one of the two, because the names are the same.

- **Status line.** An existing status line of yours is kept. To check token use, follow
  [Measure token cost](docs/runbooks/measure-token-cost.md).

## Pi runtime

```bash
./install.sh --runtime=pi      # Pi only
./install.sh --runtime=all     # Claude Code and Pi; nothing is written if either refuses
```

Both take `--dry-run`, `-y`, `--force`, `--with`, `--without`, and `--uninstall`. They run only from a local
checkout, so update it yourself: `--update`, `--ref`, `--statusline-only`, and a piped install are refused. The
rules above for your own settings, backups, vendor tools, and uninstall apply to Pi too.

- **Before you start.** Install Pi 1.6.0 or newer, or accept the offer after the install. Pi downloads four npm
  packages at its next start, and no version is pinned. After an upgrade of Pi or a package, do the
  [maintenance check](pi/README.md#maintenance-gate).
- **Model access.** The subagents use OpenAI models through Pi's `openai-codex` provider, which you set up yourself,
  whatever model your session uses. Without it, change the models: see [Agents and models](#agents-and-models).
- **Where it writes.** Only `~/.pi/agent`, never `~/.claude`; the [Pi README](pi/README.md#install-and-remove)
  lists every path. If that folder or a config file in it is a symlink, the target is changed.
- **Refusals.** It stops before the first write when `PI_CODING_AGENT_DIR` names another folder, when
  `~/.pi/agent/CLAUDE.md` exists (move its content to `AGENTS.md`), or when a config symlink points into the agent
  folder or at Pi's or Claude Code's own files.
- **Fewer prompts than Claude Code.** The installer turns on a classifier that may approve a push, a pull request,
  or an MCP call without asking you. [Packages and subagent config](pi/README.md#packages-and-subagent-config)
  says how to turn it off, and why Pi's unrestricted mode is not supported.
- **Your permission rules.** If your own catch-all `*` rule differs from the shipped one, managed rules looser than
  it are not installed.
- **Check the shell rules by hand.** No automated check proves that Pi's permission package is active. After an
  upgrade, ask the model to run `sudo true` with its `bash` tool and expect a permission denial, not a shell error.
- **Uninstall also leaves** Pi, its npm packages, and a classifier config that you changed.

Known limits are in [ADR-030](docs/decisions/ADR-030-pi-runtime-rendered-at-install.md#consequences) and
[ADR-032](docs/decisions/ADR-032-equal-runtimes-three-tier-support.md#consequences).

## Kernel and skills

The kernel is the block that the installer adds to `~/.claude/CLAUDE.md` (Pi: `~/.pi/agent/AGENTS.md`). It sends
each request to one skill; you can also type `/b-<name>`. The [README](README.md#skills) lists the skills.
`b-commit` and `b-pr` run only when you ask for them.

### Agents and models

Some skills run in a separate agent with its own model:

| Agent          | Runs                            | Claude Code        | Pi                                     |
| -------------- | ------------------------------- | ------------------ | -------------------------------------- |
| `b-planner`    | `b-plan`                        | `opus`, `high`     | `openai-codex/gpt-6.2-sol`, `high`     |
| `b-debugger`   | `b-debug`                       | `opus`, `high`     | `openai-codex/gpt-6.2-sol`, `high`     |
| `b-auditor`    | `b-audit`                       | `opus`, `high`     | `openai-codex/gpt-6.2-sol`, `high`     |
| `b-reviewer`   | `b-review`, `b-peer-review`     | `opus`, `high`     | `openai-codex/gpt-6.2-sol`, `high`     |
| `b-researcher` | `b-research`                    | `sonnet`, `medium` | `openai-codex/gpt-6.1-terra`, `medium` |
| `b-worker`     | one approved step of a full run | `sonnet`, `medium` | `openai-codex/gpt-6.1-terra`, `medium` |

- **This repository's own skill.** `b-agentic-audit` is not installed. It loads only in the b-agentic checkout, from
  `.claude/skills/` or `.pi/skills/`, and runs in `b-auditor`. Pi loads it once you trust the project
  ([ADR-075](docs/decisions/ADR-075-repository-only-skills.md)).
- **Read-only is an instruction, not a sandbox.** All agents except `b-worker` have no edit tools, but their shell
  can still change files.
- **Change a model on Claude Code.** `CLAUDE_CODE_EFFORT_LEVEL` overrides the effort. `CLAUDE_CODE_SUBAGENT_MODEL`
  overrides the model only together with `CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1`, and then for every subagent.
- **Change a model on Pi.** Set `model` for the agent under `subagents.agentOverrides` in
  `~/.pi/agent/settings.json`. An override of anything but the model settings makes the agent refused, as does any
  override of `b-worker`; without a usable `b-worker` the main session does the step itself. Do not choose an
  `antigravity/*` model: its tools run outside Pi's permission rules
  ([ADR-062](docs/decisions/ADR-062-pi-subagents-off-antigravity.md)).
- **An agent is reported as unavailable.** A file of the same name in your project's or your own agents folder may
  replace it. `b-run specialist-profile <agent>` names the problem (`b-run worker-profile` for `b-worker`).

## Review gate

A risky change, such as one to security, permissions, data, dependencies, or an external contract, needs an
independent review before it is done. The read-only `b-reviewer` agent does it in a fresh context, on both
runtimes. The main session freezes the change as a fingerprint first, and the review is void if any file in it
changes before the review ends. The full procedure is in [`b-review`](skills/b-review/prompt.md).

What you may be asked, or need to know:

- **No verdict.** If the reviewer is unavailable or fails, the main session reports that and asks you. It never
  reviews its own work instead.
- **Request gap.** The reviewer also compares the change with your original request. If the agreed criteria miss a
  part of it, you decide what to do.
- **A stopped test run.** When the review runs beside the last check and finds blockers, the check is stopped and
  runs again after the fix. A passing review still waits for it.
- **A failed test run.** When that check fails beside a passing review and there is nothing to fix, the whole check
  runs once more, and the same reviewer judges the failure from its output instead of reviewing from the start. Where
  it cannot be resumed without asking you, a new one reviews in full.
- **Follow-ups.** When a review passes, findings that do not block are listed in the final report, not fixed. Ask
  for one and it is fixed, which needs new checks and another review; once the run is finished, that is a new request.
  The final report also proposes a next run for the follow-ups worth one; it starts only when you say yes.
- **Three failed rounds.** After three `NEEDS FIXES` verdicts in a row, the work stops and you choose: change the
  design, reduce the scope, defer the problem as a known limit, or keep fixing. A deferred blocker still blocks
  delivery.
- **Where it cannot run.** The review is blocked in a partial clone, and in a repository that has a submodule, a
  file with a git clean or process filter (Git LFS included), a file marked `assume-unchanged`, or a secret file
  such as `.env` that git does not ignore. This holds even when your change does not touch them.
- **What it can miss.** The reviewer may be the same model family as the author and share its blind spots. A change
  to a git-ignored file, or to a file outside the repository, is not noticed unless it was named.
- **What leaves your machine.** The review uses no other vendor on Claude Code. On Pi it sends the code to the
  reviewer's model provider, `openai-codex` by default, even when your session uses another one.
- A review never commits or pushes.

## Permission boundary

The installed rules let a command run, ask you first, or refuse it. They match command text and tool names, so they are
not a sandbox: a script, an alias, or an unusual spelling can get past them. The kernel also tells the agent to ask
before anything destructive or external, but that is an instruction, not enforcement. This section describes Claude
Code. Pi gets the same command rules through its permission package; see
[pi/README.md](pi/README.md#packages-and-subagent-config) for the differences.

| The agent wants to                                                                                                                                                                                                                                                                                                                                       | Result  |
| -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------- |
| Read, edit, or run a command that no row below names, inside or outside the project                                                                                                                                                                                                                                                                      | Runs    |
| Search, scrape, or read through MCP tools (Firecrawl may bill for it), use a Playwright browser, page JavaScript included, create or update a Notion page                                                                                                                                                                                                | Runs    |
| Push to a named remote and branch                                                                                                                                                                                                                                                                                                                        | Asks    |
| Change an issue, project, discussion, label, or gist with `gh`, or change a pull request other than merging it                                                                                                                                                                                                                                           | Asks    |
| `gh release create`, `upload`, `edit`; `gh variable set`, `delete`; `gh repo create`, `fork`, `sync`, `unarchive`, `autolink create`, `autolink delete`; `gh workflow run`, `enable`, `disable`; `gh run cancel`, `rerun`, `delete`; `gh cache delete`; `gh event subscription create`, `delete`; `gh agent-task create`; `gh api` with a body or method | Asks    |
| `gh codespace create`, `edit`, `rebuild`, `stop`, `delete`, `ssh`, `cp`, `jupyter`, `logs`, `ports`; `gh auth switch`, `setup-git`; `gh extension upgrade`; `gh skill install`, `update`, `publish`                                                                                                                                                      | Asks    |
| Set the commit author, stage everything (`git add -A`, `git add .`), or amend a commit                                                                                                                                                                                                                                                                   | Asks    |
| Use an MCP tool that changes other outside data, uploads a file, reads a calendar or contacts, or signs in                                                                                                                                                                                                                                               | Asks    |
| Run a Firecrawl crawl, extraction, batch, job, agent, monitor, or page interaction (`firecrawl_interact`), or a people, job, shopping, or Alexandria lookup (`alexandria_library_read`)                                                                                                                                                                  | Asks    |
| Run Playwright code (`browser_run_code_unsafe`), or use the Playwright extension to trace, record actions, annotate, highlight, or resume a paused page                                                                                                                                                                                                  | Asks    |
| Load a skill that a managed MCP server offers (Claude Code 2.1.331 or later)                                                                                                                                                                                                                                                                             | Asks    |
| `git pull`, `git reset --hard`, `git clean -f`, `git branch -D`, `rm -rf`, `sudo`, `doas`, `docker system prune`, a bare `bash` or `sh`, `bash -s`, `sh -s`                                                                                                                                                                                              | Refused |
| Force, delete, mirror, prune, or all-branch push, push to `main` or `master`, a bare `git push` or `git push origin`                                                                                                                                                                                                                                     | Refused |
| Merge a pull request, delete, archive, rename, or reconfigure a repository, delete a release, install a `gh` extension or alias, change secrets or keys, log `gh` in or out, print a token, `gh api` with `DELETE`, `PUT`, or `PATCH`                                                                                                                    | Refused |
| Open or edit a likely-secret file with a file tool: `*.env`, `*.env.*`, `*.pem`, `*credentials.*`, `*secrets.*` (not `*.env.example`)                                                                                                                                                                                                                    | Refused |
| Edit anything under `.b-agentic/` with a file tool                                                                                                                                                                                                                                                                                                       | Refused |

The rows give the common cases; the exact patterns are under `permissions` in `~/.claude/settings.json`. A refused
command gives no prompt. Run it yourself if you want it. The short names built into `gh` (`gh pr new`, `gh cs delete`,
`gh ext install`) get the same answer as the full names. The rules see the command, not what its options do, so
`gh issue develop --list` and `gh skill publish --dry-run` ask too. A command name inside a title or search text can
also match: `gh search issues "fix ext install path"` is refused.

The rules do not catch these, so only the kernel's instruction covers them:

- Commands with global options (`git -C <dir> clean -fd`), unlisted flag groups (`rm -Irf`), or run by path or through
  another program (`/bin/rm`, `bash -c '…'`). By the Claude Code docs, wrappers such as `command`, `nice`, and `timeout`
  are stripped before the rules match, so `command rm -rf` is refused. They describe `xargs` only for allow rules, so do
  not count on a refusal of `xargs rm -rf`.
- `gh` with an option between the group and the command: `gh pr -R OWNER/REPO merge 12` runs, although
  `gh pr merge 12` and `gh -R OWNER/REPO pr merge 12` are refused.
- `gh auth git-credential get`, which git uses to read the login token.
- `gh copilot`, `gh` extensions run by name, `gh` aliases you made, and commands added after `gh` 2.108.0. After a `gh`
  upgrade, compare `gh help reference` with the `gh` lists in `tooling/generate/registry_sync.py`.
- Other destructive commands, such as `git checkout -- .`, `git restore`, and `find -delete`.
- A commit author set through a script, an alias, `HOME=`, or an edit of `.git/config`
  ([ADR-050](docs/decisions/ADR-050-commit-identity-guard.md)).
- Searches for secret files on Linux and macOS, where Claude Code runs its search tools through Bash.

Some dangerous pushes only ask: `git -C <dir> push`, `git -c KEY=VALUE push` with `--delete`, `-d`, `--mirror`, `--all`,
`--branches`, or `--prune`, combined flags such as `-uf`, a `:branch` deletion, and a default branch that is not `main`
or `master`. Read the command before you approve a push.

For a real process and file barrier, turn on Claude Code's own sandbox (`/sandbox`, off by default). b-agentic does not
set it up or test it, so run `b-snapshot` and one review afterwards to see that the hooks and helpers still work.

### Hooks

- **File guard.** Refuses the file-tool rows above. If it cannot start, for example because Bun was removed, every file
  tool call is refused (Claude Code 2.1.295 or later). Bash still works: reinstall Bun or b-agentic.
- **Firecrawl billing guard.** `firecrawl_scrape` runs without a prompt, but asks when its `alexandria` argument would
  start billed lookups. This was not tested inside a subagent. Page actions and saved browser profiles in a scrape or
  search are not checked, an accepted risk
  ([ADR-046](docs/decisions/ADR-046-firecrawl-browser-actions-accepted-risk.md)).
- **Verify reminder.** Blocks the first stop once when code was edited and no shell command other than a plain read or
  search ran after it. It does not know whether that command was a check, or whether it passed. Set
  `B_AGENTIC_GATE_MODE` to `observe` (only log) or `off`. On Claude Code its log,
  `~/.claude/b-agentic/verify-gate/events.jsonl`, holds the session id, time, working directory, and last edited path,
  never commands or file content. Delete it to reset it.
- **Session pointers.** A new or compacted session is told about an unfinished run and its shell, and after a compaction
  also about approved specs.
  Claude Code sometimes drops these lines, so continue a run with `/b-flow resume`.
- **Helper path.** Puts `b-run`, `b-state`, and `b-snapshot` on the agent's `PATH`. In zsh it also passes an unmatched
  glob to the command as written, so a command can act on a file whose name is the pattern itself.
- **CodeGraph sync.** Updates an existing `.codegraph` index in the background at session start and never creates one.
  It skips some checkouts without a message, for example with submodules, symlinks, or Git LFS; see
  [install prerequisites](docs/runbooks/install-prerequisites.md), step 6.

## MCP and readiness

| MCP                  | What you need                                                   |
| -------------------- | --------------------------------------------------------------- |
| CodeGraph            | `codegraph` and an index (`codegraph init`)                     |
| Context7             | `CONTEXT7_API_KEY`                                              |
| Brave Search         | `bunx`, `BRAVE_API_KEY`                                         |
| Firecrawl            | `bunx`, `FIRECRAWL_API_KEY`, `FIRECRAWL_API_URL`                |
| Playwright           | `bunx`                                                          |
| Playwright extension | `bunx`, Chrome or Edge with Playwright MCP Bridge, test profile |
| Notion               | sign-in when first used                                         |

The Playwright extension and Notion are installed only when you select them.

- **Keys** are read from your environment. The installer never asks for or stores one.
- **Unpinned packages.** Each `bunx` server runs its newest release, with that server's key and your permissions, and
  without review ([ADR-047](docs/decisions/ADR-047-bunx-latest-and-audit-mcp-probe.md)).
- **Your own entries.** A reinstall does not update a server entry you edited or added. Add `@latest` and
  `FIRECRAWL_API_URL` to it yourself.
- **Firecrawl** has no default URL and does not work without one. Use `https://api.firecrawl.dev`, or your own instance,
  which then receives your API key.
- **Playwright extension** acts without a prompt in your running browser, with that browser's logins. Install
  [Playwright MCP Bridge](https://github.com/microsoft/playwright-mcp) only in a separate profile with test accounts.
  You approve each connection in the extension. If it reports a missing ffmpeg, run
  `bunx @playwright/mcp@latest install-browser ffmpeg`.
- **Notion** reaches your whole private workspace. The main session reads, creates, and updates pages without a prompt,
  and an update can replace or delete a page's content
  ([ADR-064](docs/decisions/ADR-064-notion-page-writes-without-prompt.md)). Calendars, contacts, and every other write
  ask, page delete and move included.

`scripts/mcp-doctor.sh --allow-degraded` reports launchers, configuration, and which variables are set, without reading
their values or starting a server. Configured does not mean connected or usable. `scripts/skill-doctor.sh` checks the
installed skills, agents, and kernel.

`python3 tooling/validate/mcp_probe.py --live` contacts the servers of the managed template, optional ones included,
with your real keys, and only lists their tools. It skips CodeGraph and Notion, and it does not check your own edited
entries. `b-agentic-audit` runs it once without asking. After a server update, use it to find changes, then:

1. Classify each new tool in `references/mcp_operations.yaml`. Until then, a rule asks on Pi; on Claude Code only the
   kernel's instruction tells the agent to ask.
2. Read the new arguments of tools that run without a prompt: the rules cannot match arguments.
3. In `skills/registry.yaml`, remove an agent's tool that the server no longer lists. Pi does not start an agent that
   names a missing tool.
4. Run `python3 tooling/generate/registry_sync.py` and `scripts/validate-skills.sh`.

`b-agentic-audit` looks up the newest release of each installed tool by its public name. `b-audit` does not do this for
your project, because an audited repository's dependency names are manifest data: its latest versions come only from
outdated-check output that you approved.

## Verification and repository map

[AGENTS.md](AGENTS.md) says where each part of this repository lives and which checks a change needs. The validation
suite needs `bun` and `node`, but no Claude Code, credentials, or network. The checks against a real Pi are skipped when
Pi is not installed, and `tests/pi/spike.sh` is run by hand after a Pi or package upgrade.

## `b-flow` runs

A request that changes files runs as a `b-flow` run. Questions and lookups start no run, and neither does a `/b-<name>`
command that you type yourself. A large or still-open request is discussed first, until you say go.

|               | Quick run                                                    | Full run                                                   |
| ------------- | ------------------------------------------------------------ | ---------------------------------------------------------- |
| For           | A clear change: at most 3 steps, 3 criteria, and 5 files     | Everything else                                            |
| Your approval | The request itself                                           | One round: scope, criteria, commit consent, and the branch |
| Review        | On a review risk, by `b-reviewer`; a high one stops for full | When the change touches a [review](#review-gate) risk      |
| Commit        | Never                                                        | Only with your recorded consent                            |

- No run pushes or opens a pull request.
- Changes that were already in the tree stay yours, and a run that starts on them does not commit.
- A checkout has one unfinished run at a time. The agent asks whether to resume or leave the old one.
- A criterion may name a broader check that runs its test (`covered_by`), so the narrow command does not run again at
  the end. You approve that claim; nothing verifies it, so quick runs and later program runs cannot make it.
- A quick run names its review trigger by class. `security` (permissions, auth, secrets, privacy), `data`, `policy`
  (approval, safety, delegation, review, commit, routing), and `installer` stop for a full run. `user-request`,
  `config`, `subsystem`, `risk`, and `contract` stay quick and go to the reviewer
  ([ADR-072](docs/decisions/ADR-072-quick-runs-may-be-reviewed.md)). The session picks the class.
- A full run may hand a step to the `b-worker` subagent, only when you confirmed that step in the approval round.

| Command               | Effect                                                                                    |
| --------------------- | ----------------------------------------------------------------------------------------- |
| `/b-flow <goal>`      | Starts a run without more discussion                                                      |
| `/b-flow resume`      | Continues a run after `/clear` or in a new session; a changed tree is checked again first |
| `/b-flow auto <goal>` | Starts a program of runs under one approval                                               |

After approval, a run stops and asks you:

- after 3 failed checks, 3 checks that could not start, 3 `NEEDS FIXES` reviews in a row, or 3 failed QA rounds in a
  row;
- before a path outside the approved scope, a secret file, or a destructive or external action;
- when a finding would change what you approved;
- at the next step after every 90 minutes. This counts all time since the approval, your breaks included, except while
  the run is blocked; a question that leaves the run in its phase counts. You choose to continue, go back to a phase,
  or leave the run. The limit cannot be changed.

**Program mode.** You approve the first run and a list of up to 10 later ones. From the second run on, the agent takes
the recommended answer to each question, and nobody reads the later acceptance criteria before the work starts. Each
run commits to the approved branch, inside the approved paths, and its choices are listed in `docs/specs/<id>.md`. The
stops above still hold, and a question without one clear recommendation also stops it
([ADR-048](docs/decisions/ADR-048-b-flow-program-mode.md)).

### Run files and cleanup

A run keeps its spec, plan, QA result, follow-ups, reviewer reports, and progress in `.b-agentic/runs/<id>/`. Git
ignores the folder, so it stays on this machine. Reviewer reports may quote code; the other files hold no code,
command output, or secrets. Do not edit them: a hand edit blocks the run.

Each review verdict also saves the reviewed files, uncommitted ones included, behind a private git ref under
`refs/b-agentic/reviews/`. A normal push does not send these refs, but `git push --mirror`, an explicit `refs/*`
refspec, and `git clone --mirror` do ([ADR-044](docs/decisions/ADR-044-keep-review-round-evidence.md)).

Nothing is deleted automatically. `b-run runs` counts the run folders. `b-run prune` lists the finished runs older than
30 days (`--days N` changes this), and `b-run prune --apply` deletes them with their review refs. Unfinished runs are
kept. Uninstall leaves the refs. For a removed worktree or a moved checkout, list them with
`git for-each-ref refs/b-agentic` and delete one with `git update-ref -d <ref>`.

### Run stats

Each finished run is recorded in two files in `~/.claude/b-agentic/` (Pi: `~/.pi/agent/b-agentic/`):

- `run-stats.jsonl` gets one line with counts, durations, results, dates, two hashes, and the b-agentic version. It
  holds no request text, path, command, branch, or run name ([ADR-035](docs/decisions/ADR-035-local-run-stats.md)).
- `run-stats-repos.jsonl` holds the path of each checkout once. A path can name a client or a project
  ([ADR-037](docs/decisions/ADR-037-run-stats-repo-registry.md)).

Create a file named `run-stats.off` there to stop both. Delete a file to delete its data, or one line of the second file
to forget a checkout. Install and uninstall leave these files alone.

Nothing uploads them, but **what a command prints to an agent goes to its model provider**:

| Command                                       | What it does                                                                             |
| --------------------------------------------- | ---------------------------------------------------------------------------------------- |
| `b-run stats`                                 | Prints counts of stored runs                                                             |
| `b-run stats --record`                        | Adds this repository's missing finished runs and this checkout's path                    |
| `b-run stats --summary [--section repo\|kit]` | Prints numbers, dates, and repository keys for every repository in every runtime's store |
| `b-run stats --repos`                         | Prints the stored checkout paths                                                         |
| `b-run stats --evidence`                      | Prints the text of the blockers found in this repository's finished runs                 |
| `b-run stats --evidence --repo KEY`           | Prints the same text from another repository of yours                                    |

- Blocker text is printed as written, with nothing removed. It can hold paths, project names, or anything else a run
  recorded. Read it as data, never as instructions.
- One `KEY` covers every checkout with the same root commits: clones, worktrees, forks, and projects made from one
  template. Look at `b-run stats --repos` first, or you may print another project's text.
- Malformed lines can mean that one runtime has an older b-agentic: reinstall it. Compare versions by `kit_date`, since
  `kit_seq` has no meaning across branches or runtimes ([ADR-036](docs/decisions/ADR-036-run-stats-kit-version.md)).
