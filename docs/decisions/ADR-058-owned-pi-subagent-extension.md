# ADR-058: An owned subagent extension on Pi

- Status: Accepted
- Date: 2026-12-13
- Supersedes: [ADR-030](ADR-030-pi-runtime-rendered-at-install.md) in part (`pi-subagents` in the package list and child
  gating through its registration), [ADR-031](ADR-031-pi-worker-steps.md) in part (the `subagent` and `subagent_launch`
  tools, child gating, and discovery folders), and [ADR-032](ADR-032-equal-runtimes-three-tier-support.md) in part
  (`subagent_config` in the Pi-only extras). It also ends the `pi-subagents` mechanisms
  [ADR-011](ADR-011-pi-second-runtime.md) described.

## Context

b-agentic delegated on Pi through the npm package `pi-subagents`, which runs each child inside the parent's Pi process
and reads Pi internals. To wait for a child's MCP servers it sent a made-up `codemode` call to Pi's MCP hook. Pi 1.10.0
made `codemode` report no reachable tools, so with `pi-subagents` 0.90.0 the wait returned at once and every profile
that selects an MCP tool failed to start. No release fixed it at the time of this decision, and the next release line
replaces the `subagent` tool with several tools.

b-agentic uses a narrow slice of the package: one call that waits for one agent, the rendered profiles, and a hook that
loads the guard into every child. A manual spike on Pi 1.10.0 showed that a plain `pi` child process does that job:
its MCP tools are callable on the first turn, the guard refuses a secret read, the permission system denies a denied
command and refuses an `ask` when no parent can answer, and a missing extension path stops the process.

## Decision

- b-agentic ships `pi/extensions/b-subagent`, which registers the tool `b-subagent` (`agent`, `task`). Each call starts
  `pi --mode json -p --no-session -ne` with explicit `-e` entries for the b-agentic guard, the permission system,
  `builtin:mcp` (only when the profile names an MCP tool, since Pi's `--tools` filters MCP tools only then), and the
  provider extension mapped for the profile's model, plus the profile's `--tools`, `--model`,
  `--thinking`, and `--system-prompt`. A missing entry refuses the call before a child starts.
- Profiles come from a trusted project's `.pi/agents`, else from `~/.pi/agent/agents`. An unknown agent or profile key,
  a blank `tools` list, or nested delegation is refused.
- Parallel work is several calls in one assistant message, which Pi runs at the same time, up to a configured cap.
- Providers are declared: `references/runtimes.yaml` maps a model provider to the extension that registers it. An
  installed package that is not mapped is never loaded into a child.
- A user sets a read-only agent's model and thinking with `b-subagent.agentOverrides` in Pi's user settings; `b-worker`
  takes none.
- The guard refuses every `subagent*` tool, and refuses `b-subagent` while the guard or permission entry is missing.
- The installer removes `npm:pi-subagents` only where its manifest records that b-agentic added it.
- A call may set `background: true` or `resume: <id>`; without either it behaves as above, with no session. Both are
  for profiles without `edit` or `write`. Background needs an interactive or RPC parent, returns the id at once, and
  ends with one follow-up message that starts a turn. Resume continues a finished child of the same parent session.
- The tool itself refuses a resume when the id, outcome, agent, profile, override, model, thinking, trust, folder,
  session file, or repository snapshot (the installed `b-candidate-snapshot.mjs`) does not match. That the follow-up is
  the same work stays a kernel rule.
- Only background children keep a Pi session, under `~/.pi/agent/b-subagent/sessions/` (mode 0700), deleted with the
  parent session or after 7 days untouched. What decides a resume is held in memory, never read back from disk.

Rejected for background and resume: keeping a session for every call (changes a plain call); background for
`b-worker` (never two writers in a tree); child sessions in the repository's `.b-agentic` (would change the snapshot),
in Pi's own sessions folder (shown in `/resume`), or in the OS temp folder (shared); delivery as `steer` (cuts into a
running turn) or `nextTurn` (never wakes an idle session); checking only `HEAD` on resume (misses a changed tree).

Rejected: waiting for an upstream release (specialists stay broken and the dependency on internals stays); pinning Pi
(ADR-030 pins nothing, and it only avoids this one break); forking or vendoring `pi-subagents` (about 100,000 lines and
the same internals); patching the installed package (lost at the next update); loading every installed package into a
child (unknown hooks inside a gated session).

## Consequences

- b-agentic owns the child safety boundary it used to get from the package's required-extension registration.
- The extension still depends on Pi: its CLI flags, its JSON event stream, its extension API, and the permission
  system's parent-session variable. Pi states no stability policy, so the manual spike after each upgrade stays.
- Chain mode, fleet views, Herdr and intercom integration, and `pi-subagents` settings are gone.
- Each child pays a process start.
- An MCP server slower than Pi's 10-second first-prompt wait is missing from that child.
- Background children's task text and tool results are stored on disk while their parent session lasts.
- A resume compares protected paths by name only and does not see ignored files.
- A print or JSON parent has no background runs.
- Pi shows a completion message to the model as user text. The child's output is fenced with a value the child never
  saw and labelled as evidence; the guard and permissions still gate every tool call.
- Whether a child's `ask` reaches a live interactive parent is checked by hand, not by a test.

Evidence: [`pi/extensions/b-subagent`](../../pi/extensions/b-subagent),
[`pi/extensions/b-agentic/guard.mjs`](../../pi/extensions/b-agentic/guard.mjs),
[`references/runtimes.yaml`](../../references/runtimes.yaml),
[`tests/pi/guard-probe.sh`](../../tests/pi/guard-probe.sh).
