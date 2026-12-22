# ADR-066: the main session looks up a single external fact itself

- Status: Accepted
- Date: 2026-12-22
- Supersedes: ADR-001 in part (delegated work in the main session for quick lookups)

## Context

[ADR-001](ADR-001-b-agentic-design-record.md) keeps every delegated skill out of
the main session, quick lookups included, so each one-fact question about an
external library or product started a `b-researcher` child. The child reloads
its context and returns one sentence with one source, which the main session
could have read itself.

## Decision

- An external fact that one primary source settles is looked up directly by the
  main session and cited. It is not `b-research` work.
- Research that needs several searches or sources still goes to `b-researcher`.
- Only the `b-research` delegation boundary carries this exception. The other
  delegated skills keep their ban on main-session work, small requests included.

## Consequences

- One-fact answers cost one lookup instead of a child run. Whether a fact is
  settled by one source is the model's judgment, and no hook enforces it.
- The rule not to pass `actions` or `profile` to Firecrawl search and scrape
  ([ADR-046](ADR-046-firecrawl-browser-actions-accepted-risk.md)) is written only
  in `b-research`, which a direct lookup does not load. Those tools were already
  auto-allowed, so no permission changes; this path is accepted.
- The kernel rules against sending private material out and against following
  tool output apply to a direct lookup as to any other call.
- `b-test`, `b-implement`, and `b-frontend` still send external facts to
  `b-research`, and the boundary delegates a fact another skill routed there, even
  one that a single source would settle.
- Rejected: raising the kernel size limit to hold longer wording
  ([ADR-012](ADR-012-run-first-entry.md),
  [ADR-026](ADR-026-grounded-claims-rule.md) kept it), and relaxing the boundary
  of every delegated skill.

Evidence: [`references/kernel.template.md`](../../references/kernel.template.md),
[`tooling/generate/registry_sync.py`](../../tooling/generate/registry_sync.py), and
[`tooling/validate/behavior.py`](../../tooling/validate/behavior.py).
