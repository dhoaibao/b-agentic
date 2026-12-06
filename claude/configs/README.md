# Claude Code configuration ownership

`mcp.base.json` is the canonical checked-in MCP template;
`settings.template.json` is generated from `references/mcp_operations.yaml` and
the hook list in `tooling/generate/registry_sync.py`. Edit sources and run
`python3 tooling/generate/registry_sync.py`, never the generated file.

| Source | Installed path (default `~/.claude`) | Owner |
| --- | --- | --- |
| `settings.template.json` | `settings.json` | Claude Code; only missing `permissions.allow/ask/deny` rules and hook commands are added, each recorded in the manifest; `statusLine` is set only when none is configured (or it is still the recorded one), so your own status line is kept and reported |
| `mcp.base.json` | `~/.claude.json` (`mcpServers`) | Claude Code; ten servers, no stored credentials (`${VAR}` references); `tablepro`, `excalidraw`, `drawio`, and `notion` install only when selected (`--with=ID` or the installer checkbox); an entry you already have that differs is kept |
| none for DataGrip | same file | The DataGrip MCP entry is user and IDE managed (Auto-Configure in DataGrip); b-agentic ships only its `mcp__datagrip__*` permission rules; the read-only `allow` rules install only when the optional `datagrip` component is selected, while the `ask` rules always ship |
| `agents/b-*.md` | `agents/b-*.md` | Five generated read-only specialist profiles (tool allowlists, no editing tools), including `b-reviewer`, and the `b-worker` writer profile for approved `b-flow` plan steps |
| `../hooks/*.mjs` | `b-agentic/hooks/` | `b-path-guard`, `b-alexandria-guard` (a fail-closed `PreToolUse` hook on `firecrawl_scrape` that asks when its `alexandria` argument would run billed provider lookups), `b-verify-gate`, `b-spec-context` (a fail-open `SessionStart` hook on `compact` that points back at approved `docs/specs/*.md`), `b-run-context` (a fail-open `SessionStart` hook that points at the active `b-flow` run id and phase), `b-helper-path` (a fail-open `SessionStart` hook that, through `CLAUDE_ENV_FILE`, puts `b-agentic/bin/` first on the session's `PATH` and lets zsh pass unmatched globs through as bash does, [ADR-045](../../docs/decisions/ADR-045-helpers-on-agent-path.md)), `b-shell-context` (a fail-open `SessionStart` hook on `startup`, `resume`, `clear`, and `compact` that emits one line naming the Bash or Zsh shell from `CLAUDE_CODE_SHELL`, `$SHELL`, or zsh-before-bash across `PATH` and standard install directories, without executing candidates), `b-codegraph-session` (a silent fail-open `SessionStart` hook on `startup`, `resume`, `clear`, and `compact` that launches `b_codegraph_worker.py` detached to run only `codegraph sync -q <root>` for a Git worktree with a proven valid local index, under a metadata-dir `flock` with `CODEGRAPH_DIR=.codegraph`, telemetry and watch-fallback Git hooks disabled, child `core.fsmonitor=false`, and silent skips for unsafe or unprovable checkouts: submodules, symlinks, protected paths, Git clean/process filters; it never runs `init`) |
| `../bin/*.mjs`, `../bin/*.py`, `../bin/b-*` wrappers | `b-agentic/bin/` | `b-state`, `b-run`, and `b-snapshot` (short `sh` wrappers that skills call by name, installed owner-executable with the absolute Bun path, ADR-028 and ADR-045; start a new session after an install, and see the [operational reference](../../REFERENCE.md) for the optional `PATH` line for your own terminal), `b-candidate-snapshot` (the candidate fingerprint used by the review gate), `b-state` (the `b-flow` run-state helper; main session only, fails closed), `b_run.py` (the single writer and validator of the run's markdown artifacts, schemas in `b-agentic/references/artifacts.yaml`: a launcher of `b_run_lib.py`, whose checked-hash bytecode the installer builds into `b-agentic/bin/__pycache__/`, ADR-040), `b_codegraph_worker.py` (the detached, guarded per-worktree CodeGraph `sync -q` worker launched by `b-codegraph-session` and Pi), `b-statusline` (the status line: model and effort, repo and branch, context, session cost, cache hit ratio, 5-hour and weekly limits; read-only), `b-lim` (you type `b-lim claude` or `b-lim pi` to run the agent under a resource cap shared by all such sessions; only those two names, and a warning with no limit where no systemd user manager is usable, [ADR-049](../../docs/decisions/ADR-049-b-lim-session-resource-limits.md); defaults, overrides, risks, and the `PATH` line are in the [operational reference](../../REFERENCE.md)) |
| `../../skills/*/SKILL.md` | `skills/b-*/SKILL.md` | Generated skills, also the `/b-*` commands |
| `../../references/kernel.template.md` | block in `CLAUDE.md` | Generated kernel between `<!-- b-agentic:start -->` and `<!-- b-agentic:end -->` |

The installer records everything it owns in `b-agentic/install.json`, backs up
each user file it changes under `b-agentic/backups/`, keeps files you modified,
refuses a symlinked managed directory or manifest, writes through (never replaces)
a symlinked config file, and never touches `~/.config/opencode` (a removed runtime; see
[ADR-020](../../docs/decisions/ADR-020-claude-code-only-again.md)) or `~/.pi` (the opt-in Pi runtime has its own installer; see
[pi/README.md](../../pi/README.md)). A hook entry or file an
earlier release recorded and this one no longer ships is retired on upgrade:
`settings.json` stops naming a script before the script is deleted, a hook you
edited is kept and reported, and its script is kept until that entry is gone.
State written at run time lives in `b-agentic/`, including the local run-stats store
(`run-stats.jsonl`, switched off by an empty `run-stats.off` beside it; see
[ADR-035](../../docs/decisions/ADR-035-local-run-stats.md) and the
[operational reference](../../REFERENCE.md)), and the repository registry beside it
(`run-stats-repos.jsonl`, the checkout paths that `b-run stats --repos` lists; the same
off file stops new entries, and deleting a line or the file forgets a checkout; see
[ADR-037](../../docs/decisions/ADR-037-run-stats-repo-registry.md)); install, sync, and
uninstall never touch these files. An older install wrote
`codex-approved-repos.json`, a per-repository approval for sending a repository
to Codex (OpenAI); nothing reads it since the Codex gate was removed
([ADR-043](../../docs/decisions/ADR-043-remove-codex-review-gate.md)), and
an upgrade or uninstall leaves that user data alone.

Servers use Claude Code's standard shape (`type` `stdio` or `http`). Credentials
are environment references; expansion of those references in the user-scope MCP
file follows Claude Code's documented behavior and is not exercised by this
repository's checks. Restart Claude Code after changing MCP configuration.
