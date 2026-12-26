# Agent profile gate limits

## Problem

`b-run worker-profile` and `b-run specialist-profile NAME` check, before a delegation, that a child
agent gets no editing tool that the check did not see. Six limits remain.

## Why deferred

The gates were fixed on 2026-12-13 for the cases that were found. These limits were noted then and
are not approved for work.

## What is known

- **The check is still an instruction.** A call-time refusal (a `PreToolUse` hook on the `Agent`
  tool, and the Pi guard on `subagent`) would not depend on the main session running it. It touches
  the settings template and the installer merge.
- **Nested delegation is not refused.** A specialist override that lists `Agent` (Claude Code) or
  otherwise allows `subagent` passes, and could start an agent with more tools. The generated
  profiles grant neither.
- **Other ways to change things.** The check names editing tools only: a mutating MCP tool, or a
  server-wide `mcp:` entry on Pi, passes. The generated profiles grant neither.
- **Pi keys that stay allowed.** A profile's `extensions` and `runner` keys are not refused.
- **Claude Code's retry when YAML fails.** Claude Code reads some frontmatter again with values
  quoted after a parse failure. The gate refuses the unquoted values that make plain YAML fail.
- **The gate reads lines, not YAML.** It refuses what it cannot prove, so an agent file with a
  top-level line that is not a plain key or list item, such as a description that runs on
  unindented, stops the worker step and every specialist delegation. Reading each file with the
  runtime's own parser would remove that cost and the guesswork.

The sources that the gates do not read are listed in the `unchecked` field of their output.

## Open questions

- What is the input shape of a `PreToolUse` hook on the `Agent` tool?
- Can a `model` value move a Pi child to an external agent adapter?
- What does Claude Code rewrite when it retries frontmatter?
