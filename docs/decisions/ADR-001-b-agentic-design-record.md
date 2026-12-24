# ADR-001: b-agentic design record

- Status: Accepted
- Date: 2026-08-11
- Supersedes: none

Refinements update this record in place. A reversed decision gets a new ADR
with `Supersedes: ADR-001`, and the superseded area is noted here.

[ADR-043](ADR-043-remove-codex-review-gate.md) removed the Codex review gate, and this
record now describes the review path that replaced it: `b-review` runs only in the
read-only `b-reviewer` subagent. The gate's history is kept in
[ADR-003](ADR-003-subagent-review-gate.md), which first removed it,
[ADR-007](ADR-007-codex-first-review-gate.md), which restored it with `b-reviewer` as the
fallback, [ADR-021](ADR-021-codex-gate-without-repo-approval.md), which dropped its
per-repository approval, and ADR-043.

[ADR-046](ADR-046-firecrawl-browser-actions-accepted-risk.md) refines the Safety and MCP
areas below with an accepted risk on the auto-allowed Firecrawl scrape and search.

Superseded in part by [ADR-052](ADR-052-session-start-shell-and-codegraph-hooks.md): the
"does not promise detached background work" non-goal under Consequences, for the one
bounded CodeGraph sync worker that the `b-codegraph-session` hook starts; the same record
adds the `b-shell-context` hook.

[ADR-015](ADR-015-step-writer-worker.md) supersedes, for a `b-flow` run's approved
worker steps, the sentence "Worktree mutation, user interaction, verification, and
reporting stay in the main session" under "Workflow and skill design", and the set of
generated agents: five read-only specialists plus one writer child, `b-worker`.

[ADR-011](ADR-011-pi-second-runtime.md) again supersedes the second-runtime
non-goal under Consequences, the single-runtime statement in Context, and the
`~/.claude`-only boundary under "Product boundary and architecture", by adding
Pi as an opt-in second runtime that installs under `~/.pi/agent`. The passages
below describe the default Claude Code runtime; ADR-011 recorded the Pi one, and
[ADR-019](ADR-019-opencode-second-runtime.md) replaced Pi with OpenCode (`~/.config/opencode`).
[ADR-020](ADR-020-claude-code-only-again.md) then removed OpenCode, and [ADR-027](ADR-027-antigravity-runtime-removed.md) removed Antigravity. [ADR-030](ADR-030-pi-runtime-rendered-at-install.md) (with worker steps in [ADR-031](ADR-031-pi-worker-steps.md); [ADR-042](ADR-042-remove-parallel-worker-steps.md) later removed parallel worker steps on both runtimes) restored Pi rendered at install time under `~/.pi/agent`, and [ADR-032](ADR-032-equal-runtimes-three-tier-support.md) elevates Claude Code and Pi to equal main-flow runtimes under the three-tier feature model while keeping Claude Code as the default install; the passages below describe the default Claude Code runtime.

Superseded in part by [ADR-002](ADR-002-dual-runtime-support.md): the
single-runtime statement in Context, the `~/.claude`-only boundary under
"Product boundary and architecture", the second-runtime non-goal under
Consequences, and the Anthropic-models-only statement under "Workflow and skill
design" (OpenCode specialists pin `opencode_model`).

Superseded in part by [ADR-006](ADR-006-retire-clickup-integration.md): the
ClickUp MCP server, skill, and `b-clickup-guard` hook described below are
history; they were removed.

OpenCode was replaced by Codex in [ADR-004](ADR-004-codex-runtime.md), restored in [ADR-005](ADR-005-opencode-restored.md), and removed again in [ADR-008](ADR-008-claude-code-only.md), which also retired the TablePro component; [ADR-041](ADR-041-tablepro-optional-component.md) restored TablePro.

[ADR-059](ADR-059-opencode-replaces-pi.md) brought OpenCode back as a runtime
rendered at install time, and [ADR-060](ADR-060-three-supported-runtimes.md)
keeps Claude Code, Pi, and OpenCode all supported, with Pi main-flow parity
claimed again since 2026-12-22 ([ADR-030](ADR-030-pi-runtime-rendered-at-install.md#acceptance)). [ADR-061](ADR-061-opencode-anthropic-subagent-models.md) sets
Anthropic model defaults for the managed OpenCode subagents.
[ADR-068](ADR-068-opencode-runtime-removed.md) then removed the OpenCode runtime, leaving Claude Code and Pi
supported; the OpenCode passages below are history. These replace the
two-runtime statements above; the passages below describe the default Claude
Code runtime unless they name another.

Superseded in part by [ADR-066](ADR-066-direct-single-fact-lookup.md): delegated
work never running in the main session for quick lookups, for the single external
fact that one primary source settles.

## Context

b-agentic's default runtime is Claude Code
([ADR-020](ADR-020-claude-code-only-again.md)). Pi
([ADR-030](ADR-030-pi-runtime-rendered-at-install.md),
[ADR-031](ADR-031-pi-worker-steps.md)) is also supported, rendered at install time
([ADR-032](ADR-032-equal-runtimes-three-tier-support.md)).
The three-tier parity model of
[ADR-032](ADR-032-equal-runtimes-three-tier-support.md) applies to both,
and Pi main-flow parity is claimed again since 2026-12-22. b-agentic ships an
always-loaded kernel, canonical skills, named read-only specialists, managed MCP
configuration, hooks and small CLIs, and a merge-safe installer. On every
runtime the read-only `b-reviewer` subagent is the independent changed-code
reviewer ([ADR-043](ADR-043-remove-codex-review-gate.md)).
OpenCode was removed by [ADR-068](ADR-068-opencode-runtime-removed.md); its last tree is commit
`0d2aa5a0`. The earlier Pi tree was removed from this repository (the last Pi
tree is commit `ba7bc2db`) and nothing here restores that committed tree; Pi
returns as an install-time render from `references/runtimes.yaml`, with its
hand-written parts in `pi/`.

Evidence: [`references/kernel.template.md`](../../references/kernel.template.md),
[`skills/registry.yaml`](../../skills/registry.yaml), and
[`claude/configs/settings.template.json`](../../claude/configs/settings.template.json).

## Decision

Each area below states what was decided and the evidence that backs it; accepted
residual risks are recorded with the area they belong to.

### Product boundary and architecture

Global assets install under `~/.claude` only: the managed hooks, agents, and
instructions refer to that path, so the installer refuses a different
`CLAUDE_CONFIG_DIR`. Project guidance remains in repository
`AGENTS.md` and `CLAUDE.md`. Canonical policy and skill sources live in
`references/` and `skills/`; the registry generator renders each skill file
(a skill is also its `/b-<name>` command), the five specialist profiles, the
kernel's generated blocks, and the settings template (permissions, hooks, and the status line).
Skills install as bare `~/.claude/skills/b-*`, not as a namespaced plugin.
The kernel lives in a marked block of `~/.claude/CLAUDE.md`. The Claude Code
installer owns only what its manifest records, and never writes under `~/.pi` or
`~/.config/opencode`.

Evidence: [`install.sh`](../../install.sh),
[`tooling/install/claude_install.py`](../../tooling/install/claude_install.py), and
[`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py).

### Workflow and skill design

The kernel selects one skill at a time. Claude Code discovers skill
descriptors and runs a skill as `/b-<name>`. Skills marked
`routing.explicit_request` route only on an explicit user request but stay
model-invocable (no `disable-model-invocation`). Each skill's registry `contract`
states what it is to a `b-flow` run: a `phase` skill that completes a run phase, a
`provider` of evidence to one, a `utility` outside every run, or the `orchestrator`
(`b-flow`). Who executes a skill still comes from `execution`; the generator checks
the contract phases against the run CLIs and that every run phase has a skill.
Worktree mutation, user interaction, verification, and reporting stay in the
main session. b-agentic generates five named read-only specialists for the
`Agent` tool: `b-planner`, `b-researcher`, `b-debugger`, `b-auditor`, and `b-reviewer`. Each
child reads its named skill, has a tool allowlist without `Edit`, `Write`,
`NotebookEdit`, or nested delegation, and returns the skill's own output
format. Read-only shell behavior is instructed, not enforced by a child-specific
permission policy.
Delegated skills never run in the main session, including for quick lookups,
except that the main session looks up an external fact one primary source settles
([ADR-066](ADR-066-direct-single-fact-lookup.md)):
the generator writes a `Delegation boundary` (with the parent-owned evidence
handoff and `$ARGUMENTS`) into each delegated skill file, and the kernel repeats
the rule. An unavailable subagent is reported, not replaced by self-execution.
Claude Code starts subagents in the background by default (fork mode is on
unless `CLAUDE_CODE_FORK_SUBAGENT=0`), so work that gates action waits for the
completion notification; work the main session continues without is independent
and read-only. `b-review` is a `subagent`-mode skill with `b-reviewer` as its agent: the main
session freezes the candidate, calls `b-reviewer`, and compares the candidate identity after
it returns ([ADR-043](ADR-043-remove-codex-review-gate.md)). `b-qa` is an optional
main-session acceptance gate after review: it compares the candidate with the
review fingerprint, maps each acceptance criterion to fresh evidence, and ends
with a QA verdict without committing or pushing. It has no specialist, because
`b-reviewer` already gives review independence, children are read-only and cannot drive
main-session-only browser or dev-server work, and unbounded orchestration is a
non-goal. On Claude Code, specialists run
on Anthropic models only (`fable`, `opus`, `sonnet`, or `haiku`), so the earlier Gemini
research model is gone.

The kernel's "Peer agent messaging" section applies only when the user asks agents
to talk to each other. It adds no other rules and grants no authority: under
`HERDR_ENV=1` the agent uses the `herdr` skill, otherwise `hc --skill` when `hc` is on
`PATH`, and the two cannot message each other.

Evidence: [`references/kernel.template.md`](../../references/kernel.template.md),
[`skills/registry.yaml`](../../skills/registry.yaml),
[`skills/b-qa/prompt.md`](../../skills/b-qa/prompt.md), and
[`claude/agents/b-researcher.md`](../../claude/agents/b-researcher.md).

### Safety and approval design

The generated settings template allows repository-local tools and named
read-only, conditional-read, and trusted-mutation MCP tools, asks before other
classified mutations, uploads, lifecycle, and auth tools, asks before a `git push` that names its remote and branch and before `gh` commands that change reversible GitHub
state (`gh pr create`, `gh auth switch`, `gh release create`, `gh api` with a body or method flag),
and denies named dangerous commands (`git pull`, `git reset --hard`, `git clean -f`,
`git branch -D`, `rm -rf`, destructive, credential, or code-installing `gh` commands such as
`gh pr merge`, `gh repo delete`/`archive`/`edit`, `gh release delete`, `gh extension install`,
`gh alias set`, `gh auth login`/`token`, and `gh api` with a `DELETE`, `PUT`, or `PATCH` method, force, delete,
mirror, all/branches, prune, `main` or `master`, and destination-less (`git push`, `git push origin`) pushes, privilege escalation, bare
shells) plus unambiguous secret files through `Read(path)` and `Edit(path)` rules
(Claude Code warns about and ignores `Write(path)` rules; an `Edit` rule
covers every built-in file-editing tool). The `git reset --hard`, `git clean -f`, `git branch -D`, and `rm -rf`
denies also match option-placement and combined-flag spellings (`git clean -fd`, `rm -fr`, `rm -r -f`) while their
dry-run and single-flag neighbours stay allowed; global-option forms, unlisted flag clusters, wrappers, and other
destructive commands remain residual and are stopped only by the kernel's prose rule (listed in
[REFERENCE.md](../../REFERENCE.md#permission-boundary)). Claude Code deny rules cannot carve out `.env.example`, so the `b-path-guard` PreToolUse hook enforces
the exact path rules (`*.env`, `*.env.*`, `*.pem`, `*credentials.*`,
`*secrets.*`, with `*.env.example` allowed) for the file tools, including the glob a search tool is given (Glob's `pattern`, not Grep's content regex). It
checks the names a call carries, not the files a directory search would visit.
Native Linux and macOS Claude Code builds replace `Glob` and `Grep` with `bfs` and
`ugrep` behind Bash, so there the hook never sees a search; those searches rely on
the kernel's secret-file rule and the Claude Code deny rules, which is an accepted
residual risk (`--tools Grep Glob` restores the dedicated tools). The file-tool path
guard sets `onFailure: "block"` (Claude Code 2.1.295 or later), so a guard that
crashes, times out, or cannot start blocks the call instead of letting it through;
hook input it cannot read before its 5-second idle deadline blocks too, while
malformed input still fails open by design.
If the path guard fails closed (for example `bun` or the hook script is missing),
repair or reinstall: Bash is not guarded by it and still works. How an older client treats the unknown key is
undocumented.
`b-pr` is the only skill that pushes: on an explicit request it pushes the
current non-default branch with an explicit `origin <branch>` destination and
opens a draft PR, and it never forces, pulls, rebases, or merges. To push as an
account that can write to the repository it may run `gh auth switch` between
accounts already logged in, which changes `gh`'s global active account until it
restores the original; each switch asks, and an interrupted run can leave the
switched account active, an accepted residual risk. Its HTTPS push
runs as `git -c ... push`, which the deny rules match only for force and `main` or
`master` pushes; delete, mirror, all-branch, and prune forms there stay at the ask
prompt as an accepted residual risk. Unlike the
earlier policy, the managed rules neither deny nor prompt for outside-project writes
(bare `Edit`, `Write`, and `Bash` allows); the kernel's approval rule is the control,
and any native prompt comes from Claude Code's built-in protected-path checks, the permission mode, or user settings (refined 2026-11-07). Permission rules are not filesystem or process isolation; shell
indirection and MCP arguments the rules cannot see remain residual risks (the
former ClickUp image exception, checked by `b-clickup-guard`, was removed by ADR-006). For
the `actions` and `profile` arguments of the auto-allowed Firecrawl scrape and search, that
risk is accepted by [ADR-046](ADR-046-firecrawl-browser-actions-accepted-risk.md).
The Codex gate's disclosure checks, approval, and guard tripwire that this area once
described are history ([ADR-007](ADR-007-codex-first-review-gate.md),
[ADR-021](ADR-021-codex-gate-without-repo-approval.md));
[ADR-043](ADR-043-remove-codex-review-gate.md) removed them. No managed hook checks a
direct `/codex:*` call, and sending code to Codex needs the same explicit approval as any
external transmission.
Deny-rule syntax and hook exit-code behavior follow Claude Code's documented contracts but
were not exercised against a live session; the offline hook probe covers only the scripts.

The deny list is long on purpose (measured 2026-12-22): the settings template holds 746 deny
rules, 19,058 characters, of which 366 are `rtk` forms. In auto mode Claude Code 2.1.353 or later
also shows deny rules to the model, up to a cap: one session listed part of them and counted
383 as not shown. Every rule stays. By
[Claude Code's documentation](https://code.claude.com/docs/en/permissions), a trailing ` *` also
matches the bare command only when it is the rule's only wildcard, so 70 of the 154 pairs
`Bash(X)` and `Bash(X *)` could be merged (1,518 characters, 8%), and the other 84, such as
`git push * main`, could not. With the cap, a shorter list would probably show other rules
instead of saving context (inferred, not measured). The `rtk` forms stay because no managed hook checks
shell commands and RTK's hook rewrites a command to its `rtk` form. Reopen this when the cap
goes away, when `/context` shows a material cost
([measure token cost](../runbooks/measure-token-cost.md)), or when the documented matching changes.

A skill that an MCP server serves is that server's text, not b-agentic's (2026-12-22). Kernel
rule 7 therefore follows loaded non-MCP skills only, on every runtime. OpenCode loaded such a
skill, named `SERVER:SKILL`, without a prompt, so its rendered permissions asked for `*:*` and its
auto mode left that ask to the user; that runtime and its render were removed by
[ADR-068](ADR-068-opencode-runtime-removed.md). A saved "Always allow" or a user's own agent rule can
still allow one, and the rule was checked against the rendered permissions, not a live MCP skill.
On Claude Code, by [its documentation](https://code.claude.com/docs/en/mcp), loading an MCP
skill prompts in the Manual and `acceptEdits` modes and is mostly left to the classifier in auto
mode. b-agentic therefore ships an `ask` rule `Skill(mcp__SERVER__*)` for every server in
`references/mcp_operations.yaml` (user decision, 2026-12-23), DataGrip included, whose server the IDE adds.
With it, every load that Claude starts prompts, in auto, plan, and `bypassPermissions` modes too, and
"Allow this version" no longer skips the prompt. It does not cover a skill the user types, or a server that
the user, a plugin, or claude.ai adds. The rule form needs Claude Code 2.1.331 or later; how an older
version reads it is not documented. That the rule wins over the whole-tool `Skill` allow follows from the
documented order (deny, ask, allow) and was not tried with a live MCP skill. Pi's MCP documentation does
not mention such skills.

The `b-verify-gate` hook is an advisory, one-shot reminder, not a boundary: a
PostToolUse hook tracks non-prose edits made after the last shell command that is
not plain read-only inspection (searches, listings, `git status`/`diff`/`log`; an
ambiguous command still counts as a check; a subagent's command, which carries
an `agent_id`, never does), and
the Stop hook blocks the first stop once (exit 2) with the verify and review
rule, never repeating in the same continuation. It fails open on malformed input
or unusable state. Its per-session state lives in a user-owned `0700` directory
under `~/.claude/b-agentic/` (override `B_AGENTIC_GATE_DIR`), and state files are opened
without following symlinks.

`B_AGENTIC_GATE_MODE` sets how the Claude Code gate acts, read from the hook's
environment (a shell export or the `env` key of Claude Code's user settings): `enforce` (the
default, today's behavior), `observe` (never blocks; logs what enforce would
have blocked), or `off` (does nothing and writes nothing). An unset or
unrecognized value is `enforce`, so a typo never disables the gate. Gate
decisions append to an event log (events.jsonl) in the same private directory, as one JSON
line each with the session, time, mode, event (`would-block`, `blocked`,
`acted` or `dismissed`), working directory, and last edited path, never a command
or file content. `acted` means the main session ran a non-inspection shell
command after the reminder; `dismissed` means it did not, so the ratio is the
false-positive signal to review before tightening anything. The log is opened
append-only without following symlinks, written only into a private directory,
and stops growing at 256 KiB; delete the file to reset it. The mode is advisory like
the gate: an agent that can edit the user settings can set `off`.

The `b-spec-context` hook keeps user-approved acceptance criteria reachable
across context compaction without storing state: a `SessionStart` hook matched on
`compact` only lists the paths of up to five `docs/specs/*.md` files whose first
40 lines carry a `Status: approved` line (2,000 characters at most, newest
first), as facts rather than instructions, and never injects file content. It
reads only plain regular files, skips symlinks and likely-secret names, sets no
`onFailure`, and exits 0 silently on any error, so it cannot block startup or
compaction. Claude Code also runs it when a subagent compacts (the payload has
no `agent_id`); that residual risk is accepted because the output is a short
pointer. Per the Claude Code hooks reference (v2.1.322), `SessionStart` output on
`compact` is added to the context, but issue #15174 reported otherwise, so a
live check after `/compact` stays a manual acceptance step.

The `b-run-context` hook points a new or compacted session at the active
`b-flow` run ([ADR-009](ADR-009-b-flow-automatic-run.md)): a `SessionStart`
hook matched on `startup|resume|clear|compact` prints one line with the
validated run id, its phase, and its folder, as a pointer that only an explicit
`/b-flow resume` acts on. It reads the state as untrusted input without
following symlinks, never writes, sets no `onFailure`, and exits 0 with no
output on an error or when there is no unfinished run. Per its source note,
Claude Code can drop this context for `startup` and `fork` sources, so the
pointer is best effort and the run files stay the record.

Two more `SessionStart` hooks on the same matcher, `b-shell-context` (a one-line shell
advisory) and `b-codegraph-session` (a detached `codegraph sync -q` worker that runs only in a
checked, locally indexed worktree), are recorded with their accepted risks in
[ADR-052](ADR-052-session-start-shell-and-codegraph-hooks.md).

Evidence: [`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py),
the former Codex guard hook (removed by
[ADR-003](ADR-003-subagent-review-gate.md), restored as a Bash tripwire by
[ADR-007](ADR-007-codex-first-review-gate.md), and removed again by
[ADR-043](ADR-043-remove-codex-review-gate.md)),
[`claude/hooks/b-verify-gate.mjs`](../../claude/hooks/b-verify-gate.mjs),
[`claude/hooks/b-spec-context.mjs`](../../claude/hooks/b-spec-context.mjs),
[`claude/hooks/b-run-context.mjs`](../../claude/hooks/b-run-context.mjs),
[`claude/hooks/b-path-guard.mjs`](../../claude/hooks/b-path-guard.mjs),
[`claude/hooks/b-alexandria-guard.mjs`](../../claude/hooks/b-alexandria-guard.mjs) (a fail-closed
`PreToolUse` hook that asks when the auto-allowed `firecrawl_scrape` carries an `alexandria` argument, which
permission rules cannot match and which the server still runs although it no longer lists it; it checks no other
argument, per [ADR-046](ADR-046-firecrawl-browser-actions-accepted-risk.md)),
the ClickUp guard (removed by [ADR-006](ADR-006-retire-clickup-integration.md)), and
[`tests/hooks/hooks-probe.sh`](../../tests/hooks/hooks-probe.sh).

### MCP and external-evidence design

The ClickUp integration and related safety-hook decision in this section were
superseded by [ADR-006](ADR-006-retire-clickup-integration.md).

Eleven base servers are configured in Claude Code's standard `mcpServers` shape:
six are always installed, and the optional draw.io, Excalidraw, Notion,
`playwright_ext`, and TablePro servers are added only after install opt-in.
`references/mcp_operations.yaml` classifies every known tool, and each class maps to an allow or ask rule on
`mcp__<server>__<tool>`; unclassified tools keep Claude Code's approval prompt.
The retired adapter's lazy and search-exposed modes are gone. The design does not
rely on Claude Code's tool search deferring large tool sets, because a child
spawn loads the full schemas of its allowlisted tools
([ADR-023](ADR-023-per-agent-mcp-tool-scope.md)). Notion workspace reads are
`conditional-read` (calendar and contact reads are `private-read`), not
`read-only`, because a `read-only` tool is eligible for the per-agent `mcp_tools`
allowlists of the specialists and the writer child
([ADR-023](ADR-023-per-agent-mcp-tool-scope.md)), and a private workspace must not
reach children. Specialists name
their tools in `tools:`; `b-researcher` additionally lists three public-web
Firecrawl tools (search, scrape, and map) classified `conditional-read`. Search and
scrape also accept browser actions and a profile, an accepted risk
([ADR-046](ADR-046-firecrawl-browser-actions-accepted-risk.md)). Credentials stay environment
references (`${VAR}`), never stored values. Expansion of those references in
the user-scope MCP file is a documented Claude Code behavior that was not
exercised live. `mcp-doctor` checks only local configuration, launcher, and
variable presence and starts no MCP or browser sessions.
Playwright page-driving tools (`browser_navigate`, `browser_tabs`, `browser_click`,
`browser_type`, `browser_evaluate`, `browser_take_screenshot`, and the other
in-page interaction tools) are `trusted-mutation`, run without a prompt by the
user's decision because browser testing is prompt-heavy; `browser_tabs` `new`
and `browser_navigate` can reach any URL, and `browser_evaluate` runs page-context
JavaScript. `browser_file_upload`, `browser_drop`, and `browser_run_code_unsafe`
stay `external-mutation` because they read local files or run MCP-side code.
The auto-allowed Playwright reads, `browser_evaluate`, and `browser_take_screenshot`
accept a `filename` that the MCP writes inside the workspace, which no permission rule
or hook sees; b-browser forbids that argument on every auto-allowed tool that accepts
it (screenshots only under the approved evidence root), and the prompt-only
enforcement is an accepted residual risk.
b-browser also tries the auto-allowed tools before asking for
`browser_run_code_unsafe`, limits `browser_evaluate` to read-only measurement, and
asks before running a new Playwright script through `Bash`; this guidance is
prompt-only too.
Unrestricted navigation also reaches localhost and intranet services, and a
prompt-injected page could steer the auto-allowed click, type, and evaluate
tools there; the isolated headless profile limits stored-credential exposure,
and this is accepted as the user's decision.
The optional `playwright_ext` server runs in the user's own browser profile, so that
limit does not apply to it; [ADR-055](ADR-055-playwright-extension-video-evidence.md)
records its risks.

MCP tools fall into nine classes in `references/mcp_operations.yaml`: `read-only`
and `conditional-read` (allowed), `trusted-mutation` (allowed by the user's
decision, main session only), and `local-upload`, `private-read`,
`external-mutation`, `monitor-lifecycle`, `local-mutation`, and `auth` (ask). Notion
`notion-create-pages` and `notion-update-page`
([ADR-064](ADR-064-notion-page-writes-without-prompt.md)) and the Playwright page-driving tools above are the
`trusted-mutation` tools, run without a prompt by the user's decision. The rest of this paragraph is
history, removed by [ADR-006](ADR-006-retire-clickup-integration.md), when ClickUp `createTask` and
`updateTask` were also in that class. The ClickUp MCP reads and uploads a local image path or
`data:` URI and downloads and re-uploads an external image URL named in task
markdown, and no permission rule sees MCP arguments. The `b-clickup-guard`
PreToolUse hook therefore asks whenever `description` or `append_description`
references an image other than an existing `*.clickup-attachments.com` HTTPS URL.
It matches markdown, reference-style, and `<img>` spellings by pattern, so an
unusual spelling can escape it, and it fails open on malformed input. That a hook
`ask` overrides the `allow` rule was not exercised live, and the `b-clickup`
prompt rule against unapproved image references remains the second layer.

Optional components: `b-datagrip`, `b-tablepro`, `b-excalidraw`, `b-drawio`, and the
skill-less `notion` and `playwright-ext` MCP servers, with their MCP servers, routing lines, and `allow`
permission rules, are declared under `optional_components` in `skills/registry.yaml`. Generated assets stay complete;
the installers filter them after an explicit choice (checkbox, `--with`/`--without`),
drop skill lines marked `<!-- requires: b-x -->` whose skill is not installed,
record the choice in the manifest, and remove a deselected component's recorded,
unmodified assets on the next sync. `ask` and `deny` rules always ship, so a server
that stays configured keeps its prompts and denials.

The DataGrip MCP server is IDE-managed: the user enables it in DataGrip and
Claude Code connects to it, so b-agentic ships no template and `mcp_doctor`
treats it as optional. It is never `read-only`, because that class feeds every
specialist profile and database metadata and rows must stay in the main session.
Schema metadata tools are `conditional-read`. Tools that return rows or query
history are `private-read` (ask), SQL execution and cancel are
`external-mutation`, and connection create and edit are `auth`. Permission rules
cannot tell a `SELECT` from a write, so every `execute_sql_query` call asks and
the `b-datagrip` prompt carries the read-only, row-limit, single-statement, and
remote-connection guardrails. No hook inspects the SQL: a pattern match cannot
classify data-modifying CTEs, side-effecting functions, or Redis commands, and
hooks fail open. The server enforces no read-only mode, so a read-only database
user remains the hard control. Neither the approval prompt for DataGrip tools nor
DataGrip's `projectPath` handling is exercised by this repository's checks.

TablePro follows the same split with a shipped loopback template: metadata is
`conditional-read` and never `read-only`, while `connect`, row reads, exports, and
every `execute_query` call ask, and `b-tablepro` carries the SQL guardrails
([ADR-041](ADR-041-tablepro-optional-component.md)).

Evidence: [`references/mcp_operations.yaml`](../../references/mcp_operations.yaml),
[`claude/configs/mcp.base.json`](../../claude/configs/mcp.base.json), and
[`tooling/validate/mcp_doctor.py`](../../tooling/validate/mcp_doctor.py).

### Installation, configuration, and lifecycle

`install.sh` installs from the checkout that contains it, or clones to
`~/.b-agentic-claude` when piped (never `~/.b-agentic`, which keeps serving the
frozen Pi installer). Without an explicit `y` on a post-sync interactive `[y/N]`
prompt (skipped under `-y`, `--dry-run`, `--uninstall`, `--statusline-only`,
non-terminal stdout, or no `/dev/tty`; superseded in part by
[ADR-033](ADR-033-opt-in-vendor-tool-installs.md)), it runs no vendor installers:
missing `rtk`, `codegraph`, `bunx`, and `claude` are reported; interactively, it
offers `curl -fsSL https://claude.ai/install.sh | bash`,
`curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh`,
`rtk init -g --hook-only --auto-patch`,
`curl -fsSL https://raw.githubusercontent.com/colbymchenry/codegraph/main/install.sh | sh`, and
`curl -fsSL https://releases.herdr.dev/app/install.sh | sh`, then, on every interactive run once the app and
its config home (`~/.config/herdr-app`, or a non-empty `HERDR_APP_HOME`) exist,
`curl -fsSL https://raw.githubusercontent.com/dhoaibao/herdr-mods/main/install.sh | sh` (a missing config home only
warns to open Herdr once and re-run; on Pi vendor installers write outside `~/.claude` and `~/.pi/agent`). The installer copies skills, agents,
hooks, CLIs, and references; replaces the kernel block in the user `CLAUDE.md`; merges
permission rules and hook entries into the user settings file (plus the status
line, only when none is configured) and servers into the user MCP file; and records everything in an install manifest. It parses
every user JSON file before the first write, backs up each file it changes,
keeps files the user modified or that it did not install, refuses a symlinked
managed directory or manifest, writes through (never replaces) a symlinked
config file, and is idempotent. Uninstall removes only recorded, unmodified
assets and entries. The MCP file is `~/.claude.json`; Claude Code rewrites it,
so restart Claude Code after an install. The installer plans every change in
memory and refuses on a structural problem (a malformed or wrongly shaped user
file, duplicate or reversed kernel markers, a symlinked managed directory)
before the first write. That preflight covers every destination the run may
touch, including the backups directory, the manifest, and each managed ancestor
directory, and refuses a symlink or a non-directory in the way. It then records
its intent in the manifest as a `pending` section that sits beside the last
committed ownership, so an interrupted run can be finished by a retry or removed
by an uninstall: both recognize the old and the new state, never arbitrary
modified content. Ownership is never inferred from content: a file, hook,
server, or kernel block identical to the managed one is only ours when a
previous run recorded it, and a modified kernel block or hook is kept. The bootstrap script
honors `--dry-run` before cloning or fetching, runs git with its destination
overrides (`GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`, and similar) cleared,
and refuses to clone or update when the real worktree, git directory, or common
directory is the home directory or lies under `~/.pi`, resolving symlinks.

Evidence: [`install.sh`](../../install.sh),
[`tooling/install/claude_install.py`](../../tooling/install/claude_install.py), and
[`tests/install/claude-install-probe.sh`](../../tests/install/claude-install-probe.sh).

### Verification and change discipline

Canonical sources regenerate before static validation. The suite checks
routing, generated assets, capability and MCP policy, decision traceability,
the hooks, and the snapshot CLI. Release validation adds the
sandbox installer probe. None of it needs Claude Code, credentials, or a
network; live provider behavior and approval prompts are separate
evidence, not inferred from static checks.
The suite also resolves the repository paths that the skill prompts, the kernel,
and `AGENTS.md` cite, and fails on a missing one or on an exception nothing
needs. A citation of an installed `~/.claude/b-agentic/` copy is checked against
its source, and a path meant to be absent here is listed with its reason in
`tooling/validate/prompt_paths.py`. The check skips bare file names, directories,
wildcards, placeholder paths, and paths without a known source suffix, accepts a
unique path suffix, and passes a user-project path that happens to exist here.
Both audit skills report a finding with quoted evidence, a confidence, and an
action; a `low` finding is a flag and cannot yield `NEEDS FIXES`. A stricter
evidence threshold wins over `low`: a suspicion below it is a `b-debug`
follow-up, not a finding. Working safety
rules, tool contracts, and redundancy are not findings, a clean surface is a
result, and history, pins, and decisions are checked before a removal is
proposed. The suite pins that wording, which does not show that an auditor
follows it.
Every candidate gets an inspected diff and applicable checks. Classify the
final change against the task baseline. Independent review is required by
request or for security/privacy/authority, data integrity, externally consumed
contracts, dependencies/runtime configuration, installer or user-config merge
behavior, approval/safety/delegation/review/commit/routing policy, behavior
across independently owned subsystems, or a concrete risk checks do not cover.
Routine skill-prompt wording is not automatically policy. Direct tests/docs and
faithfully regenerated outputs count with their source. A bounded, clear,
verified low-risk change may skip review with its reason reported. Failed
checks or unexpected paths block completion; ambiguous acceptance goes to the
user. To spend less on costly checks, prompt guidance that no helper enforces
sets timing, order, and duplicate runs only: a plan lists no check another listed
check already covers (unless an `AC-n` or a repository rule needs that command),
`b-flow` settles the candidate before running its checks cheapest first and the
heaviest last, and a fix batch passes its related checks before `verify`. Every
approved check still runs, and a repository's full-suite choice stays in its
`AGENTS.md`.
The review gate is the read-only `b-reviewer` subagent
([ADR-043](ADR-043-remove-codex-review-gate.md)), run while nothing edits. The
handoff carries acceptance, triggers, check results, candidate paths, and, for a
re-review, prior finding IDs, dispositions, and sweep and check results; every
round is a fresh child. Main records the candidate fingerprint at the freeze, the
reviewer confirms it at its start and end, and main recomputes it after the
reviewer returns; any difference voids the review. Main verifies each blocker
against the candidate before acting and disputes one only through a fresh round.
`NEEDS FIXES` requires an evidenced blocker (acceptance, correctness, security/data/contract, check,
snapshot, path, or generated-output class); main fixes blockers as a batch, one
whole defect class at a time, and after 3 consecutive `NEEDS FIXES` rounds asks
the user. From round 2, before fixing a blocker that shares a root cause with a
fixed one, main states whether to patch or change the design, continues on a
patch, and asks before a design change; at the 3-round stop it first groups
those rounds' blockers by root cause, names the recurring groups, and offers a
design change, a narrower scope, a deferral with a recorded known limit, or more
patching. For every fixed blocker, main also states the invariant it violated,
lists the ways it can be broken (another input or environment form, another
entry or exit path, state changing midway, old data or configuration, at least),
and checks each, because a site search alone follows the code and not the ways
an invariant breaks. A re-review checks the list for a missing way under the
same blocker classes and limits, and the review packet asks for that check when
it lists a fixed blocker. Whether this
reduces recurring blockers is unproven. This is prompt guidance that no helper
enforces. A deferral pauses
delivery: the finding stays a blocker, and no required check or safety evidence
is waived. The design question writes no run state, so the consecutive count
stands and a resumed session relies on stating the judgment again. Protected
paths require permission before content is hashed. The
read-only `b-candidate-snapshot` CLI computes the identity for the whole
repository as one fingerprint, lists protected paths and submodules without
hashing or diffing them, excludes git-ignored files unless named with
`--include-ignored`, treats tracked files hidden by index flags (assume-unchanged,
or skip-worktree while present on disk) as incomplete, and refuses when a
repository filter would run a program or the repository is a partial clone. Without the CLI,
`b-review` blocks instead of hand-hashing.

Evidence: [`scripts/validate-skills.sh`](../../scripts/validate-skills.sh),
[`tooling/validate/behavior.py`](../../tooling/validate/behavior.py),
[`tooling/validate/prompt_paths.py`](../../tooling/validate/prompt_paths.py),
and [`claude/bin/b-candidate-snapshot.mjs`](../../claude/bin/b-candidate-snapshot.mjs).

## Consequences

Accepted residual risks are recorded with each decision above. The intentional
non-goals follow.

Claude Code and Pi are supported runtimes rendered from one canonical source tree with Claude Code as the default
install ([ADR-032](ADR-032-equal-runtimes-three-tier-support.md)); Pi main-flow parity is claimed since
2026-12-22. The OpenCode runtime, its auto-mode plugin, and its judge configuration were removed by
[ADR-068](ADR-068-opencode-runtime-removed.md). b-agentic does not commit a rendered runtime tree or maintain
a persistent subagent store. It maintains no custom permission engine or
argument-aware MCP gate on Claude Code or Pi beyond the `alexandria` check on
`firecrawl_scrape` described above. On Claude Code, it does
not ship themes,
TUI widgets beyond the read-only `b-statusline` status line (refined 2026-11-07),
notifications, a self-updating command, or third-party extension
management (Pi ships the vendored `dracula` theme and classifier config as
runtime-exclusive Tier 3 extras under
[ADR-032](ADR-032-equal-runtimes-three-tier-support.md)); Claude Code's own
`AskUserQuestion`, todo list, and compaction cover
what those extensions did. The repository does not promise detached background
work (except the one bounded CodeGraph sync worker of
[ADR-052](ADR-052-session-start-shell-and-codegraph-hooks.md)), authenticated MCP readiness
from configuration, or unbounded
orchestration. The one bounded exception is a
`b-flow` run with a persisted stop condition for each loop
([ADR-009](ADR-009-b-flow-automatic-run.md)). Under
[ADR-012](ADR-012-run-first-entry.md), a clear change request can enter a run
without an explicit `/b-flow`. When the
[ADR-022 discussion gate](ADR-022-discussion-first-entry.md#decision) holds,
wait for the user's explicit go before initializing a run.

Evidence: [`README.md`](../../README.md),
[`REFERENCE.md`](../../REFERENCE.md), and
[`claude/configs/README.md`](../../claude/configs/README.md).
