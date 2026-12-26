# b-audit sends package names to Context7

## Problem

Two rules disagree on whether an audited repository's package names may leave the machine without
the user's approval.

## Why deferred

Found in a review on 2026-12-08. It was older than the work under review, so it was recorded as a
known limit.

## What is known

- The [`b-audit` prompt](../../skills/b-audit/prompt.md) lets the child query Context7 with public
  package names and asks for no approval.
- The same prompt refuses registry-contacting commands because they send manifest data off the
  machine, and the [operational reference](../../REFERENCE.md) calls an audited repository's
  dependency names manifest data.

## Open questions

- Does the child need approval before such a query, or are public package names allowed, with the
  reference saying so?
