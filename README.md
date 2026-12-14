# b-agentic

**A slim personal workflow kernel for Claude Code (default install), Pi, and OpenCode.**

b-agentic routes coding work to focused skills, preserves evidence and review
gates, and keeps the main session responsible for worktree changes (an approved
`b-flow` step may be applied by a `b-worker`). It
installs an always-loaded kernel, skills (also `/b-*` commands in Claude Code),
read-only specialist agents, safety hooks, and managed MCP configuration.
Changed-code review runs in the read-only `b-reviewer` subagent.

- [Operational reference](REFERENCE.md) — install, lifecycle, safety, review gate, MCP, and validation.
- [Configuration layout](claude/configs/README.md) for Claude Code — managed paths and ownership boundaries.
- [Project guidance](AGENTS.md), the [ADR-001 design record](docs/decisions/ADR-001-b-agentic-design-record.md), and [ADR-020 Claude Code only again](docs/decisions/ADR-020-claude-code-only-again.md) (Claude Code is the default runtime).
- [OpenCode runtime](opencode/README.md) — `./install.sh --runtime=opencode` ([ADR-059](docs/decisions/ADR-059-opencode-replaces-pi.md), [ADR-060](docs/decisions/ADR-060-three-supported-runtimes.md)).
- [Pi runtime](pi/README.md) — `./install.sh --runtime=pi`; parity not claimed until its subagent extension is fixed upstream ([ADR-030](docs/decisions/ADR-030-pi-runtime-rendered-at-install.md), [ADR-032](docs/decisions/ADR-032-equal-runtimes-three-tier-support.md)).

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/dhoaibao/b-agentic/main/install.sh | bash
```

Piped installs clone the source to `~/.b-agentic-claude` automatically and update it on re-runs; pass flags with
`bash -s --` (for example `| bash -s -- --with=excalidraw,drawio`). Requires [Bun](https://bun.sh) for Claude Code
(hooks, status line, helper scripts). The installer copies skills, agents, hooks, and CLIs under `~/.claude`, adds the
kernel to `~/.claude/CLAUDE.md` as a marked block, and merges permissions, hooks, and MCP servers into `settings.json`
and `~/.claude.json`, preserving everything else. Restart the agent afterwards. For OpenCode (`--runtime=opencode`),
Pi (`--runtime=pi`), or all three (`--runtime=all`), run `./install.sh` from a local checkout (see [opencode/README.md](opencode/README.md) and [pi/README.md](pi/README.md)).

- **Vendor tools.** On an interactive terminal, post-sync `[y/N]` prompts offer missing `claude`/`pi`/`opencode`, `rtk`,
  `codegraph`, the Herdr desktop app, and `herdr-mods` through their own `curl` installers. Nothing runs without an
  explicit `y`, and never under `-y`, `--dry-run`, `--uninstall`, or `--statusline-only`.
- **Optional components** (never installed without a choice): DataGrip, TablePro, Excalidraw, draw.io, Notion,
  Playwright extension (`playwright-ext`: test in your own Chrome or Edge and record video evidence).
  Pass `--with=excalidraw,drawio` to add and `--without=drawio` to remove.
- **Status line only:** `./install.sh --statusline-only`; a later plain `./install.sh` upgrades to the full setup.
- **CodeGraph:** with an existing `.codegraph` index, session hooks run a background incremental `codegraph sync`;
  they never run `init`.

See [REFERENCE.md](REFERENCE.md) for flags, vendor prompts, lifecycle, and CodeGraph sync rules, and
[pi/README.md](pi/README.md) for the Pi runtime ([ADR-030](docs/decisions/ADR-030-pi-runtime-rendered-at-install.md),
[ADR-031](docs/decisions/ADR-031-pi-worker-steps.md), [ADR-034](docs/decisions/ADR-034-all-runtimes-install.md)).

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

Each finished run leaves one numbers-only line (counts, durations, outcomes; no text, paths, or commands) in a local
`run-stats.jsonl` under `~/.claude/b-agentic/` (Pi: `~/.pi/agent/b-agentic/`; OpenCode:
`~/.config/opencode/b-agentic/`). It never leaves your machine, and
creating `run-stats.off` beside it turns it off. See [REFERENCE.md](REFERENCE.md) for review records, run-stats
commands, and what they expose.

## Skills

<!-- generated:skills-table:start -->
| Skill | Phase | Use |
|---|---|---|
| `b-plan` | Decide | Figure out what to do when scope or approach is fuzzy, then produce an execution-ready plan |
| `b-research` | Decide | Fetch outside truth: docs, API facts, comparisons, or recent evidence |
| `b-design` | Decide | Create or refresh docs/DESIGN.md as a frontend design standard |
| `b-frontend` | Build | Implement contextual frontend/UI code, styling, responsive behavior, interactions, visual refreshes, and landing pages |
| `b-excalidraw` | Build | Sketch conceptual, whiteboard, and explanatory diagrams in Excalidraw from explicit facts (optional: `--with=excalidraw`) |
| `b-drawio` | Build | Draw formal or editable technical diagrams in draw.io from explicit facts (optional: `--with=drawio`) |
| `b-implement` | Build | Make the scoped non-UI change from an approved plan or a small direct request |
| `b-datagrip` | Build | Inspect and query DataGrip databases safely through the DataGrip MCP (optional: `--with=datagrip`) |
| `b-tablepro` | Build | Inspect and query TablePro databases safely through the TablePro MCP (optional: `--with=tablepro`) |
| `b-init` | Build | Initialize or refresh repo-local agent instruction docs |
| `b-refactor` | Build | Rename, extract, move, inline, simplify, or delete behavior-preserving code |
| `b-debug` | Decide | Confirm the runtime root cause and produce an evidence-backed fix handoff without editing product code |
| `b-test` | Validate | Write or fix unit, integration, contract, and simulated-DOM tests |
| `b-browser` | Validate | Collect real-browser, visual, screenshot, live UI, or e2e evidence |
| `b-agentic-audit` | Validate | Audit b-agentic repository conformance, health, skill/kernel quality, and currentness |
| `b-audit` | Validate | Audit the current project for defects, dependency currentness, architecture drift, test gaps, docs drift, and performance risks |
| `b-review` | Validate | Review changed code |
| `b-peer-review` | Validate | Peer review another author's open pull request |
| `b-qa` | Validate | Check a reviewed candidate against its acceptance criteria with fresh evidence and a QA verdict |
| `b-flow` | Build | Run a change as a quick or full run with file-backed state, artifacts, and evidence |
| `b-commit` | Ship | Split working-tree changes into cohesive commits from an explicit user request |
| `b-pr` | Ship | Push the current branch and open a draft PR from its commits |
<!-- generated:skills-table:end -->

Claude Code discovers the installed `SKILL.md` files as `/b-*` commands (`/b-plan`, `/b-flow`, `/b-research`, `/b-implement`, `/b-test`, `/b-review`, and so on); Pi installs them as skills and prompt templates.

## Learn more

- [Operational reference](REFERENCE.md) — lifecycle, permissions, review gate, MCP, and verification.
- [Configuration layout](claude/configs/README.md) — Claude Code installed paths and ownership boundaries.
- [OpenCode runtime](opencode/README.md) — what `--runtime=opencode` installs, auto mode, and checks.
- [Pi runtime](pi/README.md) — Pi install (`--runtime=pi`), packages, theme, maintenance gate, and checks.
- [Project guidance](AGENTS.md) — repository architecture, canonical sources, and verification.
- [ADR-001 design record](docs/decisions/ADR-001-b-agentic-design-record.md) — evidence-backed architecture decisions.
