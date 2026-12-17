# b-pr ticket keys

Status: draft

## Goal

A PR opened by `b-pr` keeps the external ticket key (such as a Jira key) that
the branch or its commits carry. Today the title is forced to
`<type>: <subject>` within 50 characters and `## Related` accepts only
`Closes #N`, so the key is dropped even in a repository whose PR titles
normally carry it.

## Requirements

Undecided. Open questions:

- Whether the key goes in the title, in `## Related`, or both.
- Whether the title follows a convention observed in the repository (scope,
  key prefix, length) and what evidence establishes that convention.
- Whether `b-commit` changes with it, since `b-pr` reuses its subject format.
- How a key is recognized without matching unrelated `ABC-123` text.

## Acceptance criteria

- AC-1: To be written once the questions above are decided.

## Out of scope

- Reading or writing the ticket system itself.
