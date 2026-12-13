# OpenCode runtime

The hand-written parts of the OpenCode runtime, which is proposed to replace Pi
([ADR-059](../docs/decisions/ADR-059-opencode-replaces-pi.md)). No installer ships it yet.

- `bin/` holds the helper wrappers. They set `B_AGENTIC_HELPER_DIR`, so `b-state`, `b-run` and `b-snapshot` take
  `OPENCODE_SESSION_ID` as the lock owner and never an inherited Claude Code or Pi session id. Run stats are not kept
  on OpenCode yet.
- The kernel, skills, commands, agents and permissions are rendered from the canonical sources:
  `python3 tooling/generate/registry_sync.py --render opencode --out DIR`. The rendered tree is never committed.
