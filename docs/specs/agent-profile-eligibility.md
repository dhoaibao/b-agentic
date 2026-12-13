# Agent profile eligibility

Status: implemented

Recorded on 2026-12-13, after `b-run worker-profile` was found to pass a `b-worker` file
that the runtime loads with more tools than the check read. The worker gate was fixed
first, then the specialists on the same day with `b-run specialist-profile`. What is left
is under [Open follow-ups](#open-follow-ups) and is not approved for work.

## Goal

A delegated agent never gets more tools than the check that let it start has seen.

## Requirements

### 1. Specialists were checked by reading the file

- The main session was told to read the specialist's "parsed frontmatter `tools` value".
  A model reading the file does not parse it as the runtime does: Claude Code ends the
  frontmatter at the first `---` anywhere, so a line such as `# --- notes` before `tools:`
  left the agent with every tool while the file still showed a read-only list (observed
  with Claude Code 2.1.346). Pi keeps a `#` in a one-line value and drops a line that
  ends in a lone carriage return.
- Fixed: the rendered profile check (`profile_check` in
  [`references/runtimes.yaml`](../../references/runtimes.yaml)) runs
  `b-run specialist-profile NAME`, which applies the worker gate's reading to every file
  that may be that specialist and fails closed. An override the gate cannot read with
  certainty, such as a multi-line `tools` list, is refused.
- On Pi, a settings override of a specialist passes only when it sets `model`,
  `thinking`, `fallbackModels`, `fast`, or `defaultProvider`, so that the documented way
  to choose another model keeps working.

### 2. Sources the gates do not read

Named in the `unchecked` field of `specialist-profile` and `worker-profile`. From
documentation or source, not probed:

- Claude Code: agents from the managed settings folder, `--agents` JSON and `--add-dir`
  folders; agent folders above the repository root; whether it reads an extension other
  than `.md`, or one in another letter case.
- Pi: agents added by packages or registered at runtime; folders named by
  `PI_SUBAGENT_EXTRA_AGENT_DIRS`; folders above the repository root.
- OpenCode: agents defined in config files; a relocated config folder.

## Open follow-ups

- **The check is still an instruction.** A call-time refusal (a `PreToolUse` hook on the
  `Agent` tool, and the Pi guard on `subagent`) would not depend on the main session
  running it. It needs the hook's input shape checked, and it touches the settings
  template and the installer merge.
- **Nested delegation is not refused.** A specialist override that lists `Agent` (Claude
  Code), or that allows `subagent` (OpenCode), passes, and could start an agent with more
  tools. The generated profiles grant neither.
- **Other ways to change things.** The check names editing tools only: a mutating MCP
  tool, a server-wide `mcp:` entry on Pi, or an OpenCode `allow` of `execute` passes.
  The generated profiles grant none of these.
- **Pi keys that stay allowed.** A profile's `extensions` and `runner` keys are not
  refused, and it is not checked whether a `model` value can move a Pi child to an
  external agent adapter.
- **Claude Code's retry when YAML fails.** Claude Code reads some frontmatter again with
  values quoted after a parse failure. What it rewrites is not known. The gate refuses the
  unquoted values that make plain YAML fail.
- **The gate reads lines, not YAML.** It refuses what it cannot prove, so an agent file
  with a top-level line that is not a plain key or list item, such as a description that
  runs on unindented, stops the worker step and every specialist delegation. Reading each
  file with the runtime's own parser would remove that cost and the guesswork.

## Acceptance criteria

1. `AC-1`: a specialist profile that the runtime would load with an editing tool is
   refused before the delegation.
2. `AC-2`: the folders in requirement 2 are checked, or named as a limit where the gate
   reports.

## Out of scope

- Changing what a specialist may do.
