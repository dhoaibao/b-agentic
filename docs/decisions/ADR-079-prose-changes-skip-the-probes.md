# ADR-079: A change to prompts and docs only takes the static checks, not the probes

- Status: Accepted
- Date: 2026-12-31
- Supersedes: none

## Context

A change to a skill prompt took the full suite. In one checkout's local records of 135 finished runs, counted on
2026-12-31, all 11 whose scope held only prose, a skill prompt included, ran it and none recorded a failure; all 7 with
a recorded suite failure had other paths in scope. The probes test code on fixture repositories and check what no
prompt or doc of this repository says; the static checks do. The user chose a narrower required check for such changes.

## Decision

- `scripts/validate-skills.sh --prose` runs every static check and no probe.
- It first refuses unless every uncommitted change, staged, unstaged, or untracked, is on the prose list in
  `tooling/validate/prose_scope.py`: skill prompts, their generated copies, `docs/**/*.md`, `AGENTS.md`, and the
  READMEs. A rename counts both paths. It also refuses a clean tree, a git failure, and `--release`.
- A candidate of only such changes takes it in place of the full suite. Every other change takes the suite. The default
  run, `--release`, and CI are unchanged, and an approved plan's checks still run as listed.

## Consequences

- Loading changed prompts in a real Pi is no longer a required check for such a change. CI does not do it either, as Pi
  is not installed there; the full suite on a machine with Pi does (`tests/pi/guard-probe.sh`).
- Committed but unchecked code is invisible to `--prose`.
- A probe that starts to check what a prompt or doc of this repository says must take those paths off the list.

Rejected: a rule in `AGENTS.md` alone, which nothing would enforce; choosing probes by path for code changes, where
every recorded suite failure occurred.

Evidence: [`tooling/validate/run.sh`](../../tooling/validate/run.sh),
[`tooling/validate/prose_scope.py`](../../tooling/validate/prose_scope.py), and
[`.github/workflows/validate.yml`](../../.github/workflows/validate.yml).
