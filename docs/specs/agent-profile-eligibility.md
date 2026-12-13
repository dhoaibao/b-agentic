# Agent profile eligibility

Status: draft

Recorded on 2026-12-13, after `b-run worker-profile` was found to pass a `b-worker` file
that the runtime loads with more tools than the check read. That gate is fixed. The items
below have the same cause and are not approved for work.

## Goal

A delegated agent never gets more tools than the check that let it start has seen.

## Requirements

### 1. Specialists are checked by reading the file

- Before every delegated skill, the main session is told to read the specialist's "parsed
  frontmatter `tools` value" (`profile_check` in
  [`references/runtimes.yaml`](../../references/runtimes.yaml), rendered into each
  delegated skill).
- A model reading the file does not parse it as the runtime does. Claude Code ends the
  frontmatter at the first `---` anywhere, so a line such as `# --- notes` before
  `tools:` leaves the agent with every tool, `Edit` and `Write` included, while the file
  still shows a read-only list. Observed with Claude Code 2.1.346.
- Pi keeps a `#` in a one-line value and drops a line that ends in a lone carriage return,
  so the list it loads can differ from the one on screen too.
- A possible fix is a `b-run` command that applies the worker gate's reading to a named
  specialist, with the profile check calling it. That changes delegation policy and needs
  its own review.

### 2. Folders and file types the worker gate does not read

From documentation or source, not probed:

- Claude Code also loads agents from the managed settings folder, `--agents` JSON and
  `--add-dir` folders.
- Whether Claude Code reads an extension other than `.md`, or one in another letter case,
  and which project folders it walks outside a repository, is not checked.
- Pi can add agents from packages and at runtime, which no file check sees.

### 3. Claude Code's retry when YAML fails

Claude Code reads some frontmatter again with values quoted after a parse failure. What it
rewrites is not known. The gate refuses the unquoted values that make plain YAML fail.

### 4. The gate reads lines, not YAML

It refuses what it cannot prove, so an agent file with a top-level line that is not a plain
key or list item, such as a description that runs on unindented, stops the worker step and
the main session applies it. Reading each file with the runtime's own parser would remove
both that cost and the guesswork.

## Acceptance criteria

1. `AC-1`: a specialist profile that the runtime would load with an editing tool is
   refused before the delegation.
2. `AC-2`: the folders in requirement 2 are checked, or named as a limit where the gate
   reports.

## Out of scope

- Changing what a specialist may do.
