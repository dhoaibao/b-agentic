---
name: b-init
description: >
  Initialize or refresh repo-local agent instruction docs: canonical
  AGENTS.md plus a minimal CLAUDE.md shim that routes readers to
  AGENTS.md, grounded in repo evidence with user-owned content preserved.
  Also writes docs/README.md, one short index of what deserves a doc
  (decisions, backlog, runbooks) and where it goes.
metadata:
  phase: Build
  execution_mode: main
---

<!-- Generated from skills/registry.yaml and skills/b-init/prompt.md. Edit those sources, not this file. -->

# b-init

Initialize or refresh repo-local agent instruction docs. `AGENTS.md` is canonical. `CLAUDE.md` is a thin shim that imports `AGENTS.md`. `docs/README.md` is the one docs index: it tells agents what deserves a doc, where it goes, and how short to keep it.

## When to use

- The user wants a project-level `/init` equivalent for agent guidance.
- `AGENTS.md` or `CLAUDE.md` is missing, stale, or inconsistent.
- A repo needs a concise maintainer guide grounded in its actual structure.
- A repo lacks a `docs/README.md` index for project docs, or it is stale.

## When NOT to use

- The task is runtime-home installation or adapter config -> use repo docs or installer flow.
- The user wants a broader plan before writing docs -> use **b-plan**.
- The user wants frontend/UI code or behavior changes -> use **b-frontend**; other code or product behavior changes -> use **b-implement**.

## Tool guidance

- `Bash` - inspect the repository layout, status, and existence of referenced paths or commands.
- `Read`/`Edit`/`Write` - inspect source guidance and make precise documentation changes while preserving user-owned text.

## Steps

1. Confirm the target scope (repository root or a subtree) and whether this is a create, refresh, or reconcile operation.
2. Run `rtk git status --short` before inspecting or changing the repository. Preserve unrelated changes.
3. Before drafting, inventory only the evidence needed for a useful guide:
   - language and package manifests, lockfiles, and the repository's actual lint, format, type, test, and CI configuration or scripts;
   - local canonical docs and any documented architecture or design decisions;
   - existing `docs/` files and folders, including `docs/README.md` and `docs/DESIGN.md`; and
   - observable technical surfaces that could make a change unsafe or easy to misplace, such as request/input, authentication, persistence or migrations, rendering/templates/HTML, external integrations, and infrastructure/deployment.
   Treat absent evidence as absence. Do not infer a stack, risk surface, command, owner, policy, or enforcement claim that the repository does not show.
4. Establish the ownership boundary before writing:
   - `AGENTS.md` is the canonical instruction file. Keep `CLAUDE.md` as the exact thin import shim when it is in scope: inside the managed markers, the heading `# Claude Code Instructions` followed by the line `@AGENTS.md` on its own line (not in backticks or a code block), so Claude Code loads `AGENTS.md` instead of relying on the model to read it. Developer-owned text in `CLAUDE.md` stays outside the markers. A legacy managed block holding only the redirect sentence ("Read `./AGENTS.md` first. ...") is replaced by the import on refresh; any other content in that block follows the migration-choice rule below.
   - Only the text between `<!-- b-init-managed:start -->` and `<!-- b-init-managed:end -->` is b-init-managed. `## Project Rules` is developer-owned, must stay outside those markers, and must be preserved verbatim; it must never be regenerated, moved, or deleted during refresh.
   - If a target has meaningful unmarked content, unmarked-content replacement remains a material choice. Do not silently replace it; ask whether to preserve it, explicitly replace it, or stop.
   - A legacy four-section managed block is not proof that every line was generated. Do not silently discard unknown content. Surface it and request a material migration choice before replacing the block.
   - `docs/README.md` follows the same marker rule: only the text between its `<!-- b-init-managed:start -->` and `<!-- b-init-managed:end -->` markers is b-init-managed, and text outside them is developer-owned. An existing `docs/README.md` without markers is user-owned; reconcile it with the same preserve, explicit-replace, or stop choice.
   - Never move, rename, or delete existing docs to match the convention. Report non-conforming docs as a focused gap, or offer to move them as a separate explicit choice.
   - An earlier b-init wrote a README in each docs folder. Leave those files unchanged and report them. Offer their removal as a separate explicit choice, only for a README with nothing outside its markers and no project content, such as an index of docs, inside them.
5. Resolve material choices before editing. Use `AskUserQuestion` for grouped options. Offer a preserve option, a clean-baseline migration option only when the user explicitly approves it, and a stop option. A clean-baseline choice may remove old generated boilerplate, but any specifically identified durable developer rule must be moved to `## Project Rules` verbatim rather than lost. Without an explicit choice, leave the existing content unchanged.
6. Build the managed block as a slim, strong, usable operating guide. It must contain exactly these ordered top-level sections and no other level-two section:
   - `## Repository Purpose` - one short paragraph stating what the repository ships or maintains, grounded in repository evidence.
   - `## Project Operating Guide` - use descriptive nested headings only as evidence warrants. Cover only (a) architecture and change map: where relevant changes belong; (b) canonical sources, generated outputs, and required change flows: what owns truth and which companion or regeneration steps are required; (c) project-specific constraints and boundaries that could cause an incorrect change; and (d) one short nested heading (for example `### Documentation`) that points to `docs/README.md` for creating and updating docs; do not copy its folder roles, naming, or templates into `AGENTS.md`.
   - `## Verification` - list each existing, applicable repository verification command once. Keep this to normal checks for the project, not an exhaustive setup, release, diagnostic, or tool-readiness catalog. If an applicable check is absent, state a focused gap or TODO instead of inventing a command.
7. Create or refresh `docs/README.md` between its managed markers. It is the only docs file b-init writes: create no docs folder, folder README, `.gitkeep`, or other placeholder, because a folder appears with its first doc. Name a folder that does not exist yet in backticks, not as a link. Keep the file short; it states:
   - What needs no doc: how the system works is in code and tests, why a line is unusual is in a comment, why a change was made is in the commit body, and rules, boundaries, and checks are in `AGENTS.md`. Write a doc only for what those cannot hold.
   - The three doc types, each with its naming, template, and rules:
     - `decisions/`: `ADR-NNN-<kebab-title>.md` (3 digits, never reused), only for a choice that is hard to reverse and that a comment or commit body cannot explain. The title states the decision; then Status/Date/Supersedes, Context, Decision, Rejected (one line per alternative with its reason), Consequences (what must stay true, when to revisit). Aim for at most about 300 words, more only when a security or data decision needs it. Leave out implementation detail, changed-file lists, test results, how-to steps, and open work. A refinement updates the ADR in place; a reversed decision gets a new ADR with `Supersedes: ADR-NNN`, and the old one notes it.
     - `backlog/`: `<item>.md`, one file per piece of open or deferred work; Problem, Why deferred, What is known, Open questions. It has no status and no acceptance criteria: a backlog file is not approved work. Delete it once the work is done or dropped, and record an ADR only when the reason for dropping it matters later.
     - `runbooks/`: `<verb>-<object>.md`, for steps a person or agent runs to set up, operate, or recover the project; Purpose, Prerequisites, numbered Steps, Verify, Troubleshooting. Commands must be runnable.
   - Any other `docs/` folder that already holds docs, with its one-line role; for example `specs/` for approved specs with their acceptance criteria.
   - Shared rules: search for an existing doc and update it in place before creating one; use lowercase kebab-case ASCII `.md` names with no dates, except `ADR-NNN-` prefixes, `README.md`, and `DESIGN.md`; `docs/DESIGN.md` stays at the docs root under **b-design**.
8. Include only facts that answer where to change, source of truth, required companion or regeneration changes, a non-obvious project constraint, or how to verify. Prefer links to deeper docs over copied catalogs. Omit non-actionable catalogs or link to deeper docs instead of copying them into `AGENTS.md`. Ground non-obvious claims in paths or links to evidence, and distinguish configuration-backed conventions from contextual boundaries or gaps.
9. Apply the output quality standard: slim means no duplicated facts or exhaustive catalog; strong means explicit ownership, evidence, boundaries, and verification; usable means an agent can find the next edit and required flow quickly. Preserve the project's "slim, strong, usable" philosophy as a concrete b-init output quality standard.
10. Keep generic kernel workflow, tool, and secret policy out of the project supplement. The always-loaded kernel owns that guidance; do not restate, weaken, or replace it. If evidence is insufficient, write a bounded gap rather than a generic best-practice or security catalog.
11. Verify that referenced paths and commands exist. Use `Bash` for repository-local checks, regenerate any generated skill output from its canonical source, confirm `docs/README.md` exists with resolving links and that no docs folder, folder README, or placeholder file was added, and inspect the diff for noise, discarded developer rules, duplicated verification, or invented detail.

## Output format

Files changed (including `docs/README.md`), repository evidence used, verification, and any focused gaps left intentionally unresolved.

## Rules

- Keep `AGENTS.md` primary and `CLAUDE.md` a minimal `@AGENTS.md` import.
- Under `docs/`, write only `docs/README.md`; never move or delete existing docs without an explicit choice.
- Preserve developer-owned `## Project Rules` verbatim outside the managed markers.
- Edit canonical sources and regenerate generated skill output; do not hand-edit `SKILL.md`.
- Prefer evidence-backed orientation and links over metadata dumps or command catalogs.
- Use explicit migration choices and focused gaps instead of guessing or silently discarding content.
- Keep the result slim, strong, and usable.
