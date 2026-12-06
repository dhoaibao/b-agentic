# ADR-052: SessionStart shell-context and CodeGraph session hooks, and a bounded detached sync

- Status: Accepted
- Date: 2026-12-06
- Supersedes: [ADR-001](ADR-001-b-agentic-design-record.md) in part (the "does not promise detached background work" non-goal under Consequences, for the one CodeGraph sync worker below)

## Context

Two managed `SessionStart` hooks shipped after [ADR-001](ADR-001-b-agentic-design-record.md)
without a decision record, in the commits "feat: add session shell context advisory" and
"feat: sync CodeGraph index on session start". ADR-001 describes every other managed hook with
its accepted risks; these two were documented only in the operational reference, the README
files, and an install runbook. A b-agentic audit found that the CodeGraph hook conflicts with two
written statements: ADR-001's Consequences say the repository does not promise detached
background work, and kernel rule 6 says never to run CodeGraph init, index, sync, daemon, or
install. The runbook reconciles the second (agents never run those commands; the hook does), but
the design record did not.

## Decision

- Record `b-shell-context` as a fourth `SessionStart` hook on `startup|resume|clear|compact`. It
  emits one `additionalContext` line naming the shell Claude Code's Bash tool uses (Bash or Zsh,
  chosen from `CLAUDE_CODE_SHELL`, then `SHELL`, then a `PATH` search), checks candidates without
  running them, rejects control characters and oversized values, sets no `onFailure`, and exits 0
  silently on any error. Pi gets a counterpart in its guard extension, which injects the same
  advisory once before the next model call.
- Record `b-codegraph-session` as a fifth `SessionStart` hook on the same matcher, also launched
  by Pi's guard on its session-start and compaction events. It starts one detached Python worker
  and neither waits for it nor emits context. The worker runs `codegraph sync -q` only in a Git
  worktree whose root holds a real local index and that passes the boundary proof (no symlinked,
  protected, or oddly formed source paths, no submodules or nested repositories, no effective
  Git clean or process filter). Before it creates its lock file it returns unless the worktree
  root holds a real `.codegraph` directory, so an unindexed checkout gets no lock file; the full
  index proof stays under the lock. Any missing tool, lock contention, failed check, or command
  error is a silent no-op, and it never runs `init`, `index`, or a daemon command.
- Scope ADR-001's detached-work non-goal: the repository still promises no general detached
  background work. This worker is the one bounded exception, limited to `codegraph sync -q` in
  a checked worktree, one run per worktree at a time (a nonblocking lock drops overlapping
  triggers), with a timeout.
- State that kernel rule 6 binds agents, not managed automation. Agents never run CodeGraph
  lifecycle commands; the installed hook may run the single `sync` command above, because the
  user installs and enables the hook, and nothing in the rule's text names that distinction.
  The kernel text is unchanged, so no generated asset changes.
- Accept these risks:
  - A vendor binary found on `PATH` runs automatically. The worker drops `GIT_*` variables and
    relative `PATH` entries and sets its own CodeGraph variables (telemetry off, watch-fallback
    Git hooks off, `core.fsmonitor=false` for child Git calls), but passes the rest of the
    environment through.
  - The sync writes inside the repository's `.codegraph` directory without a prompt per run. The
    index is derived data and the hook skips every checkout whose proof fails, but a sync still
    changes files the user did not ask to change in that session.
  - The index check mirrors CodeGraph v1.6.7's own initialized test (a regular database file of
    at least 100 bytes with a `nodes` table). A CodeGraph change that makes its own test
    stricter could let the worker sync while CodeGraph selects an unchecked ancestor index, so
    the check must be revisited on a CodeGraph upgrade.
  - Live delivery of `SessionStart` context is unverified for `b-shell-context`, as for
    `b-run-context` in ADR-001 (upstream issues 10373, 93458, and 15174), so the advisory is best
    effort.
- Rejected: leaving both hooks documented only in the reference (the design record would keep
  contradicting shipped behavior); one ADR per hook (same wiring and matcher, more index churn);
  rewording the kernel rule (adds a kernel-policy change and regeneration for a distinction the
  ADR can state); moving the lock under `.codegraph` (it would write into the index directory
  and break the lock's inode-stability checks); deleting the lock after use (it races other
  holders).

## Consequences

- ADR-001's non-goal now reads as scoped by this record; ADR-001 points here from its top note,
  its hook paragraphs, and the Consequences sentence.
- A user with `codegraph` and `python3` on `PATH` gets background index syncs in every indexed
  checkout where they start a session. A global Git clean or process filter (for example Git LFS)
  makes the hook do nothing in every repository, without a message.
- Lock files already created in unindexed repositories by earlier versions stay; they are empty
  and harmless to Git.
- Not checked: whether `SessionStart` context is delivered live, and how a sync behaves next to a
  running CodeGraph daemon.

Evidence: [`claude/hooks/b-shell-context.mjs`](../../claude/hooks/b-shell-context.mjs),
[`claude/hooks/b-codegraph-session.mjs`](../../claude/hooks/b-codegraph-session.mjs),
[`claude/bin/b_codegraph_worker.py`](../../claude/bin/b_codegraph_worker.py),
[`claude/configs/settings.template.json`](../../claude/configs/settings.template.json),
[`pi/extensions/b-agentic/guard.mjs`](../../pi/extensions/b-agentic/guard.mjs),
[`references/kernel.template.md`](../../references/kernel.template.md),
[`tests/hooks/hooks-probe.sh`](../../tests/hooks/hooks-probe.sh),
[`REFERENCE.md`](../../REFERENCE.md),
[`docs/runbooks/install-prerequisites.md`](../runbooks/install-prerequisites.md).
