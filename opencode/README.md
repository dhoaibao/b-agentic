# OpenCode runtime

The hand-written parts of the OpenCode runtime, which is proposed to replace Pi
([ADR-059](../docs/decisions/ADR-059-opencode-replaces-pi.md)). No installer ships it yet.

- `bin/` holds the helper wrappers. They set `B_AGENTIC_HELPER_DIR`, so `b-state`, `b-run` and `b-snapshot` take
  `OPENCODE_SESSION_ID` as the lock owner and never an inherited Claude Code or Pi session id. Run stats are not kept
  on OpenCode yet.
- `plugins/b-agentic/` is the guard plugin: likely-secret paths and `.b-agentic` run artifacts on the file tools, an
  ask for worktree removal and for a billed `alexandria` lookup, the verify reminder, and run, spec and shell context.
  It reuses the hook modules of `claude/hooks`, which it loads from `b-agentic/hooks/` beside the `plugins/` folder.
  With OpenCode's `machines` flag on, it refuses `cd`, the machine copy and move tools, and any path that names a
  computer, since it cannot check what they reach.
  It does not check shell commands; the rendered `policies` do. OpenCode runs without a plugin that fails to load, and
  a project configuration can remove it. No judge decides asks yet.
- Checks: `node tests/opencode/guard-cases.mjs` needs only node and ripgrep; `bash tests/opencode/plugin-probe.sh`
  runs the installed `opencode` against a scripted local model under throwaway folders, and skips without it.
- The kernel, skills, commands, agents and permissions are rendered from the canonical sources:
  `python3 tooling/generate/registry_sync.py --render opencode --out DIR`. The rendered tree is never committed.
