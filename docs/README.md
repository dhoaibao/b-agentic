<!-- b-init-managed:start -->

# Docs

What deserves a doc here, and where it goes.

## Before writing a doc

- How the system works is in code and tests.
- Why a line is unusual is in a comment next to it.
- Why a change was made is in the commit body.
- Rules, boundaries, and checks are in [AGENTS.md](../AGENTS.md).

Write a doc only for what those cannot hold. Search for an existing doc and update it in place before
creating one.

## Doc types

### [decisions/](decisions/)

- **When:** a choice that is hard to reverse and that a comment or commit body cannot explain.
- **Name:** `ADR-NNN-<kebab-title>.md`, 3 digits, never reused. The title states the decision.
- **Template:** Status/Date/Supersedes, Context, Decision, Consequences (what must stay true, when to
  revisit), Rejected (one line per alternative with its reason).
- **Length:** at most about 300 words, more only when a security or data decision needs it. Leave out
  implementation detail, changed-file lists, test results, how-to steps, and open work.
- **Changes:** a refinement updates the ADR in place. A reversed decision gets a new ADR with
  `Supersedes: ADR-NNN`, and the old one notes it.

### [backlog/](backlog/)

- **When:** open or deferred work, one file per piece of work.
- **Name:** `<item>.md`.
- **Template:** Problem, Why deferred, What is known, Open questions.
- **No status, no acceptance criteria:** a backlog file is not approved work.
- **Changes:** delete the file once the work is done or dropped. Record an ADR only when the reason for
  dropping it matters later.

### [runbooks/](runbooks/)

- **When:** steps a person or agent runs to set up, operate, or recover the project.
- **Name:** `<verb>-<object>.md`.
- **Template:** Purpose, Prerequisites, numbered Steps, Verify, Troubleshooting. Commands must be
  runnable.

## Names

Use lowercase kebab-case ASCII `.md` names with no dates, except the `ADR-NNN-` prefix, `README.md`, and
`DESIGN.md`. `docs/DESIGN.md` stays at the docs root under `b-design`.

<!-- b-init-managed:end -->

## In this repository

- The design baseline is [ADR-001](decisions/ADR-001-b-agentic-design-record.md).
- A new ADR needs a line in the [ADR index](decisions/README.md), the section order above, an `Evidence:`
  marker, and links to tracked sources. `tooling/validate/decision_design.py` checks this.
- ADRs written before this convention are longer. Shorten one only when you change it anyway.
- `docs/specs/` exists only while a `b-flow` program or an approved spec needs it. A spec there has a
  `Status: draft|approved|implemented` line near the top, which the `b-spec-context` hook reads.
