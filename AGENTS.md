<!-- b-init-managed:start -->

## Repository Purpose

b-agentic is a slim personal workflow kernel for Claude Code (the default runtime) and Pi (`./install.sh --runtime=pi`). It ships an always-loaded kernel, skills that double as commands, managed MCP configuration, read-only specialist agents plus `b-worker`, safety hooks, and installer and validation tooling. See the [public overview](README.md), the [operational reference](REFERENCE.md), and the [Pi runtime](pi/README.md).

## Project Operating Guide

### Where to change what

| To change                                                        | Edit                                                             |
| ---------------------------------------------------------------- | ---------------------------------------------------------------- |
| Skill text                                                       | `skills/*/prompt.md`                                             |
| Skill metadata, routing, agents, `b-worker`, optional components | `skills/registry.yaml`                                           |
| Kernel                                                           | `references/kernel.template.md`                                  |
| MCP policy, capabilities and their tiers                         | `references/mcp_operations.yaml`, `references/capabilities.yaml` |
| Per-runtime wording, Pi packages and models                      | `references/runtimes.yaml`                                       |
| `b-flow` artifact schemas                                        | `references/artifacts.yaml`                                      |
| Hooks, helper CLIs, MCP template                                 | `claude/`                                                        |
| Pi guard, wrappers, theme                                        | `pi/`                                                            |
| Installer and its terminal UI                                    | `install.sh`, `tooling/install/`                                 |
| Generator, checks, tests                                         | `tooling/generate/`, `tooling/validate/`, `scripts/`, `tests/`   |

Read the [ADR-001 design record](docs/decisions/ADR-001-b-agentic-design-record.md) when a change crosses these areas.

### Repository skills

These skills exist only here and are never installed (ADR-075). Route to them as to any other skill:

- b-agentic repository and design-conformance audit -> `b-agentic-audit`, delegated to `b-auditor`.

Add one under `repository_skills` in `skills/registry.yaml`, with its `skills/<name>/prompt.md` and a line above.

### Documentation

- [docs/README.md](docs/README.md) says what deserves a doc, which folder it goes in, and its template; read it before creating one.
- Record deferred work worth keeping, such as open follow-ups, undecided designs, or an evaluation baseline, in `docs/backlog/`: session memory, `.b-agentic/runs/`, and stashes stay on one machine. Keep other repositories' names and text, local paths, and stored data out of it.

### Generated files

- `python3 tooling/generate/registry_sync.py` writes `skills/*/SKILL.md`, `claude/agents/*`, `claude/configs/settings.template.json`, the `README.md` skills table, the generated blocks of the kernel, and the repository skills under `.claude/skills/`, `.pi/skills/`, and `.pi/prompts/`. Edit the source and regenerate; never edit the output.
- The Pi install tree is rendered at install time and never committed; only the repository skills' Pi copies are. Write sources in Claude Code wording; put Pi differences in `references/runtimes.yaml` or a `<!-- runtime: NAME[,NAME] -->` marker.
- `skills/registry.yaml` and `references/*.yaml` must stay in the JSON-compatible YAML subset.

### Boundaries

- Main-flow features must work on both runtimes (`shared` or `adapted`); only `exclusive` extras need no parity ([ADR-032](docs/decisions/ADR-032-equal-runtimes-three-tier-support.md)).
- The installer changes files the user owns: merge, keep unrelated content, write through symlinked config files, and refuse symlinked managed directories or manifests.
- A Claude Code sync writes only `~/.claude` and `~/.claude.json`, a Pi sync only `~/.pi/agent`; `--runtime=all` checks both before writing either, and any other `--runtime` is refused. Vendor installers write elsewhere, so they run only after an interactive `y`. Do not pin Pi's npm packages.
- A template or passing check does not prove live MCP or model readiness.
- There is no database, deployment, or service client code here. Do not invent conventions for it; reassess when evidence appears.
- Keep this file slim: ownership, boundaries, and required flows only, with links for the rest.

## Verification

- `python3 tooling/generate/registry_sync.py --check`: generated files match their sources (`--self-test` adds generator and Pi render checks).
- `scripts/validate-skills.sh`: the full suite; `--release` adds the installer probes and already includes the default run; `--prose` runs the static checks and no probe.
- `scripts/b-agentic-audit.sh`: ADR traceability and size checks; `--skip-preflight` leaves out the suite.
- `bun run quality`: format, lint, type, shell, and Markdown checks. It and the pre-commit hook need the Bun in `packageManager` or newer.
- `git diff --check`: whitespace errors.

While editing, run only the checks for what changed: one probe under `tests/`, one state shard (`bash tests/state/state-probe.sh <case>`), or one `tooling/validate/` script. On the final candidate run the required checks, cheap ones first and the full suite last; never skip or weaken one to save time. The suite is costly: a new plan runs it once per candidate, with `--release` alone when the installer probes are needed and the audit with `--skip-preflight`. A candidate that changes only prompts and docs, as [`prose_scope.py`](tooling/validate/prose_scope.py) lists them, takes `--prose` in place of the suite ([ADR-079](docs/decisions/ADR-079-prose-changes-skip-the-probes.md)); it sees uncommitted changes only, so a candidate that includes commits takes the suite. An approved plan's checks still run as listed.

<!-- b-init-managed:end -->
