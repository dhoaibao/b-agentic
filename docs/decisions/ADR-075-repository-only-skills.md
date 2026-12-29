# ADR-075: A skill only this repository uses is generated into it, never installed

- Status: Accepted
- Date: 2026-12-29
- Supersedes: in part [ADR-070](ADR-070-drawio-removed.md) (every registry skill is installed) and
  [ADR-032](ADR-032-equal-runtimes-three-tier-support.md) (no Pi file is committed)

## Context

`b-agentic-audit` checks b-agentic against its own design record, yet every install shipped it and
routed to it in every repository. Another skill of that kind is planned.

## Decision

- `skills/registry.yaml` keeps such skills under `repository_skills`, apart from `skills`. Their
  prompt stays under `skills/<name>/`.
- The generator writes each one to `.claude/skills/`, `.pi/skills/`, and `.pi/prompts/`, committed
  and checked like other generated files.
- No installed file names one. `AGENTS.md` routes to it, and the kernel lets its Delegation
  boundary send it to a specialist.
- A repository skill is a utility: never a run phase or the routing entry.

## Consequences

- The installers are unchanged: they read only `skills`, so the next install removes an
  unmodified old copy and keeps an edited one.
- Until a machine is installed again, the old personal copy wins over the project copy on Claude
  Code.
- Pi loads the copies only once the project is trusted, and trust covers anything else under `.pi/`.
- The kernel exception applies in every repository, so it covers only a read-only specialist the
  kernel lists; a project skill that names one is a delegated skill, under the same rules.

## Rejected

- A flag on entries of `skills`: one missed filter would ship the skill.
- Hand-written project skills: two copies with no generator check.
- One copy for both runtimes: the delegation wording differs.

Evidence: [`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py),
[`skills/registry.yaml`](../../skills/registry.yaml),
[`tooling/validate/behavior.py`](../../tooling/validate/behavior.py), and
[`tests/install/pi-install-probe.sh`](../../tests/install/pi-install-probe.sh).
