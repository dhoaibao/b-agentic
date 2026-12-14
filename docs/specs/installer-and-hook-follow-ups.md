# Installer and hook input follow-ups

Status: draft

Four items deferred on 2026-11-28 while fixing the findings of a repository audit. Each
was in the code before those fixes. None is approved for work yet, and the criteria
below are proposals.

## Goal

Keep the four open limits visible, with what is known about each, until each is fixed
or accepted for good.

## Requirements

Ordered by risk.

### 1. A piped install trusts any `.git` entry in `B_AGENTIC_DIR`

- When piped, [`install.sh`](../../install.sh) treats a `B_AGENTIC_DIR` that holds a
  `.git` entry as its existing clone and turns the update on by itself. It does not
  check that the checkout is b-agentic. This includes plain runs with no ref.
- With another project's checkout there, a sync run passes `verify_checkout`, which
  checks the git directory layout and the protected locations but not the identity of
  the project. It then fetches with `--prune`, checks out the requested ref or
  fast-forwards, and only then runs an installer file from that tree. A tree without
  that file fails at that point, after it was changed. A tree with a file at that path
  would have it run. `--dry-run` and `--uninstall` skip the fetch and checkout but
  reach the same installer path.
- An empty or broken `.git` entry also takes this path, so git runs before the run
  fails.
- Basis: code reading, and a branch probe by the Codex review showing that git is
  reached with a ref or `--update`. No run against another project's checkout was made.
- Open design question: how to recognize a real b-agentic clone before any git command
  without refusing a legitimate fork or a `B_AGENTIC_REPO` mirror.

### 2. Another spelling of the clone path counts as a local checkout

- A ref alone is applied when the script's own folder is `B_AGENTIC_DIR`. The two are
  compared as strings, so a trailing slash or a path through a symlink does not match,
  and the run is refused with the advice to add `--update`. Adding it works.
- Basis: code reading, and a Codex review probe with a trailing slash. The symlink form
  was not run.

### 3. A clone path with `..` after a symlink fails checkout verification

- `verify_checkout` resolves some paths with the shell's `cd`, which by default drops
  `..` as text, while `git -C` follows the symlink first. For such a `B_AGENTIC_DIR`
  the two can name different folders.
- Basis: an installer probe case cloned into such a path and then failed with
  "is not a usable git checkout". That `cd` is the cause is inferred from the code.
- The check on a new clone's destination follows the filesystem, so it can accept a
  path that this later step then fails on.

### 4. The hook input deadline does not cover blocking stdin

- The shared `readStdin` reader in the hooks and the status line checks its 5-second
  deadline only when a read fails with `EAGAIN`. On a blocking pipe whose writer stays
  open, the read does not return, so the deadline is never checked.
- Basis: the verify gate, spec context, Alexandria guard, status line, and path guard
  were each still waiting after 8 seconds in that setup, both before and after the
  late-input fix. Whether Claude Code can give a hook such a pipe was not observed.
- A fix changes every copy of the reader together; the hooks probe fails when the
  copies differ. See [`tests/hooks/hooks-probe.sh`](../../tests/hooks/hooks-probe.sh).

## OpenCode installer follow-ups

Deferred on 2026-12-14 by the review of the [OpenCode installer](../../tooling/install/opencode_install.py). None is
approved for work, and they have no acceptance criteria yet.

- An edited or unmanaged `b-agentic/auto-mode-rules.json` is kept with a warning, so a newly installed plugin can run
  on old rules. The wrappers, helpers, hooks and plugin files refuse the install instead.
- An install cut short after it writes `b-agentic/auto-mode.json` does not record it, so uninstall keeps the file.
- A hand-damaged manifest field such as `created` or `kernel_sha256` ends in a traceback, not an install error.
- An interactive install prints its merge warnings only after the confirmation and the writes.

## Acceptance criteria

- AC-1: WHEN a piped run finds a `B_AGENTIC_DIR` that is not a b-agentic clone THEN it
  exits before any command that changes that folder and before running a file from it.
- AC-2: WHEN a ref is requested and the script's folder and `B_AGENTIC_DIR` are the
  same directory under different spellings THEN the ref is applied as for an exact
  match.
- AC-3: WHEN `B_AGENTIC_DIR` is a valid clone reached through a symlink followed by
  `..` THEN checkout verification and the later git commands use the same directory,
  or the run is refused before any git command with a message naming the path form.
- AC-4: WHEN a hook or the status line has a blocking stdin pipe whose writer stays
  open THEN it ends at the deadline with its documented failure outcome, or the limit
  is accepted in a decision record that says why it cannot occur or does no harm.

## Out of scope

- Changing which cases refuse a ref or `--update`.
- Changing a hook's failure outcome.
