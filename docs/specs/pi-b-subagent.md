Status: implemented

# b-subagent: an owned subagent extension for the Pi runtime

## Goal

Replace the `pi-subagents` package with an extension that b-agentic owns, so that delegation on Pi depends on Pi's
documented CLI and extension APIs rather than on Pi internals. Pi 1.10.0 broke the internal path `pi-subagents` 0.90.0
used, and every specialist that selects MCP tools failed to start. The decision is in
[ADR-058](../decisions/ADR-058-owned-pi-subagent-extension.md).

## Runs

| Run | Slug                       | Delivers                                                                  |
| --- | -------------------------- | ------------------------------------------------------------------------- |
| 1   | `pi-b-subagent`            | `b-subagent` replaces `pi-subagents`: one call that waits, parallel calls |
| 2   | `pi-b-subagent-background` | Background runs with a completion message, and resume of a finished child |

## Requirements

- The main session calls `b-subagent` with an agent name and a task, and gets the child's final text.
- Each child is its own gated `pi` process: it loads only the guard, the permission system, built-in MCP (only for a profile that names an MCP tool), and the
  provider extension its model needs. A missing one refuses the call before a child starts.
- A child never has `b-subagent`, a `subagent*` tool, or `ask_user_question`; a read-only profile never has `edit` or
  `write`.
- Several calls in one assistant message run at the same time, up to a configured cap.
- The guard refuses every third-party `subagent*` tool.
- The installer removes `npm:pi-subagents` only where b-agentic added it.
- Claude Code output does not change.

## Acceptance criteria

The criteria of each run are approved in that run. Run 1:

- AC-1: the Pi render drops `pi-subagents`, allows `b-subagent`, and renders its configuration; Claude output is
  unchanged.
- AC-2: the extension's core cases pass (profiles, refusals, MCP names, providers, arguments, output cap, abort, cap).
- AC-3: the guard refuses `subagent*` always, and `b-subagent` while child gating is not in place.
- AC-4: under real Pi with a scripted model, a child is gated and two calls overlap in time.
- AC-5: the installer migrates and uninstalls without touching what the user added.
- AC-6: `b-run worker-profile` checks the new profile and settings shape.
- AC-7: on a live Pi session, `b-research` and `b-review` run through `b-subagent` with their MCP tools.
- AC-8: a child's `ask` reaches the interactive parent or is denied, never silently allowed.
- AC-9: this document and ADR-058 are complete.

Run 2 (approved automatically; its criteria were not read by the user):

- AC-1: a call without `background` or `resume` behaves as in run 1.
- AC-2: a background call returns at once, sends one completion message, shares the cap, and is refused in print or JSON
  mode and for a profile with `edit` or `write`.
- AC-3: a resume is refused unless the session, child, profile, folder, session file, and repository match.
- AC-4: parent shutdown stops children and deletes their sessions; stale folders are removed after 7 days.
- AC-5: the guard gates background and resumed calls like any other.
- AC-6: under real Pi, background, completion, and resume work in RPC mode, and print mode refuses background.
- AC-7: the Pi README, the reference, and ADR-058 describe all of this.
- AC-8: this document records run 2 and its decisions.

## Out of scope

- Chain mode, fleet or TUI widgets, Herdr or intercom integration, worktrees.
- Changes to Claude Code output or to the canonical skill prompts.
- Adding `pi-antigravity` or any other package to the managed package list.
- Push or pull request.

## Standing approval

- Date: 2026-12-13, by the user, in run 1's approval round.
- Consent: commit `yes` in both runs, on the current branch (`main`). No push and no pull request.
- Envelope: `pi/extensions/b-subagent/**`, `pi/extensions/b-agentic/**`, `references/runtimes.yaml`,
  `tooling/generate/registry_sync.py`, `tooling/install/pi_install.py`, `claude/bin/b_run_lib.py`,
  `tooling/validate/run.sh`, `tests/pi/**`, `tests/artifacts/artifact-probe.sh`,
  `tests/install/pi-install-probe.sh`, `docs/decisions/**`, `docs/specs/pi-b-subagent.md`, `pi/README.md`,
  `REFERENCE.md`.
- Run 2 is approved without anyone reading its criteria.
- Hard stops: a push or pull request; a path outside the envelope; a run not listed, or one that needs a split; a change
  to an approved criterion or to run 1's behavior; a refused program approval; a question with no single recommended
  option; a dirty tree or a `HEAD` behind or diverged from `origin`; any time stop.

## Decisions

| Run | Phase   | Question                              | Chosen (recommended)                                          | Alternatives                                   | Basis            |
| --- | ------- | ------------------------------------- | ------------------------------------------------------------- | ---------------------------------------------- | ---------------- |
| 1   | clarify | Own extension or wait                 | Own extension, named `b-subagent` (user)                      | Wait for upstream; pin Pi; fork `pi-subagents` | user             |
| 1   | clarify | Tool name                             | `b-subagent` (recommended)                                    | `subagent`                                     | user             |
| 1   | clarify | Features                              | Waiting call, parallel, background with resume (user)         | Waiting call only                              | user             |
| 1   | clarify | Split                                 | Two runs, run 2 automatic (user)                              | Two runs each approved (recommended); one run  | user             |
| 1   | clarify | A user's own `pi-subagents`           | The guard refuses its tools (recommended)                     | Keep gating it with the old hook               | user             |
| 1   | approve | Child's model provider                | Provider-to-extension map in `runtimes.yaml` (recommended)    | Load every installed package                   | user             |
| 1   | approve | Model overrides                       | `b-subagent.agentOverrides` in `settings.json` (recommended)  | Drop overrides                                 | user             |
| 1   | approve | Branch                                | `main` (user)                                                 | `feat/pi-b-subagent` (recommended)             | user             |
| 2   | plan    | Resumable calls                       | Finished background or resumed children only (recommended)    | Every call; a separate flag                    | plan (automatic) |
| 2   | plan    | Who runs in the background or resumes | Profiles without `edit` or `write` (recommended)              | `b-worker` too                                 | plan (automatic) |
| 2   | plan    | Child session store                   | `~/.pi/agent/b-subagent/sessions`, mode 0700 (recommended)    | `.b-agentic`; Pi sessions; OS temp             | plan (automatic) |
| 2   | plan    | Retention                             | Deleted at parent shutdown; stale after 7 days (recommended)  | Keep for ever                                  | plan (automatic) |
| 2   | plan    | Completion delivery                   | `sendMessage` follow-up that starts a turn (recommended)      | `steer`; `nextTurn`                            | plan (automatic) |
| 2   | plan    | Print or JSON parent                  | Background refused (recommended)                              | Keep the parent alive                          | plan (automatic) |
| 2   | plan    | Resume checks by the tool             | Session, agent, profile, cwd, file, fingerprint (recommended) | Rules only; `HEAD` only                        | plan (automatic) |
| 2   | plan    | Fingerprint source                    | Installed `b-candidate-snapshot.mjs` (recommended)            | Own Git hashing                                | plan (automatic) |
| 2   | plan    | Code layout and ADR                   | `core.mjs` and `index.ts`; ADR-058 in place (recommended)     | New module; new ADR                            | plan (automatic) |
| 2   | plan    | Run 1 follow-ups                      | R2-1 wording; R1-4 settled by this run (recommended)          | R1-3; R2-2; agent name in prompts              | plan (automatic) |
