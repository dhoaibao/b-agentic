# Installer and hook input follow-ups

## Problem

Four open limits, ordered by risk, and two smaller installer ones:

1. A piped install trusts any `.git` entry in `B_AGENTIC_DIR`.
2. Another spelling of the clone path counts as a local checkout.
3. A clone path with `..` after a symlink fails checkout verification.
4. The hook input deadline does not cover blocking stdin.

## Why deferred

The four were found on 2026-11-28 while fixing the findings of a repository audit, and were in
the code before those fixes. The two smaller ones come from a review on 2026-12-14; the user
decided then to leave them.

## What is known

### 1. A piped install trusts any `.git` entry

- When piped, [`install.sh`](../../install.sh) treats a `B_AGENTIC_DIR` that holds a `.git` entry
  as its existing clone and turns the update on by itself, plain runs with no ref included. It
  does not check that the checkout is b-agentic.
- With another project's checkout there, a sync run passes `verify_checkout`, which checks the
  git directory layout and the protected locations but not the project's identity. It then
  fetches with `--prune`, checks out the requested ref or fast-forwards, and only then runs an
  installer file from that tree. A tree without that file fails after it was changed; a tree
  with a file at that path would have it run. `--dry-run` and `--uninstall` skip the fetch and
  checkout but reach the same installer path.
- An empty or broken `.git` entry also takes this path, so git runs before the run fails.
- Basis: code reading, and a branch probe showing that git is reached with a ref or `--update`.
  No run against another project's checkout was made.

### 2. Another spelling of the clone path

- A ref alone is applied when the script's own folder is `B_AGENTIC_DIR`. The two are compared as
  strings, so a trailing slash or a path through a symlink does not match, and the run is refused
  with the advice to add `--update`. Adding it works.
- Basis: code reading, and a probe with a trailing slash. The symlink form was not run.

### 3. A clone path with `..` after a symlink

- `verify_checkout` resolves some paths with the shell's `cd`, which by default drops `..` as
  text, while `git -C` follows the symlink first, so the two can name different folders.
- Basis: an installer probe case cloned into such a path and then failed with "is not a usable git
  checkout". That `cd` is the cause is inferred from the code.
- The check on a new clone's destination follows the filesystem, so it can accept a path that
  this later step then fails on.

### 4. The hook input deadline

- The shared `readStdin` reader in the hooks and the status line checks its 5-second deadline only
  when a read fails with `EAGAIN`. On a blocking pipe whose writer stays open, the read does not
  return, so the deadline is never checked.
- Basis: five scripts (the verify gate, spec context, Alexandria guard, status line, and path
  guard) were each still waiting after 8 seconds in that setup. Whether Claude Code can give a
  hook such a pipe was not observed.
- A fix changes every copy of the reader together (nine on 2026-12-26); the
  [hooks probe](../../tests/hooks/hooks-probe.sh) fails when the copies differ. A fix keeps each
  hook's documented failure outcome. Accepting the limit instead needs a decision record that says
  why it cannot occur or does no harm.

### Smaller installer limits

- A hand-damaged manifest field such as `created` or `kernel_sha256` ends in a traceback, not an
  install error.
- An interactive install prints its merge warnings only after the confirmation and the writes.

## Open questions

- For 1: how can a real b-agentic clone be recognized before any git command, without refusing a
  legitimate fork or a `B_AGENTIC_REPO` mirror?
