# b-pr ticket keys

## Problem

A PR opened by `b-pr` loses the external ticket key (such as a Jira key) that the branch or
its commits carry. The title is forced to `<type>: <subject>` within 50 characters and
`## Related` accepts only `Closes #N`, so the key is dropped even in a repository whose PR
titles normally carry it.

## Why deferred

The design is undecided; see the open questions.

## What is known

- The title and `## Related` rules are in the [`b-pr` prompt](../../skills/b-pr/prompt.md).
- Reading or writing the ticket system itself is not part of this.

## Open questions

- Does the key go in the title, in `## Related`, or both?
- Does the title follow a convention observed in the repository (scope, key prefix, length),
  and what evidence establishes that convention?
- Does `b-commit` change with it, since `b-pr` reuses its subject format?
- How is a key recognized without matching unrelated `ABC-123` text?
