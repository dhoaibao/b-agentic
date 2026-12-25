<!-- b-init-managed:start -->

# Decisions

ADRs: why a choice was made over its alternatives. See
[ADR-001](ADR-001-b-agentic-design-record.md) for the design baseline and
[ADR-002](ADR-002-dual-runtime-support.md) for the superseded dual-runtime support,
[ADR-003](ADR-003-subagent-review-gate.md) for the subagent review gate,
[ADR-004](ADR-004-codex-runtime.md) for the superseded Codex runtime, and
[ADR-005](ADR-005-opencode-restored.md) for the superseded restore of OpenCode and removal of Codex,
[ADR-006](ADR-006-retire-clickup-integration.md) for retiring ClickUp support, and
[ADR-007](ADR-007-codex-first-review-gate.md) for the Codex-first review gate with the subagent fallback, and
[ADR-008](ADR-008-claude-code-only.md) for removing OpenCode and TablePro, and
[ADR-009](ADR-009-b-flow-automatic-run.md) for the bounded `b-flow` automatic run, and
[ADR-010](ADR-010-run-artifact-cli.md) for the single writer of its run artifacts, and
[ADR-011](ADR-011-pi-second-runtime.md) for Pi as an opt-in second runtime, and
[ADR-012](ADR-012-run-first-entry.md) for change requests entering a quick or full run, and
[ADR-013](ADR-013-concurrent-plan-checks.md) for plan checks that may run together, and
[ADR-014](ADR-014-checked-plan-steps.md) for plan steps checked when they are recorded, and
[ADR-015](ADR-015-step-writer-worker.md) for one writer subagent applying an approved plan step, and
[ADR-016](ADR-016-parallel-worker-steps.md) for the superseded parallel worker steps, each in its own worktree, and
[ADR-017](ADR-017-bun-hook-runtime.md) for the managed hooks and status line running under Bun with Node as the fallback, and
[ADR-018](ADR-018-bun-only-runtime.md) for Bun as the only runtime for Claude Code, superseding ADR-017, and
[ADR-019](ADR-019-opencode-second-runtime.md) for the superseded OpenCode second runtime in place of Pi, superseding ADR-011, and
[ADR-020](ADR-020-claude-code-only-again.md) for Claude Code only again, superseding ADR-019, and
[ADR-021](ADR-021-codex-gate-without-repo-approval.md) for the Codex review gate without a per-repository approval, superseding parts of ADR-007, and
[ADR-022](ADR-022-discussion-first-entry.md) for the discussion-first entry gate and the split of oversized requests, refining ADR-012, and
[ADR-023](ADR-023-per-agent-mcp-tool-scope.md) for per-agent MCP tool allowlists, refining ADR-001 and ADR-015, and
[ADR-024](ADR-024-prune-old-runs.md) for cleaning up old run folders on request, refining ADR-010 and ADR-012, and
[ADR-025](ADR-025-antigravity-second-runtime.md) for the superseded Antigravity second runtime, and
[ADR-026](ADR-026-grounded-claims-rule.md) for the grounded-claims kernel rule, refining ADR-022, and
[ADR-027](ADR-027-antigravity-runtime-removed.md) for removing the Antigravity runtime again, superseding ADR-025, and
[ADR-028](ADR-028-short-helper-wrappers.md) for short helper wrappers in place of the long runtime commands, refining ADR-018, and
[ADR-029](ADR-029-self-describing-helper-clis.md) for self-describing helper CLIs, refining ADR-010 and ADR-028, and
[ADR-030](ADR-030-pi-runtime-rendered-at-install.md) for the Pi second runtime rendered at install time, superseding the no-second-runtime decisions of ADR-020 and ADR-027, and
[ADR-031](ADR-031-pi-worker-steps.md) for `b-worker` and parallel worktree steps on Pi, superseding ADR-030 in part, and
[ADR-032](ADR-032-equal-runtimes-three-tier-support.md) for equal main-flow runtimes (Claude Code and Pi) and three-tier feature support, superseding ADR-030 in part, and
[ADR-033](ADR-033-opt-in-vendor-tool-installs.md) for opt-in interactive `[y/N]` vendor tool installs after sync, superseding ADR-001 and ADR-030 in part, and
[ADR-034](ADR-034-all-runtimes-install.md) for the `--runtime=all` installer across Claude Code and Pi, extending ADR-030, ADR-032, and ADR-033, and
[ADR-035](ADR-035-local-run-stats.md) for a local, numbers-only store of finished run metrics, refining ADR-010 and ADR-024, and
[ADR-036](ADR-036-run-stats-kit-version.md) for recording in each run-stats line the kit version the run started on, superseding ADR-035 in part, and
[ADR-037](ADR-037-run-stats-repo-registry.md) for a registry of checkout paths so the run evidence of a named repository can be read, superseding ADR-035 in part, and
[ADR-038](ADR-038-required-blocker-analytics.md) for requiring the class and escaped stage on each new blocker, superseding ADR-010 in part, and
[ADR-039](ADR-039-run-time-budget-stop.md) for stopping a run on a time budget until the user decides, refining ADR-009 and ADR-035, and
[ADR-040](ADR-040-precompiled-run-cli.md) for shipping the run CLI as a launcher and a module with checked-hash bytecode, refining ADR-010 and ADR-028, and
[ADR-041](ADR-041-tablepro-optional-component.md) for the superseded return of TablePro as an optional component, superseding ADR-008 in part, and
[ADR-042](ADR-042-remove-parallel-worker-steps.md) for removing parallel worker steps, superseding ADR-016, and ADR-031, ADR-032, and ADR-039 in part, and
[ADR-043](ADR-043-remove-codex-review-gate.md) for removing the Codex review gate, superseding ADR-007 and ADR-021, and ADR-001, ADR-028, and ADR-032 in part, and
[ADR-044](ADR-044-keep-review-round-evidence.md) for keeping each review round's report and snapshot, superseding ADR-009 and ADR-010 in part and refining ADR-024, and
[ADR-045](ADR-045-helpers-on-agent-path.md) for calling the helpers by short name from each agent's `PATH`, superseding
ADR-028 and ADR-029 in part and refining ADR-018, and
[ADR-046](ADR-046-firecrawl-browser-actions-accepted-risk.md) for accepting the risk of browser actions on the
auto-allowed Firecrawl scrape and search, refining ADR-001 and ADR-023, and
[ADR-047](ADR-047-bunx-latest-and-audit-mcp-probe.md) for `@latest` on every `bunx` MCP server and a default live
tool-list probe in `b-agentic-audit`, refining ADR-001 and ADR-046, and
[ADR-048](ADR-048-b-flow-program-mode.md) for one approval covering a program of runs, refining ADR-009, ADR-022, and
ADR-039, and
[ADR-049](ADR-049-b-lim-session-resource-limits.md) for the superseded `b-lim` running an agent session under a
shared resource cap, and
[ADR-050](ADR-050-commit-identity-guard.md) for a kernel rule and ask prompts against setting a commit identity by
override, refining ADR-001, and
[ADR-051](ADR-051-herdr-install-prompts.md) for Herdr desktop-app and herdr-mods install prompts, refining
ADR-033 and ADR-034, and
[ADR-052](ADR-052-session-start-shell-and-codegraph-hooks.md) for the shell-context and CodeGraph session hooks with a
bounded detached sync, superseding ADR-001 in part, and
[ADR-053](ADR-053-b-lim-removed.md) for removing `b-lim`, superseding ADR-049, and
[ADR-054](ADR-054-peer-pr-review-skill.md) for `b-peer-review`, a peer review of another author's open PR that is
separate from the `b-review` gate, and
[ADR-055](ADR-055-playwright-extension-video-evidence.md) for the optional Playwright extension server and video QA
evidence in `b-browser`, refining ADR-001, and
[ADR-056](ADR-056-pi-rtk-hook-prompt.md) for an opt-in RTK hook prompt on Pi, superseding ADR-033 in part and refining
ADR-034, and
[ADR-057](ADR-057-staging-and-amend-ask-rules.md) for ask prompts on stage-all and amend, superseding ADR-050 in part, and
[ADR-059](ADR-059-opencode-replaces-pi.md) for the superseded replacement of Pi with OpenCode, with an owned
auto-mode plugin, and
[ADR-060](ADR-060-three-supported-runtimes.md) for supporting Claude Code, Pi, and OpenCode, superseding ADR-059 and
ADR-034 in part, itself superseded in part by ADR-068, and
[ADR-061](ADR-061-opencode-anthropic-subagent-models.md) for explicit Anthropic defaults for the managed OpenCode
subagents, superseding ADR-059 in part, itself superseded in part by ADR-067 and ADR-068, and
[ADR-062](ADR-062-pi-subagents-off-antigravity.md) for moving the managed Pi subagents off the Antigravity provider,
refining ADR-030, and
[ADR-063](ADR-063-fetch-origin-before-work.md) for fetching the current branch before a run or an edit task, refining
ADR-001, and
[ADR-064](ADR-064-notion-page-writes-without-prompt.md) for running Notion page create and update without a prompt,
refining ADR-001, and
[ADR-065](ADR-065-enforced-red-evidence-and-request-fit-review.md) for a failing run recorded before a behavior change
and the user's request in the review packet, refining ADR-009, ADR-010, and ADR-014, and
[ADR-066](ADR-066-direct-single-fact-lookup.md) for the main session looking up a single external fact itself,
superseding ADR-001 in part, and
[ADR-067](ADR-067-anthropic-5-6-subagent-models.md) for the Anthropic 5.6 models on the managed Pi and OpenCode
subagents, superseding ADR-061 and ADR-062 in part, itself superseded in part by ADR-068, and
[ADR-068](ADR-068-opencode-runtime-removed.md) for removing the OpenCode runtime and keeping Claude Code and Pi,
superseding ADR-059 and ADR-060, ADR-061, and ADR-067 in part,
[ADR-069](ADR-069-datagrip-tablepro-excalidraw-removed.md) for removing the DataGrip, TablePro, and Excalidraw
components, superseding ADR-041, and ADR-001 in part, and
[ADR-070](ADR-070-drawio-removed.md) for removing draw.io and optional skills, superseding ADR-069 and ADR-001 in
part.

## Naming

`ADR-NNN-<kebab-title>.md`. Use three digits and never reuse a number.

## Template

Status/Date/Supersedes, Context, Decision, Consequences.

## Rules

- Refinements update an ADR in place.
- A reversed decision gets a new ADR with `Supersedes: ADR-NNN`, and the old ADR
  notes the superseded area.
- This `README.md` is not an ADR.

<!-- b-init-managed:end -->
