# ADR-045: Helpers on the agent's PATH, called by short name

- Status: Accepted
- Date: 2026-11-30
- Supersedes: in part [ADR-028](ADR-028-short-helper-wrappers.md) (the full wrapper path in skills, kernel, and
  registry, and its rejection of a `PATH` directory) and [ADR-029](ADR-029-self-describing-helper-clis.md) (printed
  commands naming the wrapper path); refines [ADR-018](ADR-018-bun-only-runtime.md)

## Context

[ADR-028](ADR-028-short-helper-wrappers.md) gave each helper one command string, the full path under
`~/.claude/b-agentic/bin/` (Pi: `~/.pi/agent/b-agentic/bin/`). That string is still long to read and type. Both
runtimes can set the `PATH` of the agent's own shell without touching a user's shell startup file: Claude Code runs the
contents of `CLAUDE_ENV_FILE`, which a `SessionStart` hook may append to, before each Bash command, and Pi builds its
shell environment from `process.env`. Both runtimes install wrappers with the same names, so one shared `PATH` entry
would let one runtime run the other's helpers.

On 2026-11-30 a marker command in a scratch folder, put on `PATH` each way, resolved in the main session and in one
subagent on both runtimes (Claude Code 2.1.332 with a `general-purpose` child, Pi 1.7.0 with a `b-planner` child).

## Decision

- Each runtime puts its own helper folder first on the `PATH` of its agent shell. Claude Code does it with the managed
  `SessionStart` hook `b-helper-path.mjs` (`startup|resume|clear|compact`), which appends one line to
  `CLAUDE_ENV_FILE`, once per file. The line prepends `$HOME/.claude/b-agentic/bin` unless it is already first, so
  sourcing it again changes nothing. The Pi extension moves `~/.pi/agent/b-agentic/bin` to the front of
  `process.env.PATH` when it loads, keeping one copy.
- The same Claude Code hook appends a second line, once per file: `if [ -n "${ZSH_VERSION:-}" ]; then setopt nonomatch; fi`.
  Agents write bash-style commands such as `grep --include=*.md`, which zsh aborts when nothing matches, even when
  the session names zsh as its shell. Under sh and bash the line does nothing. Pi needs no counterpart: its bash tool
  runs `/bin/bash` by default on Unix (read from Pi 1.8.0 on 2026-12-03), which already passes such a word through.
- Skills, the kernel, and the registry name `b-run`, `b-state`, and `b-snapshot` with their arguments, never a full
  wrapper path. There is one form and no fallback: on `command not found` the agent stops and reports.
- Printed usage, `next` lines, refusals, packets, hints, and guard messages name the short command.
  `B_AGENTIC_HELPER_DIR` still selects the runtime and no longer shapes printed text.
- Hook and status line commands in the settings file keep the long form
  ([ADR-018](ADR-018-bun-only-runtime.md)): a hook does not read the agent's `PATH`. The wrappers and their flags are
  unchanged.
- No installer prompt and no shell startup file edit. A user who wants the names in their own terminal adds the line
  the docs give.

## Consequences

- One short command string per helper on both runtimes; each agent resolves its own runtime's wrapper, also when one
  runtime was started from the other's shell.
- The `PATH` change exists only in a session started after the install: a session already open has no entry until its
  next `SessionStart` (Claude Code) or a restart (Pi). Until then a helper call fails with `command not found` and the
  agent stops.
- The hook fails open: if it cannot write, the session runs on without the names.
- In a Claude Code zsh session an unmatched glob is passed to the command literally instead of aborting it, so a
  command may act on a file whose name is the pattern itself (`rm [ab].txt` with neither `a.txt` nor `b.txt`). Other
  differences between zsh and bash remain.
- Residual risk: a command that changes `PATH` itself, such as activating an environment that holds a file with the
  same name, can shadow a helper. The full path could not be shadowed.
- Rejected: the `PATH` write inside the read-only `b-run-context.mjs` (Pi imports it), `env.PATH` in the settings file
  (a literal value frozen at install, inside the merged user configuration), links in `~/.local/bin` (outside the sync
  roots, and the runtimes would contend for each name), a short name with a full-path fallback (two forms for the model
  to choose between), and an installer prompt that edits `.bashrc` or `.zshrc` (writes a user file for a line the user
  can add).

Evidence: [`claude/hooks/b-helper-path.mjs`](../../claude/hooks/b-helper-path.mjs),
[`pi/extensions/b-agentic/guard.mjs`](../../pi/extensions/b-agentic/guard.mjs),
[`references/kernel.template.md`](../../references/kernel.template.md),
[`tooling/validate/behavior.py`](../../tooling/validate/behavior.py), and
[`tests/hooks/hooks-probe.sh`](../../tests/hooks/hooks-probe.sh).
