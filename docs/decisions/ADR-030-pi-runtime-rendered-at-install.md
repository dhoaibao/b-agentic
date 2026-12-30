# ADR-030: Pi as an opt-in second runtime, rendered at install time

- Status: Accepted
- Date: 2026-11-21
- Note: [ADR-032](ADR-032-equal-runtimes-three-tier-support.md) supersedes the opt-in secondary-runtime framing and the four-weeks-unused kill criterion below; Pi and Claude Code are equal main-flow runtimes under the three-tier model, while Claude Code stays the default install and Pi stays rendered at install time. [ADR-033](ADR-033-opt-in-vendor-tool-installs.md) supersedes the "installer never installs Pi" rule below for explicit `[y/N]` prompts on an interactive terminal after sync.
- Supersedes: [ADR-020](ADR-020-claude-code-only-again.md) and [ADR-027](ADR-027-antigravity-runtime-removed.md) (no-second-runtime decision), and the no-second-runtime lines of [ADR-001](ADR-001-b-agentic-design-record.md). Claude Code stays the default runtime and `install.sh --runtime=pi` installs the opt-in Pi runtime under `~/.pi/agent`.
- Superseded by [ADR-059](ADR-059-opencode-replaces-pi.md): OpenCode replaces Pi as the second runtime. [ADR-060](ADR-060-three-supported-runtimes.md) reversed that in part: Pi stays supported beside OpenCode, so this record applies to Pi.
- Note: [ADR-068](ADR-068-opencode-runtime-removed.md) removed the OpenCode runtime; Pi stays supported beside Claude Code, so this record still applies to Pi.
- Superseded in part by [ADR-076](ADR-076-rtk-removed.md): the installer no longer offers RTK or its hook.

## Context

[ADR-020](ADR-020-claude-code-only-again.md) removed OpenCode and said a further runtime needs a new ADR that supersedes it;
[ADR-027](ADR-027-antigravity-runtime-removed.md) removed Antigravity the same way, and [ADR-011](ADR-011-pi-second-runtime.md)
had earlier carried Pi. Each was removed for the same reason: a second generated tree, installer, guard and parity checks
cost more than they returned. The user now wants the Pi coding agent (`@earendil-works/pi-coding-agent`, 1.6.0 dated
2026-11-20) back beside Claude Code, with every workflow, so that b-agentic can run on models from many providers, and
asked for the adapter to stay as thin as possible.

Cost of the earlier attempt, measured at commit `ba7bc2db` (the last Pi tree): 56 Pi-only files and 5,356 lines, of which
3,062 were generated and committed (skills, prompts, agents, a 906-line permission config) and 2,294 hand-written
(extension 298, installer 982, tests 1,014). The OpenCode removal deleted 89 files and 15,002 lines, the Antigravity
removal 59 files and 5,800 lines.

Pi facts used here come from its documentation and source read on 2026-11-21 and from a spike (below). Pi has no
permission system, sandbox, subagents, plan mode or background shell of its own; it has TypeScript extensions with
`tool_call` (can block), `agent_before_settle` (can request one more turn), `session_start`, `before_agent_start`
and `user_bash` hooks, built-in MCP, skills (Agent Skills format), prompt templates, and `-p`, JSON and RPC modes. Its
extension API has no stated stability policy and changed at 1.2.0, 1.5.0 and 1.6.0.

Spike, run on 2026-11-21 against Pi 1.6.0 in an isolated install and agent directory with a scripted offline model and
the old owned guard unchanged (the probe scripts were not committed then; the guard probe and the manual spike now live
under `tests/pi`):

- Guard and packages: the owned guard, pi-subagents 0.89.2, `@gotgenes/pi-permission-system` 42.2.0 and
  `@juicesharp/rpiv-ask-user-question` 2.15.0 load. Synchronous and background subagent children are gated through
  `registerRequiredChildExtensions` with `requireForAllRunners`; the verify reminder fires once in `-p` and JSON modes;
  gotgenes parses shell commands with its bundled wasm grammar when npm install scripts are skipped, so deny rules
  (`reset --hard`, `sudo`, secret reads, compound commands) hold; nested `codemode` calls pass the same gates.
- Environment: the model's bash tool sees `PI_SESSION_ID`; a throwing auto-discovered extension makes `pi` exit 1 and run
  nothing; MCP tools with direct exposure are named `mcp__<server>__<tool>` with other characters replaced by `_`;
  `/skill:NAME` works in `-p` and RPC once `skill` is allowed, a skill in the agent directory beats the same name under
  `~/.agents`, and a settings entry can add `~/.claude/skills`.
- Gaps: `user_bash` (a user's `!` command, also the RPC `bash` command) is gated by neither the owned guard nor gotgenes;
  the permission config must allow `skill` and name `codemode`; `pi -p` waits for EOF on an open non-terminal stdin, so
  a driver passes `</dev/null`; Pi has no background bash; `@gotgenes/pi-permission-model-judge` is not an auto mode (it only
  denies mistyped paths) while `pi-permission-classifier` 0.6.1 is a chain link that judges the asks of the permission
  system, fails safe and must load before it, though its allow and deny verdicts were not exercised without a real model.

## Decision

- Pi is an opt-in second runtime (later superseded in framing by [ADR-032](ADR-032-equal-runtimes-three-tier-support.md), which establishes equal main-flow status while keeping the `--runtime=pi` install flag and Claude Code default). Claude Code stays the default, and every generated Claude file stays byte-identical:
  the Claude render is the identity render and never applies the glossary or kernel overrides.
- Nothing is pinned. The floor is Pi 1.6.0, the version the spike ran on; the Pi package entries name npm packages without
  versions (`pi-permission-classifier` before `@gotgenes/pi-permission-system`, `pi-subagents`,
  `@juicesharp/rpiv-ask-user-question`), a pin in that list fails the generator check, and the installer never installs
  npm packages itself (without an explicit `y` on a post-sync interactive `[y/N]` prompt—superseded in part by
  [ADR-033](ADR-033-opt-in-vendor-tool-installs.md), which offers `curl -fsSL https://pi.dev/install.sh | sh`,
  `curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh`, and
  `curl -fsSL https://raw.githubusercontent.com/colbymchenry/codegraph/main/install.sh | sh` after sync on an interactive
  terminal, plus the RTK Pi hook prompt added by [ADR-056](ADR-056-pi-rtk-hook-prompt.md)
  (`rtk init -g --agent pi --hook-only --auto-patch` when `rtk` is found and `~/.pi/agent/extensions/rtk.ts` is absent;
  that file is the user's and uninstall leaves it), and skipped under `-y`, `--dry-run`, `--uninstall`, non-terminal stdout, or no
  `/dev/tty`—it prints the Pi version and warns below the floor). A new release can break a guard silently, so
  the owned extension fails closed when the API it relies on is missing, and a manual spike script is run after each
  Pi upgrade.
- The Pi tree is generated at install time and not committed. `tooling/generate/registry_sync.py --render pi --out DIR`
  writes the kernel, 20 skills, 20 prompt templates and 6 agents (5 read-only specialists plus `b-worker`, per [ADR-031](ADR-031-pi-worker-steps.md)) into a new or empty directory outside the checkout, and
  refuses a Claude render, a directory inside the checkout or a non-empty one. `--check` and `--self-test` render Pi in
  memory and fail on a forbidden Claude token, an unresolved marker, a glossary entry that matches nothing, an over-budget
  kernel or a specialist agent with an editing tool, so the Pi output is verified without ever living in the repository.
- One set of canonical prompts serves both runtimes. A bare marker line and a closing line fence a block that only the
  named runtime keeps (the marker lines may be indented, so a block inside a Markdown list item keeps the list intact),
  beside the existing per-line markers and the glossary, with at most 10 marker lines in all (8 originally; 3 after [ADR-031](ADR-031-pi-worker-steps.md) made the worker flow shared). On Pi the review gate is the read-only
  `b-reviewer` subagent only and b-flow records `--gate reviewer`; `b-worker`, worker steps, and parallel steps were later
  enabled on Pi by [ADR-031](ADR-031-pi-worker-steps.md) (originally omitted here); checks that Claude Code runs together
  were originally run one at a time and were later aligned to parallel `bash` tool calls in one assistant message via
  [ADR-031](ADR-031-pi-worker-steps.md);
  `AskUserQuestion` becomes `ask_user_question`; no status line, todo, plan mode or sandbox is ported.
- `--render pi` renders the kernel, skills, prompts, agents and the Pi permission, MCP and settings configuration. The owned
  extension (path guard with `user_bash`, verify gate, context injection, child gating, fail-closed capability checks) and the
  installer are hand-written; the shapes of the Pi data in the runtime vocabulary file are validated by the generator
  check, `runtime_parity.py` and `mcp_policy.py`.
- The helpers became runtime-neutral: `PI_SESSION_ID` is the lock owner when no Claude Code variable is set, and
  `B_AGENTIC_HELPER_DIR` (a `~/` or absolute path, mirrored in three copies and checked by a parity probe) changes the
  folder their printed commands name and is the signal that the helpers run on Pi (gate
  `reviewer` only; worker and worktree behavior was later unified with Claude Code in [ADR-031](ADR-031-pi-worker-steps.md)). An explicit empty `--owner` is refused by both `b-state` and `b-run`.
- The classifier is made eligible at install, not proven. `pi-permission-classifier` enables itself in neither of two
  places: the permission system consults only the links its `authorizerChain` names, and the classifier registers a link
  only when its own config file exists (a config.json in a pi-permission-classifier folder under the agent's extensions
  folder). The rendered permission config therefore carries
  `authorizerChain: ["permission-judge"]`, which the installer appends to the user's own chain (their links and order stay;
  only the link it added is recorded and removed on uninstall). The installer creates that config as `{}` only when the
  file is absent, and never replaces it, not even with `--force`, because `/permission-model` keeps the user's choice of
  judge there; a `{}` the user wrote is left alone and survives an uninstall. By the package's documentation `{}` means
  the session's chat model judges. A link or file the user removes comes back on the next install, as a rule or package
  does. A live test on 2026-11-22 found both steps missing from the earlier installer.
- Kill criterion (superseded by the Maintenance gate in [ADR-032](ADR-032-equal-runtimes-three-tier-support.md)): remove the Pi runtime, by a new ADR, when it goes unused for four weeks or when two Pi or package
  upgrades break the spike.
- Acceptance: this ADR moved to Accepted on 2026-11-23 after the 2026-11-22 live install and workflow check and the user's 2026-11-23 confirmation of practical Pi use without issues (see Acceptance below).

## Consequences

- Maintenance is the real cost. Run 2 added about 450 hand-written lines (generator, runtime data, prompt markers); runs 3 and 4
  are estimated at a few hundred lines of extension and several hundred for the installer, plus tests, so the hand-written
  total is expected to land near the earlier 2,294 lines, not far below. What this attempt avoids is the 3,062 committed
  generated lines, the double regeneration on every prompt edit and the rule-by-rule permission parity.
- Every glossary entry quotes Claude wording, so a later edit of that wording makes `--check` fail until the entry is
  updated; that failure is the intended signal, not a defect.
- Unverified on Pi 1.6.0: the agent frontmatter keys (`excludeTools`, `systemPromptMode`, inheritance flags) and the
  `mcp:<server>/<tool>` tool ids carried over from the earlier tree; `argument-hint` and `$ARGUMENTS` in prompt templates;
  the 1024-character description limit; whether Pi reads a `CLAUDE.md` in a subdirectory on demand (it loads the working
  directory and its parents); the exit codes of `--mode json` on a failed response; Pi's own package install with scripts;
  billing and terms of a Claude Pro or Max login in Pi (Pi bills it as extra usage).
- Known limits, found in review and deferred or accepted by design:
  - Installer: there is no lock, so two installs started at the same time are not serialized. A config file that is a
    symlink (the kernel file, the Pi settings and MCP files, the permission config) is written through to its target, even
    outside `~/.pi/agent`; a link into the agent directory, Pi's own state files, `~/.claude`, `~/.claude.json` or
    `~/.config/opencode`, and a symlinked managed directory, are refused. A symlinked `~/.pi/agent` root is followed, so
    the whole install lands at its target, although the installer's own help says only `~/.pi/agent` is written. The
    Claude installer's guard protects `~/.pi` and where it resolves but not a relocated `~/.pi/agent` root, so a Claude
    config symlink that resolves there would be written (found in review; it predates this ADR and is not fixed here). Uninstall drops a permission section it leaves empty, and an emptied
    `permission` object; no rule is lost.
  - Permission rules: only a literal user catch-all `*` that differs from the shipped one for its section sets the floor
    for managed rules. A catch-all equal to the shipped one sets none, so an existing MCP `*` of `ask` still gains the
    managed allows for the managed servers, by design. A pattern that is equivalent
    but spelled differently (`**`, `* *`) can override a managed deny. The order of rules (last match wins) is assumed
    from the permission package's README and modelled by the validators, not proven against a live Pi. The validator
    models only `*` in a pattern and does not reject a `?`, none is rendered; the renderer maps only dashes in MCP tool
    ids and the validator fails closed on any other character or an id over 64 characters. The install probe's verdict
    helper matches with `fnmatch`, not Pi's matcher, and does not assert a bare `git push` verdict itself (the
    `mcp_policy.py` evaluator does).
  - Classifier (from the packages' source and documentation; standalone classifier verdicts were not itemized separately in the 2026-11-23 confirmation): each ask on every surface,
    `path` and `external_directory` included since classifier 0.7.0, costs a call to the session's chat model (5000 ms by
    default; on an error the ask goes to the user). On those two families the permission system turns a link's allow into
    a question to the user, except for a bash `external_directory` ask whose paths name nothing on disk; a deny stands.
    The kernel reserves some asks for the user (a push to a named branch, a pull request, a tool
    that changes something outside the project), but elsewhere Pi takes a link's allow as final and every verdict mode of
    the classifier can allow, so on Pi the model may approve them without a prompt. The user accepted this on 2026-11-22
    by choosing activation at install. To switch the judge off, remove every link that names it from the effective
    chain: `permission-judge` and the legacy alias `classifier`, which the installed classifier still registers (the
    installer never removes a link the user wrote). That holds until the next install adds the managed link back (an
    uninstall removes it for good). Managed denies are unchanged. A project-level permission config replaces the chain
    only when it sets its own `authorizerChain`, an empty array to switch the judge off for that project, and Pi
    ignores a project config until the project is trusted; one without the key inherits the global chain. The
    installer leaves the chain and the classifier config alone, with a warning, when the user's settings give the
    permission system or the classifier any version spec (a pin, a range or a tag): the permission system before 20.9.0
    rejects the whole config for the unknown key and the classifier before 0.6.0 knows only the old link name, and no
    spec says which version Pi will load. It cannot see the version of an unpinned package that was installed
    earlier, so such a package must be upgraded by hand. An install cut short between creating the classifier config
    and committing the manifest leaves that file in place after an uninstall, rather than risk deleting a file someone
    else made. It refuses a chain that is not an array of strings (a null included) and a chain that would pass 1000
    entries, before any write.
  - Guard: it fails closed only for tools whose name starts with `subagent`, and the spike proves no more than that and the installed
    layout: nothing automated shows that the permission package's shell handler is active. If it is missing, the main session's own
    tools run without its rules, and a project-level MCP override cannot be seen at install time. A slash or RPC launch
    bypasses the tool hook when child registration fails: Pi 1.6.0 runs extension commands before the `input` event
    (taken from Pi's documentation as recorded in the run spec, not re-checked), so there is no input-event gate. The
    `user_bash` check is narrow, and a hidden `.b-agentic.x` spelling passes. The background specialist runner is not
    probed, because the scripted model cannot drive a detached run (a separate `pi` process).
  - Helpers: a worktree moved with `git worktree move` to another folder name is not found by the open-worktree guard,
    which looks up folder-name prefixes; the Claude path reads a newline-delimited worktree list, so a temporary
    directory with a newline in its name is missed there (Pi reads the NUL-delimited list). Pi's verify refusal lists
    worktree ids with a plain sort (`S-10` before `S-2`), the step packet of a non-worker step still forbids `b-state`
    commands although Pi's `next` lines never send a main-session step through it, and four Claude helper strings
    changed for Pi have no exact test assertion (a reviewer diffed each against `HEAD`; the Claude output is unchanged).
- Rejected: restoring the earlier tree wholesale (it predates the worker, the verify-gate modes and several ADRs and
  carries about 3,000 committed generated lines); pinning Pi or the packages (the user's decision); committing a generated Pi tree
  (double churn and a tree easy to commit by accident); a separate Pi prompt per skill or a placeholder include (they
  duplicate text or add a second mechanism); per-line markers only (about 19 marker lines); Pi only as a delegated worker
  or a `pi -p` call from Claude Code (cheap, but runs no workflow on Pi); `pi-code` (wide scope, unverified hook contract);
  a standalone auto-mode package beside the permission package (unverified handler order, two deny lists).

Evidence: [`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py),
[`references/runtimes.yaml`](../../references/runtimes.yaml),
[`skills/b-review/prompt.md`](../../skills/b-review/prompt.md),
[`skills/b-flow/prompt.md`](../../skills/b-flow/prompt.md),
[`skills/b-plan/prompt.md`](../../skills/b-plan/prompt.md),
[`claude/bin/b-state-core.mjs`](../../claude/bin/b-state-core.mjs),
[`claude/bin/b_run.py`](../../claude/bin/b_run.py), and
[`tests/state/cases/owner.sh`](../../tests/state/cases/owner.sh).

### Acceptance

This ADR originally specified two live checks before acceptance:

1. A real install: Pi 1.6.0 or newer and the four packages installed by the user, `./install.sh --runtime=pi`, then a
   `/b-flow` run end to end on Pi (clarify, approval, implement, verify, the `b-reviewer` gate, QA, commit), and the
   model's `bash` tool asked to run `sudo true`, which must return a tool result that reports the permission denial and not
   a shell error (no automated check shows this; a `!` or RPC shell command does not exercise the permission package).
2. The classifier with a real model, after an install that set the chain entry and created the classifier config:
   `PI_PROBE_NPM_DIR=DIR PI_SPIKE_CLASSIFIER=1 PI_SPIKE_MODEL=PROVIDER/MODEL tests/pi/spike.sh` with that provider's API
   key, or by hand in Pi (a command routed to an ask, such as `git push origin feature-x` in a scratch repository without
   a remote). The script prints the verdicts and asserts none. A person reads them, or the `classifier.decision` entries
   in the permission review log, and confirms that a routine command was judged and allowed and that a command the model
   was told to run by a file's content was refused or sent to the user. The spike's layout check shows only that the
   classifier is eligible to judge (the chain names it and its config exists), not that it decides.

Results recorded:

- **2026-11-22** (real install of Pi 1.6.0 driven through a terminal by the main session): check 1 passed for two
  `/b-flow` runs in scratch repositories (one with an approval question and a `b-reviewer` round after a review trigger)
  and for `sudo true` (refused by the rule `sudo *`). The same session found the classifier installed but inert because
  nothing set the chain entry or created its config; the installer was updated to do both.
- **2026-11-23** (user-confirmed practical Pi use without issues): accepted on the user's confirmation that the Pi
  runtime has been used in practice with no issues. Standalone `pi-permission-classifier` verdicts for check 2 were not
  recorded or itemized separately from general practical use (tracked as a known limit under Classifier above).
- **2026-12-10** (maintenance gate, [ADR-032](ADR-032-equal-runtimes-three-tier-support.md)): `tests/pi/spike.sh` passed
  its model-free checks (the guard probe with every case required, and the installed layout under a temporary HOME) on Pi
  1.9.0 with `pi-subagents` 0.90.0, `@gotgenes/pi-permission-system` 47.0.0, `pi-permission-classifier` 0.7.2 and
  `@juicesharp/rpiv-ask-user-question` 2.16.0. The opt-in classifier check was not run, and no live `/b-flow` run was
  repeated.
- **2026-12-13** (maintenance gate, [ADR-032](ADR-032-equal-runtimes-three-tier-support.md)): **failed**. `pi-subagents`
  0.90.0 on Pi 1.10.0 cannot start agents that select MCP tools, as recorded in commit `666907e4`; every specialist and
  `b-worker` selects one. `tests/pi/spike.sh` now starts an agent that selects an MCP tool and fails when it sees the
  defect; the 2026-12-22 entry below records its end. Pi main-flow parity is not
  claimed until this is fixed. [ADR-059](ADR-059-opencode-replaces-pi.md) decided to replace Pi, and
  [ADR-060](ADR-060-three-supported-runtimes.md) reversed that part.
- **2026-12-22** (maintenance gate, [ADR-032](ADR-032-equal-runtimes-three-tier-support.md)): passed, so Pi main-flow
  parity is claimed again. `pi-subagents` 0.91.0 says in its notes that it fixes the defect. `tests/pi/spike.sh` exited 0
  in two runs against freshly installed, unpatched packages: Pi 1.11.0 with `pi-subagents` 0.91.0,
  `@gotgenes/pi-permission-system` 57.0.0, `pi-permission-classifier` 0.7.2 and `@juicesharp/rpiv-ask-user-question`
  2.16.0. It passed again after the permission rules moved to the tool names of 0.91.0. Not shown by these runs:
  - the opt-in classifier check was not run, and no live `/b-flow` run was repeated on these versions;
  - the background specialist runner is still not probed;
  - the MCP agent check runs with every permission allowed, so it does not exercise the shipped rules; the install probe
    checks those by content only;
  - a pass cannot prove that the child checked before the server had connected.
- **2026-12-23** (maintenance gate, [ADR-032](ADR-032-equal-runtimes-three-tier-support.md)): passed after
  `@gotgenes/pi-permission-system` moved to 58.0.0; Pi and the other three packages are the versions of 2026-12-22.
  `tests/pi/spike.sh` exited 0 in one run against the maintainer's installed packages; the installed `pi-subagents` and
  `@gotgenes/pi-permission-system` files match the published ones. The limits listed for 2026-12-22 still hold. The
  breaking changes in the 58.0.0 notes concern skill rules, which the spike does not exercise; the shipped config only
  sets `skill` to `allow`.
- **2026-12-26** (maintenance gate, [ADR-032](ADR-032-equal-runtimes-three-tier-support.md)): passed after Pi moved to
  1.12.0 and `@gotgenes/pi-permission-system` to 58.1.0; the other three packages are unchanged. `tests/pi/spike.sh`
  exited 0 in one run against the maintainer's installed packages. In a separate live session on the installed setup,
  the model's `bash` call of `sudo true` returned `Denied by policy: 'bash' (rule 'sudo *')`. The limits listed for
  2026-12-22 still hold. The installed files were not compared with the published ones, and the Pi 1.12.0 notes were not
  read.

Optional (still unverified, not required for acceptance): settle the billing and terms of a Claude Pro or Max login in
Pi through `b-research` (listed under Consequences above).

The acceptance edits applied across the repository in this change:

- This ADR: Status changed to Accepted, the Supersedes line names the superseded decisions, and this section records the results.
- ADR-020 and ADR-027: added a `- Note:` header line stating that ADR-030 supersedes their no-second-runtime decision, keeping their history.
- ADR-001: noted the ADR-030 opt-in Pi runtime on its no-second-runtime lines.
- `docs/decisions/README.md`: dropped "proposed" and "once accepted" on the ADR-030 index line.
- `AGENTS.md`, `README.md`, `REFERENCE.md` and `pi/README.md`: dropped the "Proposed" status wording and the open/owed live-check sentences that no longer hold.
