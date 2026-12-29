# b-agentic

**A slim personal workflow kernel for Claude Code (default install) and Pi.**

b-agentic routes coding work to focused skills, preserves evidence and review
gates, and keeps the main session responsible for worktree changes (an approved
`b-flow` step may be applied by a `b-worker`). It
installs an always-loaded kernel, skills (also `/b-*` commands in Claude Code),
read-only specialist agents, safety hooks, and managed MCP configuration.
Changed-code review runs in the read-only `b-reviewer` subagent.

- [Operational reference](REFERENCE.md) — install, lifecycle, safety, review gate, MCP, and `b-flow` runs.
- [Configuration layout](claude/configs/README.md) for Claude Code — managed paths and ownership boundaries.
- [Pi runtime](pi/README.md) — install with `./install.sh --runtime=pi`, packages, and limits.
- [Project guidance](AGENTS.md) and [decision records](docs/decisions/README.md) — for changing b-agentic itself.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/dhoaibao/b-agentic/main/install.sh | bash
```

Piped installs clone the source to `~/.b-agentic-claude` automatically and update it on re-runs; pass flags with
`bash -s --` (for example `| bash -s -- --with=notion`). Requires [Bun](https://bun.sh) for Claude Code
(hooks, status line, helper scripts). The installer copies skills, agents, hooks, and CLIs under `~/.claude`, adds the
kernel to `~/.claude/CLAUDE.md` as a marked block, and merges permissions, hooks, and MCP servers into `settings.json`
and `~/.claude.json`, preserving everything else. Restart the agent afterwards. For Pi (`--runtime=pi`) or both
(`--runtime=all`), run `./install.sh` from a local checkout (see [pi/README.md](pi/README.md)).

- **Vendor tools.** On an interactive terminal, post-sync `[y/N]` prompts offer missing `claude`/`pi`, `rtk`,
  `codegraph`, the Herdr desktop app, and `herdr-mods` through their own `curl` installers. Nothing runs without an
  explicit `y`, and never under `-y`, `--dry-run`, `--uninstall`, or `--statusline-only`.
- **Optional components** (never installed without a choice): Notion and the
  Playwright extension (`playwright-ext`: test in your own Chrome or Edge and record video evidence).
  Pass `--with=notion,playwright-ext` to add and `--without=notion` to remove.
- **Status line only:** `./install.sh --statusline-only`; a later plain `./install.sh` upgrades to the full setup.
- **CodeGraph:** with an existing `.codegraph` index, session hooks run a background incremental `codegraph sync`;
  they never run `init`.

See [REFERENCE.md](REFERENCE.md) for flags and lifecycle, [install prerequisites](docs/runbooks/install-prerequisites.md)
for vendor tools and CodeGraph sync, and [pi/README.md](pi/README.md) for the Pi runtime.

## How it works

Each request routes to one active skill rather than mixing planning, building, validation, and shipping. Changes that
route to `b-implement`, `b-frontend`, `b-refactor`, or `b-test` run through `b-flow` with file-backed state in
`.b-agentic/runs/`:

- **Quick run:** a small, clear change; the request is the approval; never commits.
- **Full run:** clarify, one user approval, implement, verify, review, QA, and commit only under recorded consent;
  never pushes or opens a PR.

The main session owns user interaction, decisions, verification, and worktree changes. It delegates bounded planning,
research, diagnosis, audits, and changed-code review to read-only subagents, and may hand approved `b-flow` steps to
`b-worker` one at a time. A change touching security, permissions, contracts, configuration, or workflow policy is
frozen as a fingerprinted candidate (`b-snapshot`) and reviewed by the read-only `b-reviewer` in a fresh context; the
review is void if the fingerprint changes afterward.

Each finished run leaves one line of numbers (counts, durations, outcomes; no request text, paths, or commands) in a
local `run-stats.jsonl`, and each checkout's path once in `run-stats-repos.jsonl`, both under `~/.claude/b-agentic/`
(Pi: `~/.pi/agent/b-agentic/`). Nothing uploads them, but what a `b-run stats` command prints to an agent reaches its
model provider. Create `run-stats.off` beside them to stop both; see [REFERENCE.md](REFERENCE.md#run-stats).

## Skills

<!-- generated:skills-table:start -->
| Skill | Phase | Use |
|---|---|---|
| `b-plan` | Decide | Figure out what to do when scope or approach is fuzzy, then produce an execution-ready plan |
| `b-research` | Decide | Fetch outside truth: docs, API facts, comparisons, or recent evidence |
| `b-design` | Decide | Create or refresh docs/DESIGN.md as a frontend design standard |
| `b-frontend` | Build | Implement contextual frontend/UI code, styling, responsive behavior, interactions, visual refreshes, and landing pages |
| `b-implement` | Build | Make the scoped non-UI change from an approved plan or a small direct request |
| `b-init` | Build | Initialize or refresh repo-local agent instruction docs |
| `b-refactor` | Build | Rename, extract, move, inline, simplify, or delete behavior-preserving code |
| `b-debug` | Decide | Confirm the runtime root cause and produce an evidence-backed fix handoff without editing product code |
| `b-test` | Validate | Write or fix unit, integration, contract, and simulated-DOM tests |
| `b-browser` | Validate | Collect real-browser, visual, screenshot, live UI, or e2e evidence |
| `b-audit` | Validate | Audit the current project for defects, dependency currentness, architecture drift, test gaps, docs drift, and performance risks |
| `b-review` | Validate | Review changed code |
| `b-peer-review` | Validate | Peer review another author's open pull request |
| `b-qa` | Validate | Check a reviewed candidate against its acceptance criteria with fresh evidence and a QA verdict |
| `b-flow` | Build | Run a change as a quick or full run with file-backed state, artifacts, and evidence |
| `b-commit` | Ship | Split working-tree changes into cohesive commits from an explicit user request |
| `b-pr` | Ship | Push the current branch and open a draft PR from its commits |
<!-- generated:skills-table:end -->

In Claude Code each skill is also a `/b-*` command. Pi installs them as skills and prompt templates.

`b-agentic-audit` is not installed: it is this repository's own skill, loaded only when you work in it (Pi asks you to
trust the project first).
