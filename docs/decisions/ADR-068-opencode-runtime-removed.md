# ADR-068: The OpenCode runtime is removed

- Status: Accepted
- Date: 2026-12-24
- Supersedes: [ADR-059](ADR-059-opencode-replaces-pi.md) and in part [ADR-060](ADR-060-three-supported-runtimes.md),
  [ADR-061](ADR-061-opencode-anthropic-subagent-models.md), and
  [ADR-067](ADR-067-anthropic-5-6-subagent-models.md)

## Context

OpenCode came back as a runtime in [ADR-059](ADR-059-opencode-replaces-pi.md) and stayed as a third
supported runtime under [ADR-060](ADR-060-three-supported-runtimes.md), with its own installer, rendered tree,
guard and auto-mode plugin, tests, validators, and documentation. The user asked to remove it for the
maintenance burden: the third runtime, its installer, tests, validators and docs cost more to keep than it
returns. The runtime was last present at commit `0d2aa5a0`. The live install on this machine was uninstalled
with `./install.sh --runtime=opencode --uninstall` before the edits, while HEAD still matched that commit.

## Decision

- Claude Code (the default) and Pi stay supported runtimes. `--runtime=opencode` is refused before any write
  with a message naming this ADR and commit `0d2aa5a0` as the uninstall route; `--runtime=all` handles only
  Claude Code and Pi and leaves any existing `~/.config/opencode` tree byte-identical.
- The OpenCode runtime source in opencode/, its tests in tests/opencode/, its installer, its render path in
  `tooling/generate/registry_sync.py`, and its entry in `references/runtimes.yaml` are deleted.
  `--render opencode` exits 2 and creates nothing.
- OpenCode runtime detection, its session-id handling, and its profile parsing and checks are removed from
  the state helpers. The value `opencode` stays as a legacy value in `RUNTIMES`, `STATS_HOMES`, and the
  `run_stats` runtime enum so stored runs and run stats remain readable (user decision).
- Historical ADRs stay with supersession notes; the three OpenCode specs under `docs/specs/` are deleted
  (user decision). Deleted-file citations become plain text.
- An existing install under `~/.config/opencode` is not touched by this repository. Uninstall it from a
  checkout of commit `0d2aa5a0` with `./install.sh --runtime=opencode --uninstall` (user decision).
- `~/.config/opencode` stays a protected destination and source path for the Claude Code, Pi, and installer
  guards, reworded to name this ADR.

## Consequences

- `references/runtimes.yaml` holds only the `claude` and `pi` entries; `install.sh --runtime=all` preflights,
  plans, and applies Claude Code and Pi only.
- Stored runs whose runtime is `opencode` stay readable; unknown runtimes still fail.
- Tests, probes, and validators that covered OpenCode are removed or cover only Claude Code and Pi.
- The OpenCode guard and auto-mode plugins and the judge evaluation corpus exist only in git history.
- An OpenCode install that is not uninstalled keeps working but stops receiving updates; OpenCode also reads
  `~/.claude/skills`, so it would load the Claude Code skills without b-agentic's OpenCode guard plugin.
- A later second runtime needs a new ADR; number 068 is not reused.

Evidence: [`install.sh`](../../install.sh), [`references/runtimes.yaml`](../../references/runtimes.yaml),
[`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py),
[`claude/bin/b-state-core.mjs`](../../claude/bin/b-state-core.mjs), and
[`claude/bin/b_run_lib.py`](../../claude/bin/b_run_lib.py).
