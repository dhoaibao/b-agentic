# ADR-046: Accepted risk of browser actions on the auto-allowed Firecrawl scrape and search

- Status: Accepted
- Date: 2026-11-30
- Supersedes: none; refines [ADR-001](ADR-001-b-agentic-design-record.md) (which Firecrawl tools run without a prompt)
  and [ADR-023](ADR-023-per-agent-mcp-tool-scope.md) (which of them a specialist receives)
- Note: [ADR-068](ADR-068-opencode-runtime-removed.md) removed the OpenCode runtime and its guard plugin; the accepted risk now concerns Claude Code and Pi.

## Context

`firecrawl_scrape` and `firecrawl_search` are classed `conditional-read`, so they run without a prompt, and
`b-researcher` receives both. A repository audit on 2026-11-30 found that these two calls can do more than read:

- With firecrawl-mcp 3.42.0, both tool schemas as a live Claude Code session listed them accept `actions`, whose types
  include `click`, `write`, `press`, and `executeJavascript`, and `profile` with `saveChanges`. Search takes them
  inside `scrapeOptions`. The server's own description says browser actions can change the live page.
- By a reading of that version's source, the server withholds these only in its hosted safe mode. `firecrawl_interact`,
  the tool made for page interaction, is classed `external-mutation` and asks, so these two arguments reach similar
  effects without that prompt.
- Permission rules do not match MCP tool arguments, and no managed hook checks `actions` or `profile`. The
  `b-alexandria-guard` hook, which the Pi guard and the OpenCode guard plugin reuse, checks only `alexandria`.

So a page that carries injected instructions could lead an agent, a read-only child included, to submit a form, run
page JavaScript, or save browser profile state with no approval prompt. No such call was made, and whether the Firecrawl
backend, or an endpoint set in its place, carries these actions out was not tested.

## Decision

- The user accepts this risk. No guard, hook, permission class, or agent tool grant changes for `firecrawl_scrape` or
  `firecrawl_search`.
- The one added control is an instruction: `b-research` tells its child never to pass `actions` or `profile` to a
  Firecrawl search or scrape, `scrapeOptions` included. It enforces nothing, reaches no other agent, and does not stand
  against instructions the model follows from a page.
- The `alexandria` guard stays. firecrawl-mcp 3.42.0 no longer lists that argument but, by the same source reading,
  still runs it.

## Consequences

- Searches and scrapes keep running without a prompt, on Claude Code, Pi, and OpenCode.
- A call that interacts with a page through these two tools looks like any other read to the permission layer. Calling
  the two tools bounded describes their intended use, not a limit that is enforced.
- Reopen this record if such a call is seen, if a Firecrawl update adds another argument with effects, or if either tool
  is granted to another agent.
- The 2026-12-06 audit's live probe of firecrawl-mcp 3.42.0, the version this record was checked against, also listed
  `storeInCache` and `lockdown` on `firecrawl_scrape`. The reopen condition has not fired (same version, no other
  grant). What either argument does upstream was not verified, so this record claims no behavior for them.
- The 2026-12-09 audit's live probe of firecrawl-mcp 3.43.0 listed `domainTools` and `toolDetail` on both
  `firecrawl_scrape` and `firecrawl_search`, and `zeroDataRetention`, `redactPII`, and `parsers` on
  `firecrawl_scrape`; `actions` and `profile` remain. The tools' own descriptions present `domainTools` and
  `toolDetail` as discovery of matching Alexandria providers, not page interaction, so the reopen condition is judged
  not fired (an inference). What any of these arguments does upstream was not verified, and no behavior is claimed
  for them.
- The 2026-12-11 audit's live probe of firecrawl-mcp 3.43.1 listed five tools the policy did not class. They now ask:
  `firecrawl_job_create`, `firecrawl_job_run`, `firecrawl_job_export`, and `shopping_search` as `external-mutation`,
  and `firecrawl_job_status` as `private-read`, because without `jobId` it lists the team's recent jobs, which can
  include other sessions' (an inference). By a reading of the published package, `firecrawl_job_create` makes a
  persistent team job that can run up to 500 operations at once, `firecrawl_job_run` adds operations that run on the
  server, `firecrawl_job_export` makes an export there and may return a signed download URL without writing a local
  file, `firecrawl_job_status` is a read-only request, and `shopping_search` is a product search through an Alexandria
  provider at 5 credits per call. How jobs are billed or retained is unconfirmed. The same probe listed `enrichment`,
  `enterprise`, `highlights`, and `filter` on `firecrawl_search`; whether they are new in 3.43.1 is unknown. The
  server's own description, not independently verified, says `enrichment` includes supplemental structured results at
  standard search pricing and `highlights` returns query-relevant excerpts, gives `enterprise` the values `default`,
  `anon`, and `zdr`, and does not describe `filter`. None is presented as page interaction or an added charge, so the
  reopen condition is judged not fired (an inference).
- The 2026-12-21 audit's live probe of firecrawl-mcp 3.46.0 listed six tools the policy did not class. They now ask:
  `firecrawl_batch_create`, `firecrawl_batch_run`, `firecrawl_batch_export`, `firecrawl_batch_cancel`, and
  `firecrawl_job_cancel` as `external-mutation`, and `firecrawl_batch_status` as `private-read`. The classes rest on
  argument names alone (an inference), by analogy with the job tools above: `batch_create` and `batch_run` take
  `ops[]` (with `tool` and `args`) and top-level `concurrency`, `async`, and `export`, `batch_export` takes `jobId`,
  `format`, `tag`, `status`, `columns`, and `inline`, `batch_status` takes `includeData`, `offset`, and `limit`, and
  the two cancel tools take a `jobId`. What any of these tools does upstream was not verified, and no behavior is claimed for them.
  The same probe no longer listed `firecrawl_job_create` and `firecrawl_search_feedback`, which keep their
  classification. It listed `parseOptions` (with `rules`), `linksOptions`, `screenshotOptions`, `pdfOptions`, and
  `networkOptions` (with `urls`) on `firecrawl_scrape`, and `includeDomains`, `excludeDomains`, `sources` (with
  `type`), and `categories` on `firecrawl_search`; whether they are new since 3.43.1 is unknown. `actions` (with
  `script`) remains inside the accepted risk above. Judged by argument name only, none of the new arguments reads as
  page interaction beyond it, and only `b-researcher` holds either tool, so the reopen condition is judged not fired
  (an inference). What these arguments do upstream was not verified, and no behavior is claimed for them.
- Rejected: a guard that asks whenever `actions` or `profile` is present (harmless waits and scrolls would prompt too);
  a guard that asks only for interactive action types (a new upstream type would pass); classing both tools to ask
  (every search and scrape would prompt); removing both tools from `b-researcher` (it needs them to find and read
  public sources).

Evidence: [`references/mcp_operations.yaml`](../../references/mcp_operations.yaml),
[`skills/registry.yaml`](../../skills/registry.yaml),
[`skills/b-research/prompt.md`](../../skills/b-research/prompt.md),
[`claude/hooks/b-alexandria-guard.mjs`](../../claude/hooks/b-alexandria-guard.mjs),
[`pi/extensions/b-agentic/guard.mjs`](../../pi/extensions/b-agentic/guard.mjs). The OpenCode guard plugin was
removed with the runtime by [ADR-068](ADR-068-opencode-runtime-removed.md).
